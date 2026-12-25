import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/s.dart';
import 'media_overlay_style.dart';

/// 可选倍速档位(视频/音频共用)。
const kPlaybackSpeedOptions = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

/// 倍速数值展示:整数档去零(1x/2x),小数档保留(0.5x/1.25x)。
String formatPlaybackSpeed(double speed) {
  final text = speed == speed.roundToDouble()
      ? speed.toInt().toString()
      : speed.toString();
  return '${text}x';
}

/// 构造倍速选择菜单项列表，供 [SwipeDismissiblePopupMenuButton] 与
/// [showPlaybackSpeedMenu] 复用。
List<PopupMenuEntry<double>> buildPlaybackSpeedMenuItems(
  BuildContext context, {
  required double current,
  bool darkOverlay = false,
}) {
  final theme = Theme.of(context);
  final Color itemColor = darkOverlay
      ? MediaOverlayStyle.foreground
      : theme.colorScheme.onSurface;
  final Color checkColor = darkOverlay
      ? MediaOverlayStyle.accent(context)
      : context.emphasis.selected;

  return [
    for (final speed in kPlaybackSpeedOptions)
      PopupMenuItem<double>(
        value: speed,
        height: 40,
        child: Row(
          children: [
            SizedBox(
              width: 24,
              child: speed == current
                  ? AppIcon(AppIcons.check, size: 18, color: checkColor)
                  : null,
            ),
            Text(
              speed == 1.0
                  ? '${formatPlaybackSpeed(speed)} '
                        '(${context.l10n.mediaPlayer_speedNormal})'
                  : formatPlaybackSpeed(speed),
              style: TextStyle(
                color: speed == current && darkOverlay
                    ? MediaOverlayStyle.accent(context)
                    : itemColor,
                fontSize: 14,
                fontWeight: speed == current
                    ? FontWeight.w600
                    : FontWeight.w400,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
  ];
}

/// 弹出倍速选择菜单（复用公共 [showSwipeDismissibleMenu] 外壳，锚定在
/// [context] 对应的控件上），返回用户选择的倍速；取消返回 null。
/// 回调式设计，不绑任何播放器类型 —— 视频与音频拿到返回值后各自应用。
Future<double?> showPlaybackSpeedMenu(
  BuildContext context, {
  required double current,
  bool darkOverlay = false,
}) {
  final box = context.findRenderObject() as RenderBox?;
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
  RelativeRect position = const RelativeRect.fromLTRB(0, 0, 0, 0);
  Rect? anchorRect;
  if (box != null && overlay != null) {
    anchorRect = Rect.fromPoints(
      box.localToGlobal(Offset.zero, ancestor: overlay),
      box.localToGlobal(box.size.bottomRight(Offset.zero), ancestor: overlay),
    );
    position = RelativeRect.fromRect(anchorRect, Offset.zero & overlay.size);
  }

  // 媒体覆盖层（视频控制条）上弹菜单用深色玻璃质感（与 HUD/胶囊同一
  // 令牌），选中项琥珀强调；普通页面内跟随应用主题。
  final Color? menuColor = darkOverlay ? const Color(0xF21A1A1A) : null;

  return showSwipeDismissibleMenu<double>(
    context: context,
    position: position,
    animationAnchorRect: anchorRect,
    initialValue: current,
    color: menuColor,
    elevation: darkOverlay ? 12 : null,
    shape: darkOverlay
        ? RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(12),
            side: const BorderSide(color: Color(0x1FFFFFFF)),
          )
        : null,
    items: buildPlaybackSpeedMenuItems(
      context,
      current: current,
      darkOverlay: darkOverlay,
    ),
  );
}
