import 'package:material_ui/material_ui.dart';
import 'package:app_icons/app_icons.dart';

/// 把 PromptPreset.iconRaw 渲染成一个 Widget
///
/// iconRaw 可以是：
/// - emoji 字符（首 rune > 0xFF）：直接用 Text 渲染
/// - 历史图标名（小写下划线）：使用对应的自绘图标
/// - 未知：回退到 [AppIcons.assistant]。
class PresetIcon extends StatelessWidget {
  const PresetIcon({
    super.key,
    required this.iconRaw,
    this.size = 18,
    this.color,
  });

  final String iconRaw;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    if (_looksLikeEmoji(iconRaw)) {
      // emoji 用 Text，字号略小一点保证视觉等高
      return Text(
        iconRaw,
        style: TextStyle(fontSize: size * 0.95, height: 1),
      );
    }
    // 早期预设存储的三个名称没有轮廓后缀。
    final name = switch (iconRaw) {
      'image' || 'brush' || 'draw' => '${iconRaw}_outlined',
      _ => iconRaw,
    };
    final icon = _presetIcons[name] ?? AppIcons.assistant;
    return AppIcon(icon, size: size, color: color);
  }

  static bool _looksLikeEmoji(String s) {
    if (s.isEmpty) return false;
    final first = s.runes.first;
    // 排除 ASCII 字母、数字、下划线、冒号等
    if (first < 0x80) return false;
    return true;
  }
}

/// 选择器按预设名的声明顺序展示图标。
final List<String> kBuiltInIconNames = List.unmodifiable(_presetIcons.keys);

/// 保留已有预设中存储的图标名称，对应到应用自绘图标。
final _presetIcons = <String, AppIconSpec>{
  'image_outlined': AppIcons.photo,
  'brush_outlined': AppIcons.paintBrush,
  'draw_outlined': AppIcons.pen,
  'palette_outlined': AppIcons.palette,
  'auto_awesome_outlined': AppIcons.assistant,
  'lightbulb_outlined': AppIcons.idea,
  'summarize_outlined': AppIcons.article,
  'translate_outlined': AppIcons.translate,
  'question_answer_outlined': AppIcons.discussion,
  'smart_toy_outlined': AppIcons.robot,
  'emoji_emotions_outlined': AppIcons.smile,
  'camera_alt_outlined': AppIcons.camera,
  'movie_outlined': AppIcons.film,
  'map_outlined': AppIcons.map,
  'favorite_outline': AppIcons.heart,
  'star_outline': AppIcons.star,
  'share_outlined': AppIcons.share,
  'crop_din_outlined': AppIcons.boxUnchecked,
  'view_in_ar_outlined': AppIcons.cube,
  'sticky_note_2_outlined': AppIcons.note,
  'grid_4x4': AppIcons.table,
};
