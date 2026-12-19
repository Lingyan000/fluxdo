# Cloudflare 节点优选

受 DNS 污染或运营商路由干扰时，普通 DNS 可能只返回无法完成 HTTPS 握手的地址。节点优选从更多来源取 Cloudflare 地址，用真实的 HTTPS 请求验证它们。功能默认关闭，配置、竞速和可用赢家都由当前网络核心实例持有。

## 选址与回退

直连选址沿用既有顺序。插件固定地址规则、应用内代理、按目标计算的系统代理、IP 字面量和全局 `server_ip` 均优先于节点优选。只有配置的后缀及其子域可以使用赢家，例如 `example.com` 同时覆盖 `cdn.example.com`。有可用赢家时先试它，即使 DNS 本轮没有返回该地址。

候选和赢家都受现有 IPv6 路由状态与 IP 协议偏好约束。优选地址建连或证书校验失败时，继续尝试常规 DoH 或系统 DNS 提供的候选，并维持原有证书验证和 ECH 策略。TCP 客户端握手过慢时，既有 TLS 备用路径也可从 DNS 候选建连。HTTP/3 使用同一出站策略，优选 QUIC 先起跑，再让 DNS 候选错开竞速，QUIC 失败时仍有 TCP 路径。常规 DNS 的地址学习、粘性检查和失败降权继续适用该 DNS 路径。

赢家地址改变、被降级或停用时，以主机后缀清理相应 H1/H2/H3 池槽，并关闭相应的活跃 WebView 隧道。核心侧在途请求可完成，完成后的旧连接会脱离复用。TLS 会话票据和已有 Alt-Svc 记录仍沿用各自的缓存与失效策略。网络重置仍执行核心既有的传输和路由清理。

## 候选与竞速

收集最多 32 个去重地址，预算为 4.5 秒。候选按以下优先级进入队列，IPv6 优先时两族交错起跑，前次赢家仍位于队首。

