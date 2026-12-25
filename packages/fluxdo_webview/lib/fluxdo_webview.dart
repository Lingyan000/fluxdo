/// 系统浏览器的前台视图、后台会话和配置。每个引擎共享一份环境通道。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'src/key_mappings.dart';

part 'src/config.dart';
part 'src/controller.dart';
part 'src/bridge.dart';
part 'src/bridge_script.dart';
part 'src/session.dart';
part 'src/storage.dart';
part 'src/view.dart';
part 'src/desktop.dart';

const _engine = MethodChannel('fluxdo/webview');
int _nextId = 0;

typedef _Map = Map<Object?, Object?>;

Uri? _url(Object? value) =>
    value is String && value.isNotEmpty ? Uri.tryParse(value) : null;

Map<String, String> _headers(Object? value) => value is Map
    ? {
        for (final entry in value.entries)
          entry.key.toString(): entry.value.toString(),
      }
    : const {};
