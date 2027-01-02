import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../services/blob_image_cache.dart';
import '../common/cached_image.dart';

/// 只读取发布日志末尾的作者签名，不把正文中的提及算作贡献者。
Future<List<String>> _readCredits(String notes) async {
  final signature = RegExp(r' by @([a-zA-Z0-9-]+)[ \t]*$', multiLine: true);
  final users = <String, String>{};
  for (final match in signature.allMatches(notes)) {
    final name = match[1]!;
    users.putIfAbsent(name.toLowerCase(), () => name);
  }
  return [for (final key in users.keys.toList()..sort()) users[key]!];
}

Future<List<String>> aboutContributorsOf(BuildContext context) =>
    DefaultAssetBundle.of(context)
        .loadStructuredData('CHANGELOG.md', _readCredits);

/// 主画面和名单使用同一份小尺寸缓存。离线或账号改名时显示首字母。
class ContributorAvatar extends StatelessWidget {
  const ContributorAvatar(this.name, {super.key});

  static const size = 36.0;
  final String name;

  @override
  Widget build(BuildContext context) {
    final scheme = FluxTheme.of(context).colorScheme;
    final fallback = ColoredBox(
      color: scheme.primaryContainer,
      child: Center(
        child: Text(
          name[0].toUpperCase(),
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: scheme.onPrimaryContainer,
          ),
        ),
      ),
    );
    return ExcludeSemantics(
      child: ClipOval(
        child: SizedBox.square(
          dimension: size,
          child: CachedImage(
            url: 'https://avatars.githubusercontent.com/$name?s=96',
            bucket: BlobImageCache.avatarBucket,
            memCacheWidth: 96,
            fit: BoxFit.cover,
            placeholder: (_) => fallback,
            errorBuilder: (_, _, _) => fallback,
          ),
        ),
      ),
    );
  }
}

class AboutContributors extends StatelessWidget {
  const AboutContributors({
    super.key,
    required this.openUrl,
    this.topInset = 0,
  });

  final double topInset;

  final ValueChanged<String> openUrl;

  @override
  Widget build(BuildContext context) => FutureBuilder<List<String>>(
    future: aboutContributorsOf(context),
    builder: (context, snapshot) {
      final names = snapshot.data ?? const <String>[];
      final count = names.length + 1;
      return CustomScrollView(
        shrinkWrap: true,
        slivers: [
          // 占位随正文滚动，定位列表项时仍避开覆盖在上方的标题。
          if (topInset > 0)
            PinnedHeaderSliver(child: SizedBox(height: topInset)),
          SliverList.builder(
            itemCount: count,
            itemBuilder: (context, index) {
              final name = index == 0 ? null : names[index - 1];
              return FluxListItem(
                index: index,
                count: count,
                gap: FluxListGroup.defaultGap,
                dividerInsets: FluxListGroup.dividerAfterLeading(
                  ContributorAvatar.size,
                ),
                child: FluxListRow(
                  title: Text(name ?? 'GitHub'),
                  leading: name == null
                      ? SizedBox.square(
                          dimension: ContributorAvatar.size,
                          child: Center(child: AppIcon(AppIcons.sourceCode)),
                        )
                      : ContributorAvatar(name),
                  trailing: AppIcon(AppIcons.openInNew, size: 18),
                  onTap: () => openUrl(
                    name == null
                        ? 'https://github.com/Lingyan000/fluxdo/graphs/contributors'
                        : 'https://github.com/$name',
                  ),
                ),
              );
            },
          ),
        ],
      );
    },
  );
}
