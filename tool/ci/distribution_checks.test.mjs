import assert from 'node:assert/strict';
import test from 'node:test';
import {distributionChecks} from './distribution_checks.mjs';

const jobs = paths => Object.entries(distributionChecks(paths)).filter(([, v]) => v === true).map(([k]) => k);

test('独立平台改动只验证受影响的发布路径', () => {
  for (const path of ['linux/packaging/PKGBUILD.in', 'linux/packaging/fluxdo.spec', 'scripts/ci/linux/package.py']) {
    assert.deepEqual(jobs([path]), ['linux'], path);
  }
  assert.deepEqual(jobs(['scripts/ci/macos/setup_signing.sh']), ['macos']);
  assert.deepEqual(jobs(['macos/Podfile.lock']), ['macos']);
  assert.deepEqual(jobs(['scripts/ci/flatpak/build_app.sh']), ['flatpak']);
  assert.deepEqual(jobs(['flatpak/com.github.lingyan000.fluxdo.yml']), ['flatpak']);
  assert.deepEqual(jobs(['packages/fluxdo_webview/linux/surface.cc']), ['webview']);
  assert.deepEqual(jobs(['scripts/ci/publish_release.py']), ['publication']);
  assert.deepEqual(jobs(['.github/release_template.md']), ['publication']);
  assert.deepEqual(jobs(['docs/release.md']), []);
  assert.deepEqual(distributionChecks(['windows/setup.iss']).matrix.os, ['windows-latest']);
});

test('共用安装资源覆盖两条 Linux 路线，清单生成器覆盖所有消费者', () => {
  for (const path of ['flatpak/app.desktop', 'flatpak/icons/app.png', 'flatpak/app.metainfo.xml',
    'linux/runner/app.xml', 'linux/CMakeLists.txt', 'linux/runner/CMakeLists.txt', 'scripts/ci/linux/check_bundle.sh']) {
    assert.deepEqual(jobs([path]), ['linux', 'flatpak'], path);
  }
  const generator = ['scripts/ci/generate_distribution_manifests.py'];
  assert.deepEqual(jobs(generator), ['publication', 'linux', 'manifests']);
  assert.deepEqual(distributionChecks(generator).matrix.os, ['macos-latest', 'windows-latest']);
  assert.deepEqual(jobs(['scripts/ci/release.py']), ['publication', 'linux']);
  assert.deepEqual(jobs(['scripts/ci/linux/package.py', 'scripts/ci/macos/xcrun']), ['linux', 'macos']);
});

test('手动执行、缺少基线和工作流本身变动覆盖全部任务', () => {
  const all = ['publication', 'linux', 'webview', 'flatpak', 'macos', 'manifests'];
  assert.deepEqual(jobs(null), all);
  for (const path of ['.github/workflows/build.yaml', '.github/workflows/distribution-checks.yaml',
    'tool/ci/versions.mjs', 'tool/ci/distribution_checks.mjs', 'tool/ci/changed_paths.mjs', 'mise.toml']) {
    assert.deepEqual(jobs([path]), all, path);
  }
});
