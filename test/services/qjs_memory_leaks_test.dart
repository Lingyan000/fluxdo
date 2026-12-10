// 本文件定向验证 package:qjs 内部 C/FFI 边界（如 fromPointer / fromABI / ptr / handle）的内存安全。
// ignore_for_file: invalid_use_of_internal_member

import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qjs/qjs.dart';
import 'package:qjs/qjs.g.dart';

final class _MapHostObject extends JSHostObject {
  _MapHostObject(this._entries);

  final Map<String, double> _entries;

  @override
  JSValue get(JSRuntime rt, JSPropNameId name) {
    final value = _entries[name.string];
    return value == null ? JSValue.undefined(rt) : JSValue.number(rt, value);
  }

  @override
  void set(JSRuntime rt, JSPropNameId name, JSValue value) {
    if (value.isNumber) {
      _entries[name.string] = value.asNumber;
    }
  }

  @override
  List<JSPropNameId> getPropertyNames(JSRuntime rt) => [
    for (final key in _entries.keys) JSPropNameId.fromString(rt, key),
  ];

  @override
  bool has(JSRuntime rt, JSPropNameId name) =>
      _entries.containsKey(name.string);
}

final class _MixedSourceHostObject extends JSHostObject {
  _MixedSourceHostObject(this._atomProp, this._valueProp);

  final JSPropNameId _atomProp;
  final JSPropNameId _valueProp;

  @override
  JSValue get(JSRuntime rt, JSPropNameId name) => JSValue.number(rt, 1);

  @override
  void set(JSRuntime rt, JSPropNameId name, JSValue value) {}

  @override
  List<JSPropNameId> getPropertyNames(JSRuntime rt) => [
    _atomProp,
    _valueProp,
  ];
}

final class _ReleasedKeyHostObject extends JSHostObject {
  @override
  JSValue get(JSRuntime rt, JSPropNameId name) => JSValue.undefined(rt);

  @override
  void set(JSRuntime rt, JSPropNameId name, JSValue value) {}

  @override
  List<JSPropNameId> getPropertyNames(JSRuntime rt) {
    final jsStr = JSString.fromString(rt, 'stale_key', attachFinalizer: false);
    jsStr.jsPointer.release();
    return [JSPropNameId(jsStr.jsPointer)];
  }
}

final class _NullPointerKeyHostObject extends JSHostObject {
  @override
  JSValue get(JSRuntime rt, JSPropNameId name) => JSValue.undefined(rt);

  @override
  void set(JSRuntime rt, JSPropNameId name, JSValue value) {}

  @override
  List<JSPropNameId> getPropertyNames(JSRuntime rt) => [
    JSPropNameId.fromString(rt, 'valid_before_null'),
    JSPropNameId.fromABI(
      rt,
      Struct.create<QJSABIPropNameID>()..pointer = nullptr,
      attachFinalizer: false,
    ),
  ];
}

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      break;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void _spawnUnreleasedPreparedAndDestroyRuntime(int count) {
  final shortRt = JSRuntime.create();
  for (var i = 0; i < count; i++) {
    shortRt.prepareJavaScript('(() => $i * 2)()');
  }
  shortRt.release();
}

void _isolateLifecycleWorker(SendPort reply) {
  final rt = JSRuntime.create(
    const JSRuntimeConfig(microtaskQueue: true),
  );
  try {
    final host = JSObject.createFromHostObject(
      rt,
      _MapHostObject({'alpha': 7}),
    );
    rt.global['host'] = host.asValue;

    final hasAlpha = rt.evaluateJavascript("'alpha' in host");
    final hasBeta = rt.evaluateJavascript("'beta' in host");
    final keys = rt.evaluateJavascript("Object.keys(host).join(',')");
    final okHost =
        hasAlpha.asBoolean && !hasBeta.asBoolean && keys.asDartString == 'alpha';
    hasAlpha.release();
    hasBeta.release();
    keys.release();
    host.jsPointer.release();

    var rejectionSeen = false;
    rt.onUnhandledRejection = (promise, reason, isHandled) {
      if (!isHandled && reason.isString && reason.asDartString == 'boom') {
        rejectionSeen = true;
      }
      promise.release();
      reason.release();
    };
    rt.evaluateJavascript("Promise.reject('boom')").release();
    rt.drainMicrotasks();

    final ab1 = JSArrayBuffer.create(rt, 64);
    ab1.writeBytes(Uint8List.fromList([42]));
    final ab2 = JSArrayBuffer.fromBytes(rt, Uint8List.fromList([1, 2, 3]));
    final okBuf = ab1.data[0] == 42 && ab2.data[2] == 3;
    ab1.jsPointer.release();
    ab2.jsPointer.release();

    reply.send((okHost: okHost, rejectionSeen: rejectionSeen, okBuf: okBuf));
  } finally {
    rt.release();
  }
}

