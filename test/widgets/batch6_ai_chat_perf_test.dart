import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ai_model_manager/ai_model_manager.dart';
import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/ai_chat_input.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/ai_chat_message_item.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/ai_chat_page.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_icon_finder.dart';

/// 合法的 1x1 透明 PNG Base64。
const String _valid1x1PngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

const String _validRed1x1PngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==';

const String _validBlue1x1PngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPj/HwADBwIAMCbHYQAAAABJRU5ErkJggg==';

int _crc32(List<int> data) {
  var crc = 0xFFFFFFFF;
  for (final byte in data) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : crc >>> 1;
    }
  }
  return crc ^ 0xFFFFFFFF;
}

void _writeUint32Be(BytesBuilder out, int value) {
  out.add([
    (value >> 24) & 0xFF,
    (value >> 16) & 0xFF,
    (value >> 8) & 0xFF,
    value & 0xFF,
  ]);
}

void _writePngChunk(BytesBuilder out, String type, List<int> data) {
  final typeBytes = ascii.encode(type);
  _writeUint32Be(out, data.length);
  out.add(typeBytes);
  out.add(data);
  final crcInput = BytesBuilder(copy: false)
    ..add(typeBytes)
    ..add(data);
  _writeUint32Be(out, _crc32(crcInput.toBytes()));
}

/// 生成合法 RGB PNG 字节，供真实 `ui.ImageDescriptor.encoded` 解码与清晰度测试使用。
Uint8List _encodeRgbPng({
  required int width,
  required int height,
  required List<int> Function(int x, int y) pixelRgb,
  bool uncompressed = false,
  String? trailingTextChunk,
}) {
  final raw = Uint8List(height * (1 + width * 3));
  var offset = 0;
  for (var y = 0; y < height; y++) {
    raw[offset++] = 0; // filter: None
    for (var x = 0; x < width; x++) {
      final rgb = pixelRgb(x, y);
      raw[offset++] = rgb[0];
      raw[offset++] = rgb[1];
      raw[offset++] = rgb[2];
    }
  }
  final compressed = uncompressed
      ? ZLibCodec(level: 0).encode(raw)
      : ZLibCodec().encode(raw);

  final ihdr = BytesBuilder(copy: false);
  _writeUint32Be(ihdr, width);
  _writeUint32Be(ihdr, height);
  ihdr.add([8, 2, 0, 0, 0]); // 8-bit RGB

  final png = BytesBuilder(copy: false);
  png.add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  _writePngChunk(png, 'IHDR', ihdr.toBytes());
  _writePngChunk(png, 'IDAT', compressed);
  if (trailingTextChunk != null) {
    _writePngChunk(png, 'tEXt', ascii.encode(trailingTextChunk));
  }
  _writePngChunk(png, 'IEND', const []);
  return png.toBytes();
}

/// 生成两张等长且前 32 字符、中点 ±16 字符、尾 32 字符完全相同的标准 PNG（仅未采样中间行不同），
/// 用于证明采样指纹碰撞时缓存绝不串图。
({String b64A, Uint8List bytesA, String b64B, Uint8List bytesB})
_buildCollidingFingerprintPair() {
  const sameTrailingText =
      'Comment\x00AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
  Uint8List makePng(List<int> row15Rgb) {
    return _encodeRgbPng(
      width: 64,
      height: 64,
      uncompressed: true,
      trailingTextChunk: sameTrailingText,
      pixelRgb: (_, y) => y == 15 ? row15Rgb : const [120, 120, 120],
    );
  }

  final bytesA = makePng(const [255, 0, 0]);
  final bytesB = makePng(const [0, 0, 255]);
  return (
    b64A: base64Encode(bytesA),
    bytesA: bytesA,
    b64B: base64Encode(bytesB),
    bytesB: bytesB,
  );
}

Future<ui.Image> _resolveProviderToImage(ImageProvider provider) async {
  final completer = Completer<ui.Image>();
  final stream = provider.resolve(ImageConfiguration.empty);
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (ImageInfo info, _) {
      stream.removeListener(listener);
      if (!completer.isCompleted) {
        completer.complete(info.image.clone());
      }
      info.dispose();
    },
    onError: (Object error, StackTrace? st) {
      stream.removeListener(listener);
      if (!completer.isCompleted) {
        completer.completeError(error, st);
      }
    },
  );
  stream.addListener(listener);
  return completer.future;
}

class _CountingAiChatMessageItem extends AiChatMessageItem {
  final VoidCallback onBuild;

  const _CountingAiChatMessageItem({
    required super.message,
    required this.onBuild,
  });

  @override
  Widget build(BuildContext context) {
    onBuild();
    return super.build(context);
  }
}

class _StubHttpClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    throw UnimplementedError();
  }
}

class _FakePageAiChatService extends AiChatService {
  _FakePageAiChatService(this._streamFactory);

  final Stream<AiChatChunk> Function(String model, int callIndex)
  _streamFactory;
  int _calls = 0;

  @override
  Stream<AiChatChunk> sendChatStream({
    required AiProvider provider,
    required String model,
    required String apiKey,
    required List<AiChatMessage> messages,
    String? systemPrompt,
    ThinkingConfig thinkingConfig = const ThinkingConfig(),
    String? imagePromptContext,
    String? imageAspect,
    http.Client? requestClient,
    ChatStreamStats? stats,
  }) {
    _calls++;
    return _streamFactory(model, _calls);
  }
}

Widget _wrapTestApp(Widget child, {MediaQueryData? mediaQuery}) {
  return TranslationProvider(
    child: AppWindow(
      navigatorKey: navigatorKey,
      home: FluxScaffold(
        body: mediaQuery != null
            ? MediaQuery(data: mediaQuery, child: child)
            : child,
      ),
    ),
  );
}

