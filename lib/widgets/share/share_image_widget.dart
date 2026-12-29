import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../constants.dart';
import '../../models/topic.dart';
import '../../utils/time_utils.dart';
import '../common/emoji_text.dart';
import '../common/flair_badge.dart';
import '../common/smart_avatar.dart';
import 'share_image_art.dart';
import 'share_image_style.dart';
import 'share_post_content.dart';

/// 预览和成图共用同一棵树，只有预览外层跟随窗口缩放。
class ShareImageWidget extends StatefulWidget {
  const ShareImageWidget({
    super.key,
    required this.detail,
    required this.posts,
    required this.repaintBoundaryKey,
    required this.shareTheme,
    required this.layout,
  }) : assert(posts.length > 0);

  static const width = ShareCoverPainter.width;
  final TopicDetail detail;
  final List<Post> posts;
  final GlobalKey repaintBoundaryKey;
  final ShareImageTheme shareTheme;
  final ShareImageLayout layout;

  @override
  State<ShareImageWidget> createState() => _ShareImageWidgetState();
}

class _ShareImageWidgetState extends State<ShareImageWidget> {
  final _content = Map<Post, Widget>.identity();
  final _qrSize = ValueNotifier<double>(72);
  bool _measuring = false;

  @override
  void initState() {
    super.initState();
    _measurePoster();
  }

  @override
  void dispose() {
    _qrSize.dispose();
    super.dispose();
  }