void main() {
  test('atom 与 value 来源属性访问、比较、枚举及函数命名不泄漏 JSAtom', () {
    final rt = JSRuntime.create(
      const JSRuntimeConfig(memoryLimit: 64 * 1024 * 1024),
    );
    addTearDown(rt.release);

    // 预热基础对象并采样基线 atom 数。
    final warmup = JSObject.create(rt);
    warmup.jsPointer.release();
    rt.runGC();
    final baselineAtoms = rt.memoryUsage.atomCount;

    final badObj = rt.evaluateJavascript(
      '({ toString() { throw new Error("bad_key"); } })',
    );
    final badProp = Struct.create<QJSABIPropNameID>()
      ..pointer = badObj.jsPointer!.handle;

    const iterations = 400;
    for (var i = 0; i < iterations; i++) {
      final key = 'dyn_val_key_$i';
      final atomKey = 'dyn_atom_key_$i';

      final strA = JSString.fromString(rt, key, attachFinalizer: false);
      final strB = JSString.fromString(rt, key, attachFinalizer: false);
      final atomKeyStr = JSString.fromString(
        rt,
        atomKey,
        attachFinalizer: false,
      );
      final atomRaw = qjs_propnameid_create_from_string(rt.ptr, strA.ptr);
      final atomHandle = rt.unwrapManagedPtr(atomRaw.ptr_or_error);
      final hostAtomRaw = qjs_propnameid_create_from_string(
        rt.ptr,
        atomKeyStr.ptr,
      );
      final hostAtomHandle = rt.unwrapManagedPtr(hostAtomRaw.ptr_or_error);

      final atomProp = JSPropNameId.fromABI(
        rt,
        Struct.create<QJSABIPropNameID>()..pointer = atomHandle,
        attachFinalizer: false,
      );
      final hostAtomProp = JSPropNameId.fromABI(
        rt,
        Struct.create<QJSABIPropNameID>()..pointer = hostAtomHandle,
        attachFinalizer: false,
      );
      final valuePropA = JSPropNameId.fromABI(
        rt,
        Struct.create<QJSABIPropNameID>()..pointer = strA.jsPointer.handle,
        attachFinalizer: false,
      );
      final valuePropB = JSPropNameId.fromABI(
        rt,
        Struct.create<QJSABIPropNameID>()..pointer = strB.jsPointer.handle,
        attachFinalizer: false,
      );

      final obj = JSObject.create(rt);
      try {
        // value 来源属性读写与存在检查。
        obj.setPropertyFromPropNameId(
          valuePropA,
          JSValue.number(rt, i.toDouble()),
        );
        expect(obj.hasPropertyFromPropNameId(valuePropA), isTrue);
        final got = obj.getPropertyFromPropNameId(valuePropA);
        expect(got.asNumber, i.toDouble());
        got.release();

        // 双侧 atom / value 比较（含右侧转换抛错不泄漏左侧 atom）。
        expect(atomProp.equals(valuePropA), isTrue);
        expect(valuePropA.equals(atomProp), isTrue);
        expect(valuePropA.equals(valuePropB), isTrue);
        expect(
          qjs_managed_pointer_strict_equals(
            rt.ptr,
            atomHandle,
            strA.jsPointer.handle,
          ),
          isTrue,
        );
        expect(qjs_propnameid_equals(rt.ptr, valuePropA.ptr, badProp), isFalse);
        expect(qjs_propnameid_equals(rt.ptr, badProp, valuePropA.ptr), isFalse);
        expect(
          qjs_managed_pointer_strict_equals(
            rt.ptr,
            atomHandle,
            badObj.jsPointer!.handle,
          ),
          isFalse,
        );

        // value 来源克隆、转 UTF-8、转 UTF-16。
        final cloned = qjs_propnameid_clone(rt.ptr, valuePropA.ptr);
        expect(cloned.pointer, isNot(nullptr));
        final clonedView = JSPropNameId.fromABI(
          rt,
          cloned,
          attachFinalizer: false,
        );
        expect(clonedView.string, key);
        qjs_pointer_release(cloned.pointer);

        final utf8Ptr = qjs_propnameid_to_utf8(rt.ptr, valuePropA.ptr);
        expect(utf8Ptr, isNot(nullptr));
        try {
          expect(utf8Ptr.cast<Utf8>().toDartString(), key);
        } finally {
          qjs_free(utf8Ptr.cast());
        }
        expect(valuePropA.string, key);

        // 宿主函数名传入 value 来源 PropNameID。
        final fnRes = qjs_function_create_from_host(
          rt.ptr,
          valuePropA.ptr,
          0,
          nullptr,
          nullptr,
          nullptr,
        );
        final fnHandle = rt.unwrapManagedPtr(fnRes.ptr_or_error);
        final fnVal = JSValue.fromABI(
          rt,
          Struct.create<QJSABIValue>()
            ..kind = QJSABIValueKind.QJSABIValueKindObject
            ..data.pointer = fnHandle,
          attachFinalizer: false,
        );
        final fnName = fnVal.asObject['name'];
        expect(fnName.asDartString, key);
        fnName.release();
        fnVal.release();

        // HostObject 混合 atom/value 键枚举（命中 host_object_get_own_property_names）。
        final host = JSObject.createFromHostObject(
          rt,
          _MixedSourceHostObject(hostAtomProp, valuePropA),
        );
        rt.global['__tmpHost'] = host.asValue;
        final keysVal = rt.evaluateJavascript('Object.keys(__tmpHost).join(",")');
        expect(keysVal.asDartString, '$atomKey,$key');
        keysVal.release();
        rt.evaluateJavascript('delete globalThis.__tmpHost').release();
        host.jsPointer.release();
      } finally {
        obj.jsPointer.release();
        qjs_pointer_release(hostAtomHandle);
        qjs_pointer_release(atomHandle);
        atomKeyStr.jsPointer.release();
        strA.jsPointer.release();
        strB.jsPointer.release();
      }
    }

    // 命中无 has_cb 时走 get_own_keys_cb 的 host_object_has_own_key（C 侧 L642）。
    final hasKeyStr = JSString.fromString(
      rt,
      'dyn_no_has_cb_key',
      attachFinalizer: false,
    );
    final getOwnKeysCallable =
        NativeCallable<QJSABIHostObjectGetOwnKeysFunction>.isolateLocal((
          Pointer<Void> userData,
          Pointer<QJSABIRuntime> runtime,
        ) {
          final props = calloc<QJSABIPropNameID>(1);
          try {
            props[0].pointer = hasKeyStr.jsPointer.handle;
            final list = qjs_propnameid_list_create(props, 1);
            return Struct.create<QJSABIPropNameIDListPtrOrError>()
              ..ptr_or_error = list.address;
          } finally {
            calloc.free(props);
          }
        })..keepIsolateAlive = false;
    try {
      final hostRes = qjs_object_create_from_host_object(
        rt.ptr,
        nullptr,
        nullptr,
        nullptr,
        getOwnKeysCallable.nativeFunction,
        nullptr,
        nullptr,
      );
      final hostHandle = rt.unwrapManagedPtr(hostRes.ptr_or_error);
      final rawHostVal = JSValue.fromABI(
        rt,
        Struct.create<QJSABIValue>()
          ..kind = QJSABIValueKind.QJSABIValueKindObject
          ..data.pointer = hostHandle,
        attachFinalizer: false,
      );
      rt.global['__rawHost'] = rawHostVal;
      final present = rt.evaluateJavascript("'dyn_no_has_cb_key' in __rawHost");
      final missing = rt.evaluateJavascript("'missing_key' in __rawHost");
      expect(present.asBoolean, isTrue);
      expect(missing.asBoolean, isFalse);
      present.release();
      missing.release();
      rt.evaluateJavascript('delete globalThis.__rawHost').release();
      rawHostVal.release();
    } finally {
      getOwnKeysCallable.close();
      hasKeyStr.jsPointer.release();
    }

    badObj.release();

    // 验证转换失败未残留脏异常影响后续执行。
    final probe = rt.evaluateJavascript('40 + 2');
    expect(probe.asNumber, 42);
    probe.release();

    // 两次 GC 排空延迟释放并回收全部临时 atom。
    rt.runGC();
    rt.runGC();
    final afterAtoms = rt.memoryUsage.atomCount;
    expect(
      afterAtoms - baselineAtoms,
      lessThan(50),
      reason: '400 次动态 value 来源 atom 操作后不应遗留线性增长的 JSAtom',
    );
  });

  test('超大 UTF-16 字符串与 PropNameId 读取后立即释放，不滞留至 runtime 销毁', () {
    final rt = JSRuntime.create(
      const JSRuntimeConfig(memoryLimit: 64 * 1024 * 1024),
    );
    addTearDown(rt.release);

    // 预热并采样基线内存。
    rt.evaluateJavascript('1 + 1').release();
    rt.runGC();
    final baselineMalloc = rt.memoryUsage.mallocSize;
    final baselineStrSize = rt.memoryUsage.stringSize;

    // 空字符串读取边界（UTF-16 指针非空但 length == 0 也必须正确释放）。
    final emptyStr = JSString.fromString(rt, '', attachFinalizer: false);
    expect(emptyStr.string, '');
    emptyStr.jsPointer.release();

    // 2,000,000 个非 ASCII 字符 ≈ 4MB UTF-16 缓冲。
    final bigVal = rt.evaluateJavascript("'测'.repeat(2000000)");
    final text = bigVal.asDartString;
    expect(text.length, 2000000);
    expect(text.codeUnitAt(0), '测'.codeUnitAt(0));
    expect(text.codeUnitAt(text.length - 1), '测'.codeUnitAt(0));
    bigVal.release();

    // 1,000,000 个非 ASCII 字符属性名 ≈ 2MB UTF-16 缓冲。
    final bigPropStr = JSString.fromString(
      rt,
      '键' * 1000000,
      attachFinalizer: false,
    );
    final propRes = qjs_propnameid_create_from_string(rt.ptr, bigPropStr.ptr);
    bigPropStr.jsPointer.release();
    final propHandle = rt.unwrapManagedPtr(propRes.ptr_or_error);
    try {
      final bigProp = JSPropNameId.fromABI(
        rt,
        Struct.create<QJSABIPropNameID>()..pointer = propHandle,
        attachFinalizer: false,
      );
      final propText = bigProp.string;
      expect(propText.length, 1000000);
      expect(propText.codeUnitAt(0), '键'.codeUnitAt(0));
    } finally {
      qjs_pointer_release(propHandle);
    }

    rt.runGC();
    rt.runGC();

    final afterUsage = rt.memoryUsage;
    expect(
      afterUsage.mallocSize - baselineMalloc,
      lessThan(512 * 1024),
      reason: '读取 4MB UTF-16 字符串并释放后不应在 temp_string_buf 中滞留内存',
    );
    expect(
      afterUsage.stringSize - baselineStrSize,
      lessThan(512 * 1024),
      reason: '释放大字符串后 QuickJS stringSize 应回落至基线附近',
    );

    // 验证旧借用 ABI 仍保持向后兼容。
    final legacy = JSString.fromString(rt, 'legacy_兼容', attachFinalizer: false);
    try {
      final raw = qjs_string_get_data(rt.ptr, legacy.ptr);
      expect(raw.data, isNot(nullptr));
      expect(raw.length, 'legacy_兼容'.length);
      expect(
        String.fromCharCodes(raw.data.cast<Uint16>().asTypedList(raw.length)),
        'legacy_兼容',
      );
    } finally {
      legacy.jsPointer.release();
    }
  });

  test('JSArrayBuffer create 与 fromBytes 走引擎自有存储并校验前置参数', () {
    final rt = JSRuntime.create(
      const JSRuntimeConfig(memoryLimit: 64 * 1024 * 1024),
    );
    addTearDown(rt.release);

    rt.runGC();
    final baselineMalloc = rt.memoryUsage.mallocSize;

    // 0 字节与常规 create 零初始化。
    final zeroAb = JSArrayBuffer.create(rt, 0);
    expect(zeroAb.byteLength, 0);
    expect(zeroAb.data, isEmpty);
    zeroAb.jsPointer.release();

    final ab = JSArrayBuffer.create(rt, 16);
    expect(ab.byteLength, 16);
    expect(ab.data.every((b) => b == 0), isTrue);
    ab.writeBytes(Uint8List.fromList([0x7A]), offset: 3);
    rt.global['__buf'] = ab.asValue;
    final jsByte = rt.evaluateJavascript('new Uint8Array(__buf)[3]');
    expect(jsByte.asNumber, 0x7A);
    jsByte.release();
    rt.evaluateJavascript('delete globalThis.__buf').release();
    ab.jsPointer.release();

    // fromBytes 拷贝且隔离 Dart 源数组；支持空 Uint8List。
    final emptyFromBytes = JSArrayBuffer.fromBytes(rt, Uint8List(0));
    expect(emptyFromBytes.byteLength, 0);
    emptyFromBytes.jsPointer.release();

    final source = Uint8List.fromList([10, 20, 30, 40]);
    final copied = JSArrayBuffer.fromBytes(rt, source);
    source[0] = 99;
    expect(copied.byteLength, 4);
    expect(copied.data, orderedEquals([10, 20, 30, 40]));
    copied.jsPointer.release();

    // 4MB 缓冲区由 QuickJS 引擎自有存储分配并计入引擎统计，释放后立即回落。
    final largeAb = JSArrayBuffer.create(rt, 4 * 1024 * 1024);
    expect(
      rt.memoryUsage.mallocSize - baselineMalloc,
      greaterThan(3 * 1024 * 1024),
    );
    largeAb.jsPointer.release();
    rt.runGC();
    rt.runGC();
    expect(
      rt.memoryUsage.mallocSize - baselineMalloc,
      lessThan(512 * 1024),
    );

    // 负大小抛 RangeError。
    expect(() => JSArrayBuffer.create(rt, -1), throwsRangeError);

    // 已释放 runtime 先校验存活，不分配内存。
    final releasedRt = JSRuntime.create()..release();
    expect(() => JSArrayBuffer.create(releasedRt, 8), throwsStateError);
    expect(
      () => JSArrayBuffer.fromBytes(releasedRt, Uint8List(4)),
      throwsStateError,
    );
  });

  test('JSArrayBuffer.fromPointer 正常释放、入 C 前回滚与入 C 后失败均恰释放一次', () async {
    final rt = JSRuntime.create(
      const JSRuntimeConfig(memoryLimit: 64 * 1024 * 1024),
    );
    addTearDown(rt.release);

    // 1) 正常创建与释放：onRelease 经异步 listener 触发恰一次。
    final normalPtr = calloc<Uint8>(32);
    var normalReleaseCount = 0;
    final ab = JSArrayBuffer.fromPointer(
      rt,
      normalPtr,
      32,
      onRelease: () {
        normalReleaseCount++;
        calloc.free(normalPtr);
      },
    );
    ab.writeBytes(Uint8List.fromList([0x55]));
    expect(ab.data[0], 0x55);
    ab.jsPointer.release();
    rt.runGC();
    await _waitUntil(() => normalReleaseCount > 0);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(normalReleaseCount, 1);

    // 2) 入 C 之前失败：由 Dart 侧同步回滚恰一次。
    final releasedRt = JSRuntime.create()..release();
    final closedPtr = calloc<Uint8>(8);
    var closedReleaseCount = 0;
    expect(
      () => JSArrayBuffer.fromPointer(
        releasedRt,
        closedPtr,
        8,
        onRelease: () {
          closedReleaseCount++;
          calloc.free(closedPtr);
        },
      ),
      throwsStateError,
    );
    expect(closedReleaseCount, 1);

    final negPtr = calloc<Uint8>(8);
    var negReleaseCount = 0;
    expect(
      () => JSArrayBuffer.fromPointer(
        rt,
        negPtr,
        -1,
        onRelease: () {
          negReleaseCount++;
          calloc.free(negPtr);
        },
      ),
      throwsRangeError,
    );
    expect(negReleaseCount, 1);

    var nullPtrReleaseCount = 0;
    expect(
      () => JSArrayBuffer.fromPointer(
        rt,
        nullptr,
        16,
        onRelease: () {
          nullPtrReleaseCount++;
        },
      ),
      throwsArgumentError,
    );
    expect(nullPtrReleaseCount, 1);

    // 3) 进入 C 后失败（超过 QuickJS 2GB 上限触发 RangeError）：
    //    C 已触发 release_cb，Dart 绝不可额外释放，最终释放计数恰为 1。
    final failedPtr = calloc<Uint8>(16);
    var failedReleaseCount = 0;
    try {
      JSArrayBuffer.fromPointer(
        rt,
        failedPtr,
        0x80000000,
        onRelease: () {
          failedReleaseCount++;
          calloc.free(failedPtr);
        },
      );
      fail('超过 2GB 的外部 ArrayBuffer 应由 QuickJS 拒绝');
    } on JSException catch (error) {
      error.value.release();
    }
    await _waitUntil(() => failedReleaseCount > 0);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(failedReleaseCount, 1);

    // 4) nullptr 且 size == 0：C 侧安全走空自有缓冲并恰调用一次 release_cb。
    var zeroNullReleaseCount = 0;
    final zeroNullAb = JSArrayBuffer.fromPointer(
      rt,
      nullptr,
      0,
      onRelease: () {
        zeroNullReleaseCount++;
      },
    );
    expect(zeroNullAb.byteLength, 0);
    zeroNullAb.jsPointer.release();
    rt.runGC();
    await _waitUntil(() => zeroNullReleaseCount > 0);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(zeroNullReleaseCount, 1);
  });

  test('HostObject.getPropertyNames 读取已释放 key 抛错时安全释放临时数组', () {
    final rt = JSRuntime.create();
    addTearDown(rt.release);

    final host = JSObject.createFromHostObject(rt, _ReleasedKeyHostObject());
    rt.global['brokenHost'] = host.asValue;

    final allocBefore = debugHostObjectGetOwnKeysAllocBalance;
    for (var i = 0; i < 64; i++) {
      try {
        rt.evaluateJavascript('Object.keys(brokenHost)').release();
        fail('应抛出包含已释放 JSPointer 错误的 JSException');
      } on JSException catch (error) {
        expect(error.toString(), contains('released JSPointer'));
        error.value.release();
      }
    }
    expect(debugHostObjectGetOwnKeysAllocBalance, allocBefore);

    host.jsPointer.release();
  });

  test('模块导出正常加载与评估异常后 runtime 仍健康可用', () {
    final rt = JSRuntime.create();
    addTearDown(rt.release);

    final modules = JSModules()
      ..host(
        'cfg',
        (rt) => {
          'version': JSValue.number(rt, 3),
          'label': JSValue.string(rt, '测试导出'),
        },
      );
    rt.moduleLoader = modules;

    final ns = rt.evaluateModuleSync('''
      import { version, label } from 'cfg';
      export const summary = label + ':' + version;
    ''');
    final summary = ns['summary'];
    expect(summary.asDartString, '测试导出:3');
    summary.release();
    ns.jsPointer.release();

    try {
      rt.evaluateModuleSync('throw new Error("module_boom");', name: 'bad.js');
      fail('顶层抛错的模块应抛出 JSException');
    } on JSException catch (error) {
      expect(error.toString(), contains('module_boom'));
      error.value.release();
    }

    final check = rt.evaluateJavascript('21 * 2');
    expect(check.asNumber, 42);
    check.release();
  });

  test('同一 isolate 下双 JSRuntime 共存，释放其一不破坏另一者的顶层 NativeCallable', () {
    final rt1 = JSRuntime.create();
    final rt2 = JSRuntime.create();
    addTearDown(() {
      rt1.release();
      rt2.release();
    });

    final host1 = JSObject.createFromHostObject(
      rt1,
      _MapHostObject({'foo': 1}),
    );
    final host2 = JSObject.createFromHostObject(
      rt2,
      _MapHostObject({'bar': 2}),
    );
    rt1.global['host1'] = host1.asValue;
    rt2.global['host2'] = host2.asValue;

    final rt1Rejections = <String>[];
    final rt2Rejections = <String>[];
    rt1.onUnhandledRejection = (promise, reason, isHandled) {
      if (!isHandled && reason.isString) {
        rt1Rejections.add(reason.asDartString);
      }
      promise.release();
      reason.release();
    };
    rt2.onUnhandledRejection = (promise, reason, isHandled) {
      if (!isHandled && reason.isString) {
        rt2Rejections.add(reason.asDartString);
      }
      promise.release();
      reason.release();
    };

    final h1 = rt1.evaluateJavascript("'foo' in host1");
    expect(h1.asBoolean, isTrue);
    h1.release();
    rt1.evaluateJavascript("Promise.reject('r1')").release();
    expect(rt1Rejections, ['r1']);

    // 释放 rt1 后，顶层共享 NativeCallable 仍必须继续服务 rt2。
    host1.jsPointer.release();
    rt1.release();

    final hasBar = rt2.evaluateJavascript("'bar' in host2");
    final hasMissing = rt2.evaluateJavascript("'missing' in host2");
    final keys = rt2.evaluateJavascript("Object.keys(host2).join(',')");
    final updated = rt2.evaluateJavascript('host2.bar = 99; host2.bar');
    expect(hasBar.asBoolean, isTrue);
    expect(hasMissing.asBoolean, isFalse);
    expect(keys.asDartString, 'bar');
    expect(updated.asNumber, 99);
    hasBar.release();
    hasMissing.release();
    keys.release();
    updated.release();

    rt2.evaluateJavascript("Promise.reject('r2')").release();
    expect(rt2Rejections, ['r2']);

    host2.jsPointer.release();
  });

  test('触发 HostObject.has 与 PromiseRejectionTracker 后释放 runtime，子 isolate 自然退出', () async {
    final resultPort = ReceivePort();
    final exitPort = ReceivePort();
    Isolate? isolate;
    try {
      isolate = await Isolate.spawn<SendPort>(
        _isolateLifecycleWorker,
        resultPort.sendPort,
        onExit: exitPort.sendPort,
        debugName: 'qjs-natural-exit-test',
      );

      final result =
          await resultPort.first.timeout(const Duration(seconds: 5))
              as ({bool okHost, bool rejectionSeen, bool okBuf});
      expect(result.okHost, isTrue);
      expect(result.rejectionSeen, isTrue);
      expect(result.okBuf, isTrue);

      // 未调用 Isolate.kill，子 isolate 须因全部顶层 NativeCallable
      // keepIsolateAlive = false 而在释放 runtime 后自然退出。
      await exitPort.first.timeout(const Duration(seconds: 3));
      isolate = null;
    } finally {
      isolate?.kill(priority: Isolate.immediate);
      resultPort.close();
      exitPort.close();
    }
  });

  test('Blocker #10: JSArrayBuffer.data 返回独立拷贝防 UAF，detach 后读写抛受控 StateError', () {
    // (a) 读取 data 后立刻释放 JSArrayBuffer 与 JSRuntime，拷贝内容仍可安全读取。
    final shortRt = JSRuntime.create();
    final shortAb = JSArrayBuffer.fromBytes(
      shortRt,
      Uint8List.fromList([11, 22, 33, 44]),
    );
    final mutatedCopy = shortAb.data;
    mutatedCopy[0] = 99;
    expect(shortAb.data, orderedEquals([11, 22, 33, 44]));

    final keptSnapshot = shortAb.data;
    shortAb.jsPointer.release();
    shortRt.release();
    expect(keptSnapshot, orderedEquals([11, 22, 33, 44]));
    expect(() => shortAb.data, throwsStateError);
    expect(() => shortAb.writeBytes(Uint8List.fromList([1])), throwsStateError);

    // (b) writeBytes 边界检查及 JS 侧 ArrayBuffer.prototype.transfer() detach 防护。
    final rt = JSRuntime.create();
    addTearDown(rt.release);

    final ab = JSArrayBuffer.create(rt, 8);
    ab.writeBytes(Uint8List.fromList([1, 2, 3]), offset: 2);
    expect(ab.data, orderedEquals([0, 0, 1, 2, 3, 0, 0, 0]));
    expect(() => ab.writeBytes(Uint8List(4), offset: 6), throwsRangeError);
    expect(() => ab.writeBytes(Uint8List(1), offset: -1), throwsRangeError);

    rt.global['__detachBuf'] = ab.asValue;
    final movedByte = rt.evaluateJavascript(
      '(() => { const m = __detachBuf.transfer(); return new Uint8Array(m)[2]; })()',
    );
    expect(movedByte.asNumber, 1);
    movedByte.release();

    // 底层已被 detach：byteLength / data / writeBytes 均须抛受控 StateError 且不污染上下文。
    expect(
      () => ab.byteLength,
      throwsA(isA<StateError>().having((e) => e.message, 'message', contains('detached'))),
    );
    expect(
      () => ab.data,
      throwsA(isA<StateError>().having((e) => e.message, 'message', contains('detached'))),
    );
    expect(
      () => ab.writeBytes(Uint8List.fromList([9])),
      throwsA(isA<StateError>().having((e) => e.message, 'message', contains('detached'))),
    );
    expect(
      () => ab.writeBytes(Uint8List(0)),
      throwsA(isA<StateError>().having((e) => e.message, 'message', contains('detached'))),
    );

    final afterCheck = rt.evaluateJavascript('20 + 22');
    expect(afterCheck.asNumber, 42);
    afterCheck.release();

    rt.evaluateJavascript('delete globalThis.__detachBuf').release();
    ab.jsPointer.release();
  });

  test('Blocker #11: atom 与 prepared handle 严格校验所属 JSRuntime 身份与存活', () {
    final rt1 = JSRuntime.create();
    final rt2 = JSRuntime.create();
    addTearDown(() {
      rt1.release();
      rt2.release();
    });

    // 在两个独立 runtime 上以相同顺序创建非内建动态属性名（使其数字 JSAtom ID 可能重合）。
    final prop1 = JSPropNameId.fromString(rt1, 'custom_non_builtin_key_x');
    final prop2 = JSPropNameId.fromString(rt2, 'custom_non_builtin_key_x');

    expect(prop1.equals(prop2), isFalse);
    expect(prop2.equals(prop1), isFalse);
    expect(qjs_propnameid_equals(rt1.ptr, prop1.ptr, prop2.ptr), isFalse);
    expect(
      qjs_managed_pointer_strict_equals(rt1.ptr, prop1.ptr.pointer, prop2.ptr.pointer),
      isFalse,
    );

    // 跨 runtime 属性访问：Dart 侧与直接 C ABI 均抛受控错误，不触碰错误 runtime atom 表。
    final obj1 = JSObject.create(rt1);
    final obj2 = JSObject.create(rt2);
    expect(() => obj1.getPropertyFromPropNameId(prop2), throwsArgumentError);
    expect(
      () => obj1.setPropertyFromPropNameId(prop2, JSValue.number(rt1, 1)),
      throwsArgumentError,
    );
    expect(() => obj1.hasPropertyFromPropNameId(prop2), throwsArgumentError);
    expect(
      () => obj1.setPropertyFromPropNameId(prop1, obj2.asValue),
      throwsArgumentError,
    );

    final rawGet = qjs_object_get_property_from_propnameid(
      rt1.ptr,
      obj1.ptr,
      prop2.ptr,
    );
    expect(
      () => JSValue.fromABI(rt1, rawGet),
      throwsA(isA<JSNativeException>()),
    );
    final rawSet = qjs_object_set_property_from_propnameid(
      rt1.ptr,
      obj1.ptr,
      prop2.ptr,
      JSValue.number(rt1, 1).ptr,
    );
    expect(
      () => rt1.unwrapVoid(rawSet.void_or_error),
      throwsA(isA<JSNativeException>()),
    );
    final rawHas = qjs_object_has_property_from_propnameid(
      rt1.ptr,
      obj1.ptr,
      prop2.ptr,
    );
    expect(
      () => rt1.unwrapBool(rawHas.bool_or_error),
      throwsA(isA<JSNativeException>()),
    );

    // 跨 runtime 传入宿主函数名亦受控拒绝。
    final badHostFn = qjs_function_create_from_host(
      rt1.ptr,
      prop2.ptr,
      0,
      nullptr,
      nullptr,
      nullptr,
    );
    expect(
      () => rt1.unwrapManagedPtr(badHostFn.ptr_or_error),
      throwsA(isA<JSNativeException>()),
    );

    obj1.jsPointer.release();
    obj2.jsPointer.release();

    // PreparedJavaScript：跨 runtime 与原 runtime 销毁后交给另一 runtime 执行均抛受控错误。
    final prep = rt1.prepareJavaScript('10 + 32');
    final okEval = rt1.evaluatePreparedJavaScript(prep);
    expect(okEval.asNumber, 42);
    okEval.release();

    expect(() => rt2.evaluatePreparedJavaScript(prep), throwsArgumentError);

    // 销毁原 runtime rt1，再尝试在 rt2 上通过 Dart 入口与底层 C ABI 执行该 prepared。
    rt1.release();
    expect(() => rt2.evaluatePreparedJavaScript(prep), throwsArgumentError);
    final rawPreparedEval = qjs_runtime_prepared_javascript_evaluate(
      rt2.ptr,
      prep.ptr,
    );
    expect(
      () => JSValue.fromABI(rt2, rawPreparedEval.value),
      throwsA(isA<JSNativeException>()),
    );

    // 原 runtime 销毁后的迟到释放应完全安全。
    prep.release();

    final healthy = rt2.evaluateJavascript('6 * 7');
    expect(healthy.asNumber, 42);
    healthy.release();
  });

  test('Blocker #12: 长寿命 runtime 循环 prepare 与显式 release 256 次（不调 runGC）不累积字节码', () {
    final rt = JSRuntime.create(
      const JSRuntimeConfig(memoryLimit: 64 * 1024 * 1024),
    );
    addTearDown(rt.release);

    // 预热一次后记录基线函数计数（之后全程不调用 rt.runGC()）。
    final warmPrep = rt.prepareJavaScript('(() => 0)()');
    final warmVal = rt.evaluatePreparedJavaScript(warmPrep);
    warmVal.release();
    warmPrep.release();
    final baselineFuncs = rt.memoryUsage.jsFunctionCount;

    for (var i = 0; i < 256; i++) {
      final prep = rt.prepareJavaScript('(() => $i + 1)()');
      final val = rt.evaluatePreparedJavaScript(prep);
      expect(val.asNumber, (i + 1).toDouble());
      val.release();
      prep.release();
    }
    expect(
      rt.memoryUsage.jsFunctionCount - baselineFuncs,
      lessThanOrEqualTo(2),
      reason: 'prepare + eval + release 256 次后无需手调 runGC 也应排空延迟释放字节码',
    );

    // 纯 prepare + release（不 eval、不 runGC）256 次亦不应累积。
    for (var i = 0; i < 256; i++) {
      final prep = rt.prepareJavaScript('function f$i() { return $i; }');
      prep.release();
    }
    expect(
      rt.memoryUsage.jsFunctionCount - baselineFuncs,
      lessThanOrEqualTo(2),
      reason: '纯 prepare + release 256 次后字节码计数应收敛在有界平台',
    );

    // 保留 runtime 先销毁后迟到释放 prepared 的安全回归校验。
    final shortRt = JSRuntime.create();
    final latePrep = shortRt.prepareJavaScript('1 + 2');
    shortRt.release();
    latePrep.release();
  });

  test('Blocker #13 & Suggestion #1: registry 顺序无泄漏、枚举回滚、模块导出失败与 UTF-16 失败抛错', () {
    final rt = JSRuntime.create(
      const JSRuntimeConfig(memoryLimit: 64 * 1024 * 1024),
    );
    addTearDown(rt.release);

    // 1) registry 先验句柄再写 + 失败回滚：已释放 runtime / 已释放对象 / frozen 对象均零残留。
    final hostCountBefore = debugHostObjectRegistryCount;
    final stateCountBefore = debugNativeStateRegistryCount;

    final releasedRt = JSRuntime.create();
    final objOfReleasedRt = JSObject.create(releasedRt);
    releasedRt.release();

    expect(
      () => JSObject.createFromHostObject(releasedRt, _MapHostObject({})),
      throwsStateError,
    );
    expect(debugHostObjectRegistryCount, hostCountBefore);

    expect(() => objOfReleasedRt.setNativeState(Object()), throwsStateError);
    expect(debugNativeStateRegistryCount, stateCountBefore);

    final releasedObj = JSObject.create(rt);
    releasedObj.jsPointer.release();
    expect(() => releasedObj.setNativeState(Object()), throwsStateError);
    expect(debugNativeStateRegistryCount, stateCountBefore);

    final frozenObj = JSObject.create(rt)..freeze();
    try {
      frozenObj.setNativeState(Object());
      fail('冻结对象 setNativeState 应抛出 JSException');
    } on JSException catch (error) {
      error.value.release();
    }
    expect(debugNativeStateRegistryCount, stateCountBefore);
    frozenObj.jsPointer.release();

    // 2) qjs_propnameid_list_create 含非法/空指针项时回滚已 clone 项且返回 nullptr；
    //    Dart _hostObjectGetOwnKeysCallable 拒绝 nullptr 并保持分配计数归零。
    rt.runGC();
    final baselineAtoms = rt.memoryUsage.atomCount;
    final propsBuf = calloc<QJSABIPropNameID>(2);
    try {
      for (var i = 0; i < 200; i++) {
        final str = JSString.fromString(
          rt,
          'rollback_prop_$i',
          attachFinalizer: false,
        );
        final res = qjs_propnameid_create_from_string(rt.ptr, str.ptr);
        str.jsPointer.release();
        final validHandle = rt.unwrapManagedPtr(res.ptr_or_error);
        try {
          propsBuf[0].pointer = validHandle;
          propsBuf[1].pointer = nullptr;
          final list = qjs_propnameid_list_create(propsBuf, 2);
          expect(list, equals(nullptr));
        } finally {
          qjs_pointer_release(validHandle);
        }
      }
    } finally {
      calloc.free(propsBuf);
    }
    rt.runGC();
    rt.runGC();
    expect(
      rt.memoryUsage.atomCount - baselineAtoms,
      lessThan(30),
      reason: 'qjs_propnameid_list_create 失败回滚不得泄漏已 clone 的 JSAtom',
    );

    final allocBefore = debugHostObjectGetOwnKeysAllocBalance;
    final nullKeyHost = JSObject.createFromHostObject(
      rt,
      _NullPointerKeyHostObject(),
    );
    rt.global['__nullKeyHost'] = nullKeyHost.asValue;
    try {
      rt.evaluateJavascript('Object.keys(__nullKeyHost)').release();
      fail('属性列表创建返回 nullptr 时不得静默当作空列表');
    } on JSException catch (error) {
      expect(
        error.toString(),
        contains('Failed to allocate property name list'),
      );
      error.value.release();
    }
    expect(debugHostObjectGetOwnKeysAllocBalance, allocBefore);
    rt.evaluateJavascript('delete globalThis.__nullKeyHost').release();
    nullKeyHost.jsPointer.release();

    // 3) create_exports_module 导出对象 getter 抛错时干净失败且不泄漏。
    final resolveCb =
        NativeCallable<QJSABIModuleResolveFunction>.isolateLocal((
          Pointer<QJSABIRuntime> runtime,
          Pointer<Char> specifier,
          Pointer<Char> referrer,
        ) {
          final currentRt = JSRuntime(runtime);
          final resolved = JSValue.string(
            currentRt,
            specifier.cast<Utf8>().toDartString(),
            attachFinalizer: false,
          );
          return Struct.create<QJSABIValueOrError>()..value = resolved.ptr;
        })..keepIsolateAlive = false;
    final loadCb =
        NativeCallable<QJSABIModuleLoadFunction>.isolateLocal((
          Pointer<QJSABIRuntime> runtime,
          Pointer<Char> name,
          int type,
        ) {
          final currentRt = JSRuntime(runtime);
          final badExports = currentRt.evaluateJavascript('''
            (() => {
              const o = { first: 'ok' };
              Object.defineProperty(o, 'boom', {
                enumerable: true,
                get() { throw new Error('export_getter_fail'); },
              });
              return o;
            })()
          ''');
          final retained = badExports.retain();
          retained.jsPointer?.detachFinalizer();
          badExports.release();
          return Struct.create<QJSABIValueOrError>()..value = retained.ptr;
        })..keepIsolateAlive = false;
    try {
      qjs_runtime_set_module_loader(
        rt.ptr,
        resolveCb.nativeFunction,
        loadCb.nativeFunction,
      );
      try {
        rt.evaluateModuleSync("import * as bad from 'throwing_exports';");
        fail('导出对象 getter 抛错时模块加载应失败');
      } on JSException catch (error) {
        expect(error.toString(), contains('export_getter_fail'));
        error.value.release();
      }
    } finally {
      qjs_runtime_set_module_loader(rt.ptr, nullptr, nullptr);
      resolveCb.close();
      loadCb.close();
    }

    // 4) owned UTF-16 转换明确区分合法空字符串与转换/跨 runtime 失败。
    final emptyStr = JSString.fromString(rt, '', attachFinalizer: false);
    expect(emptyStr.string, '');
    emptyStr.jsPointer.release();

    final throwingToString = rt.evaluateJavascript(
      '({ toString() { throw new Error("utf16_fail"); } })',
    );
    try {
      // 将 throwing object 经 JSString 包装走 owned UTF-16 完整链路，须抛 JSException 而非返回 ""。
      final badAsString = JSString(throwingToString.jsPointer!);
      expect(
        () => badAsString.string,
        throwsA(
          isA<JSException>().having(
            (e) => e.toString(),
            'toString',
            contains('utf16_fail'),
          ),
        ),
      );
    } finally {
      throwingToString.release();
    }

    final otherRt = JSRuntime.create();
    addTearDown(otherRt.release);
    final foreignStr = JSString.fromString(
      otherRt,
      'foreign',
      attachFinalizer: false,
    );
    final foreignProp = JSPropNameId.fromString(otherRt, 'foreign_prop');
    try {
      final rawStrErr = qjs_string_get_data_owned(rt.ptr, foreignStr.ptr);
      expect(rawStrErr.is_error, isTrue);
      expect(
        () => rt.handleErrorCode(rawStrErr.error),
        throwsA(isA<JSNativeException>()),
      );

      final rawPropErr = qjs_propnameid_get_data_owned(rt.ptr, foreignProp.ptr);
      expect(rawPropErr.is_error, isTrue);
      expect(
        () => rt.handleErrorCode(rawPropErr.error),
        throwsA(isA<JSNativeException>()),
      );
    } finally {
      foreignStr.jsPointer.release();
    }
  });

  test('JSPropNameId.retain 在第 N 次 clone 分配失败时抛出 JSNativeException 且计数回落', () {
    final rt = JSRuntime.create(
      const JSRuntimeConfig(memoryLimit: 64 * 1024 * 1024),
    );
    addTearDown(rt.release);

    rt.runGC();
    final baselineAtoms = rt.memoryUsage.atomCount;

    try {
      // 注入第 2 次 clone 分配失败：第 1 次与第 3 次成功，第 2 次抛受控 JSNativeException。
      final str = JSString.fromString(
        rt,
        'retain_fail_key_shared',
        attachFinalizer: false,
      );
      final raw = qjs_propnameid_create_from_string(rt.ptr, str.ptr);
      str.jsPointer.release();
      final handle = rt.unwrapManagedPtr(raw.ptr_or_error);
      try {
        final prop = JSPropNameId.fromABI(
          rt,
          Struct.create<QJSABIPropNameID>()..pointer = handle,
          attachFinalizer: false,
        );
        qjs_debug_fail_next_propnameid_clone(2);
        final firstClone = prop.retain();
        expect(firstClone.string, 'retain_fail_key_shared');

        expect(
          () => prop.retain(),
          throwsA(
            isA<JSNativeException>().having(
              (e) => e.message,
              'message',
              contains('out of memory'),
            ),
          ),
        );

        final thirdClone = prop.retain();
        expect(thirdClone.string, 'retain_fail_key_shared');
      } finally {
        qjs_pointer_release(handle);
      }

      // 连续 100 次注入 retain 分配失败，验证失败路径释放 dup_js_atom 所得 atom、计数回落。
      for (var i = 0; i < 100; i++) {
        final dynStr = JSString.fromString(
          rt,
          'retain_oom_dyn_$i',
          attachFinalizer: false,
        );
        final dynRaw = qjs_propnameid_create_from_string(rt.ptr, dynStr.ptr);
        dynStr.jsPointer.release();
        final dynHandle = rt.unwrapManagedPtr(dynRaw.ptr_or_error);
        try {
          final dynProp = JSPropNameId.fromABI(
            rt,
            Struct.create<QJSABIPropNameID>()..pointer = dynHandle,
            attachFinalizer: false,
          );
          qjs_debug_fail_next_propnameid_clone(1);
          expect(() => dynProp.retain(), throwsA(isA<JSNativeException>()));
        } finally {
          qjs_pointer_release(dynHandle);
        }
      }
    } finally {
      qjs_debug_fail_next_propnameid_clone(0);
    }

    rt.runGC();
    rt.runGC();
    expect(
      rt.memoryUsage.atomCount - baselineAtoms,
      lessThan(20),
      reason: 'JSPropNameId.retain 分配失败后不应遗留泄漏的 JSAtom',
    );
  });

  test('JS_AddModuleExport 返回负值时导出模块失败，同一 runtime 后续合法模块仍可正常导入', () {
    final rt = JSRuntime.create();
    addTearDown(rt.release);

    final modules = JSModules()
      ..host(
        'broken_export_mod',
        (rt) => {
          'first': JSValue.number(rt, 1),
          'second': JSValue.number(rt, 2),
        },
      )
      ..host(
        'healthy_export_mod',
        (rt) => {
          'ok': JSValue.string(rt, '正常模块'),
          'ver': JSValue.number(rt, 7),
        },
      );
    rt.moduleLoader = modules;

    try {
      // 让第 1 个导出项成功、第 2 个导出项 JS_AddModuleExport 返回 -1。
      qjs_debug_fail_next_add_module_export(2);
      try {
        rt.evaluateModuleSync(
          "import { first, second } from 'broken_export_mod'; export const v = first + second;",
          name: 'broken_entry.js',
        );
        fail('JS_AddModuleExport 返回负值时模块加载应失败');
      } on JSException catch (error) {
        expect(error.toString(), contains('failed to add module export'));
        error.value.release();
      }
    } finally {
      qjs_debug_fail_next_add_module_export(0);
    }

    // 同一 runtime 后续合法模块导入与执行仍完全正常。
    final ns = rt.evaluateModuleSync(
      "import { ok, ver } from 'healthy_export_mod'; export const out = ok + ':' + ver;",
      name: 'healthy_entry.js',
    );
    final outVal = ns['out'];
    expect(outVal.asDartString, '正常模块:7');
    outVal.release();
    ns.jsPointer.release();
    rt.runGC();
  });

  test('原 runtime 销毁后由 Dart GC 实际触发未释放 PreparedJavaScript 的 NativeFinalizer 无崩溃', () async {
    final beforeLateCount = qjs_debug_get_prepared_late_release_count();
    _spawnUnreleasedPreparedAndDestroyRuntime(256);

    var observedLateCount = beforeLateCount;
    for (var round = 0; round < 60; round++) {
      final pressure = List<Uint8List>.generate(
        64,
        (_) => Uint8List(64 * 1024),
      );
      if (pressure.first.isNotEmpty) {
        pressure.first[0] = round & 0xFF;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
      observedLateCount = qjs_debug_get_prepared_late_release_count();
      if (observedLateCount > beforeLateCount) {
        break;
      }
    }

    expect(
      observedLateCount,
      greaterThan(beforeLateCount),
      reason: 'Dart GC 应实际触发已销毁 runtime 遗留 PreparedJavaScript 的 NativeFinalizer 回调',
    );
  });

  test('qjs_propnameid_list_create 第 2 项合法句柄内部 clone 失败时回滚释放第 1 项且后续枚举正常', () {
    final rt = JSRuntime.create(
      const JSRuntimeConfig(memoryLimit: 64 * 1024 * 1024),
    );
    addTearDown(rt.release);

    rt.runGC();
    final baselineAtoms = rt.memoryUsage.atomCount;

    final propsBuf = calloc<QJSABIPropNameID>(2);
    try {
      for (var i = 0; i < 200; i++) {
        final str1 = JSString.fromString(
          rt,
          'list_clone_ok_$i',
          attachFinalizer: false,
        );
        final str2 = JSString.fromString(
          rt,
          'list_clone_fail_$i',
          attachFinalizer: false,
        );
        final raw1 = qjs_propnameid_create_from_string(rt.ptr, str1.ptr);
        final raw2 = qjs_propnameid_create_from_string(rt.ptr, str2.ptr);
        str1.jsPointer.release();
        str2.jsPointer.release();
        final h1 = rt.unwrapManagedPtr(raw1.ptr_or_error);
        final h2 = rt.unwrapManagedPtr(raw2.ptr_or_error);
        try {
          propsBuf[0].pointer = h1;
          propsBuf[1].pointer = h2;
          // 传入 2 个完全合法的 JSPropNameId，仅令第 2 次内部 qjs_managed_pointer_clone 返回 NULL。
          qjs_debug_fail_next_propnameid_clone(2);
          final list = qjs_propnameid_list_create(propsBuf, 2);
          expect(list, equals(nullptr));
        } finally {
          qjs_pointer_release(h1);
          qjs_pointer_release(h2);
        }
      }
    } finally {
      qjs_debug_fail_next_propnameid_clone(0);
      calloc.free(propsBuf);
    }

    rt.runGC();
    rt.runGC();
    expect(
      rt.memoryUsage.atomCount - baselineAtoms,
      lessThan(30),
      reason: '列表第 2 项内部 clone 失败时第 1 项克隆句柄须回滚释放，atom 计数不得线性泄漏',
    );

    // 端到端验证 HostObject.getPropertyNames 在第 2 项 clone 失败时抛出受控异常，
    // 分配计数归零且随后正常枚举完全恢复。
    final allocBefore = debugHostObjectGetOwnKeysAllocBalance;
    final host = JSObject.createFromHostObject(
      rt,
      _MapHostObject({'k1': 1, 'k2': 2}),
    );
    rt.global['__cloneFailHost'] = host.asValue;
    try {
      qjs_debug_fail_next_propnameid_clone(2);
      try {
        rt.evaluateJavascript('Object.keys(__cloneFailHost)').release();
        fail('列表第 2 项内部 clone 失败时 Object.keys 应抛异常');
      } on JSException catch (error) {
        expect(
          error.toString(),
          contains('Failed to allocate property name list'),
        );
        error.value.release();
      }
      expect(debugHostObjectGetOwnKeysAllocBalance, allocBefore);

      // 故障注入耗尽后，同一 HostObject 后续枚举操作完全正常。
      final keysVal = rt.evaluateJavascript(
        'Object.keys(__cloneFailHost).join(",")',
      );
      expect(keysVal.asDartString, 'k1,k2');
      keysVal.release();
    } finally {
      qjs_debug_fail_next_propnameid_clone(0);
      rt.evaluateJavascript('delete globalThis.__cloneFailHost').release();
      host.jsPointer.release();
    }
  });
}