void main() {
  setUpAll(() {
    LocaleSettings.setLocaleSync(AppLocale.zh);
  });

  setUp(() {
    AiBase64ImageCache.instance.debugReset();
    AiChatMessageItem.debugOnBuild = null;
    AiChatPage.debugOnExportMessages = null;
  });

  tearDown(() {
    AiBase64ImageCache.instance.debugReset();
    AiChatMessageItem.debugOnBuild = null;
    AiChatPage.debugOnExportMessages = null;
  });

  group('Blocker #3: Base64 冷缓存异步解码、single-flight、超限单图组件缓存与防碰撞', () {
    testWidgets('(a)+(b) 历史附件冷启动首帧 0 同步解码，多预览并发仅解码 1 次且 rebuild 复用稳定 MemoryImage',
        (tester) async {
      final decodeGate = Completer<Uint8List>();
      AiBase64ImageCache.instance.debugAsyncDecoder = (_) => decodeGate.future;

      final tick = ValueNotifier<int>(0);
      addTearDown(tick.dispose);

      const sharedAttachment = AiChatAttachment(
        mimeType: 'image/png',
        base64Data: _valid1x1PngBase64,
      );
      final assistantMsg = AiChatMessage(
        id: 'assistant-img',
        role: ChatRole.assistant,
        content: '',
        createdAt: DateTime(2026, 1, 1),
        status: MessageStatus.completed,
        attachments: const [sharedAttachment],
      );
      final userMsg = AiChatMessage(
        id: 'user-img',
        role: ChatRole.user,
        content: '看看这张图',
        createdAt: DateTime(2026, 1, 1),
        status: MessageStatus.completed,
        attachments: const [sharedAttachment],
      );

      await tester.pumpWidget(
        _wrapTestApp(
          ValueListenableBuilder<int>(
            valueListenable: tick,
            builder: (context, value, _) {
              return SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('rebuild-$value'),
                    AiChatMessageItem(message: userMsg),
                    AiChatMessageItem(message: assistantMsg),
                    AiChatInput(
                      isGenerating: false,
                      onSend: (_, _) {},
                      onStop: () {},
                      debugInitialAttachments: const [sharedAttachment],
                    ),
                  ],
                ),
              );
            },
          ),
          mediaQuery: const MediaQueryData(
            size: Size(400, 800),
            devicePixelRatio: 2.0,
          ),
        ),
      );

      // (a) 首次 pumpWidget 绝不在 build() 中执行同步 base64Decode
      expect(AiBase64ImageCache.instance.debugSyncDecodeCount, 0);
      // (b) 3 处预览并发加载同一 base64Data，single-flight 合并为 1 次后台解码任务
      expect(AiBase64ImageCache.instance.debugAsyncDecodeCount, 1);
      expect(AiBase64ImageCache.instance.debugInFlightCount, 1);
      expect(find.byType(Image), findsNothing);

      // 放行异步解码后全部 3 处预览显示并共享同一个 MemoryImage
      decodeGate.complete(base64Decode(_valid1x1PngBase64));
      await tester.pump();
      await tester.pump();

      expect(AiBase64ImageCache.instance.debugSyncDecodeCount, 0);
      expect(AiBase64ImageCache.instance.debugAsyncDecodeCount, 1);
      expect(AiBase64ImageCache.instance.debugEntryCount, 1);

      final initialImages = tester.widgetList<Image>(find.byType(Image)).toList();
      expect(initialImages, hasLength(3));
      final firstMemory =
          (initialImages.first.image as AiAdaptiveResizeImage).imageProvider
              as MemoryImage;
      for (final img in initialImages) {
        final provider = img.image as AiAdaptiveResizeImage;
        expect(provider.imageProvider, same(firstMemory));
      }

      // 连续重建 5 次，0 次重复解码，MemoryImage 引用完全稳定
      for (var i = 1; i <= 5; i++) {
        tick.value = i;
        await tester.pump();
      }
      expect(AiBase64ImageCache.instance.debugDecodeCount, 1);
      final rebuiltImages = tester.widgetList<Image>(find.byType(Image)).toList();
      expect(rebuiltImages, hasLength(3));
      for (var i = 0; i < rebuiltImages.length; i++) {
        expect(rebuiltImages[i].image, equals(initialImages[i].image));
      }
    });

    testWidgets('(c) 超限单图（不入全局 LRU）连续 rebuild 不重复解码，卸载后释放', (tester) async {
      // 将全局上限设为 32 字节（小于 67B 的 PNG），模拟 >16 MiB 超限单图
      AiBase64ImageCache.instance.debugConfigure(maxTotalBytes: 32);
      AiBase64ImageCache.instance.debugAsyncDecoder = (b64) async =>
          base64Decode(b64);

      final tick = ValueNotifier<int>(0);
      addTearDown(tick.dispose);

      final oversizedMsg = AiChatMessage(
        id: 'oversized-1',
        role: ChatRole.assistant,
        content: '',
        createdAt: DateTime(2026, 1, 1),
        status: MessageStatus.completed,
        attachments: const [
          AiChatAttachment(
            mimeType: 'image/png',
            base64Data: _valid1x1PngBase64,
          ),
        ],
      );

      await tester.pumpWidget(
        _wrapTestApp(
          ValueListenableBuilder<int>(
            valueListenable: tick,
            builder: (context, value, _) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('v-$value'),
                  AiChatMessageItem(message: oversizedMsg),
                ],
              );
            },
          ),
          mediaQuery: const MediaQueryData(
            size: Size(400, 800),
            devicePixelRatio: 2.0,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      // 超限图未入全局 LRU 缓存，但已解码 1 次并由组件 State 持有
      expect(AiBase64ImageCache.instance.debugEntryCount, 0);
      expect(AiBase64ImageCache.instance.debugSyncDecodeCount, 0);
      expect(AiBase64ImageCache.instance.debugAsyncDecodeCount, 1);
      expect(find.byType(Image), findsOneWidget);

      final initialMemory =
          (tester.widget<Image>(find.byType(Image)).image
                  as AiAdaptiveResizeImage)
              .imageProvider as MemoryImage;

      // 连续重建 5 次绝不重复解码，且复用组件内同一个 MemoryImage
      for (var i = 1; i <= 5; i++) {
        tick.value = i;
        await tester.pump();
      }
      expect(AiBase64ImageCache.instance.debugDecodeCount, 1);
      final afterMemory =
          (tester.widget<Image>(find.byType(Image)).image
                  as AiAdaptiveResizeImage)
              .imageProvider as MemoryImage;
      expect(afterMemory, same(initialMemory));

      // 卸载组件释放引用后，再重新挂载才会重新解码 1 次
      await tester.pumpWidget(_wrapTestApp(const SizedBox.shrink()));
      await tester.pump();
      await tester.pumpWidget(
        _wrapTestApp(
          AiChatMessageItem(message: oversizedMsg),
          mediaQuery: const MediaQueryData(
            size: Size(400, 800),
            devicePixelRatio: 2.0,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(AiBase64ImageCache.instance.debugAsyncDecodeCount, 2);
    });

    testWidgets('(d) 异步解码中换图或卸载无报错、不串图', (tester) async {
      final completerA = Completer<Uint8List>();
      final completerB = Completer<Uint8List>();
      final completerC = Completer<Uint8List>();

      AiBase64ImageCache.instance.debugAsyncDecoder = (b64) {
        if (b64 == _valid1x1PngBase64) return completerA.future;
        if (b64 == _validRed1x1PngBase64) return completerB.future;
        return completerC.future;
      };

      final bytesA = base64Decode(_valid1x1PngBase64);
      final bytesB = base64Decode(_validRed1x1PngBase64);
      final bytesC = base64Decode(_validBlue1x1PngBase64);

      final activeB64 = ValueNotifier<String>(_valid1x1PngBase64);
      addTearDown(activeB64.dispose);

      await tester.pumpWidget(
        _wrapTestApp(
          ValueListenableBuilder<String>(
            valueListenable: activeB64,
            builder: (context, b64, _) {
              return AiBase64ImageView(
                base64Data: b64,
                targetWidth: 160,
                targetHeight: 160,
                resizeMode: AiImageResizeMode.cover,
                width: 80,
                height: 80,
                fit: BoxFit.cover,
                errorPlaceholder: const SizedBox(width: 80, height: 80),
              );
            },
          ),
        ),
      );

      // 图 A 尚在解码时切换为图 B，并让图 B 先完成
      activeB64.value = _validRed1x1PngBase64;
      await tester.pump();
      completerB.complete(bytesB);
      await tester.pump();
      await tester.pump();

      // 迟到的图 A 解码完成后不得覆盖当前图 B
      completerA.complete(bytesA);
      await tester.pump();
      await tester.pump();

      final renderedMemory =
          (tester.widget<Image>(find.byType(Image)).image
                  as AiAdaptiveResizeImage)
              .imageProvider as MemoryImage;
      expect(renderedMemory.bytes, equals(bytesB));

      // 切换为图 C 后在解码完成前卸载组件，再完成图 C 不抛异常
      activeB64.value = _validBlue1x1PngBase64;
      await tester.pump();
      await tester.pumpWidget(_wrapTestApp(const SizedBox.shrink()));
      await tester.pump();
      completerC.complete(bytesC);
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets('(e) 采样指纹相同但中间内容不同的两张等长图互不串图且真实异步 Isolate 解码正常',
        (tester) async {
      final pair = _buildCollidingFingerprintPair();
      // 先严格证明构造的两张图长度及头/中/尾 32 字符采样指纹完全相同、仅中间未采样内容不同
      expect(pair.b64A.length, pair.b64B.length);
      expect(pair.b64A.length, greaterThan(96));
      final mid = pair.b64A.length >> 1;
      expect(pair.b64A.substring(0, 32), pair.b64B.substring(0, 32));
      expect(
        pair.b64A.substring(mid - 16, mid + 16),
        pair.b64B.substring(mid - 16, mid + 16),
      );
      expect(
        pair.b64A.substring(pair.b64A.length - 32),
        pair.b64B.substring(pair.b64B.length - 32),
      );
      expect(pair.b64A, isNot(equals(pair.b64B)));

      // 不注入 mock decoder，直接走真实 Isolate.run 后台解码
      final results = await tester.runAsync(() async {
        final futA = AiBase64ImageCache.instance.loadMemoryImage(pair.b64A);
        final futB = AiBase64ImageCache.instance.loadMemoryImage(pair.b64B);
        return Future.wait([futA, futB]);
      });

      final memA = results![0]!;
      final memB = results[1]!;
      expect(memA.bytes, equals(pair.bytesA));
      expect(memB.bytes, equals(pair.bytesB));
      expect(identical(memA, memB), isFalse);
      expect(AiBase64ImageCache.instance.debugSyncDecodeCount, 0);
      expect(AiBase64ImageCache.instance.debugAsyncDecodeCount, 2);
      expect(AiBase64ImageCache.instance.debugEntryCount, 2);

      // 再次查热缓存各自精准命中不串图
      expect(AiBase64ImageCache.instance.peekMemoryImage(pair.b64A), same(memA));
      expect(AiBase64ImageCache.instance.peekMemoryImage(pair.b64B), same(memB));
    });

    test('AiBase64ImageCache 有界 LRU 超上限自动淘汰最久未使用条目', () async {
      final cache = AiBase64ImageCache(maxEntries: 2, maxTotalBytes: 1024);

      final m1 = await cache.loadMemoryImage(_valid1x1PngBase64);
      final m2 = await cache.loadMemoryImage(_validRed1x1PngBase64);
      expect(m1, isNotNull);
      expect(m2, isNotNull);
      expect(cache.debugDecodeCount, 2);
      expect(cache.debugEntryCount, 2);

      // 命中 m1 刷新其 LRU 顺序
      expect(cache.peekMemoryImage(_valid1x1PngBase64), same(m1));

      // 写入 m3 淘汰 m2
      final m3 = await cache.loadMemoryImage(_validBlue1x1PngBase64);
      expect(m3, isNotNull);
      expect(cache.debugEntryCount, 2);
      expect(cache.debugDecodeCount, 3);

      // m1 仍在热缓存，m2 已被淘汰
      expect(cache.peekMemoryImage(_valid1x1PngBase64), same(m1));
      expect(cache.peekMemoryImage(_validRed1x1PngBase64), isNull);
    });
  });

  group('Blocker #2 & P-P0-6: 比例自适应解码、ColorFiltered 条件跳过与 viewInsets 隔离', () {
    testWidgets('横向 10:1 与纵向 1:10 真实图像实际解码尺寸、cover 裁切清晰度及原图不降质',
        (tester) async {
      // 10:1 横向超宽条纹图 (2000x200) 与 1:10 纵向超高条纹图 (200x2000)
      final widePng = _encodeRgbPng(
        width: 2000,
        height: 200,
        pixelRgb: (_, y) =>
            (y ~/ 20).isEven ? const [240, 20, 20] : const [20, 20, 240],
      );
      final tallPng = _encodeRgbPng(
        width: 200,
        height: 2000,
        pixelRgb: (x, _) =>
            (x ~/ 20).isEven ? const [20, 220, 20] : const [220, 20, 220],
      );
      final wideB64 = base64Encode(widePng);
      final tallB64 = base64Encode(tallPng);

      await tester.runAsync(() async {
        // 1) BoxFit.cover 160x160 缩略图：2000x200 按 max(160/2000, 160/200)=0.8 -> 1600x160（非 160x16！）
        final wideCoverImg = await _resolveProviderToImage(
          AiAdaptiveResizeImage(
            MemoryImage(widePng),
            targetWidth: 160,
            targetHeight: 160,
            mode: AiImageResizeMode.cover,
          ),
        );
        try {
          expect(wideCoverImg.width, 1600);
          expect(wideCoverImg.height, 160);
          // 采样解码后垂直方向两个不同条纹行（y=8 红条 vs y=24 蓝条），验证高频条纹清晰保留无糊化
          final rgba = await wideCoverImg.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          expect(rgba, isNotNull);
          final row8Offset = (8 * 1600 + 800) * 4;
          final row24Offset = (24 * 1600 + 800) * 4;
          expect(rgba!.getUint8(row8Offset), greaterThan(200)); // 红通道高
          expect(rgba.getUint8(row8Offset + 2), lessThan(60)); // 蓝通道低
          expect(rgba.getUint8(row24Offset), lessThan(60)); // 红通道低
          expect(rgba.getUint8(row24Offset + 2), greaterThan(200)); // 蓝通道高
        } finally {
          wideCoverImg.dispose();
        }

        // 2) BoxFit.cover 160x160 缩略图：200x2000 按 max(160/200, 160/2000)=0.8 -> 160x1600
        final tallCoverImg = await _resolveProviderToImage(
          AiAdaptiveResizeImage(
            MemoryImage(tallPng),
            targetWidth: 160,
            targetHeight: 160,
            mode: AiImageResizeMode.cover,
          ),
        );
        try {
          expect(tallCoverImg.width, 160);
          expect(tallCoverImg.height, 1600);
        } finally {
          tallCoverImg.dispose();
        }

        // 3) BoxFit.contain 624x1200 气泡框：200x2000 按 min(624/200, 1200/2000)=0.6 -> 120x1200（超高不过解码！）
        final tallContainImg = await _resolveProviderToImage(
          AiAdaptiveResizeImage(
            MemoryImage(tallPng),
            targetWidth: 624,
            targetHeight: 1200,
            mode: AiImageResizeMode.contain,
          ),
        );
        try {
          expect(tallContainImg.width, 120);
          expect(tallContainImg.height, 1200);
        } finally {
          tallContainImg.dispose();
        }

        // 4) BoxFit.contain 624x1200 气泡框：2000x200 按 min(624/2000, 1200/200)=0.312 -> 624x62
        final wideContainImg = await _resolveProviderToImage(
          AiAdaptiveResizeImage(
            MemoryImage(widePng),
            targetWidth: 624,
            targetHeight: 1200,
            mode: AiImageResizeMode.contain,
          ),
        );
        try {
          expect(wideContainImg.width, 624);
          expect(wideContainImg.height, 62);
        } finally {
          wideContainImg.dispose();
        }

        // 5) 原图查看/复制/保存读回的仍是未下采样的原始 2000x200 与 200x2000 字节
        final msgItem = AiChatMessageItem(
          message: AiChatMessage(
            id: 'orig-check',
            role: ChatRole.assistant,
            content: '',
            createdAt: DateTime(2026, 1, 1),
          ),
        );
        final origWideBytes = await msgItem.debugReadOriginalAttachmentBytes(
          AiChatAttachment(mimeType: 'image/png', base64Data: wideB64),
        );
        final origTallBytes = await msgItem.debugReadOriginalAttachmentBytes(
          AiChatAttachment(mimeType: 'image/png', base64Data: tallB64),
        );
        expect(origWideBytes, equals(widePng));
        expect(origTallBytes, equals(tallPng));

        final bufWide = await ui.ImmutableBuffer.fromUint8List(origWideBytes!);
        final descWide = await ui.ImageDescriptor.encoded(bufWide);
        expect(descWide.width, 2000);
        expect(descWide.height, 200);
        descWide.dispose();
        bufWide.dispose();
      });

      // Widget 树断言：气泡图（contain）、用户附件缩略图（cover）、输入框缩略图（cover）均接入 AiAdaptiveResizeImage
      final tempDir = Directory.systemTemp.createTempSync('ai_widget_perf_');
      addTearDown(() {
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        try {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        } catch (_) {}
      });
      final localFile = File('${tempDir.path}/preview.png')
        ..writeAsBytesSync(base64Decode(_valid1x1PngBase64));
      AiBase64ImageCache.instance.put(
        _valid1x1PngBase64,
        base64Decode(_valid1x1PngBase64),
      );

      const mq = MediaQueryData(size: Size(400, 800), devicePixelRatio: 2.0);
      await tester.pumpWidget(
        _wrapTestApp(
          SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                KeyedSubtree(
                  key: const ValueKey('assistant-host'),
                  child: AiChatMessageItem(
                    message: AiChatMessage(
                      id: 'a-adaptive',
                      role: ChatRole.assistant,
                      content: '',
                      createdAt: DateTime(2026, 1, 1),
                      attachments: [
                        const AiChatAttachment(
                          mimeType: 'image/png',
                          base64Data: _valid1x1PngBase64,
                        ),
                        AiChatAttachment(
                          mimeType: 'image/png',
                          localPath: localFile.path,
                        ),
                      ],
                    ),
                  ),
                ),
                KeyedSubtree(
                  key: const ValueKey('user-host'),
                  child: AiChatMessageItem(
                    message: AiChatMessage(
                      id: 'u-adaptive',
                      role: ChatRole.user,
                      content: '多图',
                      createdAt: DateTime(2026, 1, 1),
                      attachments: [
                        const AiChatAttachment(
                          mimeType: 'image/png',
                          base64Data: _valid1x1PngBase64,
                        ),
                        AiChatAttachment(
                          mimeType: 'image/png',
                          localPath: localFile.path,
                        ),
                      ],
                    ),
                  ),
                ),
                KeyedSubtree(
                  key: const ValueKey('input-host'),
                  child: AiChatInput(
                    isGenerating: false,
                    onSend: (_, _) {},
                    onStop: () {},
                    debugInitialAttachments: [
                      const AiChatAttachment(
                        mimeType: 'image/png',
                        base64Data: _valid1x1PngBase64,
                      ),
                      AiChatAttachment(
                        mimeType: 'image/png',
                        localPath: localFile.path,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          mediaQuery: mq,
        ),
      );

      void expectAdaptiveImages(
        Key hostKey, {
        required int expectedWidth,
        required int expectedHeight,
        required AiImageResizeMode expectedMode,
      }) {
        final images = tester
            .widgetList<Image>(
              find.descendant(
                of: find.byKey(hostKey),
                matching: find.byType(Image),
              ),
            )
            .toList();
        expect(images, hasLength(2));
        for (final image in images) {
          expect(image.image, isA<AiAdaptiveResizeImage>());
          final adaptive = image.image as AiAdaptiveResizeImage;
          expect(adaptive.targetWidth, expectedWidth);
          expect(adaptive.targetHeight, expectedHeight);
          expect(adaptive.mode, expectedMode);
        }
      }

      // 助手气泡：宽 (400*0.85-28)*2 = 624，高 (800*0.75)*2 = 1200，contain
      expectAdaptiveImages(
        const ValueKey('assistant-host'),
        expectedWidth: 624,
        expectedHeight: 1200,
        expectedMode: AiImageResizeMode.contain,
      );
      // 用户缩略图：80*2 = 160，cover
      expectAdaptiveImages(
        const ValueKey('user-host'),
        expectedWidth: 160,
        expectedHeight: 160,
        expectedMode: AiImageResizeMode.cover,
      );
      // 输入框缩略图：64*2 = 128，cover
      expectAdaptiveImages(
        const ValueKey('input-host'),
        expectedWidth: 128,
        expectedHeight: 128,
        expectedMode: AiImageResizeMode.cover,
      );
    });

    testWidgets(
      '200x2000 超长竖图（文件图与 Base64 图）在 DPR 1.0 与 DPR 2.0 下逻辑高度均不超 maxLogicalHeight 且跨 DPR 一致',
      (tester) async {
        const screenSize = Size(400, 800);
        const maxLogicalHeight = 600.0; // 800 * 0.75
        final tallPng = _encodeRgbPng(
          width: 200,
          height: 2000,
          pixelRgb: (_, _) => const [40, 140, 220],
        );
        final tallB64 = base64Encode(tallPng);

        final tempDir = Directory.systemTemp.createTempSync('ai_tall_dpr_');
        addTearDown(() {
          PaintingBinding.instance.imageCache.clear();
          PaintingBinding.instance.imageCache.clearLiveImages();
          try {
            if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
          } catch (_) {}
        });
        final tallFile = File('${tempDir.path}/tall.png')
          ..writeAsBytesSync(tallPng);
        AiBase64ImageCache.instance.put(tallB64, tallPng);

        Future<({Size fileSize, Size base64Size})> measureAtDpr(
          double dpr,
        ) async {
          final fileHostKey = ValueKey('tall-file-bubble-$dpr');
          final b64HostKey = ValueKey('tall-b64-bubble-$dpr');
          await tester.pumpWidget(
            _wrapTestApp(
              SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    KeyedSubtree(
                      key: fileHostKey,
                      child: AiChatMessageItem(
                        message: AiChatMessage(
                          id: 'tall-file-$dpr',
                          role: ChatRole.assistant,
                          content: '',
                          createdAt: DateTime(2026, 1, 1),
                          attachments: [
                            AiChatAttachment(
                              mimeType: 'image/png',
                              localPath: tallFile.path,
                            ),
                          ],
                        ),
                      ),
                    ),
                    KeyedSubtree(
                      key: b64HostKey,
                      child: AiChatMessageItem(
                        message: AiChatMessage(
                          id: 'tall-b64-$dpr',
                          role: ChatRole.assistant,
                          content: '',
                          createdAt: DateTime(2026, 1, 1),
                          attachments: [
                            AiChatAttachment(
                              mimeType: 'image/png',
                              base64Data: tallB64,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              mediaQuery: MediaQueryData(
                size: screenSize,
                devicePixelRatio: dpr,
              ),
            ),
          );
          await tester.pump();

          final fileImgFinder = find.descendant(
            of: find.byKey(fileHostKey),
            matching: find.byType(Image),
          );
          final b64ImgFinder = find.descendant(
            of: find.byKey(b64HostKey),
            matching: find.byType(Image),
          );
          expect(fileImgFinder, findsOneWidget);
          expect(b64ImgFinder, findsOneWidget);

          final fileRawFinder = find.descendant(
            of: fileImgFinder,
            matching: find.byType(RawImage),
          );
          final b64RawFinder = find.descendant(
            of: b64ImgFinder,
            matching: find.byType(RawImage),
          );

          for (var i = 0; i < 200; i++) {
            final fileReady =
                fileRawFinder.evaluate().isNotEmpty &&
                tester.widget<RawImage>(fileRawFinder).image != null;
            final b64Ready =
                b64RawFinder.evaluate().isNotEmpty &&
                tester.widget<RawImage>(b64RawFinder).image != null;
            if (fileReady && b64Ready) break;
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await tester.pump();
          }

          final fileDecoded = tester.widget<RawImage>(fileRawFinder).image;
          final b64Decoded = tester.widget<RawImage>(b64RawFinder).image;
          expect(fileDecoded, isNotNull);
          expect(b64Decoded, isNotNull);
          // 确认两档 DPR 分别真实解码为对应物理像素高度（600px / 1200px），而非复用旧帧
          final expectedPhysicalHeight = (maxLogicalHeight * dpr).round();
          expect(fileDecoded!.height, expectedPhysicalHeight);
          expect(b64Decoded!.height, expectedPhysicalHeight);

          return (
            fileSize: tester.getSize(fileImgFinder),
            base64Size: tester.getSize(b64ImgFinder),
          );
        }

        final dpr1 = await measureAtDpr(1.0);
        final dpr2 = await measureAtDpr(2.0);

        // DPR 1.0 与 DPR 2.0 下文件图与 Base64 图逻辑高度均严格 <= maxLogicalHeight（600）
        expect(dpr1.fileSize.height, greaterThan(0));
        expect(dpr1.fileSize.height, lessThanOrEqualTo(maxLogicalHeight));
        expect(dpr1.fileSize.height, closeTo(maxLogicalHeight, 2.0));
        expect(dpr1.fileSize.width, closeTo(60.0, 2.0));

        expect(dpr1.base64Size.height, greaterThan(0));
        expect(dpr1.base64Size.height, lessThanOrEqualTo(maxLogicalHeight));
        expect(dpr1.base64Size.height, closeTo(maxLogicalHeight, 2.0));
        expect(dpr1.base64Size.width, closeTo(60.0, 2.0));

        expect(dpr2.fileSize.height, lessThanOrEqualTo(maxLogicalHeight));
        expect(dpr2.fileSize.height, closeTo(dpr1.fileSize.height, 2.0));
        expect(dpr2.fileSize.width, closeTo(dpr1.fileSize.width, 2.0));

        expect(dpr2.base64Size.height, lessThanOrEqualTo(maxLogicalHeight));
        expect(dpr2.base64Size.height, closeTo(dpr1.base64Size.height, 2.0));
        expect(dpr2.base64Size.width, closeTo(dpr1.base64Size.width, 2.0));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets('!isPartial 气泡图跳过多余 ColorFiltered，isPartial 草图保留 ColorFiltered',
        (tester) async {
      AiBase64ImageCache.instance.put(
        _valid1x1PngBase64,
        base64Decode(_valid1x1PngBase64),
      );
      final finalMsg = AiChatMessage(
        id: 'final-img',
        role: ChatRole.assistant,
        content: '',
        createdAt: DateTime(2026, 1, 1),
        status: MessageStatus.completed,
        attachments: const [
          AiChatAttachment(
            mimeType: 'image/png',
            base64Data: _valid1x1PngBase64,
          ),
        ],
      );

      await tester.pumpWidget(
        _wrapTestApp(
          AiChatMessageItem(message: finalMsg),
          mediaQuery: const MediaQueryData(
            size: Size(400, 800),
            devicePixelRatio: 2.0,
          ),
        ),
      );

      expect(
        find.descendant(
          of: find.byType(AiChatMessageItem),
          matching: find.byType(ColorFiltered),
        ),
        findsNothing,
      );

      final partialMsg = AiChatMessage(
        id: 'partial-img',
        role: ChatRole.assistant,
        content: '',
        createdAt: DateTime(2026, 1, 1),
        status: MessageStatus.completed,
        attachments: const [
          AiChatAttachment(
            mimeType: 'image/png',
            base64Data: _valid1x1PngBase64,
            partialImageIndex: 0,
          ),
        ],
      );

      await tester.pumpWidget(
        _wrapTestApp(
          AiChatMessageItem(message: partialMsg),
          mediaQuery: const MediaQueryData(
            size: Size(400, 800),
            devicePixelRatio: 2.0,
          ),
        ),
      );

      expect(
        find.descendant(
          of: find.byType(AiChatMessageItem),
          matching: find.byType(ColorFiltered),
        ),
        findsOneWidget,
      );
    });

    testWidgets('MediaQuery.viewInsets 变化不触发 AiChatMessageItem 气泡无谓重建，size 变化才重建',
        (tester) async {
      AiBase64ImageCache.instance.put(
        _valid1x1PngBase64,
        base64Decode(_valid1x1PngBase64),
      );
      var userBuilds = 0;
      var assistantBuilds = 0;

      final mqNotifier = ValueNotifier<MediaQueryData>(
        const MediaQueryData(
          size: Size(400, 800),
          devicePixelRatio: 2.0,
          viewInsets: EdgeInsets.zero,
        ),
      );
      addTearDown(mqNotifier.dispose);

      final cachedBubbles = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _CountingAiChatMessageItem(
            message: AiChatMessage(
              id: 'u-insets',
              role: ChatRole.user,
              content: '你好',
              createdAt: DateTime(2026, 1, 1),
            ),
            onBuild: () => userBuilds++,
          ),
          _CountingAiChatMessageItem(
            message: AiChatMessage(
              id: 'a-insets',
              role: ChatRole.assistant,
              content: '',
              createdAt: DateTime(2026, 1, 1),
              attachments: const [
                AiChatAttachment(
                  mimeType: 'image/png',
                  base64Data: _valid1x1PngBase64,
                ),
              ],
            ),
            onBuild: () => assistantBuilds++,
          ),
        ],
      );

      await tester.pumpWidget(
        _wrapTestApp(
          ValueListenableBuilder<MediaQueryData>(
            valueListenable: mqNotifier,
            child: cachedBubbles,
            builder: (context, mqData, child) {
              return MediaQuery(data: mqData, child: child!);
            },
          ),
        ),
      );

      expect(userBuilds, 1);
      expect(assistantBuilds, 1);

      mqNotifier.value = mqNotifier.value.copyWith(
        viewInsets: const EdgeInsets.only(bottom: 280),
      );
      await tester.pump();
      mqNotifier.value = mqNotifier.value.copyWith(
        viewInsets: const EdgeInsets.only(bottom: 160),
      );
      await tester.pump();

      expect(userBuilds, 1);
      expect(assistantBuilds, 1);

      mqNotifier.value = mqNotifier.value.copyWith(size: const Size(520, 800));
      await tester.pump();

      expect(userBuilds, 2);
      expect(assistantBuilds, 2);
    });
  });

  group('Blocker #5 & #6: 真实 AiChatPage 流式列表状态保留、历史 0 重建、贴底/滚离与窗口导出', () {
    setUp(() {
      // 避免 AiChatPage 内 MarkdownBody -> DiscourseCookService.warmUp()
      // 触发真实 PreloadedDataService 网络请求并残留 30s DeadlineDio 定时器。
      PreloadedDataService().debugSeed(loaded: true);
    });

    tearDown(() {
      PreloadedDataService().reset();
    });

    const provider = AiProvider(
      id: 'p-page',
      name: 'Page Provider',
      type: AiProviderType.openai,
      baseUrl: 'https://api.example.com/v1',
    );
    const textModel = AiModel(id: 'gpt-4o', name: 'GPT-4o');
    const optimizerModel = AiModel(id: 'opt-4o', name: 'Optimizer');
    const imageModel = AiModel(
      id: 'gpt-image-1',
      name: 'GPT Image',
      output: [Modality.image],
    );
    const selectedText = (provider: provider, model: textModel);
    const selectedOpt = (provider: provider, model: optimizerModel);
    const selectedImage = (provider: provider, model: imageModel);

    Future<SharedPreferences> createPrefs() async {
      SharedPreferences.setMockInitialValues({'ai_apikey_p-page': 'sk-test'});
      return SharedPreferences.getInstance();
    }

    testWidgets('(a) 流式中手动展开思考块与优化提示词，完成或停止后展开状态均保留；(b) 流式刷屏期间历史气泡构建次数为 0',
        (tester) async {
      final prefs = await tester.runAsync(createPrefs);
      final storage = AiChatStorageService(prefs!);

      // 预置 2 条历史消息用于检验流式期间历史气泡 0 重建
      await tester.runAsync(() async {
        await storage.saveSessionMessages(701, 's-701', [
          AiChatMessage(
            id: 'hist-u1',
            role: ChatRole.user,
            content: '历史问题',
            createdAt: DateTime(2026, 1, 1),
          ),
          AiChatMessage(
            id: 'hist-a1',
            role: ChatRole.assistant,
            content: '',
            createdAt: DateTime(2026, 1, 1),
            attachments: const [
              AiChatAttachment(
                mimeType: 'image/png',
                base64Data: _valid1x1PngBase64,
              ),
            ],
          ),
        ]);
      });
      AiBase64ImageCache.instance.put(
        _valid1x1PngBase64,
        base64Decode(_valid1x1PngBase64),
      );

      final textStream = StreamController<AiChatChunk>();
      final optStream = StreamController<AiChatChunk>();
      final imgStream = StreamController<AiChatChunk>();
      addTearDown(() {
        for (final c in [textStream, optStream, imgStream]) {
          if (!c.isClosed) unawaited(c.close());
        }
      });

      final fakeService = _FakePageAiChatService((model, _) {
        if (model == optimizerModel.id) return optStream.stream;
        if (model == imageModel.id) return imgStream.stream;
        return textStream.stream;
      });

      final notifier = TopicAiChatNotifier(
        chatService: fakeService,
        storageService: storage,
        topicId: 701,
        imagePromptOptimizerModel: selectedOpt,
        requestClientFactory: _StubHttpClient.new,
        streamFlushInterval: const Duration(milliseconds: 40),
        apiKeyLoader: (_) async => 'sk-test',
      );
      notifier.setContextPosts('测试话题', const [
        TopicPostContext(postNumber: 1, username: 'alice', cooked: '<p>内容</p>'),
      ]);

      final container = ProviderContainer(
        overrides: [
          aiSharedPreferencesProvider.overrideWithValue(prefs),
          aiChatStorageServiceProvider.overrideWithValue(storage),
          aiChatServiceProvider.overrideWithValue(fakeService),
          aiTitleModelProvider.overrideWithValue(null),
          aiImagePromptOptimizerModelProvider.overrideWithValue(selectedOpt),
          aiRequestClientFactoryProvider.overrideWithValue(_StubHttpClient.new),
          topicAiChatProvider(701).overrideWith((_) => notifier),
        ],
      );
      addTearDown(container.dispose);

      final buildCounts = <String, int>{};
      AiChatMessageItem.debugOnBuild = (id) {
        buildCounts[id] = (buildCounts[id] ?? 0) + 1;
      };

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: TranslationProvider(
            child: AppWindow(
              navigatorKey: navigatorKey,
              home: const AiChatPage(topicId: 701, embedded: true),
            ),
          ),
        ),
      );
      await tester.pump();

      // 1) 启动文本流：推入 thinking + 正文首字（思考块因已有正文进入折叠态）
      unawaited(
        notifier.sendMessage(
          '解释原理',
          ContextScope.first5,
          selectedModel: selectedText,
        ),
      );
      await tester.pump();
      final streamingMsgId = notifier.state.messages.last.id;

      textStream.add(const ThinkingDelta('深度思考步骤XYZ'));
      textStream.add(const TextDelta('正文首句'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // 手动点击展开思考块，确认思考文本可见
      expect(find.text('深度思考步骤XYZ'), findsNothing);
      await tester.tap(findAppIcon(AppIcons.thinking));
      await tester.pump();
      expect(find.text('深度思考步骤XYZ'), findsOneWidget);

      // (b) 清零计数，连续跨 3 个节流窗口推入大量正文 token：历史气泡构建次数必须严格为 0
      buildCounts.clear();
      for (var round = 0; round < 3; round++) {
        for (var i = 0; i < 15; i++) {
          textStream.add(TextDelta('字$round-$i'));
        }
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(buildCounts['hist-u1'] ?? 0, 0);
      expect(buildCounts['hist-a1'] ?? 0, 0);
      expect(buildCounts[streamingMsgId] ?? 0, greaterThanOrEqualTo(3));

      // (a-1) 流式完成后思考块展开状态依然保留（不因流式转终态卸载重建气泡）
      unawaited(textStream.close());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(notifier.state.messages.last.status, MessageStatus.completed);
      expect(find.text('深度思考步骤XYZ'), findsOneWidget);

      // (a-2) 启动两步生图：优化提示词返回后手动展开，再手动停止，展开状态依然保留
      unawaited(
        notifier.sendMessage(
          '画一张插画',
          ContextScope.first5,
          selectedModel: selectedImage,
        ),
      );
      await tester.pump();
      optStream.add(const TextDelta('cinematic watercolor forest'));
      unawaited(optStream.close());
      await tester.pump();
      await tester.pump();

      expect(find.text('cinematic watercolor forest'), findsNothing);
      await tester.tap(findAppIcon(AppIcons.magicWand));
      await tester.pump();
      expect(find.text('cinematic watercolor forest'), findsOneWidget);

      notifier.stopGeneration();
      await tester.pump();
      expect(notifier.state.messages.last.status, MessageStatus.completed);
      expect(find.text('cinematic watercolor forest'), findsOneWidget);

      // 卸载页面清理所有挂起动画/timer
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets('(c) 贴底自动跟随，手动滚离底部后流式更新不强拉回底部；且 40ms 窗口内多选导出拿到完整尾段 AB',
        (tester) async {
      final prefs = await tester.runAsync(createPrefs);
      final storage = AiChatStorageService(prefs!);

      // 预置 20 条较长历史用户消息，使列表高度显著超过视口高度
      final history = <AiChatMessage>[
        for (var i = 0; i < 20; i++)
          AiChatMessage(
            id: 'long-u-$i',
            role: ChatRole.user,
            content: '历史消息 #$i\n第二行占位内容\n第三行占位内容\n第四行占位内容',
            createdAt: DateTime(2026, 1, 1, 0, i),
          ),
      ];
      await tester.runAsync(() async {
        await storage.saveSessionMessages(702, 's-702', history);
      });

      final stream = StreamController<AiChatChunk>();
      addTearDown(() {
        if (!stream.isClosed) unawaited(stream.close());
      });
      final fakeService = _FakePageAiChatService((_, _) => stream.stream);
      final notifier = TopicAiChatNotifier(
        chatService: fakeService,
        storageService: storage,
        topicId: 702,
        requestClientFactory: _StubHttpClient.new,
        streamFlushInterval: const Duration(milliseconds: 200),
        apiKeyLoader: (_) async => 'sk-test',
      );

      final container = ProviderContainer(
        overrides: [
          aiSharedPreferencesProvider.overrideWithValue(prefs),
          aiChatStorageServiceProvider.overrideWithValue(storage),
          aiChatServiceProvider.overrideWithValue(fakeService),
          aiTitleModelProvider.overrideWithValue(null),
          aiImagePromptOptimizerModelProvider.overrideWithValue(null),
          aiRequestClientFactoryProvider.overrideWithValue(_StubHttpClient.new),
          topicAiChatProvider(702).overrideWith((_) => notifier),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: TranslationProvider(
            child: AppWindow(
              navigatorKey: navigatorKey,
              home: const MediaQuery(
                data: MediaQueryData(size: Size(400, 600)),
                child: AiChatPage(topicId: 702, embedded: true),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final scrollController = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      expect(scrollController.offset, 0.0);

      // 1) 贴底状态发起流式输出并多次推入多行内容，保持贴底（offset == 0.0）
      unawaited(
        notifier.sendMessage(
          '测试滚动与导出',
          ContextScope.first5,
          selectedModel: selectedText,
        ),
      );
      await tester.pump();
      final streamingId = notifier.state.messages.last.id;
      stream.add(const TextDelta('A'));
      stream.add(const TextDelta('B'));
      await tester.pump();

      // 2) Blocker #5 真实 UI 闭环：在 200ms 节流窗口尚未触发 flush 时多选导出，必须拿到完整 AB
      List<AiChatMessage>? exported;
      AiChatPage.debugOnExportMessages = (msgs) => exported = msgs;
      await tester.tap(findAppIcon(AppIcons.solved));
      await tester.pump();
      await tester.tap(
        find.descendant(
          of: find.byKey(ValueKey(streamingId)),
          matching: find.byType(FluxCheckbox),
        ),
      );
      await tester.pump();
      await tester.tap(findAppIcon(AppIcons.photo));
      await tester.pump();

      expect(exported, isNotNull);
      expect(exported!.single.content, 'AB');

      // 推进节流窗口后仍贴底
      stream.add(const TextDelta('\n第一段长输出\n第二段长输出\n第三段长输出'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(scrollController.offset, 0.0);

      // 3) 手动滚离底部（reverse: true 下向历史方向拖动使 offset > 100）
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 320));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(scrollController.offset, greaterThan(100));

      // 继续流式刷屏多行内容：绝不强拉回底部 0.0
      for (var i = 0; i < 4; i++) {
        stream.add(TextDelta('\n新增流式行-$i\n再加一行-$i'));
        await tester.pump(const Duration(milliseconds: 250));
      }
      expect(scrollController.offset, greaterThan(100));

      notifier.stopGeneration();
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('Blocker #8: AiReplyImageUploader 临时文件所有权与并发唯一性', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('ai_reply_uploader_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('Base64 上传成功自动清理自建临时文件', () async {
      String? uploadedPath;
      final markdown = await AiReplyImageUploader.uploadAttachment(
        const AiChatAttachment(
          mimeType: 'image/png',
          base64Data: _valid1x1PngBase64,
        ),
        tempDirProvider: () async => tempDir,
        upload: (path) async {
          uploadedPath = path;
          expect(File(path).existsSync(), isTrue);
          expect(
            File(path).readAsBytesSync(),
            equals(base64Decode(_valid1x1PngBase64)),
          );
          return '![AI](upload://ok)';
        },
      );

      expect(markdown, '![AI](upload://ok)');
      expect(uploadedPath, isNotNull);
      expect(File(uploadedPath!).existsSync(), isFalse);
      expect(tempDir.listSync(), isEmpty);
    });

    test('Base64 上传失败与写盘失败均自动清理自建临时文件/半成品', () async {
      String? failedUploadPath;
      await expectLater(
        AiReplyImageUploader.uploadAttachment(
          const AiChatAttachment(
            mimeType: 'image/jpeg',
            base64Data: _valid1x1PngBase64,
          ),
          tempDirProvider: () async => tempDir,
          upload: (path) async {
            failedUploadPath = path;
            expect(File(path).existsSync(), isTrue);
            throw StateError('upload failed');
          },
        ),
        throwsA(isA<StateError>()),
      );
      expect(failedUploadPath, isNotNull);
      expect(File(failedUploadPath!).existsSync(), isFalse);
      expect(tempDir.listSync(), isEmpty);

      // 模拟写盘半成品抛异常，同样必须清理干净
      String? halfWrittenPath;
      await expectLater(
        AiReplyImageUploader.uploadAttachment(
          const AiChatAttachment(
            mimeType: 'image/png',
            base64Data: _valid1x1PngBase64,
          ),
          tempDirProvider: () async => tempDir,
          writeBytes: (file, bytes) async {
            halfWrittenPath = file.path;
            await file.writeAsBytes(bytes.sublist(0, 4));
            throw const FileSystemException('disk full');
          },
          upload: (_) async => 'unreachable',
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(halfWrittenPath, isNotNull);
      expect(File(halfWrittenPath!).existsSync(), isFalse);
      expect(tempDir.listSync(), isEmpty);
    });

    test('并发两次 Base64 回复生成互不重名的临时文件并在全部完成后彻底清理', () async {
      final bothStarted = Completer<void>();
      final releaseBoth = Completer<void>();
      final inFlightPaths = <String>[];

      Future<String> runUpload() {
        return AiReplyImageUploader.uploadAttachment(
          const AiChatAttachment(
            mimeType: 'image/png',
            base64Data: _valid1x1PngBase64,
          ),
          tempDirProvider: () async => tempDir,
          upload: (path) async {
            inFlightPaths.add(path);
            if (inFlightPaths.length == 2 && !bothStarted.isCompleted) {
              bothStarted.complete();
            }
            await releaseBoth.future;
            expect(File(path).existsSync(), isTrue);
            return '![ok]($path)';
          },
        );
      }

      final f1 = runUpload();
      final f2 = runUpload();
      await bothStarted.future;

      expect(inFlightPaths, hasLength(2));
      expect(inFlightPaths[0], isNot(equals(inFlightPaths[1])));
      expect(File(inFlightPaths[0]).existsSync(), isTrue);
      expect(File(inFlightPaths[1]).existsSync(), isTrue);

      releaseBoth.complete();
      await Future.wait([f1, f2]);

      expect(File(inFlightPaths[0]).existsSync(), isFalse);
      expect(File(inFlightPaths[1]).existsSync(), isFalse);
      expect(tempDir.listSync(), isEmpty);
    });

    test('借用已有 localPath 上传（成功与失败）后原文件均完好存在不被删除', () async {
      final originalBytes = base64Decode(_valid1x1PngBase64);
      final borrowedFile = File('${tempDir.path}/existing_generated.png')
        ..writeAsBytesSync(originalBytes);

      final attachment = AiChatAttachment(
        mimeType: 'image/png',
        localPath: borrowedFile.path,
      );

      final okResult = await AiReplyImageUploader.uploadAttachment(
        attachment,
        tempDirProvider: () async => tempDir,
        upload: (path) async {
          expect(path, borrowedFile.path);
          return '![borrowed](upload://1)';
        },
      );
      expect(okResult, '![borrowed](upload://1)');
      expect(borrowedFile.existsSync(), isTrue);
      expect(borrowedFile.readAsBytesSync(), equals(originalBytes));

      await expectLater(
        AiReplyImageUploader.uploadAttachment(
          attachment,
          tempDirProvider: () async => tempDir,
          upload: (path) async {
            expect(path, borrowedFile.path);
            throw Exception('network down');
          },
        ),
        throwsException,
      );
      expect(borrowedFile.existsSync(), isTrue);
      expect(borrowedFile.readAsBytesSync(), equals(originalBytes));
    });
  });
}
