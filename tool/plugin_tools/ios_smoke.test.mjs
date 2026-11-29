import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { spawnSync } from 'node:child_process';

const bash = process.platform === 'win32'
  ? `${process.env.ProgramFiles}/Git/bin/bash.exe`
  : 'bash';
const shellPath = (path) => path.replaceAll('\\', '/')
  .replace(/^([A-Za-z]):/, (_, drive) => `/${drive.toLowerCase()}`);
const script = shellPath(resolve(import.meta.dirname, 'run_ios_smoke.sh'));

for (const scenario of ['success', 'system-log', 'build-failure', 'driver-failure', 'launch-failure']) {
  test(`iOS 冒烟启动与退出状态：${scenario}`, () => {
    const workspace = mkdtempSync(join(tmpdir(), 'fluxdo-ios-smoke-'));
    try {
      const bin = join(workspace, 'bin');
      mkdirSync(bin);
      writeFileSync(join(bin, 'flutter'), `#!/usr/bin/env bash
echo "flutter $*" >> calls.log
if [[ "$1" == build && "$SMOKE_SCENARIO" == build-failure ]]; then exit 7; fi
if [[ "$1" == drive ]]; then
  if [[ "$SMOKE_SCENARIO" == driver-failure ]]; then exit 8; fi
  echo 'All tests passed.'
fi
`, { mode: 0o755 });
      writeFileSync(join(bin, 'xcrun'), `#!/usr/bin/env bash
echo "xcrun $*" >> calls.log
if [[ "$2" == launch ]]; then
  if [[ "$SMOKE_SCENARIO" == launch-failure ]]; then exit 9; fi
  if [[ "$SMOKE_SCENARIO" != system-log ]]; then
    echo 'flutter: The Dart VM service is listening on http://127.0.0.1:54321/fixture=/'
  fi
  exec sleep 60
fi
if [[ "$2" == spawn && "$SMOKE_SCENARIO" == system-log ]]; then
  echo 'Runner (Flutter) flutter: The Dart VM service is listening on http://127.0.0.1:54321/fixture=/'
fi
`, { mode: 0o755 });
      const result = spawnSync(bash, ['-c', 'export PATH="$1:$PATH"; bash "$2" smoke-device',
        'ios-smoke-test', shellPath(bin), script], {
        cwd: workspace,
        env: { ...process.env, SMOKE_SCENARIO: scenario },
        encoding: 'utf8',
        timeout: 10_000,
      });
      assert.ifError(result.error);
      assert.equal(result.status, {
        success: 0, 'system-log': 0, 'build-failure': 7, 'driver-failure': 8, 'launch-failure': 1,
      }[scenario], result.stdout + result.stderr);
      const calls = readFileSync(join(workspace, 'calls.log'), 'utf8');
      assert.match(calls, /xcrun simctl terminate smoke-device com\.example\.pluginMobileSmoke/);
      if (['success', 'system-log', 'driver-failure'].includes(scenario)) {
        assert.match(calls, /flutter drive .*--use-existing-app http:\/\/127\.0\.0\.1:54321\/fixture=\//);
        assert.match(calls, /--driver test_driver\/runtime_test\.dart/);
      } else {
        assert.doesNotMatch(calls, /flutter drive/);
      }
    } finally {
      rmSync(workspace, { recursive: true, force: true });
    }
  });
}
