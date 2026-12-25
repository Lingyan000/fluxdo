import 'package:app_icons/app_icons.dart';
import 'package:material_ui/material_ui.dart';

/// 图标与所在行的文字中线对齐，和直接绘制话题卡的占位符保持一致。
/// 根 TextSpan 未设置样式时，传入同行的 [textStyle] 以取得正确的中线。
InlineSpan iconGlyphSpan(
  AppCustomIcon icon, {
  required double size,
  required Color color,
  double gap = 0,
  TextStyle? textStyle,
}) => WidgetSpan(
  alignment: PlaceholderAlignment.middle,
  style: textStyle,
  child: Padding(
    padding: EdgeInsetsDirectional.only(end: gap),
    child: AppIcon(icon, size: size, color: color, fill: 0),
  ),
);