1. 上次验证成功的地址。由宿主回传状态，仍需参与本轮探测。
2. atlas 路由表。默认地址 `https://atlas.1molchuan.top/v1/routes` 是下游维护者个人运营的节点池，可在设置中关闭。表里仅采用符合 Cloudflare 网段的地址。若暂时无法访问、表格式出错或服务停运，可继续使用本实例上一份表和其他候选源。新实例没有表缓存时直接用其他候选源。
3. 内置的九个大厂 Cloudflare 域名。通过公共 DoH 地址并询，DoH 端点用 IP 字面量连接。A、AAAA 应答中的所有 IP 都必须属于 Cloudflare 公布的网段，混有外部地址的应答整份丢弃。多家明确返回空记录时结束对该记录的查询。普通业务 DoH 和系统 DNS 的兜底处理沿用原规则。
4. 社区优选域名，由第三方个人维护，可在设置中关闭。其记录使用同样的 DoH 验证，停运或污染后跳过该来源。
5. 从 Cloudflare 公布网段随机抽样。IPv4 每个 /24 至多抽一个，跳过实测只服务 Cloudflare 自有站点的 `104.16.0.0/15`。IPv6 从代理站点常用的地址范围抽样。[Cloudflare 公布的网段](https://www.cloudflare.com/ips/)

探测最多并行八个地址。每个地址走核心已有的 TLS 栈、证书校验、指纹模板以及相同的 ECH 查询策略，发送 `GET /cdn-cgi/trace`。只有 HTTP 200 且正文含有精确的 `h=<probeHost>` 行才通过。延迟包含建连、TLS 和 HTTP 往返。每个竞速阶段最多四秒，首次通过后再等约 400 毫秒或凑满四个通过。若首选地址族仍在探测，可等到首次通过后约 1.5 秒。已完成的探测全部超时时，按候选顺序取前四个槽位中确实超时的地址，放宽单次探测限制再试一次。

IPv4 或 IPv6 优先模式在首选地址族内取最快地址。自动模式在具备 IPv6 路由时优先 IPv6，若其延迟比最快 IPv4 多出超过一个 IPv4 延迟且超过 300 毫秒，就选 IPv4。赢家只验证了配置的 `probeHost`，其他覆盖主机仍在真实建连时进行主机名和证书校验。

探测的 ECH 来自核心当前 DoH 解析器。打开公共 ECH 入口策略时，符合其规则的主机按既有策略查询 `cloudflare-ech.com` 的 HTTPS 记录，内部 SNI 和证书校验继续使用 `probeHost`。关闭 DoH 时，公共 DoH 仍可用于收集候选，探测和业务连接均按核心没有启用 ECH 时的策略发起。atlas 表里的 ECH 数据不参与配置。

## 重测

开启后安排一次竞速。换网、赢家在 60 秒内连续两次建连失败、手动操作均可触发后续竞速。自动竞速至少间隔 60 秒，每小时最多四次，额度随状态回传。断网导致的整轮失败退还本轮额度，10 秒后有覆盖主机请求时重试。其他失败等待五分钟，之后由覆盖主机请求触发竞速。网络重置会撤销旧网赢家和竞速，预算不足时等待后续请求。手动操作可替换进行中的自动竞速，手动冷却为 10 秒。没有定时重测。

## 隐私与流量

- 公共 DoH 服务收到候选域名的 A、AAAA 查询和正常网络元数据。配置的业务解析器按既有策略处理探测所需的 HTTPS/ECH 查询。
- atlas 开启时匿名 GET 路由表，表正文上限 256 KiB，缓存按 TTL 刷新，遇到 HTTP 429 时退避。社区选项产生的是公共 DoH 查询。
- 探测站收到到 `probeHost` 的 HTTPS GET，可看到源 IP 和可用的浏览器 User-Agent。请求不带论坛 Cookie、账号或登录令牌。追踪响应仅在内存中校验主机名，核心不上传优选结果。
- 一轮流量通常在几十到数百 KiB 量级，包含 DoH、TLS 握手和探测响应。这是按请求数和常见响应大小估算的量级，双栈并询、首次连接、重试和 atlas 表大小均会影响实际用量。

## Dart 接入

`fluxdo_net_set_edge_select(config_json)` 在核心运行期间更新配置，成功返回 0，无效参数返回 -1，核心未初始化返回 -2。配置包含 `enabled`、`hosts`、`probeHost`、`atlasRoutesUrl`、`communityDomains` 和可选的 `state`。空 atlas URL 关闭拉表。核心重建后需要重新应用配置。

`fluxdo_net_edge_select_status_json()` 返回 `enabled`、`phase`、`winner`、`tested`、`passed`、`lastError`、`lastRaceAt`、`state`。阶段为 `idle`、`racing`、`ready` 或 `failed`，时间使用 UTC RFC 3339，字符串用 `fluxdo_net_free_string` 释放。`state` 为不透明对象，宿主落盘并在下次初始化时原样回传。运行中停用时，状态返回 `state: {}`，宿主应覆盖旧值以清除已持久化的赢家。核心未初始化时返回 `state: null`，宿主保留已落盘的状态。

`fluxdo_net_edge_select_reselect(reason)` 返回 0 表示已开始，1 表示手动冷却，-1 表示无效参数或当前配置无法优选，-2 表示核心未初始化。换网继续调用 `fluxdo_net_reset_network_state()`。

## 验证与限制

用 `cd core/net_core && cargo test` 验证候选校验、频率限制、出站顺序和回退。真实竞速示例使用生产 FFI，可从仓库根目录运行。例中的 atlas 和社区候选可以分别用 `-` 和省略末尾参数关闭。

```sh
cargo run --manifest-path core/net_core/Cargo.toml --example edge_select -- linux.do https://223.5.5.5/dns-query https://atlas.1molchuan.top/v1/routes community
```

配置 `EDGE_SELECT_PRESET` 可让示例使用指定的内置指纹，例如 macOS 上的 `macos-safari26`。核心只优化经过自身出站的请求，直接经平台网络栈的 WebView 无法使用优选结果。测速采用 TLS/TCP，HTTP/3 可用性仍由现有 QUIC 路径判断。自定义节点尚待支持。
