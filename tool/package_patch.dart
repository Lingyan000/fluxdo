import 'dart:io';

// 本脚本可能在 pub get 之前（无 .dart_tool/package_config.json）由 CI 或全新克隆运行，
// 因此禁止静态 import 任何 `package:*` 依赖。

/// 存放通用第三方 pub 包补丁文件的目录（提交到 Git）。
const packagePatchesDirPath = 'tool/package_patches';

/// 应用补丁后的工作区本地包产物根目录（位于 `.tooling/`，已加入 `.gitignore`，不污染全局 PUB_CACHE）。
const patchedPackagesRootPath = '.tooling/patched_packages';

const _metaFileName = '.fluxdo_patch_meta';
const _appliedPatchFileName = '.fluxdo_patch_applied.patch';

/// 单个第三方包补丁文件的解析规格。
class PackagePatchSpec {
  const PackagePatchSpec({
    required this.patchFile,
    required this.packageName,
    required this.baseVersion,
    required this.description,
    required this.normalizedPatchContent,
  });

  final File patchFile;
  final String packageName;
  final String baseVersion;
  final String description;
  final String normalizedPatchContent;

  String get targetRelativePath => '$patchedPackagesRootPath/$packageName';
}

enum PackagePatchStatus {
  /// 已应用且补丁内容与基准版本均最新。
  upToDate,

  /// 本次调用完成了重建与补丁应用。
  applied,

  /// 仅检查模式：目标目录缺失。
  missing,

  /// 仅检查模式：目标目录已过期或补丁有更新。
  stale,
}

class PackagePatchResult {
  const PackagePatchResult({
    required this.spec,
    required this.status,
    required this.targetDir,
  });

  final PackagePatchSpec spec;
  final PackagePatchStatus status;
  final Directory targetDir;
}

/// 扫描 `tool/package_patches/*.patch`，按文件名排序返回全部补丁规格。
///
/// 不维护硬编码白名单：新增任何第三方包补丁只需放入 `tool/package_patches/<pkg>.patch`
/// 并在头部声明 `package` 与 `base-version`。
List<PackagePatchSpec> discoverPackagePatches({
  Directory? workspaceRoot,
}) {
  final root = workspaceRoot ?? Directory.current;
  final patchesDir = Directory(
    _join(root.path, packagePatchesDirPath),
  );
  if (!patchesDir.existsSync()) {
    return const <PackagePatchSpec>[];
  }

  final files = patchesDir
      .listSync(followLinks: false)
      .whereType<File>()
      .where((file) => file.path.toLowerCase().endsWith('.patch'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));

  return files.map(parsePackagePatchFile).toList(growable: false);
}

/// 解析单个 `.patch` 文件顶部的元信息头（`package` / `base-version` / `description`）。
PackagePatchSpec parsePackagePatchFile(File patchFile) {
  final raw = patchFile.readAsStringSync();
  final normalized = raw.replaceAll('\r\n', '\n');

  String? packageName;
  String? baseVersion;
  String? description;

  for (final line in normalized.split('\n')) {
    if (line.startsWith('diff --git ') || line.startsWith('--- ')) {
      break;
    }
    final trimmed = line.trim();
    if (trimmed.isEmpty) continue;
    final header = trimmed.startsWith('#')
        ? trimmed.substring(1).trim()
        : trimmed;
    final colon = header.indexOf(':');
    if (colon <= 0) continue;
    final key = header.substring(0, colon).trim().toLowerCase();
    final value = header.substring(colon + 1).trim();
    if (value.isEmpty) continue;
    switch (key) {
      case 'package':
        packageName = value;
      case 'base-version':
        baseVersion = value;
      case 'description':
        description = value;
    }
  }

  if (packageName == null || packageName.isEmpty) {
    throw FormatException(
      '补丁文件缺少 `# package: <包名>` 元信息头',
      patchFile.path,
    );
  }
  if (baseVersion == null || baseVersion.isEmpty) {
    throw FormatException(
      '补丁文件缺少 `# base-version: <版本号>` 元信息头',
      patchFile.path,
    );
  }

  return PackagePatchSpec(
    patchFile: patchFile,
    packageName: packageName,
    baseVersion: baseVersion,
    description: description ?? '',
    normalizedPatchContent: normalized,
  );
}

