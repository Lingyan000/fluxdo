import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:video_player/video_player.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../../constants.dart';
import '../../../services/media/playback_position_store.dart';
import '../../../utils/url_helper.dart';

/// 视频控制器的唯一 owner。inline 播放器与全屏页都只是「租户」:
/// retain()/release() 引用计数,归零才 dispose。
///
/// 这是旧 chewie 方案 `_fullscreenCache` + GlobalKey 收养机制的替代:
/// 旧方案的复杂度根因是 chewie 全屏路由跨路由引用 embedded ChewieState,
/// 宿主被 cacheExtent 回收就 use-after-dispose。Session 模型下
/// `VideoPlayer(controller)` 只是 textureId 的展示层,inline 与全屏两处
/// 各自 build 自己的展示与控制层,谁死都不连坐 —— 只要控制器活在
/// Session 里。全屏期间宿主被回收:inline release 后 refCount 仍 ≥1
/// (全屏页持有),控制器安然无恙;宿主滚回来重建时 obtain() 命中现存
/// session 直接复用(顺带获得重进秒开)。
class VideoPlayerSession {
  VideoPlayerSession._(
    this._onRelease, {
    required this.url,
    required this.controller,
  });

  /// 已解析好的真实播放 URL(session 身份键)。
  final String url;

  final VideoPlayerController controller;
  final Future<void> Function()? _onRelease;

  int _refCount = 0;
  bool _disposed = false;
  Future<void>? _initializing;

  /// 全屏路由在场标志。用 ValueNotifier 而非裸 bool:inline 靠它在全屏
  /// 进/出时各重建一次(Texture ↔ 占位切换)—— 不能指望 controller tick
  /// 驱动,暂停状态下没有 tick,裸 bool 会让退出全屏后 inline 卡在占位。
  /// inline 据此:
  /// - 不画 Texture(避免双附着歧义,单附着最稳);
  /// - RouteAware.didPushNext 豁免(全屏是自己人,不是「上层弹窗」)。
  final ValueNotifier<bool> fullscreenNotifier = ValueNotifier(false);

  bool get isFullscreen => fullscreenNotifier.value;
  set isFullscreen(bool value) => fullscreenNotifier.value = value;

  /// 长按 2x 快进前的原倍速,松手恢复用。
  double speedBeforeLongPress = 1.0;

  /// 静音前的原音量,取消静音恢复用。
  double volumeBeforeMute = 1.0;

  /// 初始化完成后从 [PlaybackPositionStore] 恢复到的续播位置;
  /// 控制层用它在用户首次点播放时提示「已从 xx:xx 继续播放」,
  /// 提示过后置 null。
  Duration? resumedPosition;

  Timer? _positionSaveTimer;
  bool _wakelockOn = false;

  /// 初始化完成(拿到 duration/尺寸)后为 true。
  bool get isInitialized => controller.value.isInitialized;

