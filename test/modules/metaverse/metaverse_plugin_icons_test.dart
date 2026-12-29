import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/modules/metaverse/market/metaverse_market_catalog.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_package_signature.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_icons.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_installer.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_manifest.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_network.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_store.dart';
import 'package:fluxdo/modules/metaverse/plugin/ui/metaverse_plugin_icon.dart';
import 'package:fluxdo/modules/metaverse/plugin/ui/metaverse_widget_library.dart';
import 'package:fluxdo/services/storage/secret_store.dart';
import 'package:jovial_svg/jovial_svg.dart';
import 'package:pointycastle/export.dart';
import 'package:rfw/formats.dart';
import 'package:rfw/rfw.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _starOutlineSvg =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
    '<path fill="currentColor" d="M12 2L9 9H2l6 4-2 7 6-4 6 4-2-7 6-4h-7z"/>'
    '</svg>';

const _starFilledSvg =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
    '<circle cx="12" cy="12" r="10" fill="currentColor"/>'
    '</svg>';

const _multicolorSvg =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
    '<rect width="24" height="24" rx="4" fill="#ff5500"/>'
    '<circle cx="12" cy="12" r="6" fill="#00aaff"/>'
    '</svg>';

String _canonical(Object? value) {
  if (value is Map) {
    final keys = value.keys.cast<String>().toList()..sort();
    return '{${keys.map((k) => '${jsonEncode(k)}:${_canonical(value[k])}').join(',')}}';
  }
  if (value is List) return '[${value.map(_canonical).join(',')}]';
  return jsonEncode(value);
}

Uint8List _bigIntToBytes(BigInt number) {
  final hex = number.toRadixString(16);
  final padded = hex.length.isOdd ? '0$hex' : hex;
  return Uint8List.fromList([
    for (var i = 0; i < padded.length; i += 2)
      int.parse(padded.substring(i, i + 2), radix: 16),
  ]);
}

String _b64Url(Uint8List bytes) => base64Url.encode(bytes).replaceAll('=', '');

AsymmetricKeyPair<RSAPublicKey, RSAPrivateKey> _generateRsaKeyPair() {
  final random = FortunaRandom()
    ..seed(
      KeyParameter(
        Uint8List.fromList(List<int>.generate(32, (i) => (i * 17 + 13) & 0xff)),
      ),
    );
  final gen = RSAKeyGenerator()
    ..init(
      ParametersWithRandom(
        RSAKeyGeneratorParameters(BigInt.from(65537), 2048, 64),
        random,
      ),
    );
  final pair = gen.generateKeyPair();
  return AsymmetricKeyPair<RSAPublicKey, RSAPrivateKey>(
    pair.publicKey,
    pair.privateKey,
  );
}

Map<String, dynamic> _signBundle(
  Map<String, dynamic> bundle,
  AsymmetricKeyPair<RSAPublicKey, RSAPrivateKey> pair,
) {
  final files = bundle['files'] as Map;
  final icons = bundle['icons'];
  final manifest = {
    ...bundle['manifest'] as Map,
    if (icons != null) 'iconsSha256': sha256.convert(utf8.encode(_canonical(icons))).toString(),
  };
  final payload = utf8.encode(
    'fluxdo-package-v1\n'
    '${sha256.convert(utf8.encode(_canonical(manifest)))}\n'
    '${sha256.convert(utf8.encode(files[manifest['ui']] as String))}\n'
    '${sha256.convert(utf8.encode(files[manifest['script']] as String))}\n',
  );
  final signer = Signer('SHA-256/RSA')
    ..init(true, PrivateKeyParameter<RSAPrivateKey>(pair.privateKey));
  final sig = signer.generateSignature(Uint8List.fromList(payload)) as RSASignature;
  return {
    ...bundle,
    'manifest': manifest,
    'publisher': {
      'algorithm': 'RSA-SHA256',
      'key': {
        'kty': 'RSA',
        'n': _b64Url(_bigIntToBytes(pair.publicKey.modulus!)),
        'e': _b64Url(_bigIntToBytes(pair.publicKey.exponent!)),
      },
      'signature': _b64Url(sig.bytes),
    },
  };
}

