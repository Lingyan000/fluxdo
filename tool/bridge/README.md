# 统一原生核心的桥接

正常开发直接使用随源码提交的绑定。只有在修改原生接口时才需要安装生成器。工具使用独立的 Dart 包和版本锁，应用无需依赖生成工具。

## 生成和校验

1. 使用项目固定的 Rust 和 Dart，准备好 rustfmt、含 libclang 的 LLVM 及本机编译原生核心所需的依赖。自动探测失败时可将 `LIBCLANG_PATH` 指向库文件或所在目录。运行 `mise r bridge:setup` 在仓库内安装固定版本的 cbindgen、FRB 生成器和 cargo-expand。用 `mise r doctor` 检查版本，生成工具缺失只作为可选项提示。
2. 修改接口后运行 `mise r bridge`，或用 `mise r bridge:watch` 监听源码和配置。一次命令同时更新 C ABI 绑定、FRB 的 Rust 和 Dart 代码以及符号清单。首次展开 FRB 接口需要 Cargo 编译依赖，后续可复用缓存。
3. 运行 `mise r bridge:check` 独立重生成并列出缺失、过期、多余的产物。检查不回写产物。提交改动前运行 `mise test:arch` 检查接口契约和模块边界。
4. 修改 Rust 代码后运行 `mise r native:clippy`（或在 `core/` 内运行 `cargo lint-core`）。工作区对裸指针接口、所有权移交和跨等待点持锁等问题启用强制检查。网络 FFI 中的生产代码还要在每个 `unsafe` 块前用 `// SAFETY:` 说明安全条件。

两路生成和签名校验全部成功后才替换有变化的文件。FRB 的 Dart 输出目录只放生成代码，删除 API 模块后会清理带 FRB 生成标记的旧文件。发现来源不明的额外 Dart 文件时会停止更新。CI 用同一入口的 `--ffi-only` 和 `--frb-only` 分开运行，便于分别安装依赖和定位失败。

## 已有 C 接口

修改 Rust 导出和 `core/fluxdo_core/src/lib.rs` 的保留符号后，一起提交 `lib/services/native/generated/` 下的 `fluxdo_ffi.g.dart`、`ffi_preflight.g.dart` 和 `tool/bridge/abi.json`。中间头文件只存在于临时目录。

五端共用一份 Dart 声明。生成器按 `fluxdo_<模块>_<操作>` 分组，读取整组和单个锚点上的 `target_os` 条件。Android 专属符号只在 Android 检查，JNI 和仅调试的入口不进入发布绑定。修改平台条件后也要重新生成预检代码。

服务通过 `FluxdoCoreLibrary.open(FluxdoModule.net)` 等入口选择模块。加载器在注册回调或分配原生资源前解析该模块的所有发布入口，成功后返回同一份绑定。任一入口缺失时该模块加载失败，其他模块仍可独立加载。服务层负责可空回调、取消和缓冲释放，页面层只使用服务 API。

## 网络宿主生命周期

控制 isolate 用 `fluxdo_net_host_generation()` 读取宿主代际，核心未启动时也可调用。代际使用 64 位整数。配置里的 `_host_generation` 约束这次启动所属的宿主，`fluxdo_net_ensure_init` 只在配置一致时复用核心。缺少复用入口时初始化失败，避免强制重启其他 isolate 正在使用的核心。

`fluxdo_net_init` 和 `fluxdo_net_ensure_init` 成功时返回监听端口，失败时返回负数。宿主须按符号判断成败，只有无效配置使用 `-1`。失败后把原始返回值交给 FRB 的 `read_network_start_failure`，得到错误类型、发生阶段和相同配置是否可能重试成功。该查询按传入的值解码，不依赖线程、当前核心或最近一次调用。端口、零与未知错误码返回空值。查询失败时保留原始错误码，不自动重放启动。

启动结果只说明本次配置是否生效。控制 isolate 独立读取当前运行状态，重配置被拒绝时原实例仍可继续提供服务。设置页保留本次应用设置的失败详情直到用户重新应用，后台 UA 刷新不覆盖这条提示。错误详情只传固定分类，不携带证书、代理凭据或原始异常文本。

关停时把启动所用的代际传给 `fluxdo_net_shutdown_if_generation`。Rust 在同一临界区内核对代际、摘取核心和在途请求，随后在锁外关停。返回 0 表示成功，-2 表示宿主已经切换，-1 表示参数无效或内部异常。过期请求不能重试为无条件关停。

