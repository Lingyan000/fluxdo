import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/constants.dart';
import 'package:fluxdo/services/app_logger.dart';
import 'package:fluxdo/services/eruda_settings_service.dart';
import 'package:fluxdo/services/webview_compat.dart';
import 'package:fluxdo/services/webview_settings.dart';

import '../support/browser_test_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const base = WebViewCompat.apis;
  const maps = WebViewCompat.importMaps;
  const reporter = 'assets/polyfill/error-reporter.js';
  const console = 'assets/polyfill/eruda.js';
  final eruda = ErudaSettingsService.instance.notifier;
  final reads = <String>[];

  List<String> sources({bool discourse = false, bool reportErrors = true}) =>
      WebViewSettings.initialScripts(
        discourse: discourse,
        reportErrors: reportErrors,
      ).map((s) => s.source).toList();

  setUp(() {
    WebViewSettings.resetPolyfillForTesting();
    final previousVerbose = AppLogger.verboseNotifier.value;
    final previousEruda = eruda.value;
    addTearDown(() {
      WebViewSettings.resetPolyfillForTesting();
      AppLogger.setVerbose(previousVerbose);
      eruda.value = previousEruda;
    });
    reads.clear();
    AppLogger.setVerbose(false);
    eruda.value = false;
    WebViewSettings.debugWebViewVersionReader = () async => null;
    WebViewSettings.debugPolyfillAssetLoader = (path) async {
      reads.add(path);
      return path;
    };
  });

  test('论坛脚本按内核支持范围选择，版本不明时交给脚本检查能力', () {
    for (final os in [TargetPlatform.android, TargetPlatform.windows]) {
      WebViewCompat plan(int major) =>
          WebViewCompat.forVersion(os, '$major.0.0.0');
      expect(plan(88).assets, [base, maps]);
      expect(plan(89).assets, [base]);
      expect(plan(109).assets, [base]);
      expect(plan(118).assets, [base]);
      expect(plan(119).assets, isEmpty);
      expect(plan(133).assets, isEmpty);
      expect(plan(158).assets, isEmpty);
      expect(WebViewCompat.forVersion(os, '140.0').assets, [base, maps]);
    }
    for (final os in [TargetPlatform.iOS, TargetPlatform.macOS]) {
      WebViewCompat plan(String version) =>
          WebViewCompat.forVersion(os, version);
      expect(plan('15.7').assets, [base, maps]);
      expect(plan('16.3.9').assets, [base, maps]);
      expect(plan('16.4').assets, [base]);
      expect(plan('16.6.1').assets, [base]);
      expect(plan('16.7').assets, isEmpty);
      expect(plan('17.4').assets, isEmpty);
      expect(plan('26.0').assets, isEmpty);
      expect(plan('605.1.15').assets, [base, maps]);
    }
    for (final os in TargetPlatform.values) {
      for (final invalid in [null, '', 'Chrome/150.0.0.0', '26.x', '140']) {
        expect(WebViewCompat.forVersion(os, invalid).assets, [base, maps]);
      }
    }
    expect(WebViewCompat.forVersion(TargetPlatform.linux, '26.0').assets, [
      base,
      maps,
    ]);
  });

  test('普通文档不读取版本或兼容资源，现代论坛文档并发查询一次即可空脚本就绪', () async {
    final version = Completer<String?>();
    var queries = 0;
    WebViewSettings.debugWebViewVersionReader = () {
      queries++;
      return version.future;
    };
    await WebViewSettings.preloadScripts();
    expect(queries, 0);
    expect(sources(), isEmpty);
    final loading = Future.wait(
      List.generate(4, (_) => WebViewSettings.preloadScripts(discourse: true)),
    );
    expect(() => sources(discourse: true), throwsStateError);
    expect(sources(), isEmpty);
    version.complete('158.0.8127.92');
    await loading;
    await WebViewSettings.preloadScripts(discourse: true);
    expect(queries, 1);
    expect(reads, isEmpty);
    expect(sources(discourse: true), isEmpty);
  });

  testWidgets('超时走能力检查，迟到的版本不改变已准备好的资源', (tester) async {
    final version = Completer<String?>();
    WebViewSettings.debugWebViewVersionReader = () => version.future;
    final loading = WebViewSettings.preloadScripts(discourse: true);
    await tester.pump(const Duration(seconds: 1));
    await loading;
    version.complete('158.0.8127.92');
    await tester.pump();
    expect(reads, [base, maps]);
    expect(sources(discourse: true), [contains(base), contains(maps)]);
    expect(sources(), isEmpty);
  });

  test('无法查询版本时合并资源读取，必需补丁失败不干扰其他页面，重试仅补缺失项', () async {
    WebViewSettings.debugWebViewVersionReader = () => throw StateError('不可用');
    WebViewSettings.debugPolyfillAssetLoader = (path) async {
      final retry = reads.contains(path);
      reads.add(path);
      if (path == maps && !retry) return '';
      return path;
    };
    await Future.wait(
      List.generate(4, (_) => WebViewSettings.preloadScripts(discourse: true)),
    );
    expect(reads, [base, maps]);
    expect(() => sources(discourse: true), throwsStateError);
    expect(sources(), isEmpty);
    await WebViewSettings.preloadScripts(discourse: true);
    expect(reads, [base, maps, maps]);
    expect(sources(discourse: true), [contains(base), contains(maps)]);
  });

  test('调试开关不启用兼容包，探针先于论坛补丁执行，未注册接收器的页面跳过回传', () async {
    await WebViewSettings.preloadScripts();
    final controller = BrowserTestController();
    WebViewSettings.registerJsErrorReporter(controller.wrapped);
    expect(controller.handlers, isEmpty);
    eruda.value = true;
    await WebViewSettings.preloadScripts();
    expect(sources(), [console]);
    AppLogger.setVerbose(true);
    await WebViewSettings.preloadScripts();
    expect(reads, [console, reporter]);
    expect(sources(), [reporter, console]);
    final previous = WebViewSettings.initialScripts();
    for (final script in previous) {
      expect(script.injectionTime, UserScriptInjectionTime.AT_DOCUMENT_START);
      expect(script.forMainFrameOnly, isTrue);
    }
    WebViewSettings.registerJsErrorReporter(controller.wrapped);
    expect(controller.handlers.keys, ['onWebViewJsError']);
    expect(sources(reportErrors: false), [console]);
    await WebViewSettings.preloadScripts(discourse: true);
    expect(sources(discourse: true), [
      reporter,
      contains(base),
      contains(maps),
      console,
    ]);
    expect(sources(discourse: true, reportErrors: false), [
      contains(base),
      contains(maps),
      console,
    ]);
    eruda.value = false;
    expect(sources(), [reporter]);
    AppLogger.setVerbose(false);
    expect(sources(), isEmpty);
    expect(previous.map((s) => s.source), [reporter, console]);
  });

  test('并发预热按脚本合并，开关变化时过期结果不覆盖新控制台', () async {
    final old = Completer<String>();
    final fresh = Completer<String>();
    WebViewSettings.debugPolyfillAssetLoader = (path) {
      reads.add(path);
      return reads.length == 1 ? old.future : fresh.future;
    };
    eruda.value = true;
    final first = WebViewSettings.preloadScripts();
    final concurrent = WebViewSettings.preloadScripts();
    eruda.value = false;
    eruda.value = true;
    final second = WebViewSettings.preloadScripts();
    fresh.complete('new');
    await second;
    old.complete('stale');
    await Future.wait([first, concurrent]);
    expect(reads, [console, console]);
    expect(sources(), ['new']);
  });

  test('可选资源失败不影响已就绪的论坛文档，下一次只重试失败的资源', () async {
    eruda.value = true;
    AppLogger.setVerbose(true);
    WebViewSettings.debugWebViewVersionReader = () async => '109.0.5414.123';
    WebViewSettings.debugPolyfillAssetLoader = (path) async {
      final failedOnce = reads.contains(console);
      reads.add(path);
      if (path == console && !failedOnce) throw StateError('测试读取失败');
      return path;
    };
    await WebViewSettings.preloadScripts(discourse: true);
    expect(sources(discourse: true), [reporter, contains(base)]);
    await WebViewSettings.preloadScripts(discourse: true);
    expect(reads, unorderedEquals([base, reporter, console, console]));
    expect(sources(discourse: true), [reporter, contains(base), console]);
  });

  test('实际资源只适配论坛主文档，保留原生模块和跨域请求，启动后恢复 CSS 检测', () async {
    WebViewSettings.debugPolyfillAssetLoader = null;
    AppLogger.setVerbose(true);
    eruda.value = true;
    await WebViewSettings.preloadScripts(discourse: true);
    final scripts = sources(discourse: true);
    expect(scripts, hasLength(4));
    expect(scripts[0], contains('onWebViewJsError'));
    expect(scripts[1], contains('core-js'));
    expect(scripts[1], isNot(contains('importShim')));
    expect(scripts[2], contains('importShim'));
    expect(scripts[3], contains('__fluxdoErudaInited'));
    await _runProbe('''
const origin = ${jsonEncode(Uri.parse(AppConstants.baseUrl).origin)};
const scripts = ${jsonEncode(scripts.sublist(1, 3))};
$_probe
''');
  });

  test('缺少模块映射时等到首个根节点才启用加载器，原生支持时不监听或改写文档', () async {
    final entry = await File('tools/polyfill-bundle/src/importmaps.js')
        .readAsString();
    await _runProbe('const entry = ${jsonEncode(entry)};\n$_importMapsProbe');
  });
}

