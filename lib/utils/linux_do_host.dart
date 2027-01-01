/// linux.do 站点域名判断工具。
///
/// 统一覆盖主域名 `linux.do` 及所有子域名（如 `www.linux.do`、`meta.linux.do`、
/// `cdk.linux.do`），供深链入口与站内链接分流共用，避免各处手写 host 判断不一致。
const String linuxDoRootDomain = 'linux.do';

/// 判断 host 是否属于 linux.do 或其任意子域名。
///
/// - 不区分大小写，忽略 FQDN 末尾的点
/// - 只匹配完整域名标签：`evil-linux.do`、`linux.do.example.com` 均返回 false
bool isLinuxDoHost(String host) {
  var normalized = host.trim().toLowerCase();
  if (normalized.endsWith('.')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  if (normalized.isEmpty) return false;
  if (normalized == linuxDoRootDomain) return true;
  if (!normalized.endsWith('.$linuxDoRootDomain')) return false;
  final labels = normalized.split('.');
  return labels.length >= 3 && labels.every((label) => label.isNotEmpty);
}

/// 是否是 HTTP(S) 协议。
bool isLinuxDoHttpScheme(String scheme) {
  final normalized = scheme.toLowerCase();
  return normalized == 'http' || normalized == 'https';
}

/// 判断 URI 是否是指向 linux.do 或其子域名的 HTTP(S) 链接。
bool isLinuxDoUri(Uri uri) =>
    isLinuxDoHttpScheme(uri.scheme) && isLinuxDoHost(uri.host);