普通关停保留事件端口和日志订阅。热重启时，原生宿主在旧 isolate 销毁前同步调用 `fluxdo_net_detach_host`。从清理开始到切换代际并摘走旧请求为止，事件和日志注册返回 0，原生诊断的固定槽也不接受新回调。调用方应当释放本次注册准备的资源，不能把旧指针留到新代际使用。

单个宿主注销和全局清理都要等待对方正在清理的投递退出。从注册表摘除条目时，已经开始的投递仍可能使用其函数指针。Dart 等注销返回后再关闭消息端口。切换代际后先放开注册和注销，再等待旧任务退出，避免任务清理时反过来等待宿主交接。正常投递、回执与日志取批不获取交接锁。

事件和日志使用各自的端口，宿主号统一分配，跨代不复用。非零宿主号可以无损放入目标平台的指针，作为 `NativeFinalizer` 的不透明令牌。原生终结器只读取编号，不解引用。主动注销后解除终结器，迟到的清理不会影响其他订阅。

## 网络事件和缓冲区所有权

每个发起请求的 Dart isolate 通过 `fluxdo_net_register_event_port` 注册独立的 `RawReceivePort` 和虚拟机的 `NativeApi.postCObject`。请求必须携带注册返回的非零 `host_id`。打包壳使用 `dart-sys` 提供的消息类型，网络子核心只依赖投递函数。

端口消息为 `[请求号, 事件类型, 回执号, Uint8List]`。收到的字节可直接交给响应流，消费者在请求结束后仍可保留和修改。禁止通过异步 Dart 回调交接需要另行释放的裸指针。

下载时，每个事件最多投递 256 KiB。打包层根据缓冲的来源和占用情况选择投递方式。

- 至少 64 KiB、长度等于分配容量的独占合并缓冲，在额度足够时通过 `kExternalTypedData` 移交，省去端口复制。投递成功后由虚拟机调用终结器释放，即使接收 isolate 在处理消息前退出也一样。投递失败由发送方立即释放。终结器仅持有字节，不依赖请求及宿主。
- 额度不足、协议栈的单个分片、小块、未装满的缓冲和控制消息使用 `kTypedData`。虚拟机在 `Dart_PostCObject` 返回前复制，Rust 随即可复用合并缓冲。这样共享存储不会暴露给可写视图，短尾片也不会长期持有大分配。

进程内所有网络端口共享 12 MiB 外部缓冲额度。移交前按字节预占，投递失败或终结器释放分配后归还。回执、请求结束和注销宿主都不能提前归还额度，因为消费者仍可保留视图。额度不足时当次直接同步复制，网络线程无需等待垃圾回收。这一限制仅覆盖 Rust 移交的外部字节，Dart 堆和进程总内存另计。

原生诊断回调接收独立的缓冲区，仍由调用方通过 `fluxdo_net_buffer_free` 释放。

首块仅合并已经就绪的数据，不等下一帧。正文长度未知、正文不超过 256 KiB 或接收时限不超过 1 毫秒时，后续分块也遵循这条规则。

已知正文超过 256 KiB 且不超过 1 MiB 时，后续批次至少已有 64 KiB 数据才等待合并，零散小帧仍立即交付。已知正文超过 1 MiB 时，后续批次从第一个非空分片起就可以等待。每批共用 1 毫秒的窗口，后续帧不延长窗口。达到投递上限或收到最后一块时立即结束合并，发生错误时先交付已读到的字节。等待时间计入接收时限，实际唤醒时间受系统调度影响。

下载背压独立于字节所有权。携带非零回执的事件在处理结束时调用 `fluxdo_net_ack_event(host_id, receipt)`，包括解码异常、请求已取消、事件类型未知的情况。每个回执只会归还一次该宿主的许可。

上传时每个请求只有一个写入者，每块最多 64 KiB。每个请求的队列同时限制为 512 KiB 和 128 块，任一上限都不能超过。这样能容纳 8 个 64 KiB 分块或 128 个 4 KiB 分块，同时限制极小分块的管理开销。队列额度只统计待发送的正文，不包含协议栈已取走的数据。

应用、冒烟测试和基准都经 `NetworkUploadWriter.write` 调用 `fluxdo_net_request_write_from`。Rust 释放请求表锁、取得队列空位和整块所需的字节额度后才分配分块，随后在调用线程上同步调用填充函数。Dart 从源数据的指定区间直接复制到 Rust 将要入队的缓冲区。空块和队列已满时都不会执行填充。短写、出队和丢弃分块都会释放相应额度。

