# Flux UI 设计与组件规范

Flux UI 服务于阅读、讨论和编辑。用户可以边滚动边操作，在触屏、键盘和鼠标之间切换，也可以把同一页收进窄窗。无论如何切换，组件都要保住阅读位置、操作对象和已经确认的结果。

设计控件时先选[反馈层级](#反馈层级)，再按[可用空间与输入](#桌面布局与输入)确定操作方式。实现前核对[动效参数来源](#动效参数来源)和[性能预算](#性能预算)。

## 组件放在哪里

同一项操作可能出现在设置页、工具栏和弹层。布局负责分配空间，控件负责输入和反馈，应用负责决定什么时候显示、数据存在哪里。用这三条边界判断代码应该放在哪里。

- [flux_ui](../packages/flux_ui/lib/flux_ui.dart) 提供主题、形状、间距、控件、材质、页面背景和手势规则。公开接口使用 Flutter 基础类型、项目自己的值类型和回调。用普通的 Widgets 树就能测试。
- [app_icons](../packages/app_icons/lib/app_icons.dart) 只关心图形与绘制。控件通过 `IconTheme` 传递颜色、尺寸、填充和透明度。字体兼容见[图标规范](icon-guidelines.md)。
- [common_ui](../packages/common_ui/lib/common_ui.dart) 负责窗口、系统本地化、页面转场和宿主装饰。菜单与下拉框通过 [FluxPopupTransitions](../packages/flux_ui/lib/src/route_interaction.dart) 接入系统返回，通过 [FluxGlyphTheme](../packages/flux_ui/lib/src/flux_glyph.dart) 沿用宿主图标。
- 应用层负责文案、权限、路由、状态订阅和持久化。设置行接收当前值与变更回调。配置描述标题、图标、说明和读写关系，复杂内容由专用组件提供。基础包不读取偏好、解析设置配置或判断主题 ID。

新组件先查现有公共入口。能用值、回调和内容插槽表达的通用行为归入基础包。遇到宿主依赖时，先尝试只拆出依赖它的那部分。例如基础包为 `DirectionalPageView` 和 `DirectionalTabBarView` 统一横滑规则，宿主协调路由返回和滚动中断。默认样式由主题提供，少数差异通过语义参数或插槽表达。

## 设计基准

**阅读时安静，操作时有回应。** Flux UI 追求克制、精致、轻盈的视觉效果，把弹性留给需要跟手和回稳的部件。静止时用对齐、留白、明暗和轮廓区分内容与操作。按下时让人看清命中了哪里，拖动时能看清正在改变什么，松手后能核对已确认的结果。减少装饰时保留文字对比度、清晰的键盘焦点和足够的触控热区。

Flux UI 的组件以本规范和对应的行为测试为准。引入外部方案时说明它解决的操作问题、适用条件和失效边界。外部实现的默认值或版本变化不会自动改变这里的约定。

### 反馈层级

先判断用户需要看清什么，再选择能表达它的最轻反馈。层级由这一次操作决定。例如同一组按钮，键盘移动焦点用基础反馈，确认切换选项用标准反馈。

| 层级 | 什么时候用 | 如何表现 |
| --- | --- | --- |
| 基础（默认） | 确认命中、悬停、聚焦或按下。常见于列表、设置行、菜单和普通按钮 | 局部变色、描边或轻微改变圆角。标题、图标和相邻条目保持原位 |
| 标准 | 需要跟踪位置、数值或选项的变化。常见于开关、滑杆和联排按钮 | 由滑块、手柄、指示器或选项轮廓表达变化。允许局部弹性，颜色和图标跟随同一状态 |
| 强调 | 主动操作后需要交代两个形态的关系，或突出一次明确的结果 | 例如浮动工具栏展开为面板时，用连续轮廓说明面板来自哪里。融合、分离或明显拉伸仅在相关过渡中短暂出现，结束后轮廓稳定 |

一次操作只突出一个变化。点设置行切换开关时，整行可以显示按压底色，滑块负责表达结果。底栏和等宽分段控件横拖时保持选项位置不变，滑块只预览落点，松手后才提交选择。滑回当前项或取消时不触发重复点击动作。图标自身的状态与动作见[图标动效层级](icon-guidelines.md#动效层级)。

自定义点击区域用 [FluxPressable](../packages/flux_ui/lib/src/flux_pressable.dart)。连续列表行保持原位，图标操作用 `FluxPressStyle.icon` 让图标和底色一起响应，独立的阅读卡片可用 `FluxPressStyle.content` 让整张卡片轻微内收。卡片内的独立按钮只反馈自身。普通表面内嵌独立按钮时传入 `containsActions: true`，列表行和阅读卡片已处理这一层关系。

已有专用手势的区域（如长按选择回应）用 [FluxPressFeedback](../packages/flux_ui/lib/src/press_feedback.dart) 绘制反馈，沿用原手势的按下、松开和取消事件。短点按立即执行，松手后允许反馈走完。滚动、拖选或预览接管时调用 `cancel()` 清除反馈。缩放只影响绘制，命中区域、弹出位置和邻项排版保持稳定。

选择强调级前，先看标准反馈下是否容易看丢操作对象或错过结果。两种表现同样清楚时采用较轻的一种。滚动经过、鼠标划过、组件重建、页面恢复和后台同步都不触发强调动作。

### 同一操作在不同场景中的约定

先确定用户改变的对象，再决定控件的布局、材质和反馈。遇到冲突时，依次保证操作结果与可访问性、输入跟手与滚动流畅、内容可读与位置稳定、状态反馈、装饰效果。下面三种变化分别由不同的层处理。

| 变化 | 保持一致 | 允许调整 | 验收方式 |
| --- | --- | --- | --- |
| 单选从设置行展开到菜单或底部面板 | 选项标识、顺序、当前值、禁用条件和确认回调 | 定位、可用高度、初始焦点和退出入口 | 同一数据分别用触摸和键盘选中，每次只提交一次。取消后原值不变 |
| 紧凑窗口放大文字 | 标题、当前值、说明的阅读顺序，控件名称和单位 | 当前值换行、行高、选项组横向滚动 | 文字放大到两倍后仍能读全数值、操作并确认结果，邻项不被遮挡 |
| 工具栏展开为面板，或用户关闭透明效果 | 输入内容、焦点、操作位置与结果 | 背景隔离程度、轮廓和过渡 | 输入途中切换，光标、文字和操作仍可用。高对比度下可直接读清前景 |

例如字号设置同时有预览、滑杆和数值时，三者都读取宿主接受的字号。手指移动时更新预览，结束时才执行需要确认的工作。窗口收窄时可以把数值放到标题下方。即使关闭动效，数值和手柄位置也能说明结果。

### 阅读与操作

- **保住阅读位置**　标题、正文和命中范围是稳定的参照。按压反馈发生在控件轮廓内或其绘制层，辅助动作预留空间。可动部件的变化不重新排版相邻内容。文本放大或换行时由内容决定高度。
- **让操作对象回应**　按下只表示命中，拖动可以预览候选值，宿主确认后才改变选中状态。使用移动指示器的组只保留一个指示器，连续反向时从当前位置转向。弹性反馈不接管子控件的点击、焦点或读屏动作。
- **让结果可核对**　选中、禁用、进度和失败在静止画面中也能分辨。值、位置、图形或文案提供颜色以外的线索。进行中的任务与已经成功的结果分开表达。关闭动画后保留同样的信息和操作。

### 尺寸与层级

尺寸以逻辑像素计。触控和紧凑密度的默认热区下限分别为 48 和 40。图形与热区分开测量。密度影响留白，操作含义与步长保持不变。

| 控件 | 静止时 | 操作时保持稳定的部分 |
| --- | --- | --- |
| 列表行 | 触控单行、双行起始高度为 56、72，紧凑为 48、64。开关在行尾，单选标记在标题前 | 标题起点和操作区。长文本可撑高行 |
| 按钮 | 默认可见高度 40，用实色、浅色和文字区分操作层级 | 按下时改变轮廓，保留标签中心、热区和相邻按钮的位置 |
| 开关 | 轨道 52 × 32，两端滑块直径均为 24，用位置和轨道明暗表示状态 | 按压和拖动只改变滑块反馈，保留轨道位置、控件名称和整行热区 |
| 滑杆 | 轨道高度 16，手柄可见高度最多 44。热区覆盖整条调节区域 | 提示悬浮在手柄上方，保留轨道位置、步长和上下文 |

### 内容与浮层

正文、设置行和普通按钮用主题底色、留白与分组表达层级。页内卡片优先用明暗差或细线分隔，阴影留给浮层。吸顶条需要遮住滚动内容时用 [PageBackdrop](../packages/flux_ui/lib/src/page_background.dart) 延续整页背景，没有背景图案时使用 `colors.page`。

浮层投影由 [FluxShadow](../packages/flux_ui/lib/src/flux_surface.dart) 统一。悬浮控件、低浮层、普通菜单和较高浮层用不同的扩散范围，保持边缘轻柔。菜单形变时由外轮廓绘制一次，内容层不重复投影。主题关闭阴影或显式传入透明色时不画投影。对照 [Miuix 的阴影分级](https://github.com/compose-miuix-ui/miuix/blob/2e2ca71445b5114385e08d4f8f104937ca8c361f/miuix-material/src/commonMain/kotlin/top/yukonga/miuix/kmp/material/GlassShadow.kt#L30-L52) 和[菜单默认值](https://github.com/compose-miuix-ui/miuix/blob/2e2ca71445b5114385e08d4f8f104937ca8c361f/miuix-glass/src/commonMain/kotlin/top/yukonga/miuix/kmp/glass/GlassPopup.kt#L145-L155)核对层级，Flutter 的局部模糊近似由 [明暗像素测试](../packages/flux_ui/test/flux_panel_shadow_test.dart) 验证。

**背景模糊与交互反馈分开处理。** 浮层与正文重叠且需要保留背景的位置线索时，由外壳统一采样。内部按钮沿用基础反馈，选中、按压和悬停时不额外采样或重复描边。

按[背景模糊的适用范围](background-blur.md)选择 [FluxBlurRecipe](../packages/flux_ui/lib/src/flux_blur_surface.dart)。使用 `colors.blurTint` 提供中性底色。同一表面展开和收起时插值调整半径和底色，关闭模糊或开启高对比度时使用实色，保留内容子树、裁切轮廓和命中范围。

### 操作与提交

同一个控件可以同时具备值、可用性和焦点。禁用时保留名称、当前值和选中信息，停止接受新操作。悬停、焦点、按压和拖动只表示当前输入。宿主回传的值决定显示与读屏结果。

| 操作 | 进行中 | 正常结束 | 取消、失去手势或被禁用 |
| --- | --- | --- | --- |
| 按钮、列表动作 | 反馈按压，允许外层滚动获胜 | 每次激活调用一次 | 清除反馈，不执行动作 |
| 开关、互斥选项 | 允许预览候选位置 | 发出一次选择请求，等待回传 | 恢复最近确认的值 |
| 连续或分档调节 | 每个不同的候选值实时回传，文字、手柄和读屏显示已接受的值 | 结束回调最多一次 | 保留已接受的值，不补发结束回调 |
| 后台任务 | 无总量时表示等待，有总量时呈现实际比例 | 收到业务成功信号后才能展示完成 | 退出等待，宿主说明失败原因或可用的下一步 |

键盘和读屏直接执行相同的动作或增减步骤。方向、边界、格式化单位和禁用条件与指针操作共用。对同一个动作只提供一个可聚焦、可宣读的入口。独立动作保留自己的名称、焦点和命中范围。

### 动效选择

高频操作优先用局部反馈。按[反馈层级](#反馈层级)决定哪些部件需要动，再按运动距离和跟手要求选择弹簧。强调级也可以短促、没有回弹。

- **指向与聚焦**　鼠标悬停提示可操作范围，键盘焦点标明下一次激活的目标。两者都不触发按压形变或提交。混合输入按本次操作反馈，保留触控热区。
- **按下与拖动**　按下立即反馈，持续调节直接跟手。允许手柄轻微拉伸，轨道、刻度和相邻控件保持稳定。数值、进度和命中范围始终遵守各自的边界。
- **释放与中断**　松手后收敛到宿主接受的结果。取消时撤去临时反馈。连续操作从当前画面转向新目标，需要承接惯性时保留当前速度。动画不阻塞输入，不延后提交，也不排队补播。
- **减少动态**　停止装饰性拉伸、回弹和融合，保留即时跟手、焦点、进度与最终状态。关闭动画或在过渡中开启减少动态，都能完成相同操作。

位置、尺寸和形状优先用 [FluxMotion](../packages/flux_ui/lib/src/flux_motion.dart) 的 `spatial` 弹簧。透明度和颜色用无过冲的 `effects`。短距离局部响应优先 `fast`，常规变化用 `default`，跨区域或需要辨认先后关系时评估 `slow`。引入独立参数时写明[来源和适用状态](#动效参数来源)。

### 性能预算

性能是组件的验收条件。一次拖动可能同时带动列表、指示器和浮层，整帧预算由它们共享。按当前刷新率计算一帧的时长，60 Hz 约为 16.67 ms，90 Hz 约为 11.11 ms，120 Hz 约为 8.33 ms。连续操作期间，UI 和光栅化两个阶段的 P95 耗时分别以一个刷新周期为上限。另查峰值和连续超时帧，避免短暂停顿被统计值掩盖。

- **只更新变化的部分**　输入先更新当前反馈，持久化和重计算按提交语义安排。纯绘制动画用 [CustomPainter 的 repaint](https://api.flutter.dev/flutter/rendering/CustomPainter-class.html) 驱动，固定尺寸的波形、光效不逐帧重建控件或重新排版。颜色、方向、尺寸和真实读数变化时仍要及时更新。
- **限制绘制范围**　高频滚动、翻页和跟手操作不逐帧模糊整页。模糊表面限制采样范围，避免每个列表项重复采样背景。新增离屏图层或重绘边界时，对照实际重绘区域、光栅化耗时和内存占用。
- **静止时停止调度**　过渡结束、任务完成或取消后停止对应动画，隐藏的面板服从 `TickerMode`。重复打开和关闭后，监听器、计时器和绘制缓存不能随操作次数持续累积。减少动态时仍保留即时输入、进度和读屏反馈。
- **超出预算时先减装饰**　对照关闭装饰前后的耗时，优先简化造成超时的光效、额外采样或轮廓过渡。保留直接跟手、状态辨认和焦点提示，在相同条件下复测。

在[真机的 profile 模式](https://docs.flutter.dev/tools/devtools/performance)下，用同一设备、刷新率、数据量和窗口尺寸比较改动前后。分别记录首次操作和稳定运行，手机覆盖长列表滚动中操作控件，平板覆盖分栏与浮层同时更新，桌面覆盖连续拖动窗口边缘。用 [FrameTiming](https://api.flutter.dev/flutter/dart-ui/FrameTiming-class.html) 分别读 `buildDuration` 和 `rasterDuration`。滚动场景可用 [ScrollFrameProbe](../lib/utils/scroll_frame_probe.dart) 核对 P95、峰值和位移间隔。组件测试检查重建次数、重绘范围和停帧行为，帧耗时以实际设备采样为准。

### 引入新交互

先写出用户遇到的具体困难和能观察到的改善，再选择实现。比如密集刻度挤成一片时，允许省略刻度绘制，同时保留每一档的键盘和读屏操作。按压形变容易带动邻项时，分别测量按下前后的标签中心和命中范围。把这些约束写进对应组件的测试。

新能力先在一个真实入口验证。按相同主题、字号、输入方式和窗口尺寸比较静止、操作中和结束后的画面，再连续操作检查中断。能跨场景复用的状态规则和反馈再进入公共组件。可见变化须单独经维护者确认。

## 参考来源

设计参数优先查平台或框架的官方文档、正式版源码和目标系统的原生控件。记录版本、源码永久链接和对应符号。官方示例用于复现交互，其中的演示值不能直接当作系统默认值。

第三方项目要作为参数或行为的正式依据，需同时满足以下条件。风格参考只用于分析视觉关系，不能据此把库内常量当作系统参数。

- **多人持续维护**　能从公开的维护职责、代码评审或发布记录确认多名维护者持续参与核心功能的维护。星标数、下载量和累计贡献人数不能单独证明这一点。
- **正式发布**　相关功能已有稳定版，提供公开文档、版本记录和可追溯到该版本的源码。实验性接口和预发布版本不作为参数或行为基准。

引用时附上维护和发布依据，说明适用范围。平台动效按[动效参数来源](#动效参数来源)核对，键鼠操作和窗口变化按[桌面组件参考](#桌面组件参考)核对。

### HyperOS 风格参考

研究 HyperOS 的设置页、分组卡片和开关时，查 [Miuix 0.9.4](https://github.com/compose-miuix-ui/miuix/releases/tag/v0.9.4)。从 [BasicComponent](https://github.com/compose-miuix-ui/miuix/blob/39c40f99844227b853f0049a0933b1f3ae6c00ba/miuix-ui/src/commonMain/kotlin/top/yukonga/miuix/kmp/basic/Component.kt#L59-L66) 看标题、说明与尾部操作的排列，从 [Card](https://github.com/compose-miuix-ui/miuix/blob/39c40f99844227b853f0049a0933b1f3ae6c00ba/miuix-ui/src/commonMain/kotlin/top/yukonga/miuix/kmp/basic/Card.kt#L50-L59) 看分组轮廓，从 [Switch](https://github.com/compose-miuix-ui/miuix/blob/39c40f99844227b853f0049a0933b1f3ae6c00ba/miuix-ui/src/commonMain/kotlin/top/yukonga/miuix/kmp/basic/Switch.kt#L87-L114) 看滑块位移、缩放和轨道颜色如何配合。

复选框的按压缩放、勾线收笔、取消时的淡出和半选横线可查 [Checkbox 的分段动画](https://github.com/compose-miuix-ui/miuix/blob/39c40f99844227b853f0049a0933b1f3ae6c00ba/miuix-ui/src/commonMain/kotlin/top/yukonga/miuix/kmp/basic/Checkbox.kt#L71-L230)。[FluxCheckbox](../packages/flux_ui/lib/src/flux_checkbox.dart) 只缩放标记，点击范围与标题保持原位。主题决定底色和圆角上限，调用处可指定轮廓和描边。

Miuix 是社区实现，用于观察风格。需要确认系统行为时对照相应版本的 HyperOS 真机。平板、折叠屏的布局与外接输入另查小米的[大屏应用 UX 设计指南](https://dev.mi.com/xiaomihyperos/documentation/detail?pId=2041)。落到 Flux UI 时，圆角和颜色取现有主题，弹簧、热区与断点按本规范确定。

### 动效参数来源

新增或调整动效，先从控件的具体状态找到它使用的 [FluxMotion](../packages/flux_ui/lib/src/flux_motion.dart) 档位和驱动方式。复用现有档位时直接引用。引入新参数时，在定义旁注明适用状态和来源，区分**官方参数**、**原生实测**和 **Flux 自定**。同一段动画的弹簧、时长和形变幅度可以有不同来源。

| 要核对的问题 | 查阅入口与方法 |
| --- | --- |
| MD3E 的控件用哪档弹簧 | 从 [AndroidX Compose Material 3 正式版 1.5.0](https://developer.android.com/jetpack/androidx/releases/compose-material3#1.5.0) 的 [Switch.kt](https://github.com/androidx/androidx/blob/919e948eaa351c590e7e6fc89d4014fad7a6e78c/compose/material3/material3/src/commonMain/kotlin/androidx/compose/material3/Switch.kt#L188) 或 [ButtonGroup.kt](https://github.com/androidx/androidx/blob/919e948eaa351c590e7e6fc89d4014fad7a6e78c/compose/material3/material3/src/commonMain/kotlin/androidx/compose/material3/ButtonGroup.kt#L138) 查 `MotionSchemeKeyTokens`。在 [MotionScheme.kt](https://github.com/androidx/androidx/blob/919e948eaa351c590e7e6fc89d4014fad7a6e78c/compose/material3/material3/src/commonMain/kotlin/androidx/compose/material3/MotionScheme.kt#L269-L287) 沿 `fromToken` 找到对应规格，确认主题使用 [Expressive 实现](https://github.com/androidx/androidx/blob/919e948eaa351c590e7e6fc89d4014fad7a6e78c/compose/material3/material3/src/commonMain/kotlin/androidx/compose/material3/MotionScheme.kt#L199-L235)，再到 [ExpressiveMotionTokens.kt](https://github.com/androidx/androidx/blob/919e948eaa351c590e7e6fc89d4014fad7a6e78c/compose/material3/material3/src/commonMain/kotlin/androidx/compose/material3/tokens/ExpressiveMotionTokens.kt#L21-L34) 查同名的 `Damping` 和 `Stiffness`。`Damping` 在这里表示阻尼比 `dampingRatio`。 |
| 并排操作如何反馈按压 | 先看[按钮组的操作与选择语义](https://developer.android.com/develop/ui/compose/components/button-group)。在 [ButtonGroup.kt](https://github.com/androidx/androidx/blob/919e948eaa351c590e7e6fc89d4014fad7a6e78c/compose/material3/material3/src/commonMain/kotlin/androidx/compose/material3/ButtonGroup.kt#L174-L185) 查展开比例和间距来源，再核对[相邻项的压缩上限](https://github.com/androidx/androidx/blob/919e948eaa351c590e7e6fc89d4014fad7a6e78c/compose/material3/material3/src/commonMain/kotlin/androidx/compose/material3/ButtonGroup.kt#L435-L485)和[短按的释放时机](https://github.com/androidx/androidx/blob/919e948eaa351c590e7e6fc89d4014fad7a6e78c/compose/material3/material3/src/commonMain/kotlin/androidx/compose/material3/ButtonGroup.kt#L945-L985)。标准小号组的间距见 [StandardButtonGroupSmallTokens](https://github.com/androidx/androidx/blob/androidx-main/compose/material3/material3/src/commonMain/kotlin/androidx/compose/material3/tokens/StandardButtonGroupSmallTokens.kt#L21-L30) 和 [MeasurementTokens](https://github.com/androidx/androidx/blob/androidx-main/compose/material3/material3/src/commonMain/kotlin/androidx/compose/material3/tokens/MeasurementTokens.kt#L31-L32)。 |
| 主操作与附加操作如何分开 | 在[分裂按钮](https://developer.android.com/develop/ui/compose/components/split-button)的 `SplitButtonLayout` 示例中核对两侧的点击行为与菜单展开时的箭头方向。在[浮动工具栏](https://developer.android.com/develop/ui/compose/components/floating-toolbar)的 `HorizontalFloatingToolbar` 示例中核对常驻内容和可收起的操作。Flux 按可用宽度与输入热区决定收纳数量，箭头旋转沿用 `FluxMotion.controlDuration`。 |
| 分段列表的圆角由哪些状态决定 | 从 [分段位置](https://github.com/androidx/androidx/blob/919e948eaa351c590e7e6fc89d4014fad7a6e78c/compose/material3/material3/src/commonMain/kotlin/androidx/compose/material3/ListItemDefaults.kt#L449-L520) 和 [状态优先级](https://github.com/androidx/androidx/blob/919e948eaa351c590e7e6fc89d4014fad7a6e78c/compose/material3/material3/src/commonMain/kotlin/androidx/compose/material3/ListItemDefaults.kt#L1135-L1157) 找到形状名。用 [ListTokens.kt](https://github.com/androidx/androidx/blob/919e948eaa351c590e7e6fc89d4014fad7a6e78c/compose/material3/material3/src/commonMain/kotlin/androidx/compose/material3/tokens/ListTokens.kt) 和 [ShapeTokens.kt](https://github.com/androidx/androidx/blob/919e948eaa351c590e7e6fc89d4014fad7a6e78c/compose/material3/material3/src/commonMain/kotlin/androidx/compose/material3/tokens/ShapeTokens.kt#L38-L70) 核对半径，在 [ListItem.kt](https://github.com/androidx/androidx/blob/919e948eaa351c590e7e6fc89d4014fad7a6e78c/compose/material3/material3/src/commonMain/kotlin/androidx/compose/material3/ListItem.kt#L1503-L1515) 核对形状使用 `FastSpatial`。Flux 的尺寸映射见[列表与分段](#列表与分段)。 |
| Apple 公开了哪些弹簧参数 | 在 Xcode 中用 SwiftUI 的 [Spring](https://developer.apple.com/documentation/swiftui/spring) 读取预设。例如对 `let s = Spring.snappy` 检查 `s.mass`、`s.stiffness` 和 `s.dampingRatio`。区分感知时长 `duration` 与回稳时间 `settlingDuration`。手势松开和中途换目标时的速度衔接见 [Animate with springs](https://developer.apple.com/videos/play/wwdc2023/10158/)。 |
| 液态玻璃何时融合、如何分离 | 运行 [Landmarks](https://developer.apple.com/documentation/swiftui/landmarks-building-an-app-with-liquid-glass) 的徽章示例。按 [SwiftUI 示例](https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views) 分别调整 `GlassEffectContainer(spacing:)` 与子项实际间距，观察融合起点。查 `glassEffectID` 看增删时的形态过渡，查 `interactive()` 看按压反馈。UIKit 对应 [UIGlassContainerEffect.spacing](https://developer.apple.com/documentation/uikit/uiglasscontainereffect/spacing)，可看[官方演示](https://developer.apple.com/videos/play/wwdc2025/284/)的 23:53 处。 |
| Flutter 如何执行这组参数 | 查项目 SDK 的 `.tooling/flutter_sdk/packages/flutter/lib/src/physics/spring_simulation.dart`。用 [withDampingRatio](https://api.flutter.dev/flutter/physics/SpringDescription/SpringDescription.withDampingRatio.html) 核对阻尼比与阻尼系数的换算，用 [SpringSimulation](https://api.flutter.dev/flutter/physics/SpringSimulation-class.html) 核对初速、位置和停止条件。`FluxSpring.animateTo` 传入控制器当前速度，`curveFor` 按零初速计算。 |

例如 [FluxSwitch](../packages/flux_ui/lib/src/flux_switch.dart) 的位置过渡使用 `fastSpatial`。阻尼比和刚度可追溯到上表固定版本的 AndroidX，`320 ms` 是控件传给 `curveFor` 的时长，归 Flux 自定。更新上游参数时，保留对应提交的永久链接和符号名，注明单位换算或偏离原因。

系统控件未公开的参数，用目标系统的原生控件做对照。记录设备、系统版本、刷新率和采样帧率，按相同尺寸与输入轨迹复现按下、拖动、反向和松手。按时间戳比较峰值形变、融合距离和回稳时间，注明拟合误差。公开预设和示例传值只说明该配置的行为，不能推断系统控件内部取值。流畅度另按[性能预算](#性能预算)验收。

查阅系统和框架实现时，对照目标设备的 [iOS 与 iPadOS 正式版发布说明](https://developer.apple.com/documentation/ios-ipados-release-notes)和 [mise.toml](../mise.toml) 指定的 [Flutter SDK 版本](https://docs.flutter.dev/install/archive)。

### 工具栏菜单的源码对照

先确定菜单从哪里展开。用 [Apple 导航栏示例](https://docs-assets.developer.apple.com/published/8b8c14d97eaf/CustomizingYourAppsNavigationBar.zip) 中的 `BarButtonMenu.swift` 核对菜单挂载，用 `CustomButtonGroupsViewController.swift` 核对分组。SwiftUI 对照 [Landmarks](https://developer.apple.com/documentation/swiftui/landmarks-building-an-app-with-liquid-glass) 的 `LandmarkDetailView.swift`，收藏按钮和菜单在同一个 `ToolbarItemGroup` 内。这些示例调用系统控件，未公开菜单内部的形变算法。

下列实现用于定位差异。引用的版本只用于复查源码，不能将第三方的时长、弹簧或非公开接口作为平台约定。

| 要验证的行为 | 复查位置 |
| --- | --- |
| 搜索与更多共用底色，点更多时整组参与形变 | 对照 [UIKit 双按钮样例](https://github.com/TelegramMessenger/Telegram-iOS/blob/4334a025cfdfcbf10ed5d98d5f07914797e7c19f/Tests/NativeNavigationReference/main.swift#L193-L204) 和 [Telegram iOS 的同组断言](https://github.com/TelegramMessenger/Telegram-iOS/blob/4334a025cfdfcbf10ed5d98d5f07914797e7c19f/submodules/TelegramUI/Components/NavigationBarComponent/Tests/NavigationBarComponentViewTests.swift#L2071-L2084)。在目标系统上运行原生样例，检查两个按钮返回的容器是否相同 |
| 入口交接与中途反向 | 查 [Flutter 组件的整组入口](https://github.com/sdegenaar/liquid_glass_widgets/blob/7b7cf0fdf4d11dd2e8baa1e7caca9ad3c0d1bb18/lib/widgets/interactive/glass_button_group.dart#L328-L403)、[当前进度与宽度](https://github.com/sdegenaar/liquid_glass_widgets/blob/7b7cf0fdf4d11dd2e8baa1e7caca9ad3c0d1bb18/lib/utils/glass_morph_controller.dart#L187-L221) 和[反向时的轮廓衔接](https://github.com/sdegenaar/liquid_glass_widgets/blob/7b7cf0fdf4d11dd2e8baa1e7caca9ad3c0d1bb18/lib/widgets/overlays/shared/glass_menu_internal.dart#L957-L986)。对照 [Telegram 的来源可见性管理](https://github.com/TelegramMessenger/Telegram-iOS/blob/4334a025cfdfcbf10ed5d98d5f07914797e7c19f/submodules/TelegramUI/Components/LensTransition/Sources/LensTransitionContainer.swift#L106-L216)，只借鉴生命周期处理 |
| 图标与菜单内容何时交接 | [Miuix 的形变参数](https://github.com/compose-miuix-ui/miuix/blob/cef338e9f1f8f069f821711ecef6964a41279bc2/miuix-glass/src/commonMain/kotlin/top/yukonga/miuix/kmp/glass/GlassMotion.kt#L217-L281) 分开控制中心、尺寸与两层内容。Flux 的 [菜单过渡](../packages/flux_ui/lib/src/popup_menu_morph.dart) 用同一个路由时钟，单个轮廓始终可见。长菜单的相对偏移受入口半径限制，避免随菜单高度放大 |
| 行与面板的轮廓 | 参照 [GlassPopup 的行距、留白与圆角](https://github.com/compose-miuix-ui/miuix/blob/cef338e9f1f8f069f821711ecef6964a41279bc2/miuix-glass/src/commonMain/kotlin/top/yukonga/miuix/kmp/glass/GlassPopup.kt#L67-L124)。[FluxMenuStyle](../packages/flux_ui/lib/src/flux_menu.dart) 统一菜单和下拉列表的外角、行轮廓与分组线起点，圆角经主题换算，主标签默认 15，辅助文字 13，内容距面板边缘 16。触控和紧凑行的最小高度分别为 48 和 40。操作菜单按安全区和键盘剩余空间决定是否滚动，表单候选列表单独限制高度 |
| 二级展开和退回 | 查看[二级面板的边界插值](https://github.com/compose-miuix-ui/miuix/blob/cef338e9f1f8f069f821711ecef6964a41279bc2/miuix-glass/src/commonMain/kotlin/top/yukonga/miuix/kmp/glass/GlassSecondaryPopup.kt#L107-L157)、[父层缩放和遮色](https://github.com/compose-miuix-ui/miuix/blob/cef338e9f1f8f069f821711ecef6964a41279bc2/miuix-glass/src/commonMain/kotlin/top/yukonga/miuix/kmp/glass/GlassTransformPopup.kt#L798-L814)和[整组退场](https://github.com/compose-miuix-ui/miuix/blob/cef338e9f1f8f069f821711ecef6964a41279bc2/miuix-glass/src/commonMain/kotlin/top/yukonga/miuix/kmp/glass/GlassIconDropdownMenu.kt#L230-L263)。圆形快捷入口从按钮自身的轮廓和图标交接，列表入口记录行未缩放时的边界，按最终宽度排版，展开时只改变可见范围。空间充足时保持起始边和顶边对齐，空间不足时移入安全区 |

验收同时覆盖触摸和精确指针。触摸时整组只有一个绘制位置，恢复时仍显示当前按钮状态。鼠标、键盘打开的菜单保留原入口。上一次退场期间按下、退场后抬手，仍按这次按下的输入类型定位。减少动态时保留操作和焦点路径。二级展开时，父层遮色、缩放与子面板用同一个进度。点二级标题或系统返回只收起子面板，选中子项时两层一起向原入口收回，结果只交付一次。

## 控件与设置项

[FluxRowContent](../packages/flux_ui/lib/src/flux_list_row.dart) 按标题与当前值、说明、下方控件的顺序排版。空间不足时，当前值整块换到标题下方。内容区只负责布局。`FluxListRow` 另提供前导和尾部插槽。只有整行可操作时才传 `onTap`。尾部有独立菜单时让菜单自己处理焦点与点击，保留标题和菜单各自的读屏名称。

- 布尔值用 `FluxSwitchRow`。点文字、按空格和拖动开关都交给同一个 `onChanged`，宿主回传的值决定最终状态。已经有自己的布局和标签时用独立的 `FluxSwitch`。
- 互斥选项放在同一个 [RadioGroup](https://api.flutter.dev/flutter/widgets/RadioGroup-class.html) 里，每个 `FluxRadioRow<T>` 只给出自己的值。组和行使用同一类型，保留方向键切换和分组读屏。禁用某一项时仍显示它的选中状态。
- 「重置」「保存」等独立动作各自接收点击和焦点。需要等宽排列并联动按压时可用 [FluxActionButtonGroup](../packages/flux_ui/lib/src/flux_action_button_group.dart)。只在邻项留白内调整轮廓，文字、热区和组宽保持原位。减少动态时关闭宽度变化。空间不足时由宿主决定是否将次要动作移入菜单，必须同时可见的操作可改为分行的独立按钮。
- 需要并排比较的短文本单选设置用 [FluxSegmentedControl](../packages/flux_ui/lib/src/flux_segmented_control.dart)。在 2～4 项内按最宽标签、字号和可用宽度判断，放不下时改用下拉菜单。选中块跟随宿主确认的值，分页沿用 `FluxTabBar.segmented` 和分页进度。
- 带图标、下载进度或独立预览的互斥选项可用 [FluxButtonGroup.connected](../packages/flux_ui/lib/src/flux_button_group.dart)，可以同时启用的选项用 `FluxMultiButtonGroup`。交互见[联排按钮](#联排按钮)。
- 主操作另有相关选项时可用 [FluxSplitButton](../packages/flux_ui/lib/src/flux_split_button.dart)。点主按钮直接执行，点箭头只打开菜单，两侧分别处理焦点和禁用状态。
- 随选择或编辑状态出现的一组操作用 [FluxFloatingToolbar](../packages/flux_ui/lib/src/flux_floating_toolbar.dart)。页面管理选择、计数和退出。用 `visible` 控制显隐，收起时立即停止响应，退场后释放占位。多选操作可用 `showLabels` 在图标下方显示名称，用 `blurred` 让整条工具栏共用一次采样。侧边可竖排，完全自定义的内容放入 `FluxFloatingToolbar.custom`。标准布局里 `leading` 放常驻工具，剩余 `actions` 按优先级排列。空间不足时 `FluxOverflowActions` 把末尾的操作移入菜单，保留名称、开关状态和禁用条件。
- 把工具栏交给 [FluxScaffold](../packages/flux_ui/lib/src/flux_scaffold.dart) 的 `floatingToolbar` 槽位，由宿主避开安全区、键盘、上下栏和悬浮按钮。底部对齐时，列表可以在工具栏后滚动。使用默认内边距的列表自动留出末项空间。手动指定内边距时，从正文子树的 `MediaQuery.paddingOf(context).bottom` 读取实际遮挡，不重复叠加系统安全区。需要随文字方向改变侧边位置时，给 `floatingToolbarAlignment` 传 `AlignmentDirectional`。
- 标准调节行用 [FluxSliderRow](../packages/flux_ui/lib/src/flux_slider_row.dart)。标题、数值由滑杆统一宣读，说明可单独阅读。含预览或自定义内容时复用 `FluxRowContent` 和 [FluxSlider](../packages/flux_ui/lib/src/flux_slider.dart)。连续值省略 `divisions`，整数逐格调节传正的 `max - min`。刻度过密时隐藏圆点，键盘和读屏仍按原步长调节。用同一个 `formatValue` 生成当前值、提示和读屏单位。
- 复选项用 `FluxCheckboxRow`。整行已有点击、焦点和复选语义时，内部只放 `FluxCheckboxIndicator`。部分选中用 `mixed`，激活后请求全选。开关、单选和复选行的控件与标题共用一个读屏状态。禁用时仍要能读出当前值，旁边的帮助按钮保留自己的点击范围与名称。
- 需要换行的短文本单选用 [FluxChoiceChipGroup](../packages/flux_ui/lib/src/flux_chip.dart)。按文字自然宽度排列，每行预留一次勾选空间。选中时勾、文字和相邻选项一起移动，切换不改变分行。
- 只需展示当前值、点击后从少量选项中选一个时，用 [ChoiceModel<T>](../lib/settings/settings_model.dart)。选项、读取值和写入值共用类型 `T`。列表值太长时用 `compactLabels` 提供短名称，选择菜单保留完整名称。
- 完成、恢复默认等操作用 [FluxButton](../packages/flux_ui/lib/src/flux_button.dart)。同一操作区用实色标识主要动作，次要操作用浅色或文字。关闭回调即禁用。

设置页沿用 [SettingsRenderer](../lib/settings/settings_renderer.dart) 与[设置行适配](../lib/widgets/settings/settings_tiles.dart)。普通开关只声明字段、标题和读写关系，设置行按文字实际可用宽度和字号测量说明。两行以内直接展示，更长的说明通过信息按钮查看全文。有示例或分项解释时也提供信息按钮。专用布局也可以复用这些行。控件无需知道设置编号和存储键。

滑杆通过 `onChanged` 实时回传数值，宿主更新 `value` 后手柄和预览同步显示。只在正常结束时才做的操作放在 `onChangeEnd`。手势取消时保留宿主已接受的值，不触发结束回调。字号卡片用 `horizontalPadding: 0` 将轨道与文字左右对齐，热区保持完整。

### 选择菜单与上下文预览

显示当前单选值的入口用 [FluxDropdown](../packages/flux_ui/lib/src/flux_dropdown.dart)。上下双箭头表示可以换值。选项文字和说明从起始侧对齐，末端为勾选标记预留固定宽度。当前项文字与勾使用同一强调色，键盘焦点另有轮廓。触摸打开和点选可用项时分别请求一次触觉反馈。关闭菜单、禁用项、鼠标与键盘操作不请求触觉反馈。触屏紧凑入口尽量让当前行贴近触点，表单和键鼠入口保留原字段可见。展开内容、排序方向和执行命令各自保留对应的提示。交互含义见 [Apple 弹出选择按钮](https://developer.apple.com/design/human-interface-guidelines/pop-up-buttons) 和 [下拉操作菜单](https://developer.apple.com/design/human-interface-guidelines/pull-down-buttons)。

需要先看清操作对象的列表行，用 [AppContextMenuSource](../lib/widgets/common/app_context_menu.dart) 包住原有点击区域，通过 `actionsBuilder` 在触发时获取可用操作。宿主处理返回手势、快捷键和窄窗右键菜单。外层侧滑项需要关闭自己的长按菜单，避免同一手势打开两层。按住滑到操作项松开可以直接执行，原地松手保留菜单。业务回调在退场后执行。

文字摘要用 [FluxContextMenuCard](../packages/flux_ui/lib/src/flux_context_menu_card.dart)，沿用来源标记和标题。列表预览采用 `FluxContextMenuPreviewFit.content`，先按可用宽度排版，再按内容高度安排操作列表。空间不足时预览和菜单分别滚动，浮起过程不逐帧重排文字。

需要复用原始内容或自定义降级行为时，用 [FluxContextMenuSource](../packages/flux_ui/lib/src/flux_context_menu.dart) 捕获来源上下文和触发位置，交给 `showAppContextMenu`。默认的 `source` 保持原尺寸，图片等可放大内容使用 `contain`。点预览可以执行来源的主操作，未指定时只关闭菜单。

话题、书签与搜索卡片预览和上下文菜单共用 [FluxPreviewBackdrop](../packages/flux_ui/lib/src/flux_preview_backdrop.dart)，只在遮罩上采样，预览和操作保持清晰。背景、来源与菜单共用退场进度，预测返回取消时从当前帧接续。高对比度或关闭背景模糊时使用加深的遮罩。普通选择菜单仍能看清周围的内容。

来源不可见或窄窗右键不适合并排预览时，入口返回 `false`，调用方可直接展示相同操作的普通菜单。已在查看完整内容、需要滚动阅读或在预览内继续编辑时，保留对应的查看器或交互页面。预览与来源的关系见 [Apple 上下文菜单](https://developer.apple.com/design/human-interface-guidelines/context-menus)。

### 列表与分段

各页话题列表、搜索结果、书签、通知和资料动态共用信息卡片的外观，描边、平铺和自定义背景沿用主题设置。宽屏按实际分栏宽度限制阅读区，加载占位、正文和长按预览共用边界。首页的稍后阅读与置顶话题合为一组，组内用细线分隔，单独出现时各自保留完整外轮廓。有收藏分类时，更新入口固定在分类行末端，不随分类横向滚动。

话题优先显示标题，书签名与提醒在标题上方共用一行小字，提醒靠右。通知和资料动态保留动作者、动作与内容来源。未读、选中和按压各有独立的提示。私信等连续列表仍用细线分隔。

先确定整行能做什么，再决定是否分段。说明行只排版，动作行提供一次激活，单选行由选项组确认选中值。开关的开闭由开关表达，打开开关不会让整行持续处于选中轮廓。只有尾部按钮或滑杆可操作时，反馈留在对应控件。分组、搜索高亮和背景色都不自动赋予一行点击或选择语义。

分段通过相邻的小圆角和间距表达内容归属。静止时首行上沿、末行下沿用外角，单项四角都用外角。悬停、聚焦或按下时，**只让当前行的四个角趋向同一半径**。因此首尾的外角在悬停时会稍微收小。聚焦和选中优先于悬停，键盘焦点另有描边。取消后按剩余状态恢复，禁用时保留值标记并撤去交互反馈。

| 轮廓的设计值 | 静止 | 悬停 | 按下、键盘聚焦或整行选中 |
| --- | --- | --- | --- |
| 普通行反馈层 | 4 | 12 | 16 |
| AndroidX 分段基准 | 外 16、内 4、间距 2 | 12 | 16 |
| Flux 分段默认 | 外 20、内 5、间距 2 | 15 | 20 |

Flux 保留分组的静态尺寸。自定义分段时，悬停取外角设计值的 3/4，激活取完整外角，再分别应用主题缩放和上限。描边、平铺模式保持整组边界。圆角用 `fastSpatial`，只更新裁剪和反馈绘制。热区、标题和相邻行保持原位，减少动态时直接显示目标轮廓。

短列表用 [FluxListGroup](../packages/flux_ui/lib/src/flux_list_group.dart) 统一排布可见项、间距和增删动效，动态条目使用稳定且唯一的 key。长列表由滚动容器按需创建 `FluxListItem(index:, count:, gap:, child:)`，根据可见条目的位置确定首尾。分段、平铺和描边从 [FluxListGroupStyle](../packages/flux_ui/lib/src/flux_list_group_style.dart) 读取。

[分隔线](../packages/flux_ui/lib/src/flux_divider.dart)的线宽跟随窗口像素比，布局占位与拖动热区保持稳定。相邻内容只由一侧画线，加载占位与正文沿用相同的起止位置。

- 连续列表用 `FluxDivider.list`。平铺和描边组自动从第二行开始画线，通过 `dividerInsets` 对齐正文。头像独占一列时跳过头像，正文横跨整行时沿用正文边距。独立楼层可以通栏，分段卡片已有间隙，组内不加线。
- 菜单只在操作组之间用 `FluxMenuDivider`，自定义面板用 `FluxDivider.group`。缩进按面板内已有的留白计算。
- 独立视口之间用 `FluxDivider.region`。自绘边界从 `listSideOf` 或 `regionSideOf` 获取颜色和线宽，遇到高对比度或窗口切换显示器时随上下文更新。

每个 [FluxListItemSurface](../packages/flux_ui/lib/src/flux_list_item.dart) 只连接一个整行操作。可操作的 `FluxListRow`、`FluxSwitchRow`、`FluxRadioRow` 和 `FluxCheckboxRow` 会自动提供交互状态。自定义整行布局使用 [FluxListAction](../packages/flux_ui/lib/src/flux_pressable.dart)，独立图标、帮助和菜单各自响应。嵌套分组用 `FluxListItemSurface.independent` 隔离外层状态。静态说明行不响应按压，拖动行内调节器时不触发整行操作。

验证[位置与状态组合](../packages/flux_ui/test/flux_list_item_test.dart)、[键鼠、触摸与取消](../packages/common_ui/test/segmented_card_interaction_test.dart)、[整行操作接入](../test/architecture/segmented_list_actions_test.dart)和[长列表局部重绘](../test/architecture/flux_ui_performance_test.dart)。

### 联排按钮

联排按钮用**轮廓变化**表达选择。外侧保留大圆角，相邻的内角收紧，选中项的两端舒展。底色、文字和图标填充随选中状态同步变化。各项静止时等高，边界清楚，选中项不持续鼓起，邻项之间不做黏连、收腰或融合。

悬停只提示命中项，键盘焦点可以与选中项分开。按住时相邻的内角从静止设计值 8 或选中轮廓收至 4，组外侧的大圆角不变。标题和图标不缩放。松开后按宿主确认的选择恢复。轮廓、颜色与图标填充使用无过冲的 `defaultEffects`，所有圆角经过主题换算。拖动时各项保持原位，不随指针偏移、拉伸或回弹。组宽、邻项位置与可点范围保持稳定。减少动态时仍能区分选中、悬停和键盘焦点。

`FluxButtonGroup.connected` 用单个值表达互斥选择。`FluxMultiButtonGroup` 用集合表达粗体、斜体、下划线等独立开关，允许全部关闭。`onChanged` 回传新的集合，显示状态由宿主的 `selected` 决定。

每项用 `FluxButtonGroupItem` 提供稳定且唯一的值、标签和可选图标。用 `enabled` 禁用单项，整组禁用时单选传 `onSelected: null`，多选传 `onChanged: null`。左右键按视觉方向移动焦点，Home 和 End 到首尾可用项，空格或回车确认。焦点移动和按下都不修改选中状态。单选的异步回调返回对应的 Future，只有宿主回传匹配的新值才产生确认反馈。

[固定组](../test/widgets/common/flclash_controls_test.dart)默认只响应点按和键盘激活，拖动超过阈值后取消点选，允许外层列表滚动或分页。显式提供 `onPreview` 的固定单选组允许横滑试选，松手确认。内容放不下时启用 [`scrollable`](../test/widgets/common/app_scrollable_button_group_test.dart)，横拖用于组内浏览，纵拖仍可滚动页面。定位选中项和键盘焦点只移动组内水平视口。

默认热区继承交互密度。内容高度和热区可以分开，布局预留空间时使用外层命中尺寸。需要独立构建按钮时才使用 `buttonBuilder`，自定义按钮把点击和键盘激活交给同一个回调。

### 表面、输入与焦点

[FluxSurface](../packages/flux_ui/lib/src/flux_surface.dart) 提供底色、轮廓、投影和裁剪。叠加表面保留父级的文字样式。聚焦、悬停或滚动导致描边与投影改变时，编辑器仍保留原来的输入连接、选区与组合文本。用 [FluxInputShell](../packages/flux_ui/lib/src/flux_input_shell.dart) 包住需要独立底色的 `FluxTextField`，由外壳统一绘制聚焦描边。表单验证用 `FluxTextFormField`。可选择的只读内容用 `FluxSelectableText`，只读文本不参与输入框的提交和校验。

同一段文字开启选择后，换行、行高和行内图标的位置应与普通文本一致。只读段落可主动获得焦点，Tab 跳过它。文字缩放、跨行拖选、父组件刷新时，选区端点和放大镜都要跟随正在显示的文字。

普通文本的手势、选区、输入连接和系统操作由 Flutter 的 `EditableText` 与 `TextSelectionGestureDetectorBuilder` 管理。窗口通过 [AppRenderHost](../lib/theme/render_host.dart) 将正文的手柄、放大镜和触控菜单接入 [FluxSelectionTheme](../packages/flux_ui/lib/src/flux_selection.dart)。虚拟化长帖单独维护跨段选区。编辑器需要自定义粘贴时，保留其余系统操作的顺序和回调。菜单按当前输入方式和可用空间排版，触控菜单避开键盘和悬浮栏，右键菜单跟随指针。

手机与触屏电脑可以先触摸、再移入鼠标、最后使用键盘。悬停直接跟随指针进出，键盘焦点从焦点系统读取。切换输入方式时，选择值、文字内容和正在操作的条目保持不变。小号悬浮按钮的可见宽高为 40，触控热区扩大到 48，紧凑密度为 40。

## 进度与结果

[线性进度条](../packages/flux_ui/lib/src/flux_linear_progress.dart)适合页面或任务所在区域，[进度环](../packages/flux_ui/lib/src/flux_circular_progress.dart)适合行内或局部预览。两者使用 `progress` 和 `tonal` 表达进度与底轨。传 `null` 表示进度未知，传 0 表示已知尚未推进。绘制和读屏取同一份 0 到 1 的比例。用 `semanticLabel` 区分任务，外层已标明任务名称时避免重复宣读。减少动态时，未知进度仍有可见标识，已知进度仍按实际值更新。

使用 [FluxLoadingSwitcher](../packages/flux_ui/lib/src/flux_content_state.dart) 区分首次加载和同一内容的刷新。刷新时保留已有视图和滚动位置。

应用通过 [AppEmptyState](../packages/common_ui/lib/src/ui_decor.dart) 传业务图标、标题、说明和操作，由 `FluxEmptyState` 负责布局和入场。列表或弹层主体确实没有数据时用默认插画。若还有下一页或可展开的置顶分组，保留加载和展开入口。分页结束提示只放在已有内容之后。

内容为空时，插画沿用业务图标和主题强调色。收藏、草稿与会话用同色深浅两层表现内容。整页搜索待输入用 `AppIcons.magnifier`，没有匹配用 `AppIcons.searchEmpty`，均显示中性线框图标。筛选条件可以单独清除时，操作保留当前关键词。选择器和表单内的空列表用 `AppEmptyState.compact`，搜索无匹配时只显示提示文字，其他内容按可用空间缩小插画。

登录、权限等原因用 `AppEmptyState.guide`，小图标与说明并排。分栏待选通过 `MasterDetailEmptyState` 接入，示意从列表中选择一行。左栏没有可选项时应隐藏相应引导，已打开的详情保持可见。场景主题可以替换内容插画和分栏示意图。搜索、权限说明、行内校验、加载错误和重试操作保持各自的反馈方式。

形状加载图案使用 [FluxSpinner](../packages/flux_ui/lib/src/flux_spinner.dart)，通过 `FluxSpinnerTheme` 注入装饰。已知进度由实际数值驱动，等待时只重绘图案。轮廓在[开发期生成并校验](../packages/flux_ui/test/flux_spinner_geometry_test.dart)，首帧直接读取配对后的控制点。下拉刷新由 [FluxRefreshIndicator](../packages/flux_ui/lib/src/flux_refresh_indicator.dart) 协调手势、二段操作和等待。窗口通过 `FluxRefreshTheme` 注入应用图案，位移与阈值共用 [RefreshRevealGeometry](../packages/flux_ui/lib/src/refresh_reveal.dart)。完成图形 `FluxSuccessIndicator` 只提供视觉反馈，宿主提供可读的操作结果。

徽记和装饰用 [FluxShapeView](../packages/flux_ui/lib/src/flux_shape.dart)。`FluxShape` 提供独立轮廓，普通控件的圆角仍由 `FluxShapes` 决定。需要裁切时用 `shape.path(rect)` 取得独立路径。形变参数 `progress` 从 0 到 1 表示圆形到目标轮廓的过渡，计时和减少动态由调用方控制。形变只作用于底图，前景图标保持居中。轮廓在[开发期配对](../packages/flux_ui/test/flux_shape_geometry_test.dart)，预设名称与几何可对照 [MaterialShapes 源码](https://github.com/androidx/androidx/blob/androidx-main/compose/material3/material3/src/commonMain/kotlin/androidx/compose/material3/MaterialShapes.kt)。

## 顶栏

[FluxPageBar](../packages/flux_ui/lib/src/flux_page_bar.dart) 负责整页的状态栏安全区、路由返回和系统图标明暗。默认使用标准布局。竖屏手机的独立阅读页可启用阅读样式，平板分窗、桌面窄窗和嵌入式面板保留各自的导航结构。

在普通 `CustomScrollView` 里，折叠顶栏用 [FluxSliverBar](../packages/flux_ui/lib/src/flux_sliver_bar.dart)，搜索框、分段器等吸顶行用 [FluxPinnedHeader](../packages/flux_ui/lib/src/flux_pinned_header.dart)。两者都保留原列表的滚动和命中区域，Android 回弹只拉伸正文。只为 `ensureVisible` 留出遮挡高度的空白占位继续用 `PinnedHeaderSliver`。外层只折叠大标题、内层滚动正文的页面用 `FluxLargeTitleScaffold`，避免松手时内外两层重复拉伸。根据滚动位置切换顶栏背景时，读取 `ScrollMetrics.extentAboveViewport`，避免短列表越界时误判已有内容滚到栏下。

页面、工具行和弹框的普通标题共用 [FluxBarTheme](../packages/flux_ui/lib/src/flux_bar_theme.dart)，默认字号 17、字重 600。普通页面、工具行和底部弹框标题都以整栏中心为准。先按两端操作组的实际占宽扣除间距，居中会碰到操作区时只向另一侧移动避让所需的距离，用尽净宽后才省略。底栏常驻栏目的名称、分类切换和筛选入口靠起始侧。私信会话的图标和名称作为一组，靠近返回键。展开的大标题、搜索输入框和编辑工具保留各自的布局。触控下操作组的可见高度为 44，单个图标按钮占 48 的点击区。紧凑布局沿用 40。菜单和页面转场按可见轮廓交接，命中区域保持稳定。核对[导航标题的可用宽度](https://developer.apple.com/documentation/uikit/uinavigationitem/titleview)和[按钮点击区域](https://developer.apple.com/design/human-interface-guidelines/buttons)时，分别测量内容、底色和热区。

正文已有大标题时，页首单独显示返回键，相关操作共用一块底色。第一行滑入顶栏时进入吸顶状态，最后一行完全离开后才显示单行标题。直接进入中间楼层时显示单行标题。按钮底色始终保留，切换时保持栏高、按钮位置和点击范围不变。搜索在同一行提供输入、清空和退出入口，清空后保留焦点。折叠栏已有自定义摘要时，将内容交给 `FluxSliverBar.large.expandedContent`，背景只承载装饰。
页面顶栏、底部弹框标题栏和工具行共用 [FluxBarSurface](../packages/flux_ui/lib/src/flux_bar_surface.dart)。`solid` 适合固定分区。桌面设置两栏各自使用纯色顶栏，正文滚到本栏下方时才显示该栏的分隔线。阅读页吸顶时可选 `blur`，背景由固定模糊或可变半径模糊衔接正文，前景文字和按钮保持清晰。关闭模糊后该模式回到纯色。

需要保留背景细节时，`translucent` 铺一层均匀的半透明底色，`gradient` 让底色在栏的下缘平滑淡出，两者都不采样正文。普通列表通过 `FluxBarTheme` 指定 `backgroundMode`，搭配 `FluxScaffold.scrollBody` 让渐变随滚动显隐。显式指定栏面的材质适合由页面控制吸顶时机的场景。弹框用 `headerBackground` 和 `scrollBuilder`。渐变和模糊均不叠加分隔线，高对比度下回到实色，吸顶分隔线随之恢复。

宿主已绘制封面或整块栏面时，内层工具行只绘制前景，避免重复叠色。额外绘制的内容不应占用命中区域或改变阅读位置。滚动面板为吸顶栏声明遮挡高度，自动聚焦和跳转后目标仍可见。

使用 [FluxScaffold.scrollBody](../packages/flux_ui/lib/src/flux_scaffold.dart) 时，列表顶部内边距和刷新起点都要加上实测的顶栏遮挡高度，空态、骨架和固定工具也要避让。普通列表默认在正文滚入顶栏后开启局部模糊。纯色、关闭背景模糊或高对比度时，正文从栏下开始，回调收到的遮挡高度为零。编辑器等自绘遮罩保留自己的滚动布局。

[FluxAppBar](../packages/flux_ui/lib/src/flux_app_bar.dart) 提供前导控件、标题、操作区和可选的下方标签栏。宿主负责安全区、路由、文案以及动作回调。标题使用剩余空间，长标题允许省略，组合标题先让出上级路径。操作较多时将低频项收入菜单。标题切换成输入框时关闭标题语义，保留输入、清除和退出搜索的独立入口。下方标签栏占满宽度并计入顶栏总高度。
根据操作的作用范围决定位置。恢复整页默认值、保存、导出和页内搜索放在当前页的顶栏，滚动正文时仍然可用。只作用于单个分组或设置项的操作跟随对应内容。承载页面的弹窗负责关闭整窗，不能借用子页面的返回动作。

每页保留自己的标题、操作、焦点和语义。切换常驻栏目时，只在上一个和当前可见的顶栏之间过渡。首页搜索收起后并入末端操作组，搜索框和下方分类行同步收放。移动端全宽页面和面板内部切页时，[顶栏过渡](../packages/flux_ui/lib/src/flux_bar_transition.dart) 读取[路由进度](../packages/common_ui/lib/src/parallax_transition.dart)。两页同侧操作共用一个变化的轮廓，右侧多个操作仍是一组。标题只在两组操作之间交接。面板只保留一根固定拖柄。手势反向时从当前进度恢复，预测返回卡片接管时不叠加横移。分栏、桌面和自定义转场保留各自的显示策略。

对照 [Telegram iOS 的导航栏绘制](https://github.com/TelegramMessenger/Telegram-iOS/blob/4334a025cfdfcbf10ed5d98d5f07914797e7c19f/submodules/Display/Source/NavigationBarTransitionLayer.swift#L133-L173) 与[胶囊配对](https://github.com/TelegramMessenger/Telegram-iOS/blob/4334a025cfdfcbf10ed5d98d5f07914797e7c19f/submodules/TelegramUI/Components/NavigationBarComponent/Sources/NavigationBarPlatterTransitionView.swift#L7-L34)检查绘制层级。标题显隐区间和操作组缩放幅度由 Flux 自定。用[页面像素测试](../test/widgets/common/parallax_transition_test.dart)和[面板返回测试](../test/widgets/common/predictive_back_sheet_test.dart)核对反向拖动时的操作位置、按钮归属与取消后的可操作性。
设置里的分组标题用于说明内容。标题用正文色，配图用次要文字色，分组内可点击的操作和选中状态按各自的语义取色。

## 桌面布局与输入

用户在桌面上常常只给应用留半个窗口，也可能在平板上同时使用键盘、鼠标和触摸屏。组件通过 [FluxAdaptive.of](../packages/flux_ui/lib/src/flux_adaptive.dart) 读取当前区域的环境。手机、平板和桌面是常见组合，不能从窗口宽度推断硬件和操作系统。

默认复用同一个控件，保留值、提交与取消规则、读屏语义和视觉层级。空间不足时调整排布。触控流程让键鼠用户难以发现操作或需要反复移动指针时，补充就近菜单、焦点或快捷键。系统菜单、窗口管理、返回等平台惯例由宿主处理。

| 维度 | 约束 |
| --- | --- |
| 可用空间 | 整窗默认读取媒体尺寸。分栏、弹窗和嵌入区域传入宿主实际分配的 `viewport`。两栏能否并排取决于目录宽度与详情最小宽度之和。高度不足 320 时建议收起常驻导航，其余情况以 600 为底部和侧边导航的分界。 |
| 输入能力 | 触摸、精确指针、键盘和手写笔可以共存。精确指针启用悬停、右键和锚点菜单。接入鼠标保留原有触摸入口，键盘单独接入时保持原来的菜单位置。 |
| 交互密度 | 触摸、笔和混合输入默认保留 48 的最小热区，纯键鼠默认 40。局部 `FluxTheme` 可显式覆盖密度，文字放大时允许继续撑高。 |
| 系统平台 | 快捷键按平台使用主修饰键，窗口管理、返回和原生反馈仍由宿主提供。缩窄窗口不改变系统行为。 |

[FluxInputTracker](../packages/flux_ui/lib/src/flux_input_tracker.dart) 每个窗口挂载一次。桌面预置键鼠，移动端预置触摸。鼠标和触控板按设备加入或移除，触摸和笔在首次操作完成后生效。触摸、笔和硬键盘缺少可靠的移除信号，本窗口保留已使用过的能力。指针移动不反复切换密度。减弱动态同时尊重系统的禁用动画和减少动态效果设置。

滚动中断使用 [DesktopScrollInteractionBinding 与 DesktopScrollInteractionBehavior](../packages/flux_ui/lib/src/desktop_scroll_interaction.dart)。鼠标按下时只停止命中的滚动区域，同一次点击仍能操作内容。触摸轻点停止惯性，继续拖动时由原有识别器判断方向。宿主在 [appScrollBehavior](../lib/utils/app_scroll_behavior.dart) 注入应用的滚动物理和拖动策略。

只需决定浮层的组件可以用 `FluxAdaptive.presentationOf`，避免订阅主题和动效。[FluxPresentation](../packages/flux_ui/lib/src/flux_presentation.dart) 要求锚点菜单至少有 320 × 240 的空间。空间不足时，具备精确指针、宽度至少 600 或横向且高度不足 400 的区域使用居中对话框，其余情况使用底部面板。[SettingsPresentation](../lib/widgets/settings/settings_presentation.dart) 负责调用应用的导航和弹层入口。

### 桌面组件参考

| 场景 | 官方组件与源码 | 在 Flux UI 中核对 |
| --- | --- | --- |
| Windows 键鼠反馈 | 用 [WinUI 3 Gallery](https://github.com/microsoft/WinUI-Gallery) 体验控件，在 Windows App SDK 2.7.2 的 [Button 模板](https://github.com/microsoft/microsoft-ui-xaml/blob/1b5b1a0ccc05ce5c8b5931dc303666975b57f498/src/controls/dev/CommonStyles/Button_themeresources.xaml#L166-L211) 查 `PointerOver`、`Pressed`、焦点和过渡 | 悬停能发现可操作项，按下才触发按压形变。键盘移动焦点时能看清目标，激活前不改变选中值 |
| Windows 窄窗与工具栏 | 查 WinUI 3 的 [NavigationView.UpdateAdaptiveLayout](https://github.com/microsoft/microsoft-ui-xaml/blob/1b5b1a0ccc05ce5c8b5931dc303666975b57f498/src/controls/dev/NavigationView/NavigationView.cpp#L1434-L1468) 和 [CommandBar](https://learn.microsoft.com/en-us/windows/apps/develop/ui/controls/command-bar) 的 `IsDynamicOverflowEnabled` | 侧栏放不下时收起，工具栏拥挤时将次要命令移入菜单。键盘仍能到达这些命令，已绑定的快捷键继续生效 |
| macOS 分栏和命令 | 查 AppKit 的 [NSSplitViewItem](https://developer.apple.com/documentation/appkit/nssplitviewitem) 中的 `minimumThickness` 和 `canCollapseFromWindowResize`，用 [NSMenuItem.keyEquivalent](https://developer.apple.com/documentation/appkit/nsmenuitem/keyequivalent) 和 [NSWindow.firstResponder](https://developer.apple.com/documentation/appkit/nswindow/firstresponder) 核对快捷键和输入焦点 | 分栏收起后保留正在编辑的内容。菜单与快捷键执行同一操作，输入框聚焦时保留文本编辑快捷键 |
| Linux 单双栏切换 | 查 GTK 4 与 libadwaita 的[自适应布局](https://gnome.pages.gitlab.gnome.org/libadwaita/doc/1-latest/adaptive-layouts.html)和 [NavigationSplitView](https://github.com/GNOME/libadwaita/blob/1.10.0/src/adw-navigation-split-view.c#L1341-L1406) 的 `collapsed`、`show-content`。多列导航另查 KDE Kirigami 的 [PageRow](https://api.kde.org/qml-org-kde-kirigami-pagerow.html) | 收窄时继续显示当前目录或详情，恢复宽度后保留选择、滚动位置和草稿 |
| Flutter 跨平台输入 | 按[输入与无障碍指南](https://docs.flutter.dev/ui/adaptive-responsive/input)核对 [FocusableActionDetector](https://api.flutter.dev/flutter/widgets/FocusableActionDetector-class.html) 的悬停、焦点和激活回调 | 基础包内部复用 [FluxActionSurface](../packages/flux_ui/lib/src/action_surface.dart)。鼠标、键盘、触摸和读屏共用一个回调，每次只提交一次。指针移动只更新相关控件 |

用少量单选项验证自适应。给手机和桌面分配[相同的 390 × 844 区域](../packages/flux_ui/test/flux_adaptive_test.dart)，触控手机用底部面板，键鼠桌面用[锚点菜单](https://learn.microsoft.com/en-us/windows/apps/develop/ui/controls/menus-and-context-menus)。再检查[混合输入](../test/settings/settings_adaptive_test.dart)，平板接鼠标后增加指针操作，触屏电脑使用手指后保留键盘操作，两者都保留触控热区。连续缩放窗口和快速划过列表时，按[性能预算](#性能预算)检查重排范围和帧耗时。

### 桌面窗口与设置

[桌面主窗口](../lib/services/window_state_service.dart)按逻辑像素约束外框，最小 800 × 600。工作区不足时按可用的宽、高分别收紧，恢复历史尺寸与切换显示器同样遵守约束。独立小程序窗口有各自的尺寸要求。

- 桌面从个人页或快捷键进入设置时，由 [SettingsPage.showDesktopDialog](../lib/pages/settings_page.dart) 打开同一个居中弹窗。弹窗上限 980 × 740，四周至少留 20，左侧目录固定 240。按弹窗自身宽度分栏，不再扣除主窗口的导航栏宽度。目录和详情之间不提供拖动手柄。
- 桌面双栏左上角是目录搜索，右侧同一高度显示当前路径、页面操作和关闭按钮。路径和目录共用本地化短名，搜索索引保留完整名称。关闭按钮固定在详情导航器外，只在顶栏末端留位。正文左右留白对称。
- 搜索框保留独立底色，上边距和侧边距一致，聚焦和清除输入时放大镜位置稳定。详情顶栏与正文同底色。两栏各自滚动到固定区域下方时才显示该栏的底部分隔线，回到顶部时隐藏，滚动期间顶栏保持原色和高度。
- 设置页通过 [SettingsPresentation](../lib/widgets/settings/settings_presentation.dart) 提交自己的标题和操作。分类首页显示「设置 / 当前分类」。详情显示返回入口和「分类 / 当前页」，搜索直达的详情也能返回分类。日志与连接列表的内容筛选保留标签栏，退出筛选后恢复当前页的标题与操作。
- 触控端保留页面导航。平板按宿主的实际宽度选择固定目录与详情并排或单页展示。分栏阈值见 [PaneBreakpoints](../lib/utils/responsive.dart)。拖窄再放宽时保留当前详情、滚动位置和编辑草稿。
- 详情限宽居中，标题、当前值和操作区保持在同一视野内。桌面紧凑行以单行 48、双行 64 为起点，保留控件的图形比例和大字换行空间。

| 用户意图 | 触控窄屏 | 桌面 |
| --- | --- | --- |
| 查看完整说明 | 点击信息按钮打开底部面板 | 点击或用键盘激活信息按钮，在原行旁打开说明 |
| 少量单选 | 底部选项列表 | 在当前值附近打开可用方向键选择的菜单 |
| 独立预览 | 底部面板 | 居中限宽，内容区自行滚动 |
| 需要连续操作的配置 | 专用页或底部表单 | 在就近导航器进入详情，保留左侧分类 |
| 需要明确决定的操作 | 确认对话框 | 居中对话框，保留明确的取消与主操作 |

悬停和键盘聚焦时提供同等反馈。信息按钮有独立的命中范围、焦点与读屏名称。风险、失败原因与影响当前状态的提示始终可见。

Tab 和 Shift+Tab 按阅读顺序移动焦点，空格或回车激活控件，单选菜单用方向键移动后再确认。设置项统一从目录搜索，单栏与双栏的搜索结果都能定位到详情中的设置项。搜索复用宿主的快捷键分发，尊重用户改键、输入法和文本输入。Esc 一次只退出最上面一层，关闭后将焦点交还触发项。页面返回、切换分类、点关闭和点遮罩都要检查未保存内容。保存失败时保留草稿。

## 弹层标题与退出

短说明和菜单尽量靠近操作位置。使用 [showFluxAnchoredPanel](../packages/flux_ui/lib/src/flux_anchored_panel.dart) 时，让锚点落在触发控件上，内容提供自然高度，浮层处理上下翻转、限宽、限高和滚动。点空白处关闭时不激活底下的控件。需要确认或编辑的内容应有稳定的操作空间。

[FluxDropdown](../packages/flux_ui/lib/src/flux_dropdown.dart) 用于从已知选项中选择一个值。[FluxMenuButton](../packages/flux_ui/lib/src/flux_popup_menu.dart) 承载即时操作。[FluxMenuTabBar](../packages/flux_ui/lib/src/flux_menu_tab_bar.dart) 首次点击切换栏目，再次点击选中项打开该栏筛选。菜单沿用触发器附近的主题和文字方向，关闭只结束当前操作。

横滑时，[FluxTabController](../packages/flux_ui/lib/src/flux_tab_controller.dart) 的 `selectionAt` 提供每个栏目的连续选中进度。图标显现、前景色和字重跟随这个进度。菜单资格、读屏选中状态与业务回调使用已经提交的 `index`，避免滑动取消时误触发。

[AppBottomSheet](../lib/widgets/common/app_bottom_sheet.dart) 提供两个入口。短菜单、说明和固定表单用 `show`，按内容确定高度。可展开列表用 `showDraggable`，列表使用传入的滚动控制器。两种入口共用 [FluxSheetScaffold](../packages/flux_ui/lib/src/flux_sheet_scaffold.dart) 和[标题栏](../packages/flux_ui/lib/src/flux_sheet_header.dart)。竖屏手机的全宽弹层在预览时从两侧和底边各内缩 8 个逻辑像素。

底部弹层的关闭按钮在起始侧，标题居中，操作在末端。普通图标和文字操作沿用关闭按钮的底色和可见高度，多个操作共用底色，各自保留命中区与禁用状态。提交类主按钮保留强调色。标题与页面共用单行居中和避让规则，超长时在末尾省略，操作和关闭按钮的命中区域互不侵占。固定表单不显示拖柄，保留退出确认。简短说明已有明确退出入口时避免再堆放同义按钮。

只需确认或取消时用 `showAppConfirmation`，只有用户明确确认才执行后续动作。按钮写出将执行的操作，可能丢失数据的选择用 `destructive` 显式标记。默认使用居中确认。只有可恢复、不会影响账号或用户数据的低风险操作才可用 `FluxConfirmationAnchor` 包住位置稳定的紧凑按钮，将构建器的上下文传入 `lowRiskAnchor`，让按钮原位变成菜单。通栏按钮直接使用居中确认。即使传入锚点，按钮宽度达到菜单最小宽度或操作标记为 `destructive` 时也始终居中。提示说明操作后果，操作行用 `confirmIcon` 配合具体动词，避免重复标题。点击外部或返回即可取消。系统返回、已关闭的菜单等没有稳定入口的操作使用居中确认。

需要在弹框内校验、异步重试或返回多种结果时用 `showAppDialog` 和 `FluxAlertDialog`。两个按钮按次操作、主操作传入，等宽排不下时主操作在上。多个操作按阅读顺序传入，使用 `FluxDialogAction.cancel` 标记取消，横排在起始侧，纵排在最下方。

弹层入场时直接到达目标位置，不越过终点再回弹。默认居中对话框只淡入淡出，底部面板从下方减速上滑。上一页的软键盘正在收起时，面板按收起后的可用空间入场。面板中的输入框接管键盘后，外壳直接跟随系统高度，内容避免再次补入键盘高度或叠加动画。

底部弹层路由默认避让状态栏和侧边遮挡。普通面板和两档面板共用安全区下方的顶部边界。键盘升起时，先从可用空间扣除键盘，再限制面板高度。长列表缩短滚动视口，标题和关闭按钮保持可用。短面板上方的空白仍归遮罩。只有自行管理系统遮挡的全屏宿主才关闭路由避让。

[可调高度的模态面板](../packages/flux_ui/lib/src/flux_resizable_sheet.dart) 用两档高度兼顾快速选择和详细编辑。关闭在起始侧，操作在末端，标题与拖柄对准面板中线。两档都保留短横拖柄和上圆角。预览时面板从两侧与底边内缩，展开时底边贴合窗口，顶部与安全区之间仍有留白。标题和操作区相对面板顶部的位置保持稳定。

[面板的连续圆角](../packages/flux_ui/lib/src/flux_sheet_corners.dart)使用同一套屏幕坐标。竖屏手机的全宽面板按[系统提供的四角半径](https://api.flutter.dev/flutter/widgets/MediaQueryData/displayCornerRadii.html)分别扣除悬浮边距，上角设计半径最多 36 个逻辑像素，下角保持与屏幕同心，再按主题换算。系统明确报告的直角按小圆角设备处理，未报告时采用主题回退值。面板在拖动中保留下角，贴底时才补齐。分栏、平板和桌面的面板沿用自身的主题圆角。

顶部整行可拖动。双档面板支持点按拖柄、点按标题或用键盘激活标题来切换高度。正文上划先展开面板，再滚动内容。反向时正文回到顶部后才带动面板。拖动取消时恢复原有高度，减弱动态时点按直接切换。单档面板和键盘弹出后只剩一档的面板只要还能下滑，就保留拖柄，取消切换高度的操作。居中弹窗、锚定浮层和不可拖动的固定表单不放拖柄。交互依据见 [Apple 的面板指南](https://developer.apple.com/design/human-interface-guidelines/sheets)。

普通正文由两档面板管理滚动。需要按需构建、按索引定位的长列表用 `FluxResizableSheet.scrollable`，把传入的滚动控制器直接交给列表。两种形式都只保留一个负责调节高度的视口，外层弹窗留出顶部安全区并关闭自身的拖动手势。多标签面板仅将控制器交给当前标签的可见列表。加载骨架自带列表时沿用该列表，纯提示内容用 `FluxSheetPlaceholder` 承接拖动。

多分类长列表需要直接展开且保留列表下拉关闭时，使用 `FluxResizableSheet.scrollable(initialSize: 1)`。该面板没有预览档，短下拉回到展开位置，滑到零高度由面板控制器通知宿主同时关闭面板与遮罩。关闭不依赖列表和面板之间经过的分页视口数量。

同一任务的后续步骤用[面板内导航](../packages/common_ui/lib/src/interaction_sheet_navigator.dart)。将导航器交给 `FluxResizableSheet.navigation`。每个页面持有自己的导航栏、正文和底部操作区，进退与手势取消由同一路由进度驱动。外壳只保留拖柄、安全区、圆角、遮罩和展开进度。根页左侧关闭整个面板，子页左侧返回上一步。系统返回和预测式返回先交给当前子页，手势取消时停留在原页。上一步的滚动位置与未提交输入应保留。子页显示时，根页的动画时钟可能暂停。面板的拖动归位由常驻外壳驱动，避免松手后停在两档之间。

子页分别提供标题、末端操作和内容。确认时把选择传回上一级，返回时放弃本级修改。筛选中的日期、分类和标签先写入面板草稿，应用时统一提交。需要回到主界面继续输入的操作可以直接结束任务，例如选中搜索技巧后把操作符插入原输入框。

选择内容在独立页面、侧栏和面板子页中共用。用 `*_selection_view.dart` 或 `*_picker_view.dart` 承载候选项、草稿与校验，通过回调区分即时选择和确认提交。宿主安排标题、操作区、尺寸和滚动控制器，处理安全区与键盘避让。需要多级返回时由导航器管理页面栈、转场和结果传递。内容不接收 `embedded` 等容器开关，也不自行弹窗或退出。见[选择内容边界检查](../test/architecture/selection_content_test.dart)。

面板内的子页沿用当前面板的圆角。横移时，离开底边的两个角也按同侧上角处理，贴边后只保留外壳裁切。普通分栏不继承面板圆角，系统预测返回接管时也不叠加子页裁切。

完整回复等直接展开的面板用 [FluxExpandedSheet](../packages/flux_ui/lib/src/flux_resizable_sheet.dart) 分配可用高度，将圆角交给 `FluxSheetScaffold`。两侧和底边贴合可用区域，顶部与两档面板展开时对齐。输入工具栏自行避让键盘和底部手势区。从快捷输入展开时，起点只参与入场。关闭时面板保持宽度向下滑出，编辑器在交接和拖动中保持挂载。

编辑器和嵌入网页可在 `FluxSheetScaffold.header` 中保留自己的工具栏。需要下拉收起时，手势范围随工具栏的实际尺寸变化，给正文留出完整的滚动和选择区域。带表情面板的短输入框用 [FluxInputSheet](../packages/flux_ui/lib/src/flux_input_sheet.dart)，交回系统键盘时只保留一份底部占位。需要回传结果或确认放弃的内容，显式关闭和系统返回共用同一套退出条件。

预览和展开使用同一实色表面，底层页面通过[主题遮罩](background-blur.md#模态背景)弱化。面板入场、切换高度、拖动和退场时，底页保持原位、原尺寸和原有裁切，保留滚动位置。

Android [预测式返回](../packages/common_ui/lib/src/predictive_back_cupertino_transitions.dart)预演时，面板以底边为锚点等比微缩，路由进度和遮罩保持稳定。取消时面板恢复原尺寸，确认时再次检查退出条件，从当前画面继续向下退场。

## 主题与作用域

[应用主题](../lib/theme/app_theme.dart) 将颜色角色、文字层级、形状和控件样式组合为 `FluxThemeData`。[AppWindow](../packages/common_ui/lib/src/app_window.dart) 在导航器上方安装主题、输入追踪、系统控件标签和消息提示，在明暗切换时统一插值。局部控件直接读取最近作用域的值，避免重复解析偏好和二次启动主题动画。

独立组件从 `FluxTheme.of(context)` 取值。局部调整基于父级数据，保留其他角色。读取新值的组件必须位于新作用域下。

```dart
final theme = FluxTheme.of(context);
return FluxTheme(
  data: theme.copyWith(density: FluxDensity.compact),
  child: child,
);
```

独立组件和组件测试可直接提供 `FluxTheme(data: ..., child: ...)`。应用窗口和包含正文或编辑器的测试使用 `AppWindow(builder: (_, child) => AppThemeBridge(child: child!), ...)`。已有窗口 builder 时，用 `AppThemeBridge` 包住导航器。[AppRenderHost](../lib/theme/render_host.dart) 在控件实际使用的位置读取局部主题，把颜色、字体、图标和操作映射到渲染器。分享卡片可独立切换明暗，窗口外的弹层仍能沿用各自作用域的样式。

跨 Navigator 展示局部内容时，压入路由前从来源捕获到目标导航器之间的 [InheritedTheme](https://api.flutter.dev/flutter/widgets/InheritedTheme/capture.html)。弹层的 builder 在捕获到的主题**里面**执行。捕获的局部覆盖是打开时的快照，导航器以上的全局主题仍会更新。优先走[统一弹层入口](../lib/utils/dialog_utils.dart)。

## 外观与交互

- **颜色**　主按钮使用 `accent / onAccent`，次按钮使用 `tonal / onTonal`，选中控件使用 `selected / onSelected`。链接用 `link`，次要信息用 `secondary`。墨色主题下链接仍保留强调色。控件禁用时，禁用反馈优先于选中反馈，图标只应用一次透明度。
- **文字**　按标题、正文、标签、辅助说明选择 `text` 中的样式。保留主题字体和行高，交给文字组件处理系统缩放。长说明应能从明确的入口查看全文。影响隐私、流量或不可逆操作的关键信息在用户作决定前可见。
- **布局**　优先用 `FluxSpacing` 的间距档位和 `shapes` 的圆角换算。图形画布、可点击范围和整行高度分别计算。`density.minTarget` 表达默认交互下限。控件的显式尺寸优先，内容可随大字号和换行增高。起止方向使用随阅读方向变化的布局。
- **输入**　受控组件由外部传入值，内部只保存按压、焦点、拖动等临时状态。整行与尾部控件共享回调，一次操作只提交一次。禁用时同时阻止指针和键盘激活。组合控件提供一个清晰的读屏操作，独立帮助按钮保留自己的焦点和语义。
- **动效**　按[反馈层级](#反馈层级)选择表现，通过 [`isReducedMotionEnabled(context)`](../packages/flux_ui/lib/src/motion.dart) 同时检查两个系统信号。成组控件使用移动指示器时复用 [FluxSelectionMotion](../packages/flux_ui/lib/src/selection_motion.dart)，布局按位置和速度分配尺寸，条目和点击区域保持稳定。不要为每个效果添加业务偏好或在控件内部维护两套风格实现。

## 验收

对每个控件说明用途、可用状态、值与回调、布局边界、输入方式、读屏输出和关闭动画后的表现。基础包用纯 Widgets 树验证，宿主再验证主题覆盖、弹层和真实数据回传。按控件能力选取下列检查，断言用户能观察到的行为。

| 检查 | 可以复现的条件 | 通过条件 |
| --- | --- | --- |
| 信息层级 | 明暗主题、墨色强调、局部背景和禁用态 | 当前值、可用操作和焦点仍可区分。图标禁用透明度只应用一次 |
| [反馈层级](#反馈层级) | 静止、指针划过、键盘移动焦点、按下后取消、快速连续切换 | 静止时能认出当前值。划过和聚焦不触发按压。主反馈清楚，邻项不跟着形变，松手后没有残余拉伸或补播 |
| [材质与可读性](#内容与浮层) | 在明暗交错的背景上打开浮层，切换背景模糊开关与高对比度 | 实色与模糊背景下都能辨认内容、焦点和选中项。材质切换不丢失输入，不移动操作位置 |
| 尺寸与方向 | 窄窗、文字放大到两倍、从右到左、触控与紧凑密度 | 文本可读，内容不溢出，首尾布局正确，按压前后热区和邻项不移动 |
| 输入等价 | 触摸、鼠标、Tab、激活键、读屏操作 | 同一意图得到相同结果。拖动调值另有点击或逐步增减入口 |
| 中断与恢复 | 反向拖回、指针取消、滚动接管、操作中禁用、宿主拒绝 | 不误提交、不重复提交，不残留按压态。已接受的值仍可核对 |
| 动态与等待 | 未知转已知、运行中切换两种减少动态信号、任务结束 | 读数与实际进度一致。静止时仍能辨认状态，结束后停止调度装饰帧 |
| [性能预算](#性能预算) | 连续拖动、滚动、调整窗口大小，隐藏后再显示 | [纯绘制动画只重绘局部](../test/architecture/flux_ui_performance_test.dart)，隐藏时暂停。真机分别核对两阶段耗时和连续超时帧 |

新配色按最终合成背景检查对比度。以 WCAG 2.2 的[文字对比度](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html)和[非文字对比度](https://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast.html)为验收参照，普通正文至少 4.5∶1，符合大号文字定义的文字以及识别可用控件和状态所必需的图形至少 3∶1。纯装饰和不可操作的禁用控件按相应例外评估。不能因单个默认主题通过而推断所有自定义背景都通过。

可用 [Flutter 无障碍检查](https://docs.flutter.dev/ui/accessibility/accessibility-testing)验证触控目标、标签和文字对比度。交互回归示例见[按钮和列表行](../packages/flux_ui/test/flux_actions_test.dart)、[调节与取消](../packages/flux_ui/test/flux_slider_test.dart)和[进度与减少动态](../packages/flux_ui/test/flux_circular_progress_test.dart)。平台读屏的实际朗读顺序和系统焦点仍需在对应设备上核对。

[依赖守卫](../test/architecture/flux_ui_dependencies_test.dart) 检查基础组件和图标的运行时依赖与导入。主题接入回归见[主题桥测试](../test/theme/flux_theme_bridge_test.dart)。
