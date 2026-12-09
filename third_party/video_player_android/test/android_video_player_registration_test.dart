// Copyright 2013 The Flutter Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/foundation.dart' show BindingBase;
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_android/video_player_android.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

void main() {
  test('registerWith succeeds before WidgetsFlutterBinding is initialized', () {
    // 复现 DartPluginRegistrant 在 WidgetsFlutterBinding.ensureInitialized()
    // 之前调用 registerWith() 的冷启动/后台引擎场景。
    expect(BindingBase.debugBindingType(), isNull);

    AndroidVideoPlayer.registerWith();

    expect(VideoPlayerPlatform.instance, isA<AndroidVideoPlayer>());
  });
}
