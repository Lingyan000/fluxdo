import 'dart:convert';
import 'dart:io';

const flutterSdkPatchPath = 'tool/flutter_patches/horizontal_drag.patch';

/// 各补丁的作用、共用源码的迁移顺序与回归检查见 docs/development.md「升级 Flutter」。
const flutterSdkPatchPaths = [
  flutterSdkPatchPath,
  'tool/flutter_patches/semantics_action_blocking.patch',
  'tool/flutter_patches/scroll_view_drag.patch',
];

/// 返回本次调用是否修改了 SDK，只读检查时返回是否需要应用补丁。
Future<bool> ensureFlutterSdkPatch(
  Directory sdk,
  File patch, {
  bool checkOnly = false,
}) async {
  final sdkRoot = Directory(sdk.resolveSymbolicLinksSync());
  final patchPath = patch.absolute.path;
  final base = RegExp(
    r'^base-commit: ([0-9a-f]{40})\r?$',
    multiLine: true,
  ).firstMatch(await patch.readAsString())?.group(1);
  if (base == null) throw FormatException('补丁缺少 Flutter 基准提交', patchPath);

  Future<ProcessResult> git(List<String> args) => Process.run(
    'git',
    args,
    workingDirectory: sdkRoot.path,
    // 离线分发的 SDK 可能没有 .git，避免 git apply 把上层项目当作目标。
    environment: {'GIT_CEILING_DIRECTORIES': sdkRoot.parent.path},
  );
  final String revision;
  if (FileSystemEntity.typeSync('${sdkRoot.path}/.git') !=
      FileSystemEntityType.notFound) {
    final head = await git(['rev-parse', '--verify', 'HEAD']);
    if (head.exitCode != 0) throw StateError('读取 Flutter 提交失败：${head.stderr}');
    revision = (head.stdout as String).trim();
  } else {
    final version = File.fromUri(
      sdkRoot.uri.resolve('bin/cache/flutter.version.json'),
    );
    revision =
        jsonDecode(await version.readAsString())['frameworkRevision'] as String;
  }
  if (revision != base) {
    throw StateError(
      'Flutter SDK 提交为 $revision，补丁 ${patch.path} 基于 $base。请使用 mise.toml 固定的 SDK，升级时同步适配补丁。',
    );
  }

  Future<bool> isApplied() async =>
      (await git(['apply', '--reverse', '--check', patchPath])).exitCode == 0;
  if (await isApplied()) return false;
  if (checkOnly) return true;

  // 不同工作区可能共用同一套 SDK。首次应用时串行写入源文件。
  final lockFile = File.fromUri(
    sdkRoot.uri.resolve('bin/cache/fluxdo-sdk-patch.lock'),
  );
  final lock = await lockFile.open(mode: FileMode.append);
  try {
    await lock.lock(FileLock.blockingExclusive);
    if (await isApplied()) return false;
    final result = await git(['apply', patchPath]);
    if (result.exitCode != 0) {
      throw StateError(
        '补丁 ${patch.path} 与 Flutter SDK 工作树冲突，请检查 ${sdkRoot.path} 的本地改动。\n${result.stderr}',
      );
    }
    return true;
  } finally {
    await lock.close();
  }
}

/// 顺序检查并应用全部 Flutter SDK 补丁；任一补丁修改（或需要修改）时返回 true。
Future<bool> ensureFlutterSdkPatches(
  Directory sdk,
  Iterable<File> patches, {
  bool checkOnly = false,
}) async {
  var changed = false;
  for (final patch in patches) {
    if (await ensureFlutterSdkPatch(sdk, patch, checkOnly: checkOnly)) {
      changed = true;
    }
  }
  return changed;
}

/// 为发行构建指定的 SDK 应用全部补丁，支持离线执行。
Future<void> main(List<String> args) async {
  if (args.length != 1) {
    stderr.writeln('用法：dart tool/flutter_sdk_patch.dart <Flutter SDK 路径>');
    exitCode = 64;
    return;
  }
  await ensureFlutterSdkPatches(
    Directory(args.single),
    flutterSdkPatchPaths.map(File.new),
  );
}
