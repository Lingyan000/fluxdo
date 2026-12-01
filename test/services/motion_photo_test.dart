import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/live_photo/motion_photo.dart';
import 'package:fluxdo/services/live_photo/live_photo_picker.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TemporaryPath extends PathProviderPlatform {
  _TemporaryPath(this.path);
  final String path;
  @override
  Future<String?> getTemporaryPath() async => path;
}

Uint8List jpeg(String xmp) {
  final data = utf8.encode('http://ns.adobe.com/xap/1.0/\u0000$xmp');
  final size = data.length + 2;
  return Uint8List.fromList([
    0xff,
    0xd8,
    0xff,
    0xe1,
    size >> 8,
    size & 255,
    ...data,
    0xff,
    0xd9,
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('识别旧版偏移和新版容器，只接受尾部视频项', () {
    expect(
      motionPhotoVideoLength(
        jpeg('<rdf:Description GCamera:MicroVideoOffset="32"/>'),
      ),
      32,
    );
    expect(
      motionPhotoVideoLength(
        jpeg(
          '<Container:Item Item:Semantic="Primary" Item:Mime="image/jpeg"/><Container:Item Item:Semantic="MotionPhoto" Item:Mime="video/mp4" Item:Length="32"/>',
        ),
      ),
      32,
    );
    expect(
      motionPhotoVideoLength(
        jpeg(
          '<Container:Item Item:Semantic="MotionPhoto" Item:Mime="video/mp4" Item:Length="32"/><Container:Item Item:Semantic="Depth" Item:Length="8"/>',
        ),
      ),
      isNull,
    );
    expect(motionPhotoVideoLength(jpeg('<rdf:Description/>')), isNull);
    expect(motionPhotoVideoLength(Uint8List.fromList([1, 2, 3])), isNull);
  });

  test('验证 MP4 边界，拒绝伪造偏移和非媒体内容', () async {
    final dir = await Directory.systemTemp.createTemp('motion_photo_test_');
    addTearDown(() async {
      final root = await Directory.systemTemp.resolveSymbolicLinks();
      expect(
        (await dir.resolveSymbolicLinks()).startsWith(
          '$root${Platform.pathSeparator}motion_photo_test_',
        ),
        true,
      );
      await dir.delete(recursive: true);
    });
    final file = File('${dir.path}/photo.jpg');
    final image = jpeg('<rdf:Description GCamera:MicroVideoOffset="24"/>');
    final movie = [
      0,
      0,
      0,
      24,
      ...ascii.encode('ftypisom'),
      ...List.filled(12, 0),
    ];
    await file.writeAsBytes([...image, ...movie]);
    final range = await findMotionPhoto(file);
    expect(range?.start, image.length);
    expect(range?.end, image.length + 24);
    await file.writeAsBytes([...image, ...List.filled(24, 0)]);
    expect(await findMotionPhoto(file), isNull);
    await file.writeAsBytes(
      jpeg('<rdf:Description GCamera:MicroVideoOffset="99999"/>'),
    );
    expect(await findMotionPhoto(file), isNull);
  });

  test('识别 RDF 条目属性和元素写法，零旧版偏移继续读取容器', () {
    expect(
      motionPhotoVideoLength(
        jpeg('<GCamera:MicroVideoOffset>32</GCamera:MicroVideoOffset>'),
      ),
      32,
    );
    expect(
      motionPhotoVideoLength(
        jpeg(
          '<rdf:Description GCamera:MicroVideoOffset="0">'
          '<rdf:Seq><rdf:li Item:Semantic="Primary" Item:Mime="image/jpeg"/>'
          '<rdf:li Item:Semantic="MotionPhoto" Item:Mime="video/mp4" '
          'Item:Length="48"/></rdf:Seq></rdf:Description>',
        ),
      ),
      48,
    );
    expect(
      motionPhotoVideoLength(
        jpeg(
          '<rdf:Description Item:Semantic="MotionPhoto" Item:Mime="video/mp4" '
          'Item:Length="48"/><rdf:Description Item:Semantic="Depth" Item:Length="8"/>',
        ),
      ),
      isNull,
    );
  });

  test('选图准备保留原文件，封面和视频字节完整分离', () async {
    final dir = await Directory.systemTemp.createTemp('motion_photo_test_');
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TemporaryPath(dir.path);
    addTearDown(() async {
      PathProviderPlatform.instance = previous;
      final root = await Directory.systemTemp.resolveSymbolicLinks();
      expect(
        (await dir.resolveSymbolicLinks()).startsWith(
          '$root${Platform.pathSeparator}motion_photo_test_',
        ),
        true,
      );
      await dir.delete(recursive: true);
    });
    final image = jpeg('<rdf:Description GCamera:MicroVideoOffset="24"/>');
    final movie = [
      0,
      0,
      0,
      24,
      ...ascii.encode('ftypisom'),
      ...List.filled(12, 0),
    ];
    final original = File('${dir.path}/photo.jpg');
    await original.writeAsBytes([...image, ...movie]);
    final picked = await LivePhotoPicker.fromPath(original.path, 'photo.jpg');
    expect(picked.motionPath, isNotNull);
    expect(await File(picked.path).readAsBytes(), image);
    expect(await File(picked.motionPath!).readAsBytes(), movie);
    expect(await original.readAsBytes(), [...image, ...movie]);
    final still = await LivePhotoPicker.fromPath(picked.path, 'photo.jpg');
    expect(still.motionPath, isNull);
  });
}