填充函数只能写入给定区间，不能读取未初始化的字节、保存指针或把视图带出回调。Rust 不保存函数指针，不从工作线程调用它。Dart 在同步调用返回或抛错时解除对源数据的引用。同一 isolate 可以交替上传多个请求，填充期间禁止重入。原生诊断工具用 `fluxdo_net_request_write` 提交已有的 C 缓冲区，两个宿主共用队列、背压和统计逻辑。

写入返回 0 才推进偏移量。返回 -1 时停止上传，等待请求终态。两个写入入口遇到超过 64 KiB 的分块都返回 -2，填充回调缺失或填充长度不符也返回 -2，Dart 取消该请求。返回 1 时调用 `fluxdo_net_request_watch_writable` 订阅一次可写通知。Rust 记住本次分块长度，在登记时重新检查容量，避免漏掉两次调用之间的出队。若只腾出部分字节，继续等到能写入整个分块才通知。

| 登记返回值 | 宿主行为 |
| --- | --- |
| 0 | 队列有空位且字节额度足够，立即重写当前分块 |
| 1 | 等待本请求的 `writable` 事件（类型 4、回执 0、空字节）再重写当前分块 |
| -1 | 写入端已关闭，停止数据源，由请求终态决定结果 |

等待时不读取下一块，不启动重试定时器。取消、提前拒绝、请求终态或释放宿主都会结束等待，忽略迟到通知。只有源流正常读完才调用 `fluxdo_net_request_finish`。加载时必须能解析可写通知入口，更新 Dart 代码时需同步重建原生库。

后台任务结束前显式调用 `NetCoreHttpAdapter.releaseEventHost()`，原生注销时取消该宿主的请求并释放所有未确认许可。端口投递失败也会注销宿主。若 isolate 被强制终止，`NativeFinalizer` 可以用宿主号补做清理，不能依赖它按时运行。宿主代际切换由 `fluxdo_net_detach_host` 同步清理。

iOS 原生指纹探针通过 `fluxdo_net_set_event_callback` 使用同一张表的 0 号槽。直接接收 C 回调的原生调用方仍需用 `fluxdo_net_buffer_free` 归还原指针和长度。应用不从消息端口切换到 C 回调。

高亮和 SVG 的输入及输出参数由 `Arena` 管理。调用成功后先登记与所在核心匹配的释放函数，再解码、复制或发送结果。高亮语言名借自 Rust 静态数据，Graphviz 的输出由任务句柄持有，两者都不能单独释放。

### 请求队列统计

刷新完整状态后从 `NetCoreStatus.requestMetrics` 读取。日志导出时单独采集，写入 `device_info` 的 `coreRequestMetrics`。两者经 FRB 读取同一组计数，核心停止或未取得有效快照时为空。只统计宿主经桥接提交的请求，覆盖所有 isolate，不含 WebView 隧道和核心内部探测。

| 字段 | 含义 |
| --- | --- |
| `inFlight` | 仍在原生请求表中的请求数 |
| `cancelled` | 以取消结束的请求总数。对同一请求重复发取消指令只计一次 |
| `queuedUploadBytes`、`peakQueuedUploadBytes` | 上传队列当前和峰值字节数。出队交给协议栈或丢弃时扣除 |
| `uploadWouldBlock` | 上传队列满时写入返回重试的次数。同一块重试多次会重复计数 |
| `pendingResponseBytes`、`peakPendingResponseBytes` | 等待 Dart 回执或原生调用方释放的响应体载荷，按实际字节数统计当前值和峰值 |
| `pendingResponseBudgetBytes` | 上述载荷占用的预算，每块至少计 4 KiB。每个请求独享 1 MiB 上限，多个请求的总数可以超过该值 |
| `responseBudgetWaiters`、`responseBudgetWaits` | 当前等待下载预算的请求数，以及进入等待的累计次数 |
| `responseBudgetWaitMicros` | 已结束的预算等待累计微秒数，包含被取消的等待，排除网络收包、等待订阅和流暂停 |

请求终态和响应回执有各自的生命周期。`inFlight` 降到零时仍可能有待确认的字节。各计数独立采样，比较两次读数时应考虑期间的并发收发。桥接队列字节数不包含协议栈、解压器或应用已接收的内容，不能据此推算进程总内存。

