import '../utils/time_utils.dart';

class InviteLinkResponse {
  final String inviteLink;
  final InviteLinkDetails? invite;

  const InviteLinkResponse({required this.inviteLink, this.invite});

  factory InviteLinkResponse.fromJson(Map<String, dynamic> json) {
    final linkValue =
        json['invite_link'] ??
        json['invite_url'] ??
        json['url'] ??
        json['link'];
    final inviteLink = linkValue is String ? linkValue : '';
    InviteLinkDetails? invite;
    final inviteJson = json['invite'];
    if (inviteJson is Map<String, dynamic>) {
      invite = InviteLinkDetails.fromJson(inviteJson);
    } else if (json['id'] is int ||
        json.containsKey('created_at') ||
        json.containsKey('invite_key') ||
        json.containsKey('expired') ||
        json.containsKey('expires_at') ||
        json.containsKey('max_redemptions_allowed')) {
      invite = InviteLinkDetails.fromJson(json);
    }
    return InviteLinkResponse(inviteLink: inviteLink, invite: invite);
  }

  Map<String, dynamic> toJson() {
    return {
      'invite_link': inviteLink,
      if (invite != null) 'invite': invite!.toJson(),
    };
  }
}

enum InviteLinkUnavailable { expired, exhausted }

class InviteLinkDetails {
  final int? id;
  final String? inviteKey;
  final int? maxRedemptionsAllowed;
  final int? redemptionCount;
  final bool? expired;
  final DateTime? createdAt;
  final DateTime? expiresAt;

  /// 仅在服务端明确返回空的到期时间时成立。缺少字段时有效期未知。
  final bool noExpiry;

  const InviteLinkDetails({
    this.id,
    this.inviteKey,
    this.maxRedemptionsAllowed,
    this.redemptionCount,
    this.expired,
    this.createdAt,
    this.expiresAt,
    this.noExpiry = false,
  });

  int? get remainingUses {
    final limit = maxRedemptionsAllowed;
    if (limit == null || limit <= 0) return null;
    return (limit - (redemptionCount ?? 0)).clamp(0, limit);
  }

  /// 只在有明确依据时停用邀请。缓存里的未过期标记可能早于当前时间。
  InviteLinkUnavailable? unavailableAt(DateTime now) {
    final expiry = expiresAt;
    if (expired == true || (expiry != null && !expiry.isAfter(now))) {
      return InviteLinkUnavailable.expired;
    }
    if (remainingUses == 0) return InviteLinkUnavailable.exhausted;
    return null;
  }

  factory InviteLinkDetails.fromJson(Map<String, dynamic> json) {
    return InviteLinkDetails(
      id: json['id'] as int?,
      inviteKey: json['invite_key'] as String?,
      maxRedemptionsAllowed: json['max_redemptions_allowed'] as int?,
      redemptionCount: json['redemption_count'] as int?,
      expired: json['expired'] as bool?,
      createdAt: TimeUtils.parseUtcTime(json['created_at'] as String?),
      expiresAt: TimeUtils.parseUtcTime(json['expires_at'] as String?),
      noExpiry: json.containsKey('expires_at') && json['expires_at'] == null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      if (id != null) 'id': id,
      if (inviteKey != null) 'invite_key': inviteKey,
      if (maxRedemptionsAllowed != null)
        'max_redemptions_allowed': maxRedemptionsAllowed,
      if (redemptionCount != null) 'redemption_count': redemptionCount,
      if (expired != null) 'expired': expired,
      if (createdAt != null) 'created_at': createdAt!.toUtc().toIso8601String(),
      if (expiresAt != null || noExpiry)
        'expires_at': expiresAt?.toUtc().toIso8601String(),
    };
  }
}
