import 'dart:async';
import 'dart:convert';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/invite_link.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/pages/invite_links_page.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/flux_button_finder.dart';

class _Account extends CurrentUserNotifier {
  _Account(this.trustLevel);
  final int trustLevel;

  @override
  User build() => User(id: 12, username: 'tester', trustLevel: trustLevel);

  void emit(User? user) => state = AsyncValue.data(user);
}

class _Invites extends Fake implements DiscourseService {
  final calls = <({int max, DateTime? expiry, String? email, String? note})>[];
  final queries = <String>[];
  final pending = <Future<List<InviteLinkResponse>>>[];
  Future<InviteLinkResponse> Function()? create;

  @override
  Future<List<InviteLinkResponse>> getPendingInvites(String username) async {
    queries.add(username);
    if (pending.isEmpty) return const [];
    return pending.removeAt(0);
  }

  @override
  Future<InviteLinkResponse> createInviteLink({
    required int maxRedemptionsAllowed,
    DateTime? expiresAt,
    String? description,
    String? email,
  }) async {
    calls.add((
      max: maxRedemptionsAllowed,
      expiry: expiresAt,
      email: email,
      note: description,
    ));
    if (create != null) return create!();
    return _newInvite;
  }
}

const _oldInvite = InviteLinkResponse(
  inviteLink: 'https://example.invalid/old',
  invite: InviteLinkDetails(id: 7),
);
const _newInvite = InviteLinkResponse(
  inviteLink: 'https://example.invalid/link',
  invite: InviteLinkDetails(id: 8),
);
const _cacheKey = 'invite_link_cache:tester';

String? _shownLink(WidgetTester tester) =>
    tester.widget<FluxSelectableText>(find.byType(FluxSelectableText)).data;

Future<_Invites> _open(
  WidgetTester tester, {
  int trustLevel = 3,
  _Invites? fake,
  InviteLinkResponse? cached,
  DateTime Function() clock = DateTime.now,
}) async {
  tester.view.physicalSize = const Size(390, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  SharedPreferences.setMockInitialValues({
    if (cached != null) _cacheKey: jsonEncode(cached.toJson()),
  });
  final prefs = await SharedPreferences.getInstance();
  final api = fake ?? _Invites();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        discourseServiceProvider.overrideWithValue(api),
        currentUserProvider.overrideWith(() => _Account(trustLevel)),
      ],
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          theme: FluxThemeData.standard(platform: TargetPlatform.android),
          home: InviteLinksPage(clock: clock),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return api;
}

Finder _field(String label) => find.byWidgetPredicate(
  (widget) => widget is FluxTextField && widget.decoration?.labelText == label,
);

Finder get _submit => findFluxButton(FluxButtonVariant.filled, '创建邀请链接');

