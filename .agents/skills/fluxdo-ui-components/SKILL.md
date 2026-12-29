---
name: fluxdo-ui-components
description: 编写或修改 FluxDO 页面、弹窗、列表、设置项和原位状态切换时，选用项目公共组件并接入页面背景、主题、光学模糊过渡与节日装饰。涵盖路由弹层、加载状态、控件、过渡动效约束、内容展示和自适应布局。也用于选用、自绘、替换或复查界面图标，按全库几何基准校准视觉重量和重心，检查跨场景的尺寸、状态和动效。
---

# FluxDO 公共组件

实现界面前，按场景查找下面的公共入口，再阅读对应组件的构造参数和现有调用。新代码优先复用已有能力，选型时核对所需交互、语义和布局是否受支持。

## 组件位置

| 位置 | 内容 | 依赖 |
|---|---|---|
| `packages/flux_ui` | 基础控件、菜单、弹层外壳、内容状态、主题、页面背景、材质、手势和动效 | Flutter |
| `packages/app_icons` | 语义图标、自绘画笔、字体图标兼容 | Flutter、material_symbols_icons |
| `packages/common_ui` | 窗口与本地化、路由转场、系统返回和宿主加载装饰 | Flutter、flutter_localizations、flux_ui、app_icons、intl、jovial_svg |
| `lib/widgets/common` 等 | 带模糊的弹层入口、头像、图片、提示、错误页、应用布局 | 应用能力 |

跨包组件从 [flux_ui.dart](../../../packages/flux_ui/lib/flux_ui.dart)、[app_icons.dart](../../../packages/app_icons/lib/app_icons.dart) 和 [common_ui.dart](../../../packages/common_ui/lib/common_ui.dart) 等公开入口导入。新增公共组件按依赖方向放置并导出，应用提供的装饰或背景可通过 `UiDecor`、`PageBackgroundScope` 注入。

## 基础组件

先读[组件规范](../../../docs/component-guidelines.md)。独立基础组件从 [flux_ui.dart](../../../packages/flux_ui/lib/flux_ui.dart) 导出，在组件内用 `FluxTheme.of(context)`，在包内用纯 Widgets 树验证。窗口由 [AppWindow](../../../packages/common_ui/lib/src/app_window.dart) 提供主题和交互，正文或编辑器的宿主在导航器上方安装 [AppThemeBridge](../../../lib/theme/app_theme.dart)。设置读写、路由和文案放在应用层。

