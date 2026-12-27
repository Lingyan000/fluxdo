import {appendFileSync} from 'node:fs';
import {posix} from 'node:path';
import {pathToFileURL} from 'node:url';
import {changedPaths} from './changed_paths.mjs';
import {versions} from './versions.mjs';

export function distributionChecks(paths) {
  const touches = (...patterns) => paths === null ||
    paths.some(path => patterns.some(pattern => posix.matchesGlob(path, pattern)));
  const all = touches('.github/workflows/{build,distribution-checks}.yaml', 'mise.toml',
    'tool/ci/{changed_paths,versions,distribution_checks,distribution_checks.test}.mjs');
  const sharedAssets = touches('flatpak/*.{desktop,metainfo.xml}', 'flatpak/icons/**',
    'linux/runner/*.xml', 'linux/{,runner/}CMakeLists.txt');
  const generator = touches('scripts/ci/generate_distribution_manifests.py');
  const release = touches('scripts/ci/release.py');
  const manifests = all || generator || touches('scripts/ci/check_distribution_manifests.py');
  const os = manifests ? ['macos-latest', 'windows-latest'] :
    touches('windows/setup.iss', 'scripts/ci/windows/**') ? ['windows-latest'] : [];
  return {
    publication: all || generator || release || touches('scripts/ci/*release*', 'scripts/ci/*altstore.py',
      'scripts/ci/{android,ios}/build.sh', '.github/release_template.md', '.github/cliff-*',
      'cliff.toml', '.github/workflows/cliff-dryrun.yaml', 'release_telegram.py', 'altstore/**'),
    linux: all || generator || release || sharedAssets || touches('linux/packaging/**', 'scripts/ci/linux/**'),
    webview: all || touches('packages/fluxdo_webview/linux/**', 'scripts/ci/linux/install_dependencies.sh'),
    flatpak: all || sharedAssets || touches('scripts/ci/flatpak/**', 'flatpak/**', 'scripts/ci/linux/check_bundle.sh'),
    macos: all || touches('macos/Podfile*', 'scripts/ci/macos/**'),
    manifests: os.length > 0,
    matrix: {os},
  };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const {GITHUB_EVENT_NAME: event, BASE_SHA: base, HEAD_SHA: head, GITHUB_OUTPUT: output} = process.env;
  const plan = distributionChecks(changedPaths({event, base, head}));
  console.log(JSON.stringify(plan));
  if (output) {
    appendFileSync(output, Object.entries(plan).map(([key, value]) => `${key}=${JSON.stringify(value)}\n`).join(''));
    appendFileSync(output, `flutter=${versions().flutter}\n`);
  }
}
