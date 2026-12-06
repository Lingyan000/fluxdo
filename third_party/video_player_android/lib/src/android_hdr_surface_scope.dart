// Copyright 2013 The Flutter Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/widgets.dart';

/// 标记子树允许在 Android 上将 HDR 视频自动升级为原生 `SurfaceView`
/// （例如独立全屏播放页），以触发 SurfaceFlinger 硬件真 HDR 峰值提亮。
///
/// 非 HDR 视频、以及未包裹在该作用域内的播放器（如帖内列表流）始终保持
/// [Texture] 纹理渲染，避免平台视图在模糊遮罩或滚动列表中穿帮。
class AndroidHdrSurfaceScope extends StatefulWidget {
  /// 创建一个 Android 全屏 HDR 表面作用域。
  const AndroidHdrSurfaceScope({
    super.key,
    this.enabled = true,
    required this.child,
  });

  /// 是否允许子树内的 HDR 视频升级为原生 `SurfaceView`。
  final bool enabled;

  /// 子树。
  final Widget child;

  static int _activeScopeCount = 0;

  /// 当前 Widget 树中是否存在任意启用中的作用域。
  static bool get hasActiveScope => _activeScopeCount > 0;

  /// 查询当前上下文是否允许 HDR 视频升级为原生 `SurfaceView`。
  static bool isEnabled(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<_AndroidHdrSurfaceScopeData>()
            ?.enabled ??
        false;
  }

  @override
  State<AndroidHdrSurfaceScope> createState() => _AndroidHdrSurfaceScopeState();
}

class _AndroidHdrSurfaceScopeState extends State<AndroidHdrSurfaceScope> {
  bool _counted = false;

  @override
  void initState() {
    super.initState();
    _syncActiveCount(widget.enabled);
  }

  @override
  void didUpdateWidget(covariant AndroidHdrSurfaceScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncActiveCount(widget.enabled);
  }

  @override
  void dispose() {
    _syncActiveCount(false);
    super.dispose();
  }

  void _syncActiveCount(bool shouldCount) {
    if (shouldCount == _counted) {
      return;
    }
    _counted = shouldCount;
    if (shouldCount) {
      AndroidHdrSurfaceScope._activeScopeCount++;
    } else if (AndroidHdrSurfaceScope._activeScopeCount > 0) {
      AndroidHdrSurfaceScope._activeScopeCount--;
    }
  }

  @override
  Widget build(BuildContext context) {
    return _AndroidHdrSurfaceScopeData(
      enabled: widget.enabled,
      child: widget.child,
    );
  }
}

class _AndroidHdrSurfaceScopeData extends InheritedWidget {
  const _AndroidHdrSurfaceScopeData({
    required this.enabled,
    required super.child,
  });

  final bool enabled;

  @override
  bool updateShouldNotify(covariant _AndroidHdrSurfaceScopeData oldWidget) {
    return enabled != oldWidget.enabled;
  }
}