- 以 [Flux UI 设计基准](../../../docs/component-guidelines.md#设计基准)判断层级、尺寸、热区和状态。外部库可用于探索多种实现。采用方案前说明要改善的操作、适用边界和可验证的结果。迁移时对照原页面，视觉改动单独确认。
- 先区分动作、选择、连续调节和异步任务，按[操作与提交](../../../docs/component-guidelines.md#操作与提交)明确谁保存值、何时回传、如何取消。核对按下与反向操作、宿主拒绝、滚动竞争、键盘和读屏、减少动态。测量反馈前后的热区和相邻内容位置。
- 控件接收值与回调，布局只排版。整行点击和尾部控件共用一次变更，禁用、键盘和读屏要一致。
- 控件显式参数优先，局部主题其次。检查大字号、紧凑与触控、局部明暗和减少动态。不要为单个设置项写一套视觉参数。
- 新增跨导航层入口，核对来源主题能否传入弹层 builder。组件与图标依赖变更运行[基础层守卫](../../../test/architecture/flux_ui_dependencies_test.dart)。

## 图标与动效

1. **先找可复用的图标。** 查 [AppIcons](../../../packages/app_icons/lib/src/app_icons.dart) 和同一操作的现有用法，复用名称和轮廓。跨页功能用统一的业务语义名，替换前按功能、文案键和图标名交叉检查菜单、手势、设置与搜索入口。接受 `Widget` 的位置用 `AppIcon`，仅接受 `IconData` 的接口、段落字形和生成代码保留可用的字体映射。
2. **从正常态派生[同一主体的不同状态](../../../docs/icon-guidelines.md#同一主体的不同状态)。** 先查控件的每个状态分支，留意自绘和字体混用。共用基础路径，保留轮廓、内纹、中心和线宽。斜线用 [IconGlyph.slashed](../../../packages/app_icons/lib/src/icon_glyph.dart) 从原图生成，按主体调整两端缩进。斜线和角标先用规范的默认留白，必要时只调整相交处。对照正常态检查裁切后是否保留关键细节。
3. **新增业务图标优先自绘。** 在 [icon_painters.dart](../../../packages/app_icons/lib/src/icon_painters.dart) 及其分文件实现，用 `AppCustomIcon` 注册到 `AppIcons`。[元宇宙插件](../../../docs/icon-guidelines.md#元宇宙插件)继续随包提供静态 SVG。
   - 有可填充主体就实现两态，当前只用作操作的图标也一样。等宽图形用 [IconGlyph.figure](../../../packages/app_icons/lib/src/icon_glyph.dart)，外线用 `line`，镂空内纹用 `detail`，实心转镂空用 `inlay`。纯线符号用 `IconGlyph.outline`，空复选框等填充会改变含义的闭合符号用 `IconGlyph.symbol`。检查宿主是否把选中值或过渡进度传给图标槽，连同斜线、角标变体一起验收。
   - 按[全库几何基准](../../../docs/icon-guidelines.md#全库几何基准)选圆、方、横矩形或竖矩形参考线。在 24 格画布上按描边外缘定位普通态主体，允许为比例和重心微调。角标、斜线单独叠加。
   - 按[视觉校准](../../../docs/icon-guidelines.md#视觉校准)画出固定的空心圆和圆角方框，与图标等大同色并排。一起轻微模糊看深浅，恢复清晰后横排、竖排看重心。保留物体本身的宽窄差异。
   - 各尺寸默认共用一份路径。按[实际使用尺寸](../../../docs/icon-guidelines.md#实际使用尺寸)确认有辨认困难且共用路径无法兼顾时，才在画笔内按尺寸局部修正。页面沿用同一语义名和默认线宽。
4. **由公共组件按场景选[动效层级](../../../docs/icon-guidelines.md#动效层级)。** 设置配置只存图标名，页面无需逐项指定动画、时长或曲线。同一个「元宇宙」图标可以有三种表现。
   - **静态（默认）** 用于设置、菜单和个人页列表，按压反馈交给整行或按钮。
   - **标准动效** 用于成组的导航和工具按钮。普通底栏、侧栏统一切换填充，浮动底栏已有移动指示器时只跟随变色。插件和导航编辑预览同样读取整组的 `IconTheme.fill`，避免直接把选中标志当作填充状态。
   - **灵动动效** 留给值得强调的主动操作或独立入口。点击独立的「元宇宙」入口时可播放一次星轨，结束后回到静态轮廓。
5. **分开处理状态和动作。** 用 `AppIcon(AppIcons.bookmark, fill: saved ? 1 : 0)` 表达收藏状态。专属动作只由用户操作触发，不能仅凭 `fill` 变化播放。列表滚入、重建、恢复和同步时直接显示当前状态。连点时从当前进度转向最新状态，专属动作不叠加、不排队。宿主在 `isReducedMotionEnabled(context)` 为真时直接显示最终状态。外层控件提供禁用颜色和读屏名称。字体和自绘图标都继承 `IconTheme.opacity`，传给 `AppIcon` 的颜色不重复合成这层透明度。独立图标可用 `AppIcon.semanticLabel`。返回、前进等图标在定义处适配阅读方向，详见[应用接入](../../../docs/icon-guidelines.md#应用接入)。
6. **复查[已有图标](../../../docs/icon-guidelines.md#已有图标复查)。** 从 `AppIcons` 和调用处确认共用轮廓、派生状态和实际尺寸，优先检查复用多、尺寸小、细节密集或状态易混淆的图标。
   - 对无文字的工具栏，核对默认和可自定义的组合。不同操作共用图标时，先确认它们能否同时出现，再并排检查能否区分。
   - 在实际入口按目标像素密度检查最小和常用尺寸。放大或像素连通检测发现异常时，回到原尺寸判断。肉眼能分清动作、主体和标记，状态稳定时就保留，整批可以零改动。
   - 仅一个入口异常先查宿主布局、主题和绘制路径。等大单独渲染后仍能复现，再按相交处、基础轮廓的顺序定位。改公共参数前验证多枚图标都受益，并核对其他共用处。
   - 每项修改建议都要说明入口和尺寸、肉眼可见的问题、调整收益及可能损失的细节。给出同位置、尺寸、像素密度和主题的前后对照，经维护者确认后再应用。
7. **跨场景[验收](../../../docs/icon-guidelines.md#验收)。** 选取实际入口，在最小和常用尺寸下比较浅色、深色、选中和禁用态。正常态和变体等大并排，再原位切换。检查主体有无跳动或变形、斜线两侧和角标周围是否留白、实心细节是否粘连。快速切换、中途取消、离开再返回，检查动作不重播。开启「减少动态效果」后核对最终状态。可切换填充的图标用同色对照实际像素。新建分享图等局部主题时保留宿主的 `FluxdoRenderIcons`。运行[图标守卫](../../../test/architecture/app_icon_contract_test.dart)和相关入口测试。

## 桌面与自适应

先读[桌面布局与输入](../../../docs/component-guidelines.md#桌面布局与输入)和[弹层标题与退出](../../../docs/component-guidelines.md#弹层标题与退出)。实现前找到本页的宿主、可用约束与 Navigator。先用已有的设置模型和呈现入口，避免在每一项里判断平台。

1. 桌面打开设置走 [SettingsPage.showDesktopDialog](../../../lib/pages/settings_page.dart)，同时验证个人页和快捷键。在 800 × 600 主窗和宽窗核对定宽目录、限宽详情与外边距。平板沿用页面导航，按 [PaneBreakpoints](../../../lib/utils/responsive.dart) 和宿主约束切换单双栏。设置使用 `MasterDetailLayout(resizableMaster: false)`，拖窄再放宽应保留当前详情与输入。
2. 设置项用 [SettingsPresentation](../../../lib/widgets/settings/settings_presentation.dart) 分流。单项说明用 `SettingsHelp`，少量单选用 `ChoiceModel<T>`，搜索与预览用 `showPanel`，多步骤配置推入就近导航器。离开有草稿的详情时，同时覆盖 `PopScope`、[切换分类](../../../lib/widgets/settings/settings_detail_guard.dart)、点遮罩和关闭弹窗。
3. 桌面双栏左上角是目录搜索，右侧同一行放路径、页面操作和关闭。目录和路径取 `SettingsDestination.displayName`，搜索结果保留完整名称。整窗关闭由宿主处理，顶栏预留末端位置，正文左右留白对称。单栏恢复页内入口。搜索使用已有的快捷键绑定，输入框内不抢键。
   - 检查搜索框上方与侧边等距，聚焦、输入和清空时图标不偏移。详情顶栏与正文同色。分别滚动左右栏，检查 `FluxScrollDivider` 仅在本栏滚过顶部后显示，回顶隐藏。
   - 设置分组复用 [SettingsSectionHeader](../../../lib/widgets/settings/settings_section_header.dart)，标题和配图用中性色，操作和选中状态单独取色。
4. 新顶栏用 [FluxAppBar](../../../packages/flux_ui/lib/src/flux_app_bar.dart)，设置页经 `SettingsPresentation.appBar` 或 `searchBar` 接入。整页恢复、保存、导出等放在 `actions`，分组操作才放在分组标题行。标签栏交给 `bottom`，输入态关闭标题语义。检查长标题、缩放、滚动后操作、搜索直达子页、退出搜索、返回与关闭整窗，确保各自只执行对应动作。
5. 鼠标悬停与键盘焦点均能发现辅助操作，行内预留位置。验证右键、Shift+F10、菜单键与长按都只打开说明。风险与状态信息保持可见。Tab、方向键、回车、空格各执行一次，Esc 只退一层并恢复焦点。
6. 对照窄屏触控、桌面宽窗、嵌入窄栏和大字号。检查浮层靠近屏幕下沿时能翻转、长内容可滚动、点击空白不穿透、深浅色和减少动态均可用。至少为一条真实业务路径补充键鼠或缩放窗口的交互测试。

## 路由与弹层

| 场景 | 公共入口 | 接入要点 |
|---|---|---|
| 打开页面 | `InteractionPageRoute` / `InteractionPageRouteBuilder` | 接入统一的路由输入策略和页面背景 |
| 应用内对话框 | `showAppDialog` | 跟随背景模糊偏好，入口在 `lib/utils/dialog_utils.dart` |
| 包内对话框 | `showInteractionDialog` | 由 common_ui 提供统一交互 |
| 贴近控件的说明和菜单 | [showFluxAnchoredPanel](../../../packages/flux_ui/lib/src/flux_anchored_panel.dart) | 用触发项的 context 定位，传自然高度内容，使用浮层自己的 context 关闭 |
| 统一外壳的底部弹框 | `AppBottomSheet.show` / `showDraggable` | 自动套 `FluxSheetScaffold`，包含标题、拖拽条与键盘处理 |
| 自定义外壳的底部弹框 | `showAppBottomSheet` | 调用方提供外壳和内容 |
| 下拉选择 | `FluxDropdown` / `FluxDropdownFormField` | 普通选择与表单校验，图标传 `AppIcon` |
| 带筛选的栏目 | `FluxMenuTabBar` / `FluxMenuTabItem` | 再次点击已选栏目打开筛选 |
| 弹出菜单 | `FluxMenuButton` / `showFluxMenu` | 支持滑动菜单外空白区域关闭 |

路由与弹窗入口约定见 [AGENTS.md](../../../AGENTS.md)，对应守卫为 `test/architecture/interaction_entry_points_test.dart`。

- 标题和正文起始边对齐，长标题可换行。独立关闭入口用轻底色和 `AppIcons.close`。检查是否已有同义操作。居中弹窗、锚定浮层和不可拖动的内容不显示拖柄。
- `AppBottomSheet.showDraggable` 的 `bodyBuilder` 收到的 `scrollController` 要传给内容滚动组件，才能联动拖拽缩放。表单可选 `FluxSheetVariant.card`，该形态关闭下滑退出。参数见 [app_bottom_sheet.dart](../../../lib/widgets/common/app_bottom_sheet.dart)。
- 关闭根层弹框时使用弹框自己的 context，或显式选择 `rootNavigator`，让关闭操作落到承载弹框的 Navigator。
- 弹框专用 controller 由弹框 State 持有并在 `dispose` 中释放，覆盖退场动画仍在使用它的阶段。

## 页面状态、加载与刷新

| 场景 | 组件 | 接入要点 |
|---|---|---|
| 加载中到内容 | `FluxLoadingSwitcher` | 传入 `loading`、`identity`、`loadingBuilder`、`child`，同一内容刷新时保留子树和滚动位置 |
| 空态 | `FluxEmptyState` | `icon` 是 Widget，`title` 是必填文字，`message` 和 `action` 可选 |
| 双栏详情区空态 | `MasterDetailEmptyState` | 窗格背景由 `MasterDetailLayout` 统一铺设 |
| 错误页 | `ErrorView` | 提供错误信息、详情与重试入口 |
| 骨架屏 | `Skeleton` + `SkeletonBox` | 复用相应业务列表已有的骨架布局 |
| 分页列表底部 | `PagedListFooter` | 统一分页加载、错误与末尾提示 |
| 不定进度加载 | `FluxSpinner` | 减少动态时显示静态状态 |
| 进度 | `FluxCircularProgress` / `FluxLinearProgress` | 未知传 `null`，已知传实际比例。两者共享进度配色和读屏规则 |
| 完成 | `FluxSuccessIndicator` | 宿主确认成功后挂载，并提供可读的结果文案 |
| 下拉刷新 | `FluxRefreshIndicator` | `show()` 触发刷新，二段动作在同一手势中交接。`FluxRefreshTheme` 只替换进度图案 |

`FluxLoadingSwitcher.identity` 应包含账号、查询等内容身份。错误和空结果通过 `child` 呈现，结束请求后同步更新 `loading`。组件实现见 [flux_content_state.dart](../../../packages/flux_ui/lib/src/flux_content_state.dart)。

整页内容为空时给 `FluxEmptyState.icon` 传 `AppEmptyIcon`，例如 `const AppEmptyIcon(AppIcons.info)`。宿主通过 `UiDecor.emptyIcon` 在原图标周围绘制静态主题细节。分栏待选由 `MasterDetailEmptyState` 统一接入。局部提示、权限、错误和自定义内容直接用原图标。

页面和行内的 `FluxSpinner` 使用 `FluxSpinnerTheme`。有实际进度时传入 `progress`，保持确定态。下拉刷新可通过 `FluxRefreshTheme` 让同一图案跟随手势、等待和收起，组件仍负责阈值和越过阈值后的旋转。应用级接入见 [fluxdo-theme](../fluxdo-theme/SKILL.md)。

## 控件

| 场景 | 组件 | 接入要点 |
|---|---|---|
| 联排单选按钮 | `FluxButtonGroup.connected` + `FluxButtonGroupItem` | `selected` 为单个值，异步 `onSelected` 返回对应 Future。单项用 `enabled` 禁用，整组禁用传 `onSelected: null` |
| 操作按钮 | `FluxButton` | 主操作默认实色，次操作用 `FluxButtonVariant.tonal` 或 `plain`。禁用时传空回调值 `null` |
| 列表 | `FluxListRow` | 当前值用 `value`，说明用 `subtitle`，独立操作用 `trailing` 并省略整行回调 |
| 开关、开关行 | `FluxSwitch` / `FluxSwitchRow` | 开关行统一处理整行点击、语义节点和键盘焦点。帮助操作保留自己的焦点和语义 |
| 列表单选 | `RadioGroup<T>` + `FluxRadioRow<T>` | 组接收当前值和回调，行提供选项值。设置页通过 `SettingsRadioTile` 接入说明 |
| 数值滑杆 | `FluxSliderRow` / `FluxSlider` | 标准行传标题、说明和数值，带预览时复用 `FluxRowContent`。连续调节省略 `divisions`，逐个整数调节用 `max - min`。用 `semanticLabel` 标明用途，`formatValue` 统一拖动提示和读屏单位 |
| 自绘元素的按压反馈 | `FluxElasticPress` | 点击和语义仍由原控件负责 |
| FAB 展开菜单 | `FluxFabMenu` | 复用展开与收起交互 |
| 底部导航 | `FluxNavigationBar` | 指示器跟随主题，应用主导航通过 `AdaptiveScaffold` 接入 |
| 选中指示器移动 | `FluxSelectionMotion` | 传入当前索引和弹簧，builder 按位置和速度绘制，整组只用一个 |
| 动画曲线 | `FluxMotion` | 位置、尺寸、形状优先用 spatial，颜色、透明度优先用 effects |
| 原位模糊切换 | `BlurReplaceSwitcher` / `BlurFadeTransition` | 仅用于原位状态或内容替换，按 `BlurTransitionPreset` 选档 |

带底色和圆角的搜索框用 `FluxInputShell` 包住 `FluxTextField`。由外壳统一绘制底色和聚焦描边，输入区保留原有的输入连接、组合文本和选区。表单项使用 `FluxTextFormField`，只读选区使用 `FluxSelectableText`。

[FluxButtonGroup.connected](../../../packages/flux_ui/lib/src/flux_button_group.dart) 提供联排轮廓、选中形变、按压、键盘焦点、滚动与确认反馈。用稳定的值标识选项，内容放不下时启用 `scrollable`。定制按钮时可用 `buttonBuilder`，点击和键盘使用同一回调。互斥选择交给组，多个可同时启用的动作分别持有状态。

## 光学模糊过渡（失焦 ↔ 对焦）

内容级模糊过渡统一使用 `flux_ui` 的 `BlurReplaceSwitcher` 与 `BlurFadeTransition`（实现见 [blur_transition.dart](../../../packages/flux_ui/lib/src/blur_transition.dart)），禁止在业务代码里零散手写 `ImageFiltered(ImageFilter.blur(...))`。需要局部视口快照定格与异步就绪协调的复杂同位切换（如富文本与源码模式切换）参考 [composer_switch_fade.dart](../../../lib/widgets/markdown_editor/composer_switch_fade.dart)。

### 适用范围与档位

模糊过渡只用于同时满足 **原位内容/状态替换**、**外框锚点稳固不动**、**低频主动触发或状态变更** 的场景，按切换面积选 `BlurTransitionPreset`：

| 档位 | 默认参数 | 适用场景 |
|---|---|---|
| `BlurTransitionPreset.micro` | `220ms`、`sigma 3.5`、`scale 0.86`、`TileMode.decal` | 固定容器内的小图标、播放/暂停、模式按钮、数字计数方框 |
| `BlurTransitionPreset.content` | `260ms`、`sigma 3.0`、`scale 0.985`、`TileMode.clamp` | AI 摘要/翻译状态切换、局部预览卡片离散形态切换、剧透展开、空态入场 |
| `BlurTransitionPreset.overlay` | `320ms`、`sigma 6.0`、`scale 0.985`、`TileMode.clamp` | 低频大块同位视图覆盖切换（如编辑与预览切换） |

高度会变化的局部内容卡片配合 `AnimatedSize(alignment: Alignment.topCenter)` 与 `BlurReplaceSwitcher.topLayoutBuilder` 使用；同一卡片若既有离散开关又有连续滑块（如字号调整），连续滑块的值不得放进切换 `Key`，保持拖拽期实时跟手。

### 禁用边界

- **禁止用于常规全屏页面 Push / Pop 转场**：整页逐帧模糊会触发整页 `saveLayer`，破坏 120Hz 与侧滑/预测返回跟手体验，也降低高频读帖效率。
- **禁止用于手势跟手分页与高频滚动**：`DirectionalTabBarView` 横滑、列表滚动项进场、聊天消息流均不得套用模糊过渡。
- **避免直接叠在原生平台视图上方**：WebView、视频播放器等 `PlatformView` 上方易出现跨平台边界闪烁或截帧异常。
- **不得把模态背景模糊的高 sigma（18~25）用于内容过渡**：背景模糊遮罩由 `showAppDialog` / `showAppBottomSheet` 独立管理，与内容级失焦对焦不是同一类效果。

### 工程约束

- **静止态零开销且零 reparent**：动画未进行或 `sigma <= kBlurTransitionDisableThreshold`（`0.25`）时，保持子树拓扑不变并将 `ImageFiltered.enabled` 设为 `false`，避免静态界面常驻离屏缓冲或丢失子组件状态。
- **无障碍与偏好降级**：一律通过 `isReducedMotionEnabled(context)`（同时检查 `disableAnimationsOf` 与 `reduceMotionOf`）和 `isBlurTransitionEnabled(context)`（联动 `BlurSettingsScope` 与高对比度）决定是否启用。减弱动态效果时退化为纯淡入或瞬切；关闭模糊或开启高对比度时关闭滤镜、仅保留无模糊过渡。
- **采样边界**：小图标与孤立文字用 `TileMode.decal` 避免边缘涂抹；矩形内容块用 `TileMode.clamp` 避免边界透明发虚。

## 分组列表与设置页

- 分组列表用 `FluxListGroup` / `FluxListItem`，由 `FluxListGroupStyle` 决定分段、描边或平铺。组装 children 前过滤隐藏项，让首尾圆角落在可见条目上。
- 长列表按需创建 `FluxListItem(index:, count:, gap:, child:)`。`FluxListRow`、`FluxSwitchRow`、`FluxRadioRow` 和 `FluxCheckboxRow` 共用组内轮廓，自定义整行操作用 `FluxListAction`。只读行与辅助按钮各自处理交互。弹框锚点用 `FluxListItem.gapOf` 取当前模式的间距。参考 [pinned_topics_header.dart](../../../lib/widgets/topic/pinned_topics_header.dart)。
- 设置项在 `lib/settings/definitions/` 中使用 `SettingsGroup` 和 `SwitchModel`、`ChoiceModel<T>`、`ActionModel`、`DoubleSliderModel`、`IntSliderModel`、`CustomModel` 描述，再交给 `SettingsGroupPage` 渲染。每项 `id` 用于搜索与 `highlightId` 定位，需要唯一。模型见 [settings_model.dart](../../../lib/settings/settings_model.dart)。
- 外观设置的条目 id 同步加入对应 `AppearanceSection.settingIds`，分区页面依赖这份映射筛选条目。入口见 [appearance_layout.dart](../../../lib/settings/definitions/appearance_layout.dart)。

## 外观与页面背景

- 圆角、图标强调色和表面色按主题 token 选取。自绘顶栏可用 `TopBarIconScope` 接入顶栏图标颜色，具体选型见 [fluxdo-theme](../fluxdo-theme/SKILL.md)。
- 话题卡片和正文等阅读内容用 `PageBackgroundScope.contentColor(context, 原有底色)`，背景启用时透出整页背景。选中与高亮色在该底色上叠加，骨架屏与加载后的内容使用一致的背景策略。
- 可收起标题栏、吸顶条和窗格底等区域需要遮住滚动内容时，用 `PageBackdrop(child: ...)` 绘制对齐整页的背景副本。无 child 的用法需要父级提供有限宽高，例如 `Positioned.fill`。实现见 [page_background.dart](../../../packages/flux_ui/lib/src/page_background.dart)。
- `UiDecor` 由应用宿主注入装饰 builder，组件消费插槽。builder 保持稳定引用，减少无关重建。接口见 [ui_decor.dart](../../../packages/common_ui/lib/src/ui_decor.dart)。
- 按场景选择 `FluxBlurRecipe`。顶栏使用 `FluxBarSurface`，局部模糊使用 `FluxBlurSurface`。需要与色罩同色的保护底时用 `FluxTheme.of(context).colors.blurTint`。

## 内容展示

| 场景 | 组件或入口 |
|---|---|
| 用户头像 | `SmartAvatar`，支持缓存直寻址、动图头像和 SVG |
| 网络图片 | `CachedImage`，按格式和目标尺寸选择解码路径 |
| 图片和图表放大 | [ImageViewerPage](../../../lib/pages/image_viewer_page.dart) 的 `open` 接收网址和画廊，`openBytes` 接收文件字节，`openWithLoader` 处理受控加载，`openDecoded` 接收已解码的 `ui.Image`，`openCanvas` 接收矢量绘制与按需导出回调 |
| 带 `:emoji:` 的短文本 | `EmojiText` |
| 相对时间 | `RelativeTimeText`，使用全局分钟心跳，长按显示精确时间 |
| 分类、标签色 | `ColorUtils.category(hex, theme)` |
| 轻提示 | `ToastService.showSuccess` / `showError` / `showInfo` |
| 带操作的提示 | `ToastService.show`，传入 `actionLabel` 与 `onAction` |
| 下载提示 | `ToastService.showDownload`，通过返回的 handle 更新进度与结果 |

展示组件位于 `lib/widgets/common/`，提示入口见 [toast_service.dart](../../../lib/services/toast_service.dart)。

## 布局与交互生命周期

- `AdaptiveScaffold` 负责手机底栏、宽屏侧栏及切换时的 body 保留。
- `MasterDetailLayout` 负责双栏和窄屏投影，窗格背景与空态按其类注释接入。
- `KeyboardInsetIsolation` 隔离后台常驻页的键盘尺寸变化，宿主传入 `active`，双栏可用 `requireFocus` 限定跟随键盘的窗格。
- `RouteMotionHoldMixin` 在转场期间暂缓展示更新。`identity` 包含内容身份，业务订阅和请求仍正常更新。窗格转场通过 `PageMotionScope` 提供相同信号。
- `InteractionGate.enabled` 在关闭确认时更新，让退场层及时让出输入。
- 横向滚动边缘渐隐可用 `FadingEdgeScrollView`。

## 验证

选择受影响组件的现有测试，并按仓库约定执行 analyze。检查实际入口中的加载、空态、错误、选中与禁用状态，以及当前改动涉及的明暗主题、自定义背景和布局切换。组件 API 与本指南有差异时，以源码签名和调用处为准并同步修正文档。