  // 整图扫码时识别器会缩小长图。二维码约占正文高度的 1/36，
  // 短图保留普通尺寸，长图留出旁边的来源文字。图片加载改变高度时只更新二维码。
  void _measurePoster() {
    if (_measuring) return;
    _measuring = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measuring = false;
      if (!mounted) return;
      final height = widget.repaintBoundaryKey.currentContext?.size?.height;
      if (height == null) return;
      final contentHeight = height - _qrSize.value;
      _qrSize.value = (contentHeight / 36).ceilToDouble().clamp(72, 132);
    });
  }

  @override
  void didUpdateWidget(ShareImageWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.posts != oldWidget.posts) {
      final selected = Set<Post>.identity()..addAll(widget.posts);
      _content.removeWhere((post, _) => !selected.contains(post));
    }
  }

  Widget _avatar(Post post) {
    return AvatarWithFlair(
      flairSize: 14,
      flairRight: -3,
      flairBottom: -1,
      flairUrl: post.flairUrl,
      flairName: post.flairName,
      flairBgColor: post.flairBgColor,
      flairColor: post.flairColor,
      avatar: SmartAvatar(
        imageUrl: post.avatarTemplate.isEmpty
            ? null
            : post.getAvatarUrl(size: 120),
        radius: 17,
        fallbackText: post.username,
        backgroundColor: colors.mix(colors.paper, colors.accent, .16),
        foregroundColor: colors.accent,
      ),
    );
  }

  ShareImageLayout get layout => widget.layout;
  late SharePosterColors colors;
  static const _mono = 'monospace';
  static const _serif = 'serif';

  @override
  Widget build(BuildContext context) {
    colors = SharePosterColors(layout, widget.shareTheme);
    final inset = switch (layout) {
      ShareImageLayout.notebook => const EdgeInsets.only(left: 49, right: 17),
      ShareImageLayout.film => const EdgeInsets.symmetric(horizontal: 26),
      ShareImageLayout.ticket => EdgeInsets.zero,
      _ => const EdgeInsets.symmetric(horizontal: 20),
    };
    return RepaintBoundary(
      key: widget.repaintBoundaryKey,
      child: NotificationListener<SizeChangedLayoutNotification>(
        onNotification: (_) {
          _measurePoster();
          return false;
        },
        child: SizeChangedLayoutNotifier(
          child: Container(
            width: ShareImageWidget.width,
            color: colors.paper,
            child: CustomPaint(
              painter: SharePaperPainter(colors),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  _cover(inset),
                  Padding(
                    padding: inset,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final (i, post) in widget.posts.indexed)
                          KeyedSubtree(
                            key: ValueKey(post.id),
                            child: _post(post, i),
                          ),
                        _source(widget.posts.first),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _rule({double height = 1, Color? color}) => ColoredBox(
    color: color ?? colors.hairline,
    child: SizedBox(height: height),
  );

  Widget _brand({Color? color, bool centered = false}) => Row(
    mainAxisAlignment: centered
        ? MainAxisAlignment.center
        : MainAxisAlignment.start,
    children: [
      const SizedBox.square(
        dimension: 19,
        child: AppSvgAsset('assets/logo.svg'),
      ),
      const SizedBox(width: 7),
      Text(
        'LINUX DO',
        style: TextStyle(
          fontFamily: layout == ShareImageLayout.terminal ? _mono : null,
          fontSize: 12,
          letterSpacing: 1.7,
          fontWeight: FontWeight.w800,
          color: color ?? colors.ink,
        ),
      ),
    ],
  );

  Widget _title({
    double size = 23,
    bool center = false,
    String? font,
    Color? color,
  }) => EmojiText(
    widget.detail.title,
    textAlign: center ? TextAlign.center : TextAlign.start,
    style: TextStyle(
      fontFamily: font,
      fontSize: size,
      height: 1.32,
      fontWeight: FontWeight.w800,
      color: color ?? colors.ink,
    ),
  );

  Widget _caption(String text, {Color? color, double size = 11}) => Text(
    text,
    style: TextStyle(
      fontFamily: _mono,
      fontWeight: FontWeight.w600,
      fontSize: size,
      letterSpacing: .35,
      color: color ?? colors.muted,
    ),
  );

  Widget _cover(EdgeInsets inset) {
    final c = colors;
    final id = widget.detail.id;
    final date = TimeUtils.formatDetailTime(widget.posts.first.createdAt)
        .split(' ')
        .first;
    Widget heading(List<Widget> children, {double bottom = 20}) => Padding(
      padding: inset + EdgeInsets.only(top: 21, bottom: bottom),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
    Widget strip({Color? color, String? tail}) => Row(
      children: [
        _brand(color: color),
        const Spacer(),
        _caption(tail ?? date, color: color ?? c.muted),
      ],
    );
    switch (layout) {
      case ShareImageLayout.mountain:
      case ShareImageLayout.orbit:
        final mountain = layout == ShareImageLayout.mountain;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            RepaintBoundary(
              child: CustomPaint(
                painter: ShareCoverPainter(c),
                child: SizedBox(
                  height: ShareCoverPainter.mastheadHeight,
                  child: Padding(
                    padding: inset,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _brand(color: c.accent),
                        const SizedBox(height: 4),
                        _caption(
                          mountain ? date.replaceAll('-', '.') : '№ $id',
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: inset,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _title(size: 22, font: mountain ? _serif : null),
                  const SizedBox(height: 16),
                  if (mountain) ...[_rule(), const SizedBox(height: 16)],
                ],
              ),
            ),
          ],
        );
      case ShareImageLayout.ticket:
        final ink = c.dark ? c.paper : FluxSwatches.white;
        return ColoredBox(
          color: c.accent,
          child: CustomPaint(
            painter: ShareCoverPainter(c),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 22, 24, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  strip(color: ink, tail: '№ $id'),
                  const SizedBox(height: 18),
                  _title(color: ink, size: 25),
                ],
              ),
            ),
          ),
        );
      case ShareImageLayout.notebook:
        return heading([
          Row(
            children: [
              Transform.rotate(
                angle: -.055,
                child: ColoredBox(
                  color: const Color(0x99f0b250),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    child: _brand(),
                  ),
                ),
              ),
              const Spacer(),
              _caption(date, color: c.accent),
            ],
          ),
          const SizedBox(height: 18),
          _title(font: _serif, color: c.accent),
          const SizedBox(height: 5),
          Align(
            alignment: Alignment.centerLeft,
            child: Transform.rotate(
              angle: -.025,
              child: SizedBox(
                width: 102,
                child: _rule(height: 4, color: const Color(0xfff1b45e)),
              ),
            ),
          ),
        ]);
      case ShareImageLayout.journal:
        return heading([
          _rule(height: 3, color: c.ink),
          const SizedBox(height: 3),
          _rule(color: c.ink),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _caption('№ $id', color: c.accent),
              AppIcon(AppIcons.star, size: 13, color: c.accent),
              _caption(date),
            ],
          ),
          Text(
            'LINUX DO',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: _serif,
              fontSize: 48,
              height: 1.18,
              fontWeight: FontWeight.w900,
              color: c.ink,
            ),
          ),
          _rule(color: c.ink),
          const SizedBox(height: 15),
          _title(font: _serif, center: true, size: 25),
          const SizedBox(height: 16),
          _rule(height: 2, color: c.ink),
        ], bottom: 12);
      case ShareImageLayout.terminal:
        return heading([
          Row(
            children: [
              for (final dot in const [
                Color(0xfffa7067),
                Color(0xffffbf4f),
                Color(0xff6ccf90),
              ])
                Padding(
                  padding: const EdgeInsets.only(right: 5),
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: dot,
                      shape: context.shapes.circle(),
                    ),
                    child: const SizedBox.square(dimension: 10),
                  ),
                ),
              const Spacer(),
              _caption('linux.do  ~/t/$id', color: c.accent),
            ],
          ),
          const SizedBox(height: 13),
          _rule(),
          const SizedBox(height: 18),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _caption('> ', size: 22, color: c.accent),
              Expanded(child: _title(font: _mono, size: 21)),
            ],
          ),
        ]);
      case ShareImageLayout.chat:
        return heading([
          _brand(centered: true, color: c.accent),
          const SizedBox(height: 14),
          _title(center: true, size: 21),
        ], bottom: 24);
      case ShareImageLayout.film:
        return heading([
          strip(color: c.accent),
          const SizedBox(height: 12),
          _title(size: 24, font: _serif),
          const SizedBox(height: 14),
          _rule(color: c.accent),
        ], bottom: 14);
      case ShareImageLayout.timeline:
      case ShareImageLayout.card:
        return heading([strip(), const SizedBox(height: 16), _title(size: 22)]);
    }
  }

  Widget _author(
    Post post, {
    bool showFloor = true,
    bool reverse = false,
    bool avatar = false,
  }) {
    final c = colors;
    final secondary = TextStyle(fontSize: 11, height: 1.45, color: c.muted);
    final name = post.name?.trim();
    final terminal = layout == ShareImageLayout.terminal;
    return Row(
      textDirection: reverse ? TextDirection.rtl : TextDirection.ltr,
      children: [
        if (avatar) ...[_avatar(post), const SizedBox(width: 10)],
        Expanded(
          child: Column(
            crossAxisAlignment: reverse
                ? CrossAxisAlignment.end
                : CrossAxisAlignment.start,
            children: [
              Text.rich(
                TextSpan(
                  text: name?.isNotEmpty == true ? name : post.username,
                  children: [
                    if (name?.isNotEmpty == true && name != post.username)
                      TextSpan(
                        text: '  @${post.username}',
                        style: secondary.copyWith(
                          fontWeight: FontWeight.normal,
                        ),
                      ),
                  ],
                ),
                style: TextStyle(
                  fontSize: 14,
                  height: 1.4,
                  color: terminal ? c.accent : c.ink,
                  fontFamily: terminal ? _mono : null,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                TimeUtils.formatDetailTime(post.createdAt),
                style: secondary,
              ),
            ],
          ),
        ),
        if (post.replyToPostNumber > 0) ...[
          const SizedBox(width: 6),
          AppIcon(AppIcons.reply, size: 14, color: c.muted),
          Text('#${post.replyToPostNumber}', style: secondary),
        ],
        if (showFloor) ...[
          const SizedBox(width: 9),
          _caption('#${post.postNumber}', color: c.accent, size: 13),
        ],
      ],
    );
  }

  Widget _post(Post post, int index) {
    final body = _content.putIfAbsent(post, () => buildSharePostContent(post));
    final last = index == widget.posts.length - 1;
    final c = colors;
    final floor = post.postNumber.toString().padLeft(2, '0');
    Widget stack(List<Widget> contents) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: contents,
    );
    Widget panel(
      Widget child, {
      double radius = 15,
      Color? color,
      BorderSide? border,
    }) => Container(
      padding: const EdgeInsets.all(14),
      decoration: ShapeDecoration(
        color: color ?? c.panel,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(radius),
          side: border ?? BorderSide.none,
        ),
      ),
      child: child,
    );
    Widget divided(Widget header) => stack([
      header,
      const SizedBox(height: 12),
      body,
      if (!last) ...[
        const SizedBox(height: 18),
        _rule(),
        const SizedBox(height: 18),
      ],
    ]);
    switch (layout) {
      case ShareImageLayout.mountain:
        return divided(_author(post, avatar: true));
      case ShareImageLayout.orbit:
      case ShareImageLayout.card:
        final space = layout == ShareImageLayout.orbit;
        return Padding(
          padding: EdgeInsets.only(bottom: last ? 0 : 12),
          child: panel(
            stack([
              _author(post, avatar: true),
              const SizedBox(height: 12),
              body,
            ]),
            radius: space ? 22 : 14,
            border: space
                ? BorderSide(color: c.accent.withValues(alpha: .32))
                : null,
          ),
        );
      case ShareImageLayout.timeline:
        return Stack(
          children: [
            if (!last)
              Positioned(
                left: 16,
                top: 40,
                bottom: 6,
                child: ColoredBox(
                  color: c.mix(c.paper, c.accent, .38),
                  child: const SizedBox(width: 2),
                ),
              ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _avatar(post),
                const SizedBox(width: 12),
                Expanded(
                  child: stack([
                    _author(post),
                    const SizedBox(height: 8),
                    body,
                    if (!last) const SizedBox(height: 24),
                  ]),
                ),
              ],
            ),
          ],
        );
      case ShareImageLayout.chat:
        final first = widget.posts.first;
        final right = (post.userId ?? 0) > 0 && (first.userId ?? 0) > 0
            ? post.userId != first.userId
            : post.username != first.username;
        return Padding(
          padding: EdgeInsets.only(bottom: last ? 0 : 18),
          child: Row(
            textDirection: right ? TextDirection.rtl : TextDirection.ltr,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _avatar(post),
              const SizedBox(width: 9),
              Expanded(
                child: stack([
                  _author(post, reverse: right),
                  const SizedBox(height: 7),
                  Container(
                    decoration: ShapeDecoration(
                      color: right
                          ? c.mix(c.paper, c.accent, c.dark ? .28 : .17)
                          : c.panel,
                      shape: RoundedSuperellipseBorder(
                        borderRadius: context.shapes
                            .borderRadius(18)
                            .copyWith(
                              topLeft: right
                                  ? context.shapes.radius(18)
                                  : Radius.zero,
                              topRight: right
                                  ? Radius.zero
                                  : context.shapes.radius(18),
                            ),
                      ),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 13,
                      vertical: 10,
                    ),
                    child: body,
                  ),
                ]),
              ),
            ],
          ),
        );
      case ShareImageLayout.ticket:
        return stack([
          if (index != 0) _perforation(),
          Padding(
            padding: EdgeInsets.fromLTRB(22, index == 0 ? 18 : 10, 22, 10),
            child: stack([
              Row(
                children: [
                  _caption('#$floor', size: 23, color: c.accent),
                  const SizedBox(width: 12),
                  SizedBox(
                    height: 33,
                    child: FluxDivider.vertical(width: 1, color: c.hairline),
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: _author(post, showFloor: false)),
                ],
              ),
              const SizedBox(height: 13),
              body,
            ]),
          ),
          if (last) _perforation(),
        ]);
      case ShareImageLayout.notebook:
        return stack([
          Row(
            children: [
              Transform.rotate(
                angle: -.08,
                child: DecoratedBox(
                  decoration: BoxDecoration(color: c.accent),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    child: _caption('#$floor', color: c.paper, size: 14),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(child: _author(post, showFloor: false)),
            ],
          ),
          const SizedBox(height: 11),
          body,
          if (!last) const SizedBox(height: 25),
        ]);
      case ShareImageLayout.terminal:
        return Padding(
          padding: EdgeInsets.only(bottom: last ? 0 : 19),
          child: stack([
            Row(
              children: [
                _caption('~/', color: c.accent, size: 18),
                const SizedBox(width: 8),
                Expanded(child: _author(post)),
              ],
            ),
            const SizedBox(height: 9),
            Container(
              decoration: BoxDecoration(
                border: Border(left: BorderSide(color: c.accent, width: 2)),
              ),
              padding: const EdgeInsets.only(left: 13),
              child: body,
            ),
          ]),
        );
      case ShareImageLayout.film:
        return Padding(
          padding: EdgeInsets.only(bottom: last ? 0 : 17),
          child: stack([
            Row(
              children: [
                AppIcon(AppIcons.play, size: 15, color: c.accent),
                const SizedBox(width: 4),
                _caption(
                  '${(index + 1).toString().padLeft(2, '0')} / ${widget.posts.length.toString().padLeft(2, '0')}',
                  color: c.accent,
                ),
                const Spacer(),
                _caption('#${post.postNumber}', color: c.accent),
              ],
            ),
            const SizedBox(height: 6),
            panel(
              stack([
                body,
                const SizedBox(height: 14),
                _rule(),
                const SizedBox(height: 10),
                _author(post, avatar: true, showFloor: false),
              ]),
              radius: 3,
            ),
          ]),
        );
      case ShareImageLayout.journal:
        return divided(
          Row(
            children: [
              Text(
                floor,
                style: TextStyle(
                  fontFamily: _serif,
                  fontSize: 31,
                  fontWeight: FontWeight.w900,
                  color: c.accent,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(child: _author(post, showFloor: false)),
            ],
          ),
        );
    }
  }

  Widget _perforation() => CustomPaint(
    painter: ShareTicketDividerPainter(colors.accent),
    child: const SizedBox(height: 18),
  );

  Widget _source(Post first) {
    final c = colors;
    final url =
        '${AppConstants.baseUrl}/t/${widget.detail.id}/${first.postNumber}';
    final ticket = layout == ShareImageLayout.ticket;
    final terminal = layout == ShareImageLayout.terminal;
    return Padding(
      padding: EdgeInsets.only(
        top: ticket ? 0 : 18,
        bottom: 16,
        left: ticket ? 22 : 0,
        right: ticket ? 22 : 0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!ticket)
            _rule(height: layout == ShareImageLayout.journal ? 2 : 1),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (terminal)
                      _caption('> cd ~/t/${widget.detail.id}', color: c.accent)
                    else if (ticket)
                      _caption(
                        '№ ${widget.detail.id}   /   ${widget.posts.length.toString().padLeft(2, '0')}',
                        color: c.accent,
                        size: 15,
                      )
                    else
                      _brand(color: c.muted),
                    const SizedBox(height: 6),
                    Text(
                      url,
                      style: TextStyle(
                        fontSize: 12,
                        color: c.muted,
                        fontFamily: terminal ? _mono : null,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              ValueListenableBuilder<double>(
                valueListenable: _qrSize,
                builder: (_, size, _) => QrImageView(
                  data: url,
                  size: size,
                  padding: EdgeInsets.all(size / 8),
                  backgroundColor: FluxSwatches.white,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