配置重建允许在途请求继续，因此沿用同一批次的计数。显式关停或宿主脱离会切换批次，晚到的回执和任务清理只修改原批次。跨批次不能用累计值相减计算增量。

## 核心日志

已初始化落盘日志的 isolate 通过 `fluxdo_net_register_log_port` 注册独立的 `RawReceivePort` 和 `NativeApi.postCObject`。端口消息只有一个整数宿主号。收到自己订阅的通知后，Dart 等待 8 毫秒合并短时日志，再调用 `fluxdo_net_take_log_batch(hostId, 0)`。一次至多取 32 条、64 KiB。仍有积压时核心再发一次通知，宿主无需轮询。返回值为空指针时没有待取内容。其他情况都由宿主用 `fluxdo_net_free_string` 归还一次。

每个宿主最多保留 256 条记录，记录的 JSON 合计不超过 256 KiB。超限时先淘汰低优先级，同级保留最新记录。无法放入单批的记录直接计入丢弃数。批次字段 `records` 按入队顺序排列，每条包含 `level`、`timestampMs`、`target`、`message` 和 `fields`。时间为事件发生时的 Unix 毫秒数。批次字段 `dropped` 统计上次取批以来丢弃的条数。日志继续经过请求归属和统一脱敏处理。

显式落盘、清空日志或释放宿主时使用 `fluxdo_net_take_log_batch(hostId, 1)` 读取当前有界快照。主动取批保留已发出的通知，避免重复唤醒。`releaseLogHost()` 取消定时器并读取快照，调用 `fluxdo_net_unregister_log_host` 后关闭端口。

日志端口设置 `keepIsolateAlive = false`。首次通知或后续通知投递失败时，Rust 只移除该订阅。已有通知尚未消费时，队列不会再次发通知。此时 isolate 退出可由 `fluxdo_net_finalize_log_port` 补做注销，释放未读记录。终结器没有及时性保证，也不负责落盘。要保留剩余日志，宿主应在退出前主动取批并完成落盘。

原生调用方的 `fluxdo_net_register_log_batch_host` 使用相同的队列和取批协议。每条事件按有订阅者的格式各编码一次。批量宿主共享不可变记录，队列和丢弃计数各自独立。逐条回调的每个宿主都取得独立缓冲区，必须各自归还。Dart 只用消息端口接收通知。

## 签名兼容性

`mise r bridge:abi` 从 ffigen 查找符号时使用的原生类型提取签名，展开回调，核对 `abi.json` 中的参数顺序、整数位宽、指针层级和返回类型。它忽略 Dart 参数名称和排版。生成器只接受兼容的新增入口，覆盖或删除旧签名时会在写入前退出。需要修改已有协议时，请保留旧导出并新增版本化入口。

PR 会用目标分支的基线再次检查。也可以执行 `mise r bridge:abi <旧版 abi.json 路径>`。签名检查覆盖 Dart 使用的 C 入口。JNI 在 Android 编译时校验原生函数类型，并通过模拟器验证宿主交接，内存所有权、同类型参数的语义和错误码仍需通过调用测试确认。

## 发布产物校验

在仓库根目录运行 `mise r bridge:exports <平台> <架构> <文件> [--debug]`。默认按 Release 校验，调试库在文件名后加 `--debug`。例如在 Windows 本地执行 `mise r bridge:exports windows x86_64 core/target/release/fluxdo_core.dll`。检查器只依赖 Dart SDK 和 LLVM 命令行工具，无需运行生成器。

| 平台 | 发布架构 | 检查文件 |
| --- | --- | --- |
| android | arm64-v8a、armeabi-v7a、x86_64 | 从 APK 解出的 `lib/<架构>/libfluxdo_core.so` |
| ios | arm64 | 最终可执行文件 `Runner.app/Runner` |
| macos | arm64、x86_64 | `fluxdo.app/Contents/Frameworks/libfluxdo_core.dylib` 的对应架构 |
| windows | x86_64 | `Release/native/fluxdo_core.dll` |
| linux | x86_64 | Flatpak 安装目录的 `native/libfluxdo_core.so` |

Windows、Linux 和 Android 将 `llvm-readobj` 加入 PATH，Android 可直接使用 NDK 中的版本。Apple 平台通过 `xcrun llvm-objdump` 读取 dyld 导出表。iOS 的静态库还要经过最终链接和裁剪，必须检查 Runner。