/// 检查或准备所有第三方包补丁，返回每个补丁的处理结果。
///
/// - `checkOnly == true`：只做状态检查，不写文件也不访问网络；
/// - `force == true`：无视现有指纹戳，重新从干净原包拷贝并应用补丁；
/// - `pubCacheDir`：可选覆写 `PUB_CACHE` 目录（测试用）；
/// - `flutterBin`：本地缺少干净原包时自动执行 `flutter pub cache add` 所用命令。
Future<List<PackagePatchResult>> ensurePackagePatches({
  Directory? workspaceRoot,
  Directory? pubCacheDir,
  String? flutterBin,
  bool checkOnly = false,
  bool force = false,
  bool quiet = false,
}) async {
  final root = Directory(
    (workspaceRoot ?? Directory.current).resolveSymbolicLinksSync(),
  );
  final specs = discoverPackagePatches(workspaceRoot: root);
  if (specs.isEmpty) {
    return const <PackagePatchResult>[];
  }

  final pubspecFile = File(_join(root.path, 'pubspec.yaml'));
  if (pubspecFile.existsSync()) {
    final pubspecContent = pubspecFile.readAsStringSync();
    for (final spec in specs) {
      _validatePubspecAlignment(spec, pubspecContent);
    }
  }

  final results = <PackagePatchResult>[];
  for (final spec in specs) {
    final result = await _ensureSinglePackagePatch(
      root: root,
      spec: spec,
      pubCacheDir: pubCacheDir,
      flutterBin: flutterBin,
      checkOnly: checkOnly,
      force: force,
      quiet: quiet,
    );
    results.add(result);
  }
  return results;
}

