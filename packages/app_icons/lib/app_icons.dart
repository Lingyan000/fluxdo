/// FluxDO 界面图标的公共入口。
///
/// 业务用 [AppIcons] 选择图标，用 [AppIcon] 展示自绘或字体图标。
/// [Symbols] 的导出保留给存量调用和生成代码。
/// 设计依据见 docs/icon-guidelines.md §应用接入。
library;

export 'package:material_symbols_icons/symbols.dart' show Symbols;

export 'src/app_action_icon.dart';
export 'src/app_icon.dart';
export 'src/app_icons.dart';
export 'src/app_playback_icon.dart';
export 'src/icon_painters.dart'
    hide
        IconGlyph,
        NavigationGlyph,
        ContentGlyph,
        EditorGlyph,
        InterfaceGlyph,
        MediaGlyph,
        EditingGlyph,
        CommunityGlyph,
        IntegrationGlyph,
        ControlGlyph,
        SettingsGlyph;
