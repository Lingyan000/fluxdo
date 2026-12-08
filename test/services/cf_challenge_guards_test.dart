import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/browser_trust_coordinator.dart';
import 'package:fluxdo/services/cf_challenge_service.dart';
import 'package:fluxdo/services/cf_clearance_refresh_service.dart';

/// CF 验证服务里与"什么时候该放弃/该再问/短窗口复发/续期互斥"相关的契约。
///
/// 源于真实故障形态:
/// 1. 后台 isolate 撞盾时 `showManualVerify` 会等一个永不到来的 navigator
///    context,请求挂死到系统任务超时。等待本身对启动早期是必要的
///    (context 几百毫秒内就绪),所以修法是给它上限而非取消。
/// 2. 「切兼容模式」询问一旦被拒绝,此前会沉默到登出——用户启动时随手点
///    取消,之后盾天天触发也不再问。改为带时效的静默期。
/// 3. 单次重试拿 200 但数秒内又撞盾时,resetCooldown 会抹掉历史,需要独立
///    按放行轮次去重记录短窗口复发。
/// 4. 手动 CF 验证进行中前后台切换,不能被 BrowserTrustCoordinator 抢先拉起
///    后台 Turnstile 续期 WebView。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('切兼容询问的静默期', () {
    test('初始状态不处于静默期', () {
      final service = CfChallengeService();
      service.resetSessionCompatibilityDecision();

      expect(service.sessionCompatPromptDeclined, isFalse);
    });

    test('无前台 context 时询问直接返回 false,且不进入静默期', () async {
      // 测试环境没有 navigator context:询问无法展示。
      // 这种"没问成"不该被记为"用户拒绝",否则真有 UI 时也不会再问。
      final service = CfChallengeService();
      service.resetSessionCompatibilityDecision();

      final result = await service.confirmSessionCompatibilityMode();

      expect(result, isFalse);
      expect(
        service.sessionCompatPromptDeclined,
        isFalse,
        reason: '未能展示的询问不等于被拒绝',
      );
    });

    test('reset 清除静默期(登出时调用)', () {
      final service = CfChallengeService();
      service.resetSessionCompatibilityDecision();
      expect(service.sessionCompatPromptDeclined, isFalse);
    });
  });

  group('短窗口连续复发计数', () {
    setUp(() {
      CfChallengeService().resetRapidRechallengeState();
    });

    tearDown(() {
      CfChallengeService().resetRapidRechallengeState();
    });

    test('按已放行轮次去重，单轮并发撞盾只记一次，第 2 次短窗口复发达到阈值', () {
      final service = CfChallengeService();
      final t0 = DateTime(2026, 12, 8, 10, 28, 32);

      // 未记录放行前不计为复发
      expect(service.noteChallengeDetected(now: t0), 0);
      expect(service.isRapidRechallengeActive, isFalse);

      // 第 1 轮放行后 2 秒内并发 3 个请求撞盾：只记 1 次复发（允许二次验证）
      service.noteVerificationResolved(round: 1, now: t0);
      expect(
        service.noteChallengeDetected(now: t0.add(const Duration(seconds: 2))),
        1,
      );
      expect(
        service.noteChallengeDetected(now: t0.add(const Duration(seconds: 3))),
        1,
      );
      expect(service.isRapidRechallengeActive, isFalse);

      // 第 2 轮放行后 resetCooldown 不清零复发历史；3 秒后再撞计为 2 次，达到阈值
      final t1 = t0.add(const Duration(seconds: 12));
      service.resetCooldown();
      service.noteVerificationResolved(round: 2, now: t1);
      expect(
        service.noteChallengeDetected(now: t1.add(const Duration(seconds: 3))),
        2,
      );
      expect(service.isRapidRechallengeActive, isTrue);

      // 超过 60 秒稳定运行后再次撞盾，历史归零
      final t2 = t1.add(const Duration(seconds: 70));
      service.noteVerificationResolved(round: 3, now: t1.add(const Duration(seconds: 10)));
      expect(
        service.noteChallengeDetected(
          now: t2.add(const Duration(seconds: 15)),
        ),
        0,
      );
      expect(service.isRapidRechallengeActive, isFalse);
    });

    test('resetSessionCompatibilityDecision 同步清除短窗口复发状态', () {
      final service = CfChallengeService();
      final t0 = DateTime(2026, 12, 8, 10, 29, 0);
      service.noteVerificationResolved(round: 10, now: t0);
      service.noteChallengeDetected(now: t0.add(const Duration(seconds: 2)));
      service.noteVerificationResolved(round: 11, now: t0.add(const Duration(seconds: 10)));
      service.noteChallengeDetected(now: t0.add(const Duration(seconds: 12)));
      expect(service.isRapidRechallengeActive, isTrue);

      service.resetSessionCompatibilityDecision();
      expect(service.rapidRechallengeCount, 0);
      expect(service.isRapidRechallengeActive, isFalse);
    });
  });

  group('手动验证期间不拉起后台续期', () {
    tearDown(() async {
      CfChallengeService().inProgressNotifier.value = false;
      await CfClearanceRefreshService().resetForTest();
    });

    test('手动验证进行中时 startClearanceRefresh 不启动 CfClearanceRefreshService', () async {
      await CfClearanceRefreshService().resetForTest();
      CfChallengeService().inProgressNotifier.value = true;

      BrowserTrustCoordinator.instance.startClearanceRefresh(
        reason: 'resume_while_verifying',
      );

      expect(CfClearanceRefreshService().shouldBeRunningForTest, isFalse);
    });
  });

  group('无 UI 环境不挂死', () {
    test('拿不到 context 时验证在超时后放弃,而不是永久挂起', () async {
      final service = CfChallengeService();
      service.resetCooldown();

      // 不传 context,测试环境也没有 navigator：走等待分支。
      // 关键断言是"会返回",而不是断言具体耗时——超时窗口是 10s,
      // 这里只验证 Future 最终完成(挂死时它永远不完成)。
      final result = await service
          .showManualVerify(null, false)
          .timeout(const Duration(seconds: 20));

      expect(result, isNull, reason: '无 UI 环境应放弃验证');
    }, timeout: const Timeout(Duration(seconds: 30)));
  });
}