  /// 共享单飞初始化：同 URL 的多个并发租户共用同一 `controller.initialize()`，
  /// 避免重复调用平台层 `createWithOptions` 导致孤儿播放器句柄泄漏。
  Future<void> ensureInitialized() {
    if (_disposed) {
      return Future<void>.error(
        StateError('VideoPlayerSession($url) is already disposed'),
      );
    }
    if (isInitialized) return Future<void>.value();
    final inFlight = _initializing;
    if (inFlight != null) return inFlight;

    late final Future<void> task;
    task = controller.initialize().then<void>(
      (_) {
        if (identical(_initializing, task)) {
          _initializing = null;
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (identical(_initializing, task)) {
          _initializing = null;
        }
        Error.throwWithStackTrace(error, stackTrace);
      },
    );
    // 防止全部等待租户超时或提前解绑时，失败的共享 Future 成为未处理 Zone 异常。
    task.ignore();
    _initializing = task;
    return task;
  }

  /// 获取一份一次性幂等租约句柄（等价于配对的一次 retain/release）。
  VideoSessionLease acquireLease() {
    retain();
    return VideoSessionLease._(this);
  }

  void _start() {
    controller.addListener(_onControllerTick);
  }

  /// 播放状态驱动的横切逻辑:wakelock 开关 + 播放中位置节流保存。
  void _onControllerTick() {
    final value = controller.value;
    final playing = value.isPlaying;
    if (playing != _wakelockOn) {
      _wakelockOn = playing;
      unawaited(WakelockPlus.toggle(enable: playing).catchError((Object _) {}));
    }
    if (playing) {
      _positionSaveTimer ??= Timer.periodic(
        const Duration(seconds: 10),
        (_) => _savePosition(),
      );
    } else if (_positionSaveTimer != null) {
      _positionSaveTimer!.cancel();
      _positionSaveTimer = null;
      // 暂停/播完是一次确定的记忆点
      _savePosition();
    }
  }

  void _savePosition() {
    final value = controller.value;
    if (!value.isInitialized || value.duration == Duration.zero) return;
    unawaited(
      PlaybackPositionStore.instance.save(url, value.position, value.duration),
    );
  }

  void retain() {
    assert(!_disposed, 'VideoPlayerSession($url) used after dispose');
    _refCount++;
  }

  void release() {
    assert(_refCount > 0);
    if (_refCount <= 0) return;
    if (--_refCount > 0) return;
    _disposeNow();
  }

  void _disposeNow() {
    if (_disposed) return;
    _disposed = true;
    _initializing = null;
    _positionSaveTimer?.cancel();
    _positionSaveTimer = null;
    _savePosition();
    // flush 内部有 dirty 短路:没有未落盘变更时是纯空操作,不会让
    // 快速滚动中批量销毁的暂停视频各写一次磁盘
    unawaited(PlaybackPositionStore.instance.flush());
    if (_wakelockOn) {
      _wakelockOn = false;
      unawaited(WakelockPlus.disable().catchError((Object _) {}));
    }
    controller.removeListener(_onControllerTick);
    fullscreenNotifier.dispose();
    unawaited(controller.dispose());
    if (_onRelease != null) {
      unawaited(_onRelease());
    }
    if (identical(VideoSessionRegistry._sessions[url], this)) {
      VideoSessionRegistry._sessions.remove(url);
    }
  }
}

/// 单次租用 [VideoPlayerSession] 的幂等租约句柄。
///
/// 每次绑定持有一份独立租约，释放时仅归还自己那一份引用计数，
/// 避免旧初始化代际在共享同一 [VideoPlayerSession] 时误解绑新代际的租约。
class VideoSessionLease {
  VideoSessionLease._(this.session);

  final VideoPlayerSession session;
  bool _released = false;

  bool get isReleased => _released;

  /// 幂等释放本租约对应的一次 retain()。
  void release() {
    if (_released) return;
    _released = true;
    session.release();
  }
}

/// url → session 全局表。同一视频在列表内滚出滚回、inline 与全屏并存
/// 时共享同一控制器。
class VideoSessionRegistry {
  VideoSessionRegistry._();

  /// 复用表 LRU 上限：超限时移出最久未使用的条目，避免长会话无限增长。
  @visibleForTesting
  static const int maxSessions = 32;

  /// 宽高比记忆 LRU 上限。
  @visibleForTesting
  static const int maxKnownAspectRatios = 512;

  static final LinkedHashMap<String, VideoPlayerSession> _sessions =
      LinkedHashMap<String, VideoPlayerSession>();

  /// 视频真实宽高比记忆(url → 实测比例)。HTML 无尺寸的视频占位只能猜
  /// 16:9,初始化完成才知道真实比例;帖子滚出 cacheExtent 被销毁、滚
  /// 回来重建时若没有这份记忆,每次路过都会"占位比 → 真实比"跳一次,
  /// 布局高度突变把滚动拉断(视口上方的视频尤甚)。有记忆后重建直接
  /// 以真实比例占位,初始化完成零布局变化。
  static final Map<String, double> knownAspectRatios =
      _LruMap<String, double>(maxKnownAspectRatios);

  @visibleForTesting
  static int get debugSessionCount => _sessions.length;

  @visibleForTesting
  static bool debugContainsSession(String url) => _sessions.containsKey(url);

  /// 取得(或创建)[url] 的 session。调用方必须配对 retain()/release()。
  ///
  /// [playableUri] 允许在保持 [url] 作为业务身份键（续播记忆/宽高比/复用）的
  /// 同时，让底层控制器消费本地缓存文件或本机回环 Range 代理；[onRelease]
  /// 会在引用计数归零时释放附带资源（若命中现存 session 则立即释放传入回调）。
  static VideoPlayerSession obtain(
    String url, {
    Uri? playableUri,
    String? mimeType,
    Future<void> Function()? onRelease,
  }) {
    final existing = _sessions.remove(url);
    if (existing != null && !existing._disposed) {
      _sessions[url] = existing;
      if (onRelease != null) unawaited(onRelease());
      return existing;
    }
    final targetUri = playableUri ?? Uri.parse(url);
    final viewType = videoViewTypeForPlatform(defaultTargetPlatform);
    final controller = targetUri.isScheme('file')
        ? VideoPlayerController.file(
            File.fromUri(targetUri),
            viewType: viewType,
          )
        : VideoPlayerController.networkUrl(
            targetUri,
            httpHeaders: _videoHeaders(targetUri),
            formatHint: videoFormatHintFromMime(mimeType),
            viewType: viewType,
          );
    final session = VideoPlayerSession._(
      onRelease,
      url: url,
      controller: controller,
    );
    session._start();
    _sessions[url] = session;
    while (_sessions.length > maxSessions) {
      final oldestKey = _sessions.keys.first;
      final oldest = _sessions.remove(oldestKey);
      // 正在被租户持有的 session 等租户 release 归零时再释放，
      // 无人 retain 的孤儿 session 在移出复用表时立即释放底层资源。
      if (oldest != null && oldest._refCount == 0 && !oldest._disposed) {
        oldest._disposeNow();
      }
    }
    return session;
  }

