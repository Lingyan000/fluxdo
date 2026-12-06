/// 纯 Dart 语义化版本解析与比较工具。
///
/// 供发版脚本及 `pub get` 前即可运行的引导/构建工具共享，严禁依赖 `package:*`。
library;

enum PrereleaseStyle { dot, compact, bare }

class PrereleaseInfo {
  const PrereleaseInfo({
    required this.identifier,
    required this.number,
    required this.style,
  });

  final String identifier;
  final int? number;
  final PrereleaseStyle style;
}

class SemVersion implements Comparable<SemVersion> {
  const SemVersion(this.major, this.minor, this.patch, {this.prerelease});

  static SemVersion? tryParse(String input) {
    final match = RegExp(
      r'^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?$',
    ).firstMatch(input);
    if (match == null) {
      return null;
    }
    return SemVersion(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
      prerelease: match.group(4),
    );
  }

  final int major;
  final int minor;
  final int patch;
  final String? prerelease;

  bool get isPrerelease => prerelease != null && prerelease!.isNotEmpty;
  String get coreString => '$major.$minor.$patch';

  PrereleaseInfo? get prereleaseInfo {
    final value = prerelease;
    if (value == null || value.isEmpty) {
      return null;
    }

    final dotMatch = RegExp(r'^([0-9A-Za-z-]+)\.(\d+)$').firstMatch(value);
    if (dotMatch != null) {
      return PrereleaseInfo(
        identifier: dotMatch.group(1)!,
        number: int.parse(dotMatch.group(2)!),
        style: PrereleaseStyle.dot,
      );
    }

    final compactMatch = RegExp(r'^([A-Za-z-]+)(\d+)$').firstMatch(value);
    if (compactMatch != null) {
      return PrereleaseInfo(
        identifier: compactMatch.group(1)!,
        number: int.parse(compactMatch.group(2)!),
        style: PrereleaseStyle.compact,
      );
    }

    return PrereleaseInfo(
      identifier: value,
      number: null,
      style: PrereleaseStyle.bare,
    );
  }

  int compareCore(SemVersion other) {
    if (major != other.major) {
      return major.compareTo(other.major);
    }
    if (minor != other.minor) {
      return minor.compareTo(other.minor);
    }
    return patch.compareTo(other.patch);
  }

  SemVersion withoutPrerelease() => SemVersion(major, minor, patch);

  SemVersion copyWith({
    int? major,
    int? minor,
    int? patch,
    String? prerelease,
  }) {
    return SemVersion(
      major ?? this.major,
      minor ?? this.minor,
      patch ?? this.patch,
      prerelease: prerelease,
    );
  }

  @override
  int compareTo(SemVersion other) {
    final core = compareCore(other);
    if (core != 0) {
      return core;
    }

    final left = prerelease;
    final right = other.prerelease;
    if (left == null && right == null) {
      return 0;
    }
    if (left == null) {
      return 1;
    }
    if (right == null) {
      return -1;
    }

    final leftParts = left.split('.');
    final rightParts = right.split('.');
    final maxLength = leftParts.length > rightParts.length
        ? leftParts.length
        : rightParts.length;
    for (var index = 0; index < maxLength; index++) {
      if (index >= leftParts.length) {
        return -1;
      }
      if (index >= rightParts.length) {
        return 1;
      }

      final leftPart = leftParts[index];
      final rightPart = rightParts[index];
      final leftNumber = int.tryParse(leftPart);
      final rightNumber = int.tryParse(rightPart);
      if (leftNumber != null && rightNumber != null) {
        if (leftNumber != rightNumber) {
          return leftNumber.compareTo(rightNumber);
        }
        continue;
      }
      if (leftNumber != null) {
        return -1;
      }
      if (rightNumber != null) {
        return 1;
      }
      if (leftPart != rightPart) {
        return leftPart.compareTo(rightPart);
      }
    }

    return 0;
  }

  @override
  String toString() =>
      prerelease == null ? coreString : '$coreString-$prerelease';
}

({String tagName, SemVersion version})? selectLatestReleaseTagEntry(
  Iterable<String> tags,
) {
  ({String tagName, SemVersion version})? latest;
  for (final rawTag in tags) {
    final tag = rawTag.trim();
    if (tag.isEmpty) continue;
    final normalized = tag.startsWith('v') ? tag.substring(1) : tag;
    final version = SemVersion.tryParse(normalized);
    if (version == null) continue;
    if (latest == null || version.compareTo(latest.version) > 0) {
      latest = (tagName: tag, version: version);
    }
  }
  return latest;
}

String? selectLatestReleaseTag(Iterable<String> tags) {
  return selectLatestReleaseTagEntry(tags)?.tagName;
}