Map<String, dynamic> _sampleBundle({Map<String, dynamic>? icons}) => {
  'format': 'fluxdo-plugin',
  'manifest': {
    'schema': 12,
    'id': 'org.example.icons',
    'name': 'Icon Demo',
    'version': '1.0.0',
    'apiVersion': 2,
    'author': 'Tester',
    'icon': 'lucide:sparkles',
    'ui': 'ui.rfwtxt',
    'script': 'main.js',
    'requiredFeatures': ['navigationEntries'],
    'permissions': {'network': <String>[]},
    'pages': [
      {
        'id': 'home',
        'widget': 'Home',
        'title': '首页',
        'navigation': {'label': '首页', 'icon': 'local:brand'},
      },
    ],
  },
  'files': {
    'ui.rfwtxt': 'import fluxdo; widget Home = Symbol(name: "lucide:sparkles");',
    'main.js': 'export default function () {}',
  },
  'icons': ?icons,
};

void main() {
  group('MetaversePluginIconSet 校验', () {
    test('接受单色、多色和带选中态的合法静态 SVG 并支持多图标库前缀名', () {
      final icons = MetaversePluginIconSet.parse({
        'star': {
          'svg': _starOutlineSvg,
          'filledSvg': _starFilledSvg,
          'monochrome': true,
        },
        'lucide:sparkles': {'svg': _starOutlineSvg},
        'local:brand-mark': {'svg': _multicolorSvg, 'monochrome': false},
      });
      expect(icons.length, 3);
      expect(icons.resolve('star')?.filledSvg, _starFilledSvg);
      expect(icons.resolve('lucide:sparkles')?.monochrome, isTrue);
      expect(icons.resolve('local:brand-mark')?.monochrome, isFalse);
      expect(MetaversePluginIconSet.parse(icons.toJson()), icons);
    });

    test('拒绝不安全 SVG 标签、外部引用、事件处理器、超大小与超数量', () {
      final invalidSvgs = [
        '<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>',
        '<svg xmlns="http://www.w3.org/2000/svg"><foreignObject/></svg>',
        '<svg xmlns="http://www.w3.org/2000/svg"><image href="https://evil.test/a.png"/></svg>',
        '<svg xmlns="http://www.w3.org/2000/svg"><use href="#x"/></svg>',
        '<svg xmlns="http://www.w3.org/2000/svg"><a xlink:href="https://evil.test"/></svg>',
        '<svg xmlns="http://www.w3.org/2000/svg" onload="evil()"><path d="M0 0"/></svg>',
        '<svg xmlns="http://www.w3.org/2000/svg"><path fill="url(#g)" d="M0 0"/></svg>',
        '<div>not svg</div>',
        '<svg xmlns="http://www.w3.org/2000/svg">${' ' * (8 * 1024 + 10)}</svg>',
      ];
      for (final svg in invalidSvgs) {
        expect(
          () => MetaversePluginIconAsset.fromSvg(svg),
          throwsA(isA<FormatException>()),
          reason: svg.substring(0, min(svg.length, 80)),
        );
      }

      expect(
        () => MetaversePluginIconSet.parse({'../escape': {'svg': _starOutlineSvg}}),
        throwsA(isA<FormatException>()),
      );

      final tooMany = {
        for (var i = 0; i < 65; i++) 'icon_$i': {'svg': _starOutlineSvg},
      };
      expect(
        () => MetaversePluginIconSet.parse(tooMany),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('随包图标签名与安装持久化', () {
    final pair = _generateRsaKeyPair();

    test('带 icons 的包通过同一套作者验签，篡改图标或清单摘要被拒绝', () async {
      final bundle = _signBundle(
        _sampleBundle(
          icons: {
            'lucide:sparkles': {'svg': _starOutlineSvg, 'monochrome': true},
            'local:brand': {'svg': _multicolorSvg, 'monochrome': false},
            'unused_inside': {'svg': _starFilledSvg, 'monochrome': true},
          },
        ),
        pair,
      );

      final sig = MetaversePackageSignature.verify(bundle);
      expect(sig, isNotNull);

      final network = MetaversePluginNetwork();
      addTearDown(network.dispose);
      final pkg = await MetaversePluginInstaller(
        network: network,
      ).importBundle(Stream.value(utf8.encode(jsonEncode(bundle))));
      expect(pkg.icons.length, 3);
      expect(pkg.signature?.fingerprint, sig!.fingerprint);

      // 篡改 SVG 内容必须验签失败
      final tamperedSvg = jsonDecode(jsonEncode(bundle)) as Map<String, dynamic>;
      ((tamperedSvg['icons'] as Map)['lucide:sparkles'] as Map)['svg'] =
          _starFilledSvg;
      expect(
        () => MetaversePackageSignature.verify(tamperedSvg),
        throwsA(isA<FormatException>()),
      );

      // 篡改 monochrome 标记必须验签失败
      final tamperedMono = jsonDecode(jsonEncode(bundle)) as Map<String, dynamic>;
      ((tamperedMono['icons'] as Map)['local:brand'] as Map)['monochrome'] =
          true;
      expect(
        () => MetaversePackageSignature.verify(tamperedMono),
        throwsA(isA<FormatException>()),
      );

      // 清单中的摘要绑定整组图标。
      final stripped = jsonDecode(jsonEncode(bundle)) as Map<String, dynamic>;
      stripped.remove('icons');
      expect(
        () => MetaversePackageSignature.verify(stripped),
        throwsA(isA<FormatException>()),
      );
      final strippedManifest = stripped['manifest'] as Map;
      strippedManifest.remove('iconsSha256');
      expect(() => MetaversePackageSignature.verify(stripped), throwsFormatException);
    });

    test('无图标与显式空图标集使用同一种签名', () {
      for (final icons in [null, <String, dynamic>{}]) {
        final bundle = _signBundle(_sampleBundle(icons: icons), pair);
        expect(MetaversePackageSignature.verify(bundle), isNotNull);
        expect((bundle['manifest'] as Map).containsKey('iconsSha256'), icons != null);
      }
    });

    test('MetaversePluginStore 持久化完整 icons 并在索引中仅保留 shellIcons', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final tempDir = await Directory.systemTemp.createTemp('fluxdo_icons_test');
      addTearDown(() => tempDir.delete(recursive: true));

      final store = MetaversePluginStore(
        preferences: prefs,
        secretStore: InMemorySecretStore(),
        rootDirectory: () async => tempDir,
      );
      final manifest = MetaversePluginManifest.parse(
        _sampleBundle()['manifest'],
      );
      final fullIcons = MetaversePluginIconSet.parse({
        'lucide:sparkles': {'svg': _starOutlineSvg, 'monochrome': true},
        'local:brand': {'svg': _multicolorSvg, 'monochrome': false},
        'page_only_icon': {'svg': _starFilledSvg, 'monochrome': true},
      });
      const code = (
        ui: 'import fluxdo; widget Home = Symbol(name: "page_only_icon");',
        script: 'export default function () {}',
      );
      final revision = MetaversePluginStore.revisionOf(code, icons: fullIcons);
      await store.writeCode(manifest.id, code, icons: fullIcons);
      final installed = InstalledMetaversePlugin(
        manifest: manifest,
        source: 'local',
        enabled: true,
        codeRevision: revision,
        shellIcons: fullIcons.pick(
          InstalledMetaversePlugin.shellIconNamesOf(manifest),
        ),
      );
      await store.saveIndex([installed]);

      final reloaded = store.loadIndex();
      expect(reloaded, hasLength(1));
      expect(
        reloaded.single.shellIcons.names.toSet(),
        equals({'lucide:sparkles', 'local:brand'}),
      );
      expect(reloaded.single.shellIcons.resolve('page_only_icon'), isNull);

      final bundle = await store.readCodeBundle(manifest.id);
      expect(bundle.code, code);
      expect(bundle.icons, equals(fullIcons));
    });
  });

  group('市场预览与组件渲染', () {
    test('MetaverseMarketEntry 解析 iconSvg 并与包内主图标一致性核对', () async {
      final source = MetaverseMarketSource(MetaverseMarketSource.defaultUrl);
      final entry = MetaverseMarketEntry.parse({
        'id': 'org.example.icons',
        'name': 'Icon Demo',
        'version': '1.0.0',
        'summary': 'Demo summary',
        'author': 'Tester',
        'repository': 'https://github.com/example/icons',
        'packageUrl': 'https://example.com/icons.fluxplugin',
        'sha256': 'a' * 64,
        'apiVersion': 2,
        'requiredFeatures': ['navigationEntries'],
        'icon': 'lucide:sparkles',
        'iconSvg': _starOutlineSvg,
        'iconMonochrome': true,
      }, source);
      expect(entry.iconAsset?.svg, _starOutlineSvg);
      expect(entry.iconAsset?.monochrome, isTrue);

      final manifest = MetaversePluginManifest.parse(_sampleBundle()['manifest']);
      const emptyCode = (ui: '', script: '');
      final matchedPkg = MetaversePluginPackage(
        manifest: manifest,
        code: emptyCode,
        source: source.id,
        icons: MetaversePluginIconSet.parse({
          'lucide:sparkles': {'svg': _starOutlineSvg, 'monochrome': true},
        }),
      );
      final mismatchedPkg = MetaversePluginPackage(
        manifest: manifest,
        code: emptyCode,
        source: source.id,
        icons: MetaversePluginIconSet.parse({
          'lucide:sparkles': {'svg': _starFilledSvg, 'monochrome': true},
        }),
      );
      expect(entry.matchesPackage(matchedPkg), isTrue);
      expect(entry.matchesPackage(mismatchedPkg), isFalse);
    });

    testWidgets('MetaversePluginIcon 遵循 IconTheme、tight 约束尺寸与兜底图标', (
      tester,
    ) async {
      final icons = MetaversePluginIconSet.parse({
        'star': {
          'svg': _starOutlineSvg,
          'filledSvg': _starFilledSvg,
          'monochrome': true,
        },
        'local:badge': {'svg': _multicolorSvg, 'monochrome': false},
      });

      // 1. 未命中图标回退 AppIcons.plugin
      await tester.pumpWidget(
        AppWindow(
          home: FluxScaffold(
            body: IconTheme(
              data: const IconThemeData(color: Color(0x80426282), opacity: .38),
              child: MetaversePluginIcon(icons: icons, name: 'missing_icon'),
            ),
          ),
        ),
      );
      final fallback = tester.widget<AppIcon>(find.byType(AppIcon));
      expect(fallback.icon, AppIcons.plugin);
      // 透明度交由 AppIcon 合成，插件回退只传原始颜色。
      expect(fallback.color, const Color(0x80426282));

      // 2. 位于 tight 44x44 容器内仍保持 size: 22 居中，不被撑满
      await tester.pumpWidget(
        AppWindow(
          home: FluxScaffold(
            body: Center(
              child: SizedBox.square(
                dimension: 44,
                child: MetaversePluginIcon(
                  icons: icons,
                  name: 'star',
                  size: 22,
                ),
              ),
            ),
          ),
        ),
      );
      expect(
        tester.getSize(
          find.byWidgetPredicate((w) => w is ScalableImageWidget),
        ),
        const Size(22, 22),
      );

      // 3. 多色图标在禁用态 opacity < 1 时应用 Opacity
      await tester.pumpWidget(
        AppWindow(
          home: FluxScaffold(
            body: IconTheme(
              data: const IconThemeData(size: 20, opacity: 0.38),
              child: MetaversePluginIcon(icons: icons, name: 'local:badge'),
            ),
          ),
        ),
      );
      expect(
        tester.getSize(
          find.byWidgetPredicate((w) => w is ScalableImageWidget),
        ),
        const Size(20, 20),
      );
      final opacityWidget = tester.widget<Opacity>(find.byType(Opacity));
      expect(opacityWidget.opacity, closeTo(0.38, 0.001));
    });

    testWidgets('RFW IconButton 选中态切换 filledSvg', (tester) async {
      final icons = MetaversePluginIconSet.parse({
        'star': {
          'svg': _starOutlineSvg,
          'filledSvg': _starFilledSvg,
          'monochrome': true,
        },
      });
      final data = DynamicContent({'selected': false});
      final runtime = Runtime()
        ..update(
          metaverseWidgetLibraryName,
          createMetaverseWidgetLibrary(
            loadImage: (_) async => Uint8List(0),
            icons: icons,
          ),
        )
        ..update(
          metaversePluginLibraryName,
          parseLibraryFile(
            'import fluxdo; widget Test = IconButton('
            'icon: "star", selected: data.selected, onPressed: event "tap" {});',
          ),
        );
      addTearDown(runtime.dispose);

      await tester.pumpWidget(
        AppWindow(
          home: FluxScaffold(
            body: RemoteWidget(
              runtime: runtime,
              widget: const FullyQualifiedWidgetName(
                metaversePluginLibraryName,
                'Test',
              ),
              data: data,
              onEvent: (_, _) {},
            ),
          ),
        ),
      );

      final iconNormal = tester.widget<MetaversePluginIcon>(
        find.byType(MetaversePluginIcon),
      );
      expect(iconNormal.filled, isFalse);

      data.update('selected', true);
      await tester.pump();

      final iconSelected = tester.widget<MetaversePluginIcon>(
        find.byType(MetaversePluginIcon),
      );
      expect(iconSelected.filled, isTrue);
    });
  });
}