检查器先对照打包壳的 `SymbolPtr` 保留表核对已提交的 Dart 绑定和模块预检代码，再根据整组和单个符号上的 `target_os`、`debug_assertions` 条件计算目标平台的实际导出清单。检查器还会核对从 FRB 的 Dart 绑定提取的动态查找入口，防止旧库因兼容回退而混入发布包。调整条件写法时同步更新 `contract.dart` 和 `test/architecture/native_exports_test.dart`。架构或文件类型错误、缺少入口、多出 `fluxdo_` 或 `Java_` 入口都会使检查失败。PR 先构建 Linux Release 核心验证 LTO 和裁剪，发布时再按上表检查各端打包结果。

## 运行时验证

在仓库根目录运行 `mise r bridge:hosts`，可在安装移动端 SDK 之前检查正式应用的宿主接入。传入 `android` 或 `ios` 可只检查一个平台。原生桥接 CI 在启动模拟器前检查两端，标签构建在编译前检查当前平台。

- Android 从 Gradle 命名空间和主清单找到 Application，检查 `onCreate` 中的初始化顺序、统一库的加载、应用上下文交接及静态 JNI 方法与 Rust 导出是否对应。
- iOS 从共享 scheme 引用的 Runner 应用目标逐项检查构建配置。设备和模拟器的 SDK 链接参数必须分别用 `-force_load` 加载[构建脚本放置的静态库](../_native_artifacts.dart)，并保留动态导出，供 Dart 在进程中查找符号。

这项检查读取仓库里的源码和工程配置。Gradle 合并清单、Xcode 最终解析的设置以及链接裁剪仍需结合实际构建产物和运行结果验证。

桌面端先执行 `dart pub get --directory=tool/bridge --enforce-lockfile`，在 `core` 目录执行 `cargo build --release --locked -p fluxdo_core --lib`，回到仓库根目录运行 `mise r bridge:smoke <Release 动态库路径>`。命令先校验导出，再在隔离的 Dart 进程中使用应用加载器打开指定库。测试只监听回环地址，通过 C ABI 控制核心启停，用 FRB 验证网络状态、日志诊断、DNS 缓存与节点优选状态，用大于单请求预算的回环响应验证端口传输和回执，检查 C 字符串释放、等价配置复用、同端口重启、过期宿主拒绝、重复关闭和 SVG 像素缓冲区归还。

桌面发布 CI 还将 `tool/bridge/probe.dart` 编译成 AOT 快照，用 `dartaotruntime` 加载同一份发布库，检查后台 isolate 退出后的日志和下载资源回收。

要用同一份核心验证 Flutter 应用行为，在仓库根目录执行 `mise r bridge:test <桌面动态库路径>`。例如 Windows 上可执行 `mise r bridge:test core/target/release/fluxdo_core.dll`，Linux 上可在 `mise r bridge:probe` 后执行 `mise r bridge:test core/target/debug/libfluxdo_core.so`。命令复用项目的测试预处理，设置 `FLUXDO_TEST_CORE` 指向指定库，并关闭 `FLUXDO_LIVE`。启动失败、配置保护、VPN 恢复和桥接查询均可离线验证。

新增同类测试时，在 `test/**/*_test.dart` 中通过 `Platform.environment['FLUXDO_TEST_CORE']` 读取路径。未提供路径时，普通测试可以跳过依赖核心的用例。`bridge:test` 自动收集这些文件，逐个核对 Flutter 的 JSON 报告。缺库、未发现测试、文件没有执行可见用例、用例失败或跳过、报告不完整都会使检查失败。

在 `core` 目录运行下列命令，可在 Rust 测试进程中复现发布检查覆盖的持锁异常、宿主交接、日志注销、请求背压和任务回收。

```sh
cargo test --locked --release -p fluxdo_net --lib -- ffi:: host_callback:: log:: tasks:: core::tests::
```

GitHub Actions 的 **Native bridge** 工作流在相关 PR 和分支推送中校验绑定、检查正式移动宿主配置，并复用 Linux 探针的 Debug 库执行 Flutter 回归。同一 PR 的新检查会替换整次旧运行。同一分支连续推送时，Linux 探针和各端模拟器分别取消重复任务，避免后一次推送没有改动某个宿主时漏掉该端的验证。