void _expectLinkActions(WidgetTester tester, {required bool enabled}) {
  for (final label in [S.current.common_copyLink, S.current.common_share]) {
    final button = tester.widget<FluxButton>(
      find.ancestor(of: find.text(label), matching: find.byType(FluxButton)),
    );
    expect(button.onPressed != null, enabled, reason: label);
  }
  expect(tester.widget<FluxButton>(_submit).onPressed, isNotNull);
  expect(
    find.byType(FluxSelectableText),
    enabled ? findsOneWidget : findsNothing,
  );
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _create(WidgetTester tester) async {
  await _tap(tester, _submit);
  // 等待成功或权限提示结束，避免计时器影响后续操作。
  await tester.pump(const Duration(seconds: 6));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('等待邀请记录时不显示空态，确认没有记录后可直接创建链接', (tester) async {
    final history = Completer<List<InviteLinkResponse>>();
    final api = _Invites()..pending.add(history.future);
    await _open(tester, fake: api);
    expect(find.byType(AppEmptyState), findsNothing);

    history.complete([]);
    await tester.pumpAndSettle();
    final empty = find.widgetWithText(AppEmptyState, S.current.invite_noLinks);
    expect(
      tester.widget<AppEmptyState>(empty).layout,
      FluxEmptyStateLayout.compact,
    );
    await _create(tester);
    expect(empty, findsNothing);
    expect(_shownLink(tester), _newInvite.inviteLink);
  });

  testWidgets('离线保留已过期的缓存链接，停用分享和复制但能创建新链接', (tester) async {
    final history = Completer<List<InviteLinkResponse>>();
    final api = _Invites()..pending.add(history.future);
    final cached = InviteLinkResponse(
      inviteLink: _oldInvite.inviteLink,
      invite: InviteLinkDetails(
        expiresAt: DateTime.now().subtract(const Duration(days: 1)),
        expired: false,
        maxRedemptionsAllowed: 1,
      ),
    );
    await _open(tester, fake: api, cached: cached);
    history.completeError(StateError('offline'));
    await tester.pumpAndSettle();
    expect(find.text(S.current.invite_linkExpired), findsOneWidget);
    expect(find.text(S.current.invite_usableCount(1)), findsNothing);
    _expectLinkActions(tester, enabled: false);
    await _create(tester);
    expect(find.text(S.current.invite_linkExpired), findsNothing);
    expect(_shownLink(tester), _newInvite.inviteLink);
    _expectLinkActions(tester, enabled: true);
  });

  testWidgets('只有过期标记时也停用链接，缺失有效期不能当作已过期', (tester) async {
    final invite = InviteLinkResponse.fromJson({
      'invite_link': _oldInvite.inviteLink,
      'expired': true,
    });
    final api = _Invites()..pending.add(Future.value([invite]));
    await _open(tester, fake: api);
    expect(find.text(S.current.invite_linkExpired), findsOneWidget);
    _expectLinkActions(tester, enabled: false);
    await _create(tester);
    expect(find.text(S.current.invite_noExpiry), findsNothing);
    _expectLinkActions(tester, enabled: true);
  });

  testWidgets('按剩余次数展示，名单刷新后次数耗尽立即停用', (tester) async {
    InviteLinkResponse invite(int used) => InviteLinkResponse.fromJson({
      'invite_link': _oldInvite.inviteLink,
      'max_redemptions_allowed': 3,
      'redemption_count': used,
      'expires_at': null,
    });
    final history = Completer<List<InviteLinkResponse>>();
    final api = _Invites()..pending.add(history.future);
    await _open(tester, fake: api, cached: invite(2));
    expect(find.text(S.current.invite_usableCount(1)), findsOneWidget);
    _expectLinkActions(tester, enabled: true);
    history.complete([invite(3)]);
    await tester.pumpAndSettle();
    expect(find.text(S.current.invite_linkExhausted), findsOneWidget);
    expect(find.text(S.current.invite_noExpiry), findsNothing);
    _expectLinkActions(tester, enabled: false);
  });

  testWidgets('页面停留期间跨过到期时间，原位更新链接和操作状态', (tester) async {
    final clock = tester.binding.clock.now;
    final invite = InviteLinkResponse(
      inviteLink: _oldInvite.inviteLink,
      invite: InviteLinkDetails(
        expiresAt: clock().add(const Duration(minutes: 1)),
      ),
    );
    final api = _Invites()..pending.add(Future.value([invite]));
    await _open(tester, fake: api, clock: clock);
    _expectLinkActions(tester, enabled: true);
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(find.text(S.current.invite_linkExpired), findsOneWidget);
    _expectLinkActions(tester, enabled: false);
  });

  testWidgets('历史请求晚于创建结果，显示、复制和本机缓存都保留新链接', (tester) async {
    final old = Completer<List<InviteLinkResponse>>();
    final api = _Invites()..pending.add(old.future);
    await _open(tester, fake: api, cached: _oldInvite);
    expect(_shownLink(tester), _oldInvite.inviteLink);
    await _create(tester);
    expect(_shownLink(tester), _newInvite.inviteLink);
    old.complete([_oldInvite]);
    await tester.pumpAndSettle();
    expect(_shownLink(tester), _newInvite.inviteLink);
    expect(find.text(S.current.invite_noExpiry), findsNothing);
    expect(find.text(S.current.invite_usableCount(1)), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(_cacheKey), jsonEncode(_newInvite.toJson()));

    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await _tap(tester, find.text('复制链接'));
    expect(copied, _newInvite.inviteLink);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
  });

  testWidgets('明确返回永久有效及使用次数时，缓存恢复后仍按服务端结果展示', (tester) async {
    final invite = InviteLinkResponse.fromJson({
      'invite_link': _newInvite.inviteLink,
      'max_redemptions_allowed': 3,
      'expires_at': null,
    });
    final history = Completer<List<InviteLinkResponse>>();
    final api = _Invites()..pending.add(history.future);
    await _open(tester, fake: api, cached: invite);
    expect(find.text(S.current.invite_noExpiry), findsOneWidget);
    expect(find.text(S.current.invite_usableCount(3)), findsOneWidget);
    history.complete([_newInvite]);
    await tester.pumpAndSettle();
    expect(find.text(S.current.invite_noExpiry), findsNothing);
    expect(find.text(S.current.invite_usableCount(3)), findsNothing);
  });

  testWidgets('只返回邀请编号时重新查找匹配链接，不等待旧查询也不取列表第一条', (tester) async {
    final old = Completer<List<InviteLinkResponse>>();
    final api = _Invites()
      ..pending.addAll([
        old.future,
        Future.value([_oldInvite, _newInvite]),
      ])
      ..create = () async => InviteLinkResponse.fromJson({'id': 8});
    await _open(tester, fake: api);
    await _create(tester);
    expect(api.queries, ['tester', 'tester']);
    expect(_shownLink(tester), _newInvite.inviteLink);
    old.complete([]);
    await tester.pumpAndSettle();
    expect(_shownLink(tester), _newInvite.inviteLink);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(_cacheKey), jsonEncode(_newInvite.toJson()));
  });

  testWidgets('创建成功但查不到对应链接时不会展示旧链接或允许复制', (tester) async {
    final api = _Invites()
      ..pending.addAll([
        Future.value([_oldInvite]),
        Future.value([_oldInvite]),
      ])
      ..create = () async => const InviteLinkResponse(inviteLink: '');
    await _open(tester, fake: api, cached: _oldInvite);
    expect(_shownLink(tester), _oldInvite.inviteLink);
    await _create(tester);
    expect(find.byType(FluxSelectableText), findsNothing);
    expect(find.text('复制链接'), findsNothing);
    expect(find.text('邀请已创建，暂时没有可复制的链接'), findsOneWidget);
    expect(find.byType(AppEmptyState), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(_cacheKey), isNull);
  });

  testWidgets('创建失败仍保留原链接并允许重试，延迟返回的空历史不会清空重试结果', (tester) async {
    final old = Completer<List<InviteLinkResponse>>();
    final api = _Invites()
      ..pending.add(old.future)
      ..create = () async => throw Exception('offline');
    await _open(tester, fake: api, cached: _oldInvite);
    await _create(tester);
    expect(_shownLink(tester), _oldInvite.inviteLink);
    api.create = null;
    await _create(tester);
    old.complete([]);
    await tester.pumpAndSettle();
    expect(api.calls, hasLength(2));
    expect(_shownLink(tester), _newInvite.inviteLink);
  });

  testWidgets('切换账号重新加载，前一账号的创建响应不再写入', (tester) async {
    final creation = Completer<InviteLinkResponse>();
    final api = _Invites()
      ..pending.addAll([
        Future.value([_oldInvite]),
        Future.value([]),
      ])
      ..create = () => creation.future;
    await _open(tester, fake: api);
    await tester.tap(_submit);
    await tester.pump();
    expect(api.calls, hasLength(1));
    final container = ProviderScope.containerOf(
      tester.element(find.byType(InviteLinksPage)),
      listen: false,
    );
    final account = container.read(currentUserProvider.notifier) as _Account;
    account.emit(User(id: 13, username: 'second', trustLevel: 3));
    await tester.pumpAndSettle();
    expect(api.queries, ['tester', 'second']);
    creation.complete(_newInvite);
    await tester.pumpAndSettle();
    expect(find.byType(FluxSelectableText), findsNothing);
    expect(_submit, findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('invite_link_cache:second'), isNull);
    expect(prefs.getString(_cacheKey), jsonEncode(_oldInvite.toJson()));
  });

  testWidgets('默认邀请只可使用一次，次日到期，不限制邮箱', (tester) async {
    final api = await _open(tester);
    expect(find.text('不限邮箱或域名'), findsOneWidget);
    expect(find.text('可用 1 次 · 1 天后到期'), findsOneWidget);
    expect(find.byType(FluxTextField), findsNothing);
    final start = DateTime.now();
    await _create(tester);
    final call = api.calls.single;
    expect(call.max, 1);
    expect(call.email, isNull);
    expect(call.note, isEmpty);
    expect(
      call.expiry!
          .subtract(const Duration(days: 1))
          .difference(start)
          .inMilliseconds,
      inInclusiveRange(0, DateTime.now().difference(start).inMilliseconds),
    );
  });

  testWidgets('收起后摘要与提交参数一致，重新展开仍可清空为无限制', (tester) async {
    final api = await _open(tester);
    await _tap(tester, find.text('不限邮箱或域名'));
    for (final label in ['1 天', '7 天', '30 天', '90 天', '永久']) {
      expect(find.text(label), findsOneWidget);
    }
    final restriction = _field('限定邮箱或域名');
    final note = _field('邀请备注（可选）');
    await tester.enterText(restriction, ' example.com ');
    await tester.enterText(note, ' 摄影小组 ');
    await _tap(tester, find.text('7 天'));
    await _tap(tester, find.text('仅限 example.com'));
    expect(find.byType(FluxTextField), findsNothing);
    expect(find.text('可用 1 次 · 7 天后到期'), findsOneWidget);
    expect(find.text('备注 · 摄影小组'), findsOneWidget);
    final start = DateTime.now();
    await _create(tester);
    final call = api.calls.single;
    expect(call.email, 'example.com');
    expect(call.note, '摄影小组');
    expect(
      call.expiry!
          .subtract(const Duration(days: 7))
          .difference(start)
          .inMilliseconds,
      inInclusiveRange(0, DateTime.now().difference(start).inMilliseconds),
    );

    await _tap(tester, find.text('仅限 example.com'));
    expect(tester.widget<FluxTextField>(note).controller!.text, ' 摄影小组 ');
    expect(find.text('备注 · 摄影小组'), findsNothing);
    await tester.enterText(restriction, ' ');
    await tester.enterText(note, '');
    await _tap(tester, find.text('永久'));
    await _tap(tester, find.text('不限邮箱或域名'));
    expect(find.text('可用 1 次 · 永久有效'), findsOneWidget);
    expect(find.textContaining('摄影小组'), findsNothing);
    await _create(tester);
    expect(api.calls, hasLength(2));
    expect(api.calls.last, (max: 1, expiry: null, email: null, note: ''));
  });

  testWidgets('窄窗切换至宽窗保留输入，展开时可以直接提交邮箱', (tester) async {
    final api = await _open(tester);
    tester.view.physicalSize = const Size(280, 800);
    await _tap(tester, find.text('不限邮箱或域名'));
    await tester.enterText(_field('限定邮箱或域名'), 'tester@example.com');
    await _tap(tester, find.text('90 天'));
    tester.view.physicalSize = const Size(1200, 700);
    await tester.pumpAndSettle();
    expect(find.text('仅限 tester@example.com'), findsOneWidget);
    expect(find.text('可用 1 次 · 90 天后到期'), findsOneWidget);
    await _create(tester);
    expect(api.calls.single.email, 'tester@example.com');
    expect(tester.takeException(), isNull);
  });

  testWidgets('账号等级不足时不会发送邀请请求', (tester) async {
    final api = await _open(tester, trustLevel: 2);
    await _create(tester);
    expect(api.calls, isEmpty);
  });
}
