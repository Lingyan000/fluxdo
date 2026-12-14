import 'dart:math' as math;

import 'package:crypto/crypto.dart' show md5;
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../utils/time_utils.dart';
import 'svg_image_cookies.dart';

/// SVG 可以由服务端按实时数据生成；文件保留期不能充当 HTTP 有效期。
class ImageHttpCachePolicy {
  /// 保持磁盘协议使用的 MD5 不变。大图校验不占用滚动帧的 UI 线程。
  static Future<String> contentDigest(Uint8List bytes) =>
      bytes.length < 64 << 10
      ? SynchronousFuture(_digest(bytes))
      : compute(_digest, bytes, debugLabel: 'image.contentDigest');

  static String _digest(Uint8List bytes) => md5.convert(bytes).toString();

  const ImageHttpCachePolicy({
    required this.freshUntil,
    this.cacheControl,
    this.expires,
    this.etag,
    this.lastModified,
    this.contentHash,
    this.cookieKey,
    this._verifiedSingleHopAnonymous = false,
    this.responseSeq,
    this.verifiedUrlRevocation,
    this.verifiedUrl,
    this.verifiedSessionId,
    this.isSvgContent = true,
  });

  final DateTime freshUntil;
  final String? cacheControl;
  final String? expires;
  final String? etag;
  final String? lastModified;
  final String? contentHash;
  final String? cookieKey;

  /// 本次响应体是否确为 SVG 格式（与 HTTP 缓存策略本身解耦，避免同 URL 返回 PNG 时的
  /// no-store 策略被渲染层误判为 SVG 格式）。
  final bool isSvgContent;

  final bool _verifiedSingleHopAnonymous;

  /// 本次 HTTP 响应的单调递增进程内序号（仅内存，不持久化到磁盘），
  /// 用于核对响应字节实例上的 `Expando` trace 与当前策略是否同源，阻断不安全 304 复用旧 200 的 trace。
  final int? responseSeq;

  /// 验证该策略为单跳匿名公开响应时的进程内 URL 撤销代次（持久化到磁盘元数据）。
  /// 另一桶撤销该 URL 后，旧策略（无论本进程内存对象、已落盘或序列化后延迟提交的磁盘文件）
  /// 都将低于当前进程撤销代次，强制无条件重新走网络验证。
  final int? verifiedUrlRevocation;

  /// 验证该策略时对应的规范 URL（持久化到磁盘元数据），
  /// 用于在磁盘写入排队、落盘提交及本进程重读磁盘策略时实时复核 URL 撤销代次。
  final String? verifiedUrl;

  /// 验证该策略时绑定的进程运行期会话标识（持久化到磁盘元数据）。
  /// 同一进程内内存策略 LRU 淘汰后重读磁盘 `.http.json` 可正常复用；
  /// 进程冷重启后会话标识切换，全部上一进程的 SVG 磁盘缓存自动失效并无条件重拉，
  /// 从根源消除跨进程复活已撤销缓存以及磁盘满/只读/损坏等外部账本故障面。
  final String? verifiedSessionId;

  /// 该策略是否在生成后被并发跨桶撤销，或已跨进程冷重启失效。
  bool get _isRevoked =>
      _verifiedSingleHopAnonymous &&
      (verifiedUrl == null ||
          verifiedUrlRevocation == null ||
          verifiedSessionId == null ||
          verifiedSessionId != SvgImageCookies.processSessionId ||
          SvgImageCookies.urlRevocationOf(verifiedUrl!) !=
              verifiedUrlRevocation);

  /// 该策略是否因并发跨桶撤销或进程冷重启而作废（与服务端自身返回的 `Cache-Control: no-store` 区分）。
  bool get isRevoked => _isRevoked;

  /// 该磁盘缓存策略是否由下载层验证为「单跳无重定向、无 Cookie、无 Set-Cookie」的纯公开响应，
  /// 且属于当前进程会话、尚未被并发撤销。升级前或上一进程遗留的 `.http.json` 会在 [fromJson] 自动失效。
  bool get verifiedSingleHopAnonymous =>
      _verifiedSingleHopAnonymous && !_isRevoked;

  static final Expando<
    ({
      int responseSeq,
      bool verifiedSingleHopAnonymous,
      int? verifiedUrlRevocation,
      String? verifiedUrl,
      String? verifiedSessionId,
      SvgImageCredentialTrace? responseTrace,
    })
  >
  _responseMetaByHeaders =
      Expando<
        ({
          int responseSeq,
          bool verifiedSingleHopAnonymous,
          int? verifiedUrlRevocation,
          String? verifiedUrl,
          String? verifiedSessionId,
          SvgImageCredentialTrace? responseTrace,
        })
      >('ImageHttpCachePolicyResponseMeta');

  /// 由下载层将本次响应序号、单跳匿名验证结果及（304 等空体响应的）逐跳凭据链
  /// 原子绑定到 [Headers] 实例，不污染 HTTP 头映射，外部服务端无法伪造。
  static void attachResponseMeta(
    Headers headers, {
    required int responseSeq,
    required bool verifiedSingleHopAnonymous,
    int? verifiedUrlRevocation,
    String? verifiedUrl,
    String? verifiedSessionId,
    SvgImageCredentialTrace? responseTrace,
  }) {
    _responseMetaByHeaders[headers] = (
      responseSeq: responseSeq,
      verifiedSingleHopAnonymous: verifiedSingleHopAnonymous,
      verifiedUrlRevocation: verifiedUrlRevocation,
      verifiedUrl: verifiedUrl,
      verifiedSessionId: verifiedSessionId,
      responseTrace: responseTrace,
    );
  }