移动端按[宿主输入](../ci/bridge_mobile.json)选择模拟器。PR 比较分支与共同祖先之间的差异，推送比较前后两份快照。删除和重命名会保留原路径。单端宿主、构建配置或模拟器脚本改动只追加对应平台。共用冒烟脚本、核心加载器或两端宿主同时改动，以及首次推送缺少基线时，都会检查两端。只改通用 Rust 实现、网络业务、工作流或分流规则时，模拟器不启动。

推送 `v*` 标签或选择 **Run workflow** 会额外验证 Linux、Windows 和 macOS 的 Release 库，并运行两个移动端模拟器。手动验收独立运行，无需发布标签、生产签名或上传权限。移动端在临时目录创建独立的测试宿主，复用正式 Dart 加载器和绑定。每端模拟器启动和测试共用 10 分钟，Release 核心编译和设备包构建单独计时。

- Android 在 x86_64 模拟器安装测试签名的 Release APK，使用正式 Kotlin 入口初始化 JNI，检查应用进程返回的结果。
- iOS 检查未签名的设备 Release Runner，再把模拟器架构的 Release 静态库链接到 Flutter 调试宿主中执行集成测试。

这些检查聚焦原生核心和桥接。正式应用的打包差异仍由标签构建逐端验证。

## 桌面桥接性能基准

在仓库根目录先执行 `dart pub get --directory=tool/bridge --enforce-lockfile`，并确保 LLVM 的 `llvm-readobj` 或 `llvm-objdump` 可用。运行 `mise r bridge:bench` 会构建本机 Release 核心，也可以给出指定的动态库路径。命令校验导出后编译一份 Dart AOT 快照。回环服务端、客户端各自运行在独立进程中。网络测试完成后，再用单独的进程测量日志和内存复制，避免改变网络计时和客户端内存峰值。所有场景沿用正式加载器和生成绑定，不覆盖应用目录中的库。

```sh
mise r bridge:bench
mise r bridge:bench -- --rounds=100
mise r bridge:bench -- --rounds=20 --upload-chunk-kib=4
dart tool/bridge/benchmark.dart core/target/release/fluxdo_core.dll
dart tool/bridge/benchmark.dart --compare before.json after.json
```

每次成功运行都会在 `build/bridge_bench/` 生成独立 JSON 报告。对比时把基线报告放在前面，百分比相对第一份计算。请在同一台机器、相同负载下交替运行两份库，使用同一版脚本、Dart SDK、架构、轮数和场景配置。报告版本 2 包含图片场景和 AOT 服务端，不能与不同版本的报告直接比较。常规网络回归只校验统计逻辑，不设跨机器速度门槛。

- **同步调用**。每项预热后采集 51 批，P50 和 P95 取每批平均单次耗时的最近秩。宿主代际经 C ABI 读取。诊断和完整状态经 FRB 读取，时间包含 Rust 采集和 Dart 桥接解码。不同调用的差值不能作为桥接层开销。
- **模板字段**。`readStatus.withFixedFields` 读取状态后，通过只读视图取出就绪标志与 H3 校准代际。`readStatus.withTemplateFields` 还读取验证范围和 H3 活动，两层扩展 JSON 都要解析。`readDiagnostics.withTemplateFields` 测量日志诊断查询和详情展开。每次调用都读取新快照，计时不含跨 isolate 传递。
- **回环传输**。服务端在父进程中只监听本机。默认预热后运行 20 轮，按轮交替场景顺序。每轮单并发和 12 并发各取 240 个 64 KiB 响应，图片场景用 6 路并发取 48 个 512 KiB 响应，另分别下载和上传一个 32 MiB 文件。检查状态码、总字节和各块首尾字节。吞吐取各轮速率中位数，延迟分位数覆盖全部请求。结果包含本机 HTTP 与事件调度，未经过 Dio、外网、磁盘或界面渲染。
- **下载投递**。各下载场景的 `response` 记录请求发起到 Dart 收到首个非空数据块的耗时 `firstDataMs`，包含响应头处理和恢复读取。只统计完整下载的 `data` 事件，排除预热和取消请求。`eventsPerRequest` 为总事件数除以请求数，`bytesPerEvent` 为总字节数除以总事件数。
- **上传写入**。每轮上传 32 MiB，默认按 64 KiB 分块。`--upload-chunk-kib` 可指定 1 到 64 的整数，只改变上传，末块按剩余长度写入。`uploadBackoff.chunkBytes` 记录分块大小。对比时两份报告必须使用同样的大小，未记录该字段的报告按 64 KiB 处理。`uploadWriteMs` 记录每轮同步调用的累计耗时及其 P50、P95，包括队列已满时立即返回的尝试。两份报告都含该字段时，对比命令会列出这两个分位数。
- **上传背压**。每轮核对 Rust 队列写满次数、Dart 重试次数与立即恢复和收到可写通知的次数之和。报告在 `uploadBackoff` 里标记 `mode: writable`，记录 `immediate`、`notifications` 和登记到恢复执行的累计耗时 `elapsedMs`。等待期间 Rust 仍可发送数据，等待占比不能直接折算为可节省的耗时。
- **资源回收**。每轮额外并发发起 12 个下载，在收到首块时取消。要求取消计数准确、在途请求和等待者清空、上传队列和待确认响应的字节与预算归零。记录预热、每轮结束 250 ms 后、关停 500 ms 后的客户端常驻内存以及进程峰值。RSS 还受虚拟机、分配器和操作系统缓存影响，不以单次读数判断泄漏。

