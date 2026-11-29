import assert from 'node:assert/strict';
import {appendFileSync, globSync, mkdirSync} from 'node:fs';
import {spawnSync} from 'node:child_process';
import {resolve, dirname} from 'node:path';
import {fileURLToPath, pathToFileURL} from 'node:url';
import {readFlutterVersion} from '../plugin_tools/toolchain.mjs';

const root = fileURLToPath(new URL('../../', import.meta.url));

// 公共 Dart、主题和构建依赖变化时保守回归。只有昂贵的设备壳进一步筛选。
export function plan(paths, all = false) {
  const shared = path => /^(?:\.github\/|tool\/|packages\/|lib\/|test\/|assets\/)/.test(path) ||
    /^(?:pubspec\.(?:yaml|lock)|mise\.toml|analysis_options\.yaml|\.gitmodules|AGENTS\.md)$/.test(path) || path.startsWith('.agents/');
  const mobile = path => /^(?:packages\/(?:qjs|fluxdo_plugin_runtime)\/|lib\/modules\/metaverse\/plugin\/runtime\/|test\/fixtures\/metaverse\/sdk\/|tool\/(?:ci|plugin_tools)\/)/.test(path) ||
    path === '.github/workflows/plugin-mobile-smoke.yaml' || path === 'mise.toml';
  return {
    desktop: all || paths.some(path => shared(path) || /^(?:android|ios|macos|windows|linux)\//.test(path)),
    mobile: all || paths.some(mobile),
  };
}

export function changedPaths({event, base, head = 'HEAD', git = args => {
  const result = spawnSync('git', args, {cwd: root, encoding: 'utf8'});
  if (result.status !== 0) throw new Error(result.stderr || '读取 Git 变更失败');
  return result.stdout;
}}) {
  if (event === 'workflow_dispatch' || !base || /^0+$/.test(base)) return null;
  // PR 使用共同祖先；push 比较前后快照，删除与重命名两端都参与分流。
  return git(['diff', '--no-renames', '--name-only', '-z',
    event === 'pull_request' ? `${base}...${head}` : base,
    ...(event === 'pull_request' ? [] : [head]), '--']).split('\0').filter(Boolean);
}

export function discover(patterns, directory = root) {
  const files = [...new Set(patterns.flatMap(pattern => globSync(pattern, {cwd: directory})))].sort();
  assert.ok(files.length, `没有发现检查目标: ${patterns.join(', ')}`);
  return files;
}

const sharedTests = [
  'test/widgets/image_viewer*_test.dart', 'test/widgets/image_live*_test.dart',
  'test/widgets/common/pin_input_test.dart', 'test/pages/following_feed_page_test.dart',
  'test/services/ldc*_test.dart', 'test/services/data_backup_service_test.dart',
];
const moduleTests = ['test/modules/metaverse/**/*_test.dart', 'test/modules/cdk/**/*_test.dart',
  'test/services/log/**/*_test.dart', 'test/architecture/**/*_test.dart', 'test/tool/**/*_test.dart'];

function run(command, args) {
  console.log(`+ ${command} ${args.join(' ')}`);
  // Windows 的 Flutter 是批处理文件。参数只来自本地受控路径，交给 Dart 避免拼 shell。
  const executable = process.platform === 'win32' && command === 'flutter' ? process.env.FLUXDO_DART : command;
  assert.ok(executable, 'Windows 检查需设置 FLUXDO_DART');
  const actual = executable !== command
    ? [resolve(dirname(executable), '../../flutter_tools.snapshot'), ...args] : args;
  const result = spawnSync(executable, actual, {cwd: root, stdio: 'inherit', windowsHide: true});
  if (result.status !== 0) throw new Error(`${command} 失败: ${result.error || result.status}`);
}

export function checkResults(results) {
  assert.equal(results.changes?.result, 'success', '变更判断必须成功');
  for (const [name, job] of Object.entries(results)) {
    assert.ok(['success', 'skipped'].includes(job.result), `${name}: ${job.result}`);
  }
}

export function main(task) {
  switch (task) {
    case 'plan': {
      const paths = changedPaths({event: process.env.GITHUB_EVENT_NAME, base: process.env.BASE_SHA, head: process.env.HEAD_SHA});
      const selected = {...plan(paths ?? [], paths === null), flutter: readFlutterVersion()};
      console.log(JSON.stringify(selected));
      if (process.env.GITHUB_OUTPUT) appendFileSync(process.env.GITHUB_OUTPUT,
        Object.entries(selected).map(([key, value]) => `${key}=${value}\n`).join(''));
      break;
    }
    case 'result': checkResults(JSON.parse(process.env.RESULTS)); break;
    case 'test': {
      mkdirSync(resolve(root, 'build/plugin-ci'), {recursive: true});
      run('flutter', ['test', '--no-pub', '--reporter', 'expanded',
        '--file-reporter', 'json:build/plugin-ci/tests.json', ...discover([...moduleTests, ...sharedTests])]);
      break;
    }
    case 'analyze': run('flutter', ['analyze', '--no-pub',
      'lib/modules/metaverse', 'lib/modules/cdk', 'lib/modules/ldc_payment', 'lib/navigation',
      'packages/fluxdo_plugin_runtime', 'tool/plugin_tools', 'tool/flutterw.dart',
      ...discover(['lib/pages/image_viewer*.dart', 'lib/widgets/common/image_live_overlay.dart',
        'lib/services/ldc_payment_service.dart', 'lib/widgets/cdk_balance_card.dart',
        'packages/common_ui/lib/src/pin_input.dart', 'lib/services/data_management/data_backup_service.dart',
        'lib/main.dart', 'lib/pages/metaverse_page.dart', 'lib/pages/bottom_nav_settings_page.dart',
        'lib/services/discourse/_users.dart', 'lib/services/background/background_notification_service.dart',
        'lib/services/log/log_writer.dart', ...moduleTests, ...sharedTests])]); break;
    case 'business': run(process.execPath, ['--test', ...discover(['test/modules/metaverse/*.test.mjs'])]); break;
    default: throw new Error('用法: node tool/ci/plugin_checks.mjs plan|analyze|test|business|result');
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) main(process.argv[2]);