  // 部分外站在缺少来源时会返回 HTML 预览页。仅向外部 HTTPS 视频
  // 发送论坛根地址，不携带话题路径或查询参数，也不传给回环代理。
  static Map<String, String> _videoHeaders(Uri uri) {
    if (!uri.isScheme('https') ||
        uri.host.isEmpty ||
        UrlHelper.isTrustedImageHost(uri)) {
      return const {};
    }
    return const {'Referer': '${AppConstants.baseUrl}/'};
  }

  /// 将初始化失败的 session 移出复用表，避免后续重建拿到损坏的控制器。
  /// 控制器与附带资源仍等已有租户全部 release 后再释放。
  static void evict(VideoPlayerSession session) {
    if (identical(_sessions[session.url], session)) {
      _sessions.remove(session.url);
    }
  }
}

class _LruMap<K, V> extends MapBase<K, V> {
  _LruMap(this.maxEntries);

  final int maxEntries;
  final LinkedHashMap<K, V> _entries = LinkedHashMap<K, V>();

  @override
  V? operator [](Object? key) {
    if (key is! K || !_entries.containsKey(key)) return null;
    final value = _entries.remove(key) as V;
    _entries[key] = value;
    return value;
  }

  @override
  void operator []=(K key, V value) {
    _entries.remove(key);
    _entries[key] = value;
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }

  @override
  V putIfAbsent(K key, V Function() ifAbsent) {
    if (_entries.containsKey(key)) {
      final value = _entries.remove(key) as V;
      _entries[key] = value;
      return value;
    }
    final value = ifAbsent();
    this[key] = value;
    return value;
  }

  @override
  void clear() => _entries.clear();

  @override
  bool containsKey(Object? key) => _entries.containsKey(key);

  @override
  Iterable<MapEntry<K, V>> get entries => _entries.entries;

  @override
  void forEach(void Function(K key, V value) action) =>
      _entries.forEach(action);

  @override
  bool get isEmpty => _entries.isEmpty;

  @override
  bool get isNotEmpty => _entries.isNotEmpty;

  @override
  Iterable<K> get keys => _entries.keys;

  @override
  int get length => _entries.length;

  @override
  V? remove(Object? key) => _entries.remove(key);

  @override
  Iterable<V> get values => _entries.values;
}

/// 把 HTML 声明的 MIME 转为 video_player 可用的格式提示。
///
/// `video/mp4` / `video/webm` 等普通容器映射为 [VideoFormat.other]，
/// 这会在 Android 上强制走 progressive 媒体路径,不再信任 `.xz`
/// 之类伪装后缀。media_kit 后端(Windows/Linux)忽略该提示,
/// mpv/ffmpeg 按内容 probe,天然无视扩展名。
@visibleForTesting
VideoFormat? videoFormatHintFromMime(String? mimeType) {
  final mime = mimeType?.split(';').first.trim().toLowerCase();
  if (mime == null || mime.isEmpty) return null;
  if (mime == 'application/dash+xml') return VideoFormat.dash;
  if (mime == 'application/vnd.apple.mpegurl' ||
      mime == 'application/x-mpegurl' ||
      mime == 'audio/mpegurl' ||
      mime == 'audio/x-mpegurl') {
    return VideoFormat.hls;
  }
  if (mime == 'application/vnd.ms-sstr+xml') return VideoFormat.ss;
  if (mime.startsWith('video/') || mime.startsWith('audio/')) {
    return VideoFormat.other;
  }
  return null;
}

/// 全平台统一使用纹理渲染（TextureLayer），保证视频与背景模糊/弹框/圆角原生合成。
/// Android API 29+ ImageReader 的 crop/rotation 缺口由 third_party/video_player_android
/// 的 GLES 表面过桥补齐（设计依据：docs/android-video-crop.md）。
VideoViewType videoViewTypeForPlatform(TargetPlatform platform) =>
    VideoViewType.textureView;