### 日志和内存复制

报告的 `bridgeCosts` 记录独立进程的采样结果。两份报告都含有该字段时，`--compare` 还会核对每轮日志数、突发条数、复制总量和分块大小，再比较相应分位数。

- **日志生产**。使用相同配置调用 `fluxdo_net_ensure_init` 复用回环核心，每次产生一条短 debug 日志。预热三轮后，每轮分别在普通和详细级别连续调用 256 次，交替两组的先后顺序。`logs.filteredUs` 和 `enabledUs` 包含配置解析与复用检查。`incrementUs` 先按轮相减，再计算每条日志的 P50、P95，估算开启详细日志增加的同步开销。单轮差值可受调度影响而为负。
- **日志消费**。按真实端口通知取批，每轮校验接收数量与来源。`takeUs` 包括取批、UTF-8 解码和归还原生字符串，`decodeUs` 只计 JSON 解码，均按每条记录计算。两项都不含等待通知、应用层合并窗口、脱敏和落盘。常规场景要求全部送达。`overflow` 单独连续写入 1,024 条后才开始读，核对接收和丢弃之和，结果只描述这次突发负载。
- **Dart 脱敏与编码**。`logPreparation` 交替使用预先构造的短日志和含用户路径、查询参数、授权字段的结构化日志，计时从调用 `LogPolicy.prepare` 到得到带换行的 UTF-8 JSONL。每轮各处理 32 条，以每条平均微秒数统计 P50 和 P95。这里不含端口取批、请求关联、订阅、去重和文件写入。样本与真实端口测试不同，两组耗时不能直接相加。仅在两份报告都有这一项且样本规模相同时比较。
- **内存复制**。`copy` 在预分配的原生内存和 Dart `Uint8List` 之间按 64 KiB 分块，每轮每个方向各复制 32 MiB。计时只覆盖 `setRange` 循环，不包含内存分配、协议栈、虚拟机消息投递或调度。该值是本机内存复制的参考值，不能直接从下载耗时中扣除。

## 结构化网络查询

应用在后台控制 isolate 串行执行启动、网络状态刷新、日志诊断、DNS 缓存查询、节点优选状态查询和关停。首次查询或启动之前，`NetworkStatusBridge` 复用统一加载器选定的核心，核对 C 函数地址、FRB 运行时符号、生成版本和接口哈希。应用预检和发布检查的符号清单都从锁定版本的 FRB 绑定生成，包含首次调用时才解析的分发与释放入口。

启动错误分类、网络状态、出口标识、日志诊断、DNS 缓存、节点优选状态仅通过 FRB 查询。启停、配置写入、请求、事件端口注册、背压回执和缓冲区释放使用 C ABI。不得为同一查询增加第二套 JSON 接口。iOS 指纹测试宿主没有 Dart 运行时，调试专用的 H3 探针一次返回校准证据和样本，发布库不导出探针。

初始化失败时报告错误，禁止启动或替换核心。控制 isolate 只缓存成功初始化的桥接。查询异常直接交给业务层处理，普通状态刷新失败时保留上一次状态。启动已成功但附带的查询失败时，先发布已确认的端口，下次刷新再获取完整状态，避免重放启动操作。

`core/net_core` 采集状态，`core/fluxdo_core/src/api.rs` 将其转换为桥接类型。核心停止时只返回宿主代际和空的运行状态，避免将未知的代理、模板配置写成默认值。完整状态和日志诊断共享模板与 H3 校准字段。缓存版本、采样次数、就绪状态和失败原因由生成代码传输。随 TLS 后端、探针端口和事件变化的审计详情保留嵌套 JSON。