  /// 读取绑定在响应头上的本次请求逐跳凭据链（供 304 复用缓存正文时附着到独立字节副本）。
  static SvgImageCredentialTrace? responseTraceForHeaders(Headers headers) =>
      _responseMetaByHeaders[headers]?.responseTrace;

  Set<String> get _directives => {
    for (final part in (cacheControl ?? '').toLowerCase().split(','))
      part.trim().split('=').first,
  };

  bool get noStore => _isRevoked || _directives.contains('no-store');

  bool isFresh(DateTime now) =>
      !noStore && !_directives.contains('no-cache') && now.isBefore(freshUntil);

  Map<String, String> get validationHeaders => _isRevoked
      ? const <String, String>{}
      : {
          'If-None-Match': ?etag,
          'If-Modified-Since': ?lastModified,
        };

  factory ImageHttpCachePolicy.fromResponse(
    Headers headers, {
    required DateTime receivedAt,
    ImageHttpCachePolicy? previous,
    String? contentHash,
    String? cookieKey,
    bool isSvgContent = true,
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
    final meta = _responseMetaByHeaders[headers];
    final directives = {
      for (final part in (control ?? '').toLowerCase().split(','))
        part.trim().split('=').first,
    };
    final isNoStore = directives.contains('no-store');
    final verified = !isNoStore && (meta?.verifiedSingleHopAnonymous ?? false);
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
      verifiedSingleHopAnonymous: verified,
      responseSeq: meta?.responseSeq,
      verifiedUrlRevocation: verified ? meta?.verifiedUrlRevocation : null,
      verifiedUrl: verified ? meta?.verifiedUrl : null,
      verifiedSessionId: verified ? meta?.verifiedSessionId : null,
      isSvgContent: isSvgContent,
    );
  }

  Map<String, Object?> toJson() {
    if (_isRevoked) {
      // 响应读完后、磁盘提交前已被并发撤销：严禁将旧条目持久化为已验证公开单跳或保留校验头。
      return {
        'freshUntil': 0,
        'cacheControl': 'no-store',
        'expires': null,
        'etag': null,
        'lastModified': null,
        'contentHash': null,
        'cookieKey': null,
        'verifiedSingleHopAnonymous': false,
        'verifiedUrl': null,
        'verifiedUrlRevocation': null,
        'verifiedSessionId': null,
      };
    }
    return {
      'freshUntil': freshUntil.millisecondsSinceEpoch,
      'cacheControl': cacheControl,
      'expires': expires,
      'etag': etag,
      'lastModified': lastModified,
      'contentHash': contentHash,
      'cookieKey': cookieKey,
      'verifiedSingleHopAnonymous': _verifiedSingleHopAnonymous,
      'verifiedUrl': verifiedUrl == null
          ? null
          : SvgImageCookies.canonicalUrlKey(verifiedUrl!),
      'verifiedUrlRevocation': verifiedUrlRevocation,
      'verifiedSessionId': verifiedSessionId,
    };
  }

  factory ImageHttpCachePolicy.fromJson(Map<String, dynamic> json) {
    final verified = json['verifiedSingleHopAnonymous'] == true;
    final verifiedUrl = json['verifiedUrl'] as String?;
    final verifiedUrlRevocation = json['verifiedUrlRevocation'] as int?;
    final verifiedSessionId = json['verifiedSessionId'] as String?;
    if (!verified ||
        verifiedUrl == null ||
        verifiedUrlRevocation == null ||
        verifiedSessionId == null ||
        verifiedSessionId != SvgImageCookies.processSessionId ||
        SvgImageCookies.urlRevocationOf(verifiedUrl) != verifiedUrlRevocation) {
      // 升级前遗留、上一进程冷重启遗留、或落盘/序列化后已被跨桶撤销的磁盘元数据：
      // 弃用旧内容哈希与旧 ETag/Last-Modified，促使调用方首次读取即无条件重新请求。
      return ImageHttpCachePolicy(
        freshUntil: DateTime.fromMillisecondsSinceEpoch(0),
        cacheControl: 'no-store',
      );
    }
    return ImageHttpCachePolicy(
      freshUntil: DateTime.fromMillisecondsSinceEpoch(
        json['freshUntil'] as int,
      ),
      cacheControl: json['cacheControl'] as String?,
      expires: json['expires'] as String?,
      etag: json['etag'] as String?,
      lastModified: json['lastModified'] as String?,
      contentHash: json['contentHash'] as String?,
      cookieKey: json['cookieKey'] as String?,
      verifiedSingleHopAnonymous: true,
      verifiedUrl: SvgImageCookies.canonicalUrlKey(verifiedUrl),
      verifiedUrlRevocation: verifiedUrlRevocation,
      verifiedSessionId: verifiedSessionId,
    );
  }
}
