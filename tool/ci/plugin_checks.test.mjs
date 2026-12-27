import {test} from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync, mkdirSync, writeFileSync, rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {plan, discover, checkResults} from './plugin_checks.mjs';
import {changedPaths} from './changed_paths.mjs';
import {versions} from './versions.mjs';

test('CI 只读取 mise 的固定工具版本', () => {
  const tools = "[tools]\r\nflutter = '3.51.1' # fixed\r\nrust = '1.96.0'\r\njava = 'temurin-21'";
  assert.deepEqual(versions(tools + '\n[tasks.dev]\nflutter = "1.0.0"'),
    {flutter: '3.51.1', rust: '1.96.0', distribution: 'temurin', java: '21'});
  for (const text of [tools.replace('3.51.1', 'latest'), tools.replace('rust', 'other'),
    tools.replace('temurin-21', 'temurin'), tools.replace('[tools]', '[tasks.dev]'),
    tools + '\nflutter = "3.51.0"']) {
    assert.throws(() => versions(text));
  }
});

test('Linux 包管理器清单不启动插件回归，宿主改动仍需检查', () => {
  assert.deepEqual(plan(['linux/packaging/PKGBUILD.in', '.github/release_template.md',
    'tool/ci/distribution_checks.mjs', '.github/workflows/distribution-checks.yaml']), {desktop:false, mobile:false});
  assert.equal(plan(['linux/CMakeLists.txt']).desktop, true);
});

test('公共组件、主题、子模块指针和新增测试触发桌面回归', () => {
  for (const path of ['lib/widgets/common/skeleton.dart', 'lib/widgets/common/fading_edge_scroll_view.dart',
    'packages/fluxdo_render', 'packages/common_ui/lib/new.dart', 'assets/themes/new.json',
    'test/modules/metaverse/new_test.dart', 'tool/flutterw.dart', 'pubspec.lock']) {
    assert.equal(plan([path]).desktop, true, path);
  }
  assert.deepEqual(plan(['docs/plugins/api.md', 'README.md']), {desktop:false, mobile:false});
});
test('设备壳覆盖运行时、实际 SDK 输入与测试脚本，普通 UI 不启动模拟器', () => {
  for (const path of ['packages/qjs/src/qjs.c', 'packages/fluxdo_plugin_runtime/lib/src/plugin_method.dart',
    'test/fixtures/metaverse/sdk/data.mjs', 'tool/plugin_tools/create_mobile_smoke.dart']) {
    assert.equal(plan([path]).mobile, true, path);
  }
  assert.equal(plan(['lib/modules/metaverse/plugin/ui/metaverse_widget_library.dart']).mobile, false);
  assert.deepEqual(plan([], true), {desktop:true, mobile:true});
});
test('桥接分流和冒烟脚本只触发插件桌面检查', () => {
  const bridge = ['.github/workflows/native-bridge.yaml', 'tool/ci/bridge_mobile.mjs',
    'tool/ci/bridge_mobile.json', 'tool/bridge/mobile_smoke.sh', 'tool/bridge/ios_smoke.sh'];
  assert.deepEqual(plan(bridge), {desktop:true, mobile:false});
  assert.equal(plan([...bridge, 'packages/qjs/src/qjs.c']).mobile, true);
});
test('PR 比较共同祖先，push 比较快照；无基线与手动运行完整检查', () => {
  const calls=[];
  const git=args => { calls.push(args); return 'old.dart\0new.dart\0'; };
  assert.deepEqual(changedPaths({event:'pull_request',base:'base',head:'head',git}), ['old.dart','new.dart']);
  assert.ok(calls[0].includes('base...head'));
  changedPaths({event:'push',base:'base',head:'head',git});
  assert.deepEqual(calls[1].slice(-3), ['base','head','--']);
  assert.equal(changedPaths({event:'workflow_dispatch',base:'base',git}), null);
  assert.equal(changedPaths({event:'push',base:'000000',git}), null);
  assert.throws(() => changedPaths({event:'push',base:'base',git:()=>{throw Error('missing');}}), /missing/);
});
test('新增测试自动发现、跨分组去重；空目标与失败任务不能静默成功', () => {
  const root=mkdtempSync(join(tmpdir(),'plugin-checks-'));
  try {
    mkdirSync(join(root,'tests'));
    writeFileSync(join(root,'tests','new_test.dart'),'');
    assert.equal(discover(['tests/**/*_test.dart','tests/*'],root).length,1);
    assert.throws(()=>discover(['missing/*'],root),/没有发现/);
  } finally { rmSync(root,{recursive:true,force:true}); }
  checkResults({changes:{result:'success'},mobile:{result:'skipped'}});
  for(const result of ['failure','cancelled','skipped']) assert.throws(()=>checkResults({changes:{result}}));
  assert.throws(()=>checkResults({changes:{result:'success'},desktop:{result:'failure'}}));
});