Future<PackagePatchResult> _ensureSinglePackagePatch({
  required Directory root,
  required PackagePatchSpec spec,
  required Directory? pubCacheDir,
  required String? flutterBin,
  required bool checkOnly,
  required bool force,
  required bool quiet,
}) async {
  final targetDir = Directory(_join(root.path, spec.targetRelativePath));
  final currentStatus = _inspectTargetStatus(targetDir, spec);

  if (!force && currentStatus == PackagePatchStatus.upToDate) {
    return PackagePatchResult(
      spec: spec,
      status: PackagePatchStatus.upToDate,
      targetDir: targetDir,
    );
  }

  if (checkOnly) {
    return PackagePatchResult(
      spec: spec,
      status: currentStatus,
      targetDir: targetDir,
    );
  }

  final patchesOutputRoot = Directory(
    _join(root.path, patchedPackagesRootPath),
  );
  patchesOutputRoot.createSync(recursive: true);

  final lockFile = File(
    _join(patchesOutputRoot.path, '.${spec.packageName}.lock'),
  );
  final lock = await lockFile.open(mode: FileMode.append);
  try {
    await lock.lock(FileLock.blockingExclusive);

    if (!force &&
        _inspectTargetStatus(targetDir, spec) == PackagePatchStatus.upToDate) {
      return PackagePatchResult(
        spec: spec,
        status: PackagePatchStatus.upToDate,
        targetDir: targetDir,
      );
    }

    final resolvedPubCache = pubCacheDir ?? resolvePubCacheDirectory();
    var sourceDir = _findCachedPackageDir(
      resolvedPubCache,
      spec.packageName,
      spec.baseVersion,
    );

    if (sourceDir == null) {
      if (!quiet) {
        stdout.writeln(
          '==> 本地 PUB_CACHE 缺少 ${spec.packageName}@${spec.baseVersion}，正在拉取干净原包...',
        );
      }
      final flutter = flutterBin ?? _resolveFlutterExecutable(root);
      final addResult = await Process.run(
        flutter,
        ['pub', 'cache', 'add', spec.packageName, '--version', spec.baseVersion],
        workingDirectory: root.path,
        runInShell: Platform.isWindows,
        environment: pubCacheDir != null
            ? {...Platform.environment, 'PUB_CACHE': pubCacheDir.path}
            : null,
      );
      if (addResult.exitCode != 0) {
        throw StateError(
          '拉取 ${spec.packageName}@${spec.baseVersion} 失败（exit=${addResult.exitCode}）。\n'
          '请检查网络或手动执行：$flutter pub cache add ${spec.packageName} --version ${spec.baseVersion}\n'
          '${addResult.stdout}${addResult.stderr}',
        );
      }
      sourceDir = _findCachedPackageDir(
        resolvedPubCache,
        spec.packageName,
        spec.baseVersion,
      );
    }

    if (sourceDir == null) {
      throw StateError(
        '未能在 PUB_CACHE (${resolvedPubCache.path}) 中找到 '
        '${spec.packageName}-${spec.baseVersion}。\n'
        '请检查 PUB_CACHE 配置或手动执行：flutter pub cache add ${spec.packageName} --version ${spec.baseVersion}',
      );
    }

    final stagingDir = Directory(
      _join(
        patchesOutputRoot.path,
        '.${spec.packageName}.staging.$pid.${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    stagingDir.createSync(recursive: true);

    try {
      _copyDirectory(sourceDir, stagingDir);

      // 使用绝对路径和 GIT_CEILING_DIRECTORIES，避免 git apply 误把主仓当作目标仓库。
      final patchAbsPath = spec.patchFile.absolute.path;
      final applyResult = await Process.run(
        'git',
        ['-c', 'core.longpaths=true', 'apply', '--whitespace=nowarn', patchAbsPath],
        workingDirectory: stagingDir.path,
        environment: {
          ...Platform.environment,
          'GIT_CEILING_DIRECTORIES': patchesOutputRoot.path,
        },
      );
      if (applyResult.exitCode != 0) {
        throw StateError(
          '应用第三方包补丁失败：${spec.patchFile.path}\n'
          '目标包：${spec.packageName}@${spec.baseVersion}\n'
          '若你刚刚升级了 ${spec.packageName}，请按 tool/package_patches/README.md 在新版本上重新对齐补丁。\n'
          '${applyResult.stdout}${applyResult.stderr}',
        );
      }

      File(_join(stagingDir.path, _metaFileName)).writeAsStringSync(
        _formatMeta(spec),
      );
      File(_join(stagingDir.path, _appliedPatchFileName)).writeAsStringSync(
        spec.normalizedPatchContent,
      );

      if (targetDir.existsSync()) {
        targetDir.deleteSync(recursive: true);
      }
      stagingDir.renameSync(targetDir.path);
    } catch (_) {
      if (stagingDir.existsSync()) {
        try {
          stagingDir.deleteSync(recursive: true);
        } catch (_) {}
      }
      rethrow;
    }

    if (!quiet) {
      stdout.writeln(
        '==> 已应用包补丁: ${spec.packageName}@${spec.baseVersion} -> ${spec.targetRelativePath}',
      );
    }

    return PackagePatchResult(
      spec: spec,
      status: PackagePatchStatus.applied,
      targetDir: targetDir,
    );
  } finally {
    await lock.close();
  }
}

PackagePatchStatus _inspectTargetStatus(
  Directory targetDir,
  PackagePatchSpec spec,
) {
  if (!targetDir.existsSync() ||
      !File(_join(targetDir.path, 'pubspec.yaml')).existsSync()) {
    return PackagePatchStatus.missing;
  }

  final metaFile = File(_join(targetDir.path, _metaFileName));
  final appliedPatchFile = File(_join(targetDir.path, _appliedPatchFileName));
  if (!metaFile.existsSync() || !appliedPatchFile.existsSync()) {
    return PackagePatchStatus.stale;
  }

  final meta = metaFile.readAsStringSync().replaceAll('\r\n', '\n');
  if (meta != _formatMeta(spec)) {
    return PackagePatchStatus.stale;
  }

  final applied = appliedPatchFile.readAsStringSync().replaceAll('\r\n', '\n');
  if (applied != spec.normalizedPatchContent) {
    return PackagePatchStatus.stale;
  }

  return PackagePatchStatus.upToDate;
}

String _formatMeta(PackagePatchSpec spec) =>
    'package=${spec.packageName}\nbase-version=${spec.baseVersion}\n';

/// 校验 `pubspec.yaml` 中该包的依赖版本与 `dependency_overrides` 声明是否与补丁一致。
void _validatePubspecAlignment(PackagePatchSpec spec, String pubspecContent) {
  final expectedPath = spec.targetRelativePath;
  final overrideSection = _extractTopLevelYamlSection(
    pubspecContent,
    'dependency_overrides',
  );
  if (overrideSection == null ||
      !overrideSection.contains('${spec.packageName}:') ||
      !overrideSection.contains(expectedPath)) {
    throw StateError(
      'pubspec.yaml 缺少补丁包 ${spec.packageName} 的 dependency_overrides 映射。\n'
      '请在 pubspec.yaml 的 dependency_overrides 下添加：\n'
      '  ${spec.packageName}:\n'
      '    path: $expectedPath\n'
      '详见 $packagePatchesDirPath/README.md。',
    );
  }

  final depConstraint =
      _extractDependencyConstraint(pubspecContent, 'dependencies', spec.packageName) ??
      _extractDependencyConstraint(
        pubspecContent,
        'dev_dependencies',
        spec.packageName,
      );
  if (depConstraint != null &&
      !_isBaseVersionCompatibleWithConstraint(spec.baseVersion, depConstraint)) {
    throw StateError(
      '第三方包版本与补丁不匹配：pubspec.yaml 中 ${spec.packageName} 声明为 "$depConstraint"，'
      '但 ${spec.patchFile.path} 的 base-version 为 ${spec.baseVersion}。\n'
      '升级依赖时请按 $packagePatchesDirPath/README.md 更新对应补丁与 base-version。',
    );
  }
}

String? _extractTopLevelYamlSection(String yaml, String sectionName) {
  final lines = yaml.replaceAll('\r\n', '\n').split('\n');
  final buf = StringBuffer();
  var inSection = false;
  for (final line in lines) {
    final isTopLevel =
        line.isNotEmpty && !line.startsWith(' ') && !line.startsWith('#');
    if (isTopLevel) {
      if (line.trim() == '$sectionName:') {
        inSection = true;
        continue;
      }
      if (inSection) break;
    } else if (inSection) {
      buf.writeln(line);
    }
  }
  return buf.isEmpty ? null : buf.toString();
}

String? _extractDependencyConstraint(
  String yaml,
  String sectionName,
  String packageName,
) {
  final section = _extractTopLevelYamlSection(yaml, sectionName);
  if (section == null) return null;
  final pattern = RegExp(
    '^  ${RegExp.escape(packageName)}:\\s*([^#\\n]+)',
    multiLine: true,
  );
  final match = pattern.firstMatch(section);
  if (match == null) return null;
  final value = match.group(1)!.trim();
  if (value.isEmpty) return null;
  if ((value.startsWith('"') && value.endsWith('"')) ||
      (value.startsWith("'") && value.endsWith("'"))) {
    return value.substring(1, value.length - 1).trim();
  }
  return value;
}

bool _isBaseVersionCompatibleWithConstraint(
  String baseVersion,
  String constraint,
) {
  final trimmed = constraint.trim();
  if (trimmed.isEmpty || trimmed == 'any') return true;
  final base = _parseSemver(baseVersion);
  if (base == null) return true;

  if (trimmed.startsWith('^')) {
    final floor = _parseSemver(trimmed.substring(1).trim());
    if (floor == null) return true;
    if (_compareSemver(base, floor) < 0) return false;
    if (floor.major > 0) {
      return base.major == floor.major;
    }
    if (floor.minor > 0) {
      return base.major == 0 && base.minor == floor.minor;
    }
    return base.major == 0 && base.minor == 0 && base.patch == floor.patch;
  }

  final exact = _parseSemver(trimmed);
  if (exact != null) {
    return _compareSemver(base, exact) == 0;
  }

  // 复合范围（如 >=1.5.0 <2.0.0）
  final rangeRe = RegExp(r'(>=|<=|>|<)\s*(\d+\.\d+\.\d+)');
  final matches = rangeRe.allMatches(trimmed).toList();
  if (matches.isEmpty) return true;
  for (final m in matches) {
    final op = m.group(1)!;
    final target = _parseSemver(m.group(2)!);
    if (target == null) continue;
    final cmp = _compareSemver(base, target);
    final ok = switch (op) {
      '>=' => cmp >= 0,
      '<=' => cmp <= 0,
      '>' => cmp > 0,
      '<' => cmp < 0,
      _ => true,
    };
    if (!ok) return false;
  }
  return true;
}

({int major, int minor, int patch})? _parseSemver(String raw) {
  final match = RegExp(r'^(\d+)\.(\d+)\.(\d+)').firstMatch(raw.trim());
  if (match == null) return null;
  return (
    major: int.parse(match.group(1)!),
    minor: int.parse(match.group(2)!),
    patch: int.parse(match.group(3)!),
  );
}

int _compareSemver(
  ({int major, int minor, int patch}) a,
  ({int major, int minor, int patch}) b,
) {
  if (a.major != b.major) return a.major.compareTo(b.major);
  if (a.minor != b.minor) return a.minor.compareTo(b.minor);
  return a.patch.compareTo(b.patch);
}

/// 解析本机 `PUB_CACHE` 根目录（兼容 Windows / macOS / Linux 与自定义环境变量）。
Directory resolvePubCacheDirectory() {
  final envPubCache = Platform.environment['PUB_CACHE']?.trim();
  if (envPubCache != null && envPubCache.isNotEmpty) {
    return Directory(envPubCache);
  }
  if (Platform.isWindows) {
    final localAppData = Platform.environment['LOCALAPPDATA']?.trim();
    if (localAppData != null && localAppData.isNotEmpty) {
      return Directory(_join(localAppData, r'Pub\Cache'));
    }
    final userProfile = Platform.environment['USERPROFILE']?.trim() ?? '';
    return Directory(_join(userProfile, r'AppData\Local\Pub\Cache'));
  }
  final home = Platform.environment['HOME']?.trim() ?? '';
  return Directory(_join(home, '.pub-cache'));
}

Directory? _findCachedPackageDir(
  Directory pubCacheDir,
  String packageName,
  String version,
) {
  final hostedDir = Directory(_join(pubCacheDir.path, 'hosted'));
  if (!hostedDir.existsSync()) {
    return null;
  }
  final expectedFolder = '$packageName-$version';
  final hostDirs = hostedDir.listSync(followLinks: false).whereType<Directory>().toList()
    ..sort((a, b) {
      // 优先 pub.dev，再兼容任意镜像源（pub.flutter-io.cn 等）。
      final aIsPubDev = a.path.endsWith('pub.dev') ? 0 : 1;
      final bIsPubDev = b.path.endsWith('pub.dev') ? 0 : 1;
      if (aIsPubDev != bIsPubDev) return aIsPubDev.compareTo(bIsPubDev);
      return a.path.compareTo(b.path);
    });

  for (final host in hostDirs) {
    final candidate = Directory(_join(host.path, expectedFolder));
    if (candidate.existsSync() &&
        File(_join(candidate.path, 'pubspec.yaml')).existsSync()) {
      return candidate;
    }
  }
  return null;
}

void _copyDirectory(Directory source, Directory destination) {
  final sourceDir = Directory(_toPlatformPath(source.path));
  for (final entity in sourceDir.listSync(followLinks: false)) {
    final name = entity.uri.pathSegments.where((s) => s.isNotEmpty).last;
    if (name == '.git') continue;
    final targetPath = _toPlatformPath(_join(destination.path, name));
    if (entity is Directory) {
      final subDir = Directory(targetPath)..createSync(recursive: true);
      _copyDirectory(entity, subDir);
    } else if (entity is File) {
      entity.copySync(targetPath);
    } else if (entity is Link) {
      Link(targetPath).createSync(entity.targetSync());
    }
  }
}

/// Windows 下路径超过 240 字符时自动加 `\\?\` 扩展前缀，避免第三方包内深层目录触发 MAX_PATH。
String _toPlatformPath(String path) {
  if (!Platform.isWindows || path.length < 240 || path.startsWith(r'\\?\')) {
    return path;
  }
  final normalized = path.replaceAll('/', '\\');
  if (normalized.startsWith(r'\\')) {
    return r'\\?\UNC\' + normalized.substring(2);
  }
  return r'\\?\' + normalized;
}

String _resolveFlutterExecutable(Directory workspaceRoot) {
  final exeName = Platform.isWindows ? 'flutter.bat' : 'flutter';
  final candidates = <String?>[
    Platform.environment['FLUTTER_BIN'],
    _flutterBinFromHome(Platform.environment['FLUXDO_FLUTTER_HOME'], exeName),
    _flutterBinFromHome(Platform.environment['FLUTTER_ROOT'], exeName),
    _flutterBinFromDartExe(exeName),
    _flutterBinFromHome(
      _join(workspaceRoot.path, '.tooling/flutter_sdk'),
      exeName,
    ),
  ];
  for (final candidate in candidates) {
    final value = candidate?.trim();
    if (value != null && value.isNotEmpty && File(value).existsSync()) {
      return value;
    }
  }
  return exeName;
}

String? _flutterBinFromHome(String? home, String exeName) {
  final trimmed = home?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  return _join(_join(trimmed, 'bin'), exeName);
}

String? _flutterBinFromDartExe(String exeName) {
  final normalized = Platform.resolvedExecutable.replaceAll('\\', '/');
  const marker = '/bin/cache/dart-sdk/bin/';
  final idx = normalized.lastIndexOf(marker);
  if (idx <= 0) return null;
  final home = normalized.substring(0, idx);
  return _join(_join(home, 'bin'), exeName);
}

String _join(String a, String b) {
  final sep = Platform.pathSeparator;
  final left = a.replaceAll('/', sep).replaceAll('\\', sep);
  final right = b.replaceAll('/', sep).replaceAll('\\', sep);
  if (left.endsWith(sep)) return '$left$right';
  return '$left$sep$right';
}

Future<void> main(List<String> args) async {
  final checkOnly = args.contains('--check');
  final force = args.contains('--force');
  final quiet = args.contains('--quiet');

  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln('''
用法: dart tool/package_patch.dart [--check] [--force] [--quiet]

自动扫描 $packagePatchesDirPath/*.patch，从本地 PUB_CACHE 拷贝干净原包到
$patchedPackagesRootPath/<包名> 并应用补丁（绝不修改全局 PUB_CACHE）。
''');
    return;
  }

  final scriptDir = Directory.fromUri(Platform.script.resolve('.'));
  final workspaceRoot = scriptDir.parent;

  try {
    final results = await ensurePackagePatches(
      workspaceRoot: workspaceRoot,
      checkOnly: checkOnly,
      force: force,
      quiet: quiet,
    );

    if (results.isEmpty) {
      if (!quiet) {
        stdout.writeln('==> 未发现待应用的第三方包补丁');
      }
      return;
    }

    if (checkOnly) {
      var hasProblem = false;
      for (final item in results) {
        final label = '${item.spec.packageName}@${item.spec.baseVersion}';
        switch (item.status) {
          case PackagePatchStatus.upToDate:
          case PackagePatchStatus.applied:
            if (!quiet) {
              stdout.writeln(
                '[OK] 包补丁 $label -> ${item.spec.targetRelativePath}',
              );
            }
          case PackagePatchStatus.missing:
            hasProblem = true;
            stderr.writeln(
              '[MISSING] 包补丁 $label 尚未准备，请执行 mise r sync 或 dart tool/package_patch.dart',
            );
          case PackagePatchStatus.stale:
            hasProblem = true;
            stderr.writeln(
              '[STALE] 包补丁 $label 已过期或与补丁文件不一致，请执行 mise r sync 或 dart tool/package_patch.dart',
            );
        }
      }
      if (hasProblem) {
        exitCode = 1;
      }
      return;
    }

    if (!quiet) {
      final appliedCount = results
          .where((r) => r.status == PackagePatchStatus.applied)
          .length;
      if (appliedCount == 0) {
        stdout.writeln('==> 第三方包补丁均已是最新状态 (${results.length} 项)');
      }
    }
  } catch (error) {
    stderr.writeln('!! 第三方包补丁处理失败：$error');
    exitCode = 1;
  }
}
