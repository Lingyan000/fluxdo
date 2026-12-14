import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/widgets.dart';
import 'package:fluxdo_render/fluxdo_render.dart';

import '../../models/topic.dart';
import '../../services/auth_session.dart';

/// 只为同时挂载的长帖分段共享状态。每个列表各自持有，最后一段销毁即移除。
final class PostInteractionSegments {
  final _mounted = <_PostKey, _PostSession>{};
}

/// 跟随单帖实例。短帖独立持有，长帖的帖头、正文分段和帖脚传同一个 [segments]。
/// 接入约定见 docs/post-interaction-state.md。
class PostInteractionScope extends StatefulWidget {
  const PostInteractionScope({
    super.key,
    required this.post,
    this.segments,
    required this.child,
  });

  final Post post;
  final PostInteractionSegments? segments;
  final Widget child;

  static RenderInteractionState? forPost(BuildContext context, Post post) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<_PostInteractions>();
    if (scope == null || scope.session.key.id != post.id) return null;
    return scope.session.document;
  }

  /// 同一帖内复用正在加载的请求，已加载时首帧直接给出原文，
  /// 避免滚回时先显示摘录再撑开。失败不缓存，保留原来的重试入口。
  static Future<Post> loadQuote(
    BuildContext context,
    int topicId,
    int number,
    Future<Post> Function() load,
  ) {
    final session = context
        .getInheritedWidgetOfExactType<_PostInteractions>()
        ?.session;
    if (session == null) return Future.sync(load);
    final cache = session.quotes ??= {};
    final key = (topicId, number);
    return cache.putIfAbsent(
      key,
      () => Future.sync(load).then(
        (post) {
          // 整帖已经销毁时，不让迟到的请求写回。
          if (cache.containsKey(key)) cache[key] = SynchronousFuture(post);
          return post;
        },
        onError: (Object error, StackTrace stack) {
          cache.remove(key);
          Error.throwWithStackTrace(error, stack);
        },
      ),
    );
  }

  @override
  State<PostInteractionScope> createState() => _PostInteractionScopeState();
}

typedef _PostKey = ({int id, int version, String cooked, int generation});

class _PostSession {
  _PostSession(this.key);

  final _PostKey key;
  final document = RenderInteractionState();
  Map<(int, int), Future<Post>>? quotes;
  int mounts = 0;
}

class _PostInteractionScopeState extends State<PostInteractionScope> {
  late _PostSession _session;

  // 仅在挂载期间引用正文。点赞、计数等更新不影响已有交互。
  _PostKey get _key => (
    id: widget.post.id,
    version: widget.post.version,
    cooked: widget.post.cooked,
    generation: AuthSession().generation,
  );

  void _attach() {
    final key = _key;
    final segments = widget.segments;
    _session = segments == null
        ? _PostSession(key)
        : segments._mounted.putIfAbsent(key, () => _PostSession(key));
    _session.mounts++;
  }

  void _detach(PostInteractionSegments? segments) {
    if (--_session.mounts != 0) return;
    segments?._mounted.remove(_session.key);
    _session.quotes?.clear();
  }

  @override
  void initState() {
    super.initState();
    _attach();
    AuthSession().generationChanges.addListener(_reset);
  }

  @override
  void didUpdateWidget(PostInteractionScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.segments != widget.segments || _session.key != _key) {
      _detach(oldWidget.segments);
      _attach();
    }
  }

  void _reset() => setState(() {
    _detach(widget.segments);
    _attach();
  });

  @override
  void dispose() {
    AuthSession().generationChanges.removeListener(_reset);
    // 同帧跨段跳转时，新分段先挂载，旧分段在帧末才 dispose。
    _detach(widget.segments);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _PostInteractions(session: _session, child: widget.child);
}

class _PostInteractions extends InheritedWidget {
  const _PostInteractions({required this.session, required super.child});

  final _PostSession session;

  @override
  bool updateShouldNotify(_PostInteractions oldWidget) =>
      session != oldWidget.session;
}