Future<void> _runProbe(String source) async {
  final folder = await Directory.systemTemp.createTemp('webview-compat-');
  try {
    final file = File('${folder.path}/probe.cjs');
    await file.writeAsString(source);
    final result = await Process.run('node', [file.path]);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
  } finally {
    await folder.delete(recursive: true);
  }
}

const _importMapsProbe = r'''
const vm = require('node:vm');
const assert = require('node:assert/strict');
function check(native, hasRoot, hasHead) {
  let notify, loads = 0;
  const head = {};
  const root = {insertBefore(el) { assert.equal(document.head, null); document.head = el; }};
  const document = {
    head: hasHead ? head : null,
    documentElement: hasRoot ? root : null,
    createElement(tag) { assert.equal(tag, 'head'); return head; },
  };
  vm.runInNewContext(entry, {
    document, HTMLScriptElement: native ? {supports: () => true} : {},
    MutationObserver: class {
      constructor(fn) { notify = fn; }
      observe(target, options) { assert.equal(target, document); assert.ok(options.childList); }
      disconnect() { notify = undefined; }
    },
    require(name) {
      assert.equal(name, 'es-module-shims');
      assert.equal(notify, undefined);
      assert.equal(document.head, head);
      loads++;
    }
  });
  if (!native && !hasRoot) {
    notify(); // 仅插入 doctype
    assert.equal(loads, 0);
    document.documentElement = root;
    notify();
  }
  assert.equal(notify, undefined);
  assert.equal(loads, native ? 0 : 1);
  assert.equal(document.head, native && !hasHead ? null : head);
}
check(true, false, false);
check(true, true, false);
check(false, false, false);
check(false, true, false);
check(false, true, true);
''';

