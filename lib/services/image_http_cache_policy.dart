import 'dart:math' as math;

import 'package:dio/dio.dart';

import '../utils/time_utils.dart';

/// SVG 可以由服务端按实时数据生成；文件保留期不能充当 HTTP 有效期。
class ImageHttpCachePolicy {
  const ImageHttpCachePolicy({
    required this.freshUntil,
    this.cacheControl,
    this.expires,
    this.etag,
    this.lastModified,
    this.contentHash,
    this.cookieKey,
  });

  final DateTime freshUntil;
  final String? cacheControl;
  final String? expires;
  final String? etag;
  final String? lastModified;
  final String? contentHash;
  final String? cookieKey;

  Set<String> get _directives => {
    for (final part in (cacheControl ?? '').toLowerCase().split(','))
      part.trim().split('=').first,
  };

  bool get noStore => _directives.contains('no-store');

  bool isFresh(DateTime now) =>
      !noStore && !_directives.contains('no-cache') && now.isBefore(freshUntil);

  Map<String, String> get validationHeaders => {
    'If-None-Match': ?etag,
    'If-Modified-Since': ?lastModified,
  };

  factory ImageHttpCachePolicy.fromResponse(
    Headers headers, {
    required DateTime receivedAt,
    ImageHttpCachePolicy? previous,
    String? contentHash,
    String? cookieKey,
  }) {
    // 304 未提供的缓存字段继续使用原响应，Date/Age 则属于本次响应。
    final control =
        headers['cache-control']?.join(',') ?? previous?.cacheControl;
    final expires = headers.value('expires') ?? previous?.expires;
    final maxAgeMatch = RegExp(
      r'(?:^|,)\s*max-age\s*=\s*"?(\d+)"?\s*(?:,|$)',
      caseSensitive: false,
    ).firstMatch(control ?? '');
    final maxAge = int.tryParse(maxAgeMatch?.group(1) ?? '');
    final date = TimeUtils.parseHttpDate(headers.value('date'));
    final ageSeconds = math.max(
      0,
      int.tryParse(headers.value('age') ?? '') ?? 0,
    );
    final apparentAge = date == null
        ? Duration.zero
        : receivedAt.difference(date);
    final age = math.max(ageSeconds, apparentAge.inSeconds);
    final lifetime =
        maxAge ??
        (TimeUtils.parseHttpDate(expires)
                ?.difference(date ?? receivedAt)
                .inSeconds ??
            0);
    return ImageHttpCachePolicy(
      freshUntil: receivedAt.add(
        Duration(seconds: math.max(0, lifetime - age)),
      ),
      cacheControl: control,
      expires: expires,
      etag: headers.value('etag') ?? previous?.etag,
      lastModified: headers.value('last-modified') ?? previous?.lastModified,
      contentHash: contentHash,
      cookieKey: cookieKey,
    );
  }

  Map<String, Object?> toJson() => {
    'freshUntil': freshUntil.millisecondsSinceEpoch,
    'cacheControl': cacheControl,
    'expires': expires,
    'etag': etag,
    'lastModified': lastModified,
    'contentHash': contentHash,
    'cookieKey': cookieKey,
  };

  factory ImageHttpCachePolicy.fromJson(Map<String, dynamic> json) =>
      ImageHttpCachePolicy(
        freshUntil: DateTime.fromMillisecondsSinceEpoch(
          json['freshUntil'] as int,
        ),
        cacheControl: json['cacheControl'] as String?,
        expires: json['expires'] as String?,
        etag: json['etag'] as String?,
        lastModified: json['lastModified'] as String?,
        contentHash: json['contentHash'] as String?,
        cookieKey: json['cookieKey'] as String?,
      );
}