TLS 和 HPACK 审计随采样模板发布失效，首次读取在采样锁外计算。H3 探针详情独立复用，端口、证书或活动变化以及校准重置都使其失效。活动在同一校准代际内也能变化。Rust 复用不可变详情及其 JSON 编码。请求计数、校准结论和连接统计按需实时读取。

启动和刷新状态时，Dart 把本次查询的类型化字段和两段扩展 JSON 随快照交给调用方。读取连接数等状态属性无需构造详情表。`templateDiagnostics` 与其中的 `h3` 是独立的只读视图。查询固定键时以类型化字段为准，即使值为空也覆盖同名扩展。读取扩展键或枚举键时才解析这一层的 JSON，结果仅在该快照内复用。解析错误在访问对应扩展时报告，其他层和固定字段仍可读。延迟读取不会再次调用核心。

每次导出日志都通过 `read_network_diagnostics` 读取实时快照，跳过连接池、监听端口和隧道计数。Rust 采集诊断时排除采样 UA 和调试探针证书，Dart 展开后再次过滤这两个键，保留未知的协议详情。读取失败、数据无效和核心未启动分别处理，诊断结果不更新业务状态。

`read_network_route_key` 可在网络核心启动前调用。Rust 用 UDP 套接字查询系统为 IPv4、IPv6 选择的本地源地址，不发送数据。仅将 IPv4 地址与 IPv6 前 64 位生成的进程内比较值交给 Dart。标识不能落盘、写入日志或跨进程比较。两条路由都不可用或采样失败时返回 `null`，不能用它判断断网。不同网络可能分配相同的源地址，目标特定的分流变化也可能无法观察到。

`ConnectivityService` 收到平台原始通知后再比较网络类型集合和出口标识。首次联网只记录基线。类型切换、可比较的出口变化或持续断网 500 毫秒后重连时，先重置连接和路由记忆，再发布恢复状态。仍在有效期内的 DNS 答案继续使用。回到前台时先完成检查再恢复轮询。出口未变且挂起不足 90 秒时复用连接。挂起更久或无法核对出口时只清连接。

DNS 统计和明细来自同一批解析器，每个子缓存只遍历一次，用相同时间点判定有效期。设置页仅统计时传入 `includeRecords: false`，Rust 会跳过明细构造、地址转换和 ECH 编码。界面条目数沿用域名、IP、ECH 正缓存和首选 IP 四项之和。完整查询保留记录类型、值列表和毫秒有效期。清空缓存仍通过同步 C 接口执行。

节点优选只迁移状态查询。配置下发和手动重新优选使用同步 C 接口。阶段、赢家、测速计数、错误和时间由生成代码传输。用于下次启动的 `state` 仍由核心定义，宿主只保存并回传。核心未启动时 `state` 为 `null`，保留已有缓存。核心运行且优选停用时返回 `{}`，清空旧缓存。轮询有未完成的查询时跳过当次定时任务，主动刷新、配置下发或核心重建后忽略迟到的旧快照。

- 使用统一生成命令，一起提交 `core/fluxdo_core/src/frb_generated.rs`、`lib/services/native/generated/frb/` 和 `tool/bridge/frb_exports.json`。保持打包壳、应用、工具包和代码生成器使用同一版 FRB。
- 验证已有代码时，先用 `dart pub get --directory=tool/bridge --enforce-lockfile` 准备依赖，再运行 `mise r bridge:probe`。它在桌面主机构建调试库，在独立进程中跨 isolate 对照启动、运行、关停和宿主切换时的网络状态、日志诊断、DNS 缓存与节点优选状态。探针还会在下载等待回执时强制终止接收 isolate，先核对旧任务和预算的释放，再验证旧宿主号失效、其他 isolate 的在途下载可以继续。日志探针分别检查自然退出和强制退出时未读批次的回收，以及其他订阅能否继续接收通知。该命令和发布冒烟检查都要求 FRB 可用。
- 验证控制 isolate 的查询时，将 `FLUXDO_TEST_CORE` 指向桌面测试库的绝对路径，运行 `mise test test/services/network/core/net_core_status_bridge_test.dart test/services/network/core/net_core_diagnostics_test.dart test/services/network/core/net_core_dns_cache_bridge_test.dart test/services/network/core/net_core_edge_select_bridge_test.dart`。测试会在回环地址启动并关停独立的核心。