const _probe = r'''
const vm = require('node:vm');
const assert = require('node:assert/strict');
const aspect = 'aspect-ratio: 1';
const relative = '(color: hsl(from white h s l))';
const rows = '(grid-template-rows: subgrid)';
function scenario({legacy = false, external = false, child = false, complete = false, interrupted = false} = {}) {
  const top = {};
  const window = child ? {top} : top;
  top.top = top;
  const supports = query => !legacy || query === aspect;
  const CSS = {supports};
  const create = () => ({});
  const attr = () => {};
  const Element = {prototype: {setAttribute:attr}};
  let restore;
  const document = {
    readyState: complete ? 'complete' : 'loading',
    createElement: create,
    addEventListener(name, fn) {assert.equal(name, 'DOMContentLoaded'); restore = fn;},
    removeEventListener(name, fn) {assert.equal(fn, restore); restore = undefined;},
  };
  const context = vm.createContext({
    CSS, Element, document, window, location:{origin:external ? origin+'.invalid' : origin},
    HTMLScriptElement:{supports:type => type === 'importmap'},
  });
  const run = source => vm.runInContext(source, context);
  if (legacy) run('delete Array.prototype.toSorted; delete Object.hasOwn; delete String.prototype.at');
  for (const source of scripts) run(source);
  assert.equal(Element.prototype.setAttribute, attr);
  assert.equal(document.createElement, create);
  assert.equal(Object.hasOwn(window, 'unsupportedBrowser'), false);
  assert.equal(Object.hasOwn(context, 'importShim'), false);
  if (!legacy || external || child) {
    assert.equal(CSS.supports, supports);
    assert.equal(run('typeof Array.prototype.toSorted'), legacy?'undefined':'function');
    assert.equal(Object.hasOwn(context, '__core-js_shared__'), false);
    return;
  }
  assert.equal(run('[4,2].toSorted((a,b)=>a-b)[0]'), 2);
  assert.equal(run("Object.hasOwn({a:1},'a') && 'xy'.at(-1)==='y'"), true);
  assert.equal(CSS.supports(relative), false);
  assert.equal(CSS.supports(rows), false);
  if (!complete) {
    assert.equal(CSS.supports(aspect), true);
    if (interrupted) {
      assert.equal(CSS.supports('display', 'grid'), false);
      assert.equal(CSS.supports(relative), false);
      assert.equal(CSS.supports(rows), false);
      restore();
    } else {
      assert.equal(CSS.supports(relative), true);
      assert.equal(CSS.supports(rows), true);
    }
    assert.equal(restore, undefined);
  }
  assert.equal(CSS.supports, supports);
  assert.equal(CSS.supports(rows), false);
}
scenario();
scenario({legacy:true});
scenario({legacy:true, interrupted:true});
scenario({legacy:true, complete:true});
scenario({legacy:true, external:true});
scenario({legacy:true, child:true});
''';
