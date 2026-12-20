part of 'discourse_service.dart';

/// 认证相关
mixin _AuthMixin on _DiscourseServiceBase {
  // --- 保守登出复检机制 ---
  // 收到 discourse-logged-out 等信号后，不立即登出，而是累积 strike 并通过
  // probe（GET /session/current.json）做二次验证，避免瞬时 cookie 传输问题
  // 或 token rotation 窗口导致的误判。
  static const Duration _strikeWindow = Duration(seconds: 45);
  static const Duration _inconclusiveCooldown = Duration(seconds: 30);
  static const Duration _candidateProbeFailureCooldown = Duration(minutes: 5);
  static const Duration _previousTTokenFallbackTtl = Duration(minutes: 15);
  int _authStrikeCount = 0;
  DateTime? _lastStrikeAt;
  DateTime? _lastInconclusiveAt;
  String? _lastRejectedSessionCandidateHash;
  DateTime? _lastRejectedSessionCandidateAt;
  String? _previousTTokenFallback;
  DateTime? _previousTTokenFallbackAt;
  Future<bool?>? _activeProbe;
  int? _probeGeneration;

  void _resetStrikes() {
    _authStrikeCount = 0;
    _lastStrikeAt = null;
    _lastInconclusiveAt = null;
  }

  String? _safeTokenHash(String? token) {
    if (token == null || token.isEmpty) return null;

    var hash = BigInt.parse('cbf29ce484222325', radix: 16);
    final prime = BigInt.parse('100000001b3', radix: 16);
    final mask = (BigInt.one << 64) - BigInt.one;

    for (final byte in utf8.encode(token)) {
      hash = (hash ^ BigInt.from(byte)) * prime & mask;
    }

    return hash.toRadixString(16).padLeft(16, '0').substring(0, 12);
  }

  int? _tokenLength(String? token) =>
      token != null && token.isNotEmpty ? token.length : null;

  bool _hasTokenValue(String? token) => token != null && token.isNotEmpty;

  bool _isRejectedSessionCandidateInCooldown(String? token) {
    final hash = _safeTokenHash(token);
    final rejectedAt = _lastRejectedSessionCandidateAt;
    if (hash == null ||
        rejectedAt == null ||
        hash != _lastRejectedSessionCandidateHash) {
      return false;
    }
    return DateTime.now().difference(rejectedAt) <=
        _candidateProbeFailureCooldown;
  }

  void _markRejectedSessionCandidate(String? token) {
    final hash = _safeTokenHash(token);
    if (hash == null) return;
    _lastRejectedSessionCandidateHash = hash;
    _lastRejectedSessionCandidateAt = DateTime.now();
  }

  void _clearRejectedSessionCandidate() {
    _lastRejectedSessionCandidateHash = null;
    _lastRejectedSessionCandidateAt = null;
  }

  void _rememberPreviousTTokenFallback(
    String? token, {
    required String reason,
    String? replacementToken,
    RequestOptions? requestOptions,
  }) {
    if (!_hasTokenValue(token) || token == replacementToken) return;

    _previousTTokenFallback = token;
    _previousTTokenFallbackAt = DateTime.now();

    LogWriter.instance.write({
      'timestamp': DateTime.now().toIso8601String(),
      'level': 'info',
      'type': 'auth',
      'event': 'previous_t_token_fallback_stored',
      'message': '已临时保存上一枚 _t，供登录失效 probe 回退使用',
      'reason': reason,
      'previousTLen': _tokenLength(token),
      'previousTHash': _safeTokenHash(token),
      'replacementTLen': _tokenLength(replacementToken),
      'replacementTHash': _safeTokenHash(replacementToken),
      if (requestOptions != null) 'method': requestOptions.method,
      if (requestOptions != null) 'url': requestOptions.uri.toString(),
    });
  }

  String? _readPreviousTTokenFallback({String? sentTToken, String? jarTToken}) {
    final token = _previousTTokenFallback;
    final storedAt = _previousTTokenFallbackAt;
    if (!_hasTokenValue(token) || storedAt == null) return null;

    if (DateTime.now().difference(storedAt) > _previousTTokenFallbackTtl) {
      _clearPreviousTTokenFallback();
      return null;
    }
    if (token == sentTToken || token == jarTToken) return null;
    return token;
  }

  void _clearPreviousTTokenFallback() {
    _previousTTokenFallback = null;
    _previousTTokenFallbackAt = null;
  }

  bool? _sameNonEmptyToken(String? left, String? right) {
    if (left == null || left.isEmpty || right == null || right.isEmpty) {
      return null;
    }
    return left == right;
  }

  String? _sentTTokenFromRequest(RequestOptions requestOptions) {
    final sentCookieHeader =
        requestOptions.headers[HttpHeaders.cookieHeader]?.toString() ??
        requestOptions.headers['Cookie']?.toString() ??
        '';
    return RegExp(
      r'(?:^|;\s*)_t=([^;]*)',
    ).firstMatch(sentCookieHeader)?.group(1);
  }

  Map<String, dynamic> _sentTDiagnostics(RequestOptions requestOptions) {
    final sentTToken = _sentTTokenFromRequest(requestOptions);
    return {
      'sentHasT': sentTToken != null && sentTToken.isNotEmpty,
      'sentTLen': _tokenLength(sentTToken),
      'sentTHash': _safeTokenHash(sentTToken),
    };
  }

  bool _isAlreadyLoggedOutSignal({String? jarTToken, String? sentTToken}) {
    return !_hasTokenValue(_tToken) &&
        !_hasTokenValue(jarTToken) &&
        !_hasTokenValue(sentTToken);
  }

  void _logAuthSignalSuppressedAlreadyLoggedOut({
    required String source,
    required String triggerInfo,
    int? statusCode,
    String? jarTToken,
    String? sentTToken,
  }) {
    LogWriter.instance.write({
      'timestamp': DateTime.now().toIso8601String(),
      'level': 'info',
      'type': 'auth',
      'event': 'auth_signal_suppressed_already_logged_out',
      'message': '本地已无登录态，忽略后续未登录响应',
      'source': source,
      'trigger': triggerInfo,
      'statusCode': statusCode,
      'memHasToken': _hasTokenValue(_tToken),
      'jarHasToken': _hasTokenValue(jarTToken),
      'sentHasT': _hasTokenValue(sentTToken),
    });
  }

  bool _isInCooldown() {
    final last = _lastInconclusiveAt;
    if (last == null) return false;
    return DateTime.now().difference(last) <= _inconclusiveCooldown;
  }

  /// 统一的 auth invalid 信号入口。
  /// [isStrong] 强信号：not_logged_in / 4xx + logged-out（1 次即触发 probe）
  ///           弱信号：2xx + logged-out（需 2 次累积）
  Future<void> _reportAuthSignal({
    required bool isStrong,
    required String source,
    required String triggerInfo,
    required RequestOptions requestOptions,
    int? statusCode,
  }) async {
    if (_isLoggingOut) return;

    final requestGeneration =
        requestOptions.extra['_sessionGeneration'] as int?;
    if (requestGeneration != null &&
        !AuthSession().isValid(requestGeneration)) {
      LogWriter.instance.write({
        'timestamp': DateTime.now().toIso8601String(),
        'level': 'info',
        'type': 'auth',
        'event': 'auth_signal_suppressed_stale_generation',
        'message': '忽略过期会话请求产生的 auth 信号',
        'source': source,
        'trigger': triggerInfo,
        'statusCode': statusCode,
        'requestGeneration': requestGeneration,
        'currentGeneration': AuthSession().generation,
      });
      return;
    }

    final jarTToken = await _cookieJar.getTToken();
    if (_isStaleSession(requestOptions)) return;
    final sentTToken = _sentTTokenFromRequest(requestOptions);
    if (_isAlreadyLoggedOutSignal(
      jarTToken: jarTToken,
      sentTToken: sentTToken,
    )) {
      _logAuthSignalSuppressedAlreadyLoggedOut(
        source: source,
        triggerInfo: triggerInfo,
        statusCode: statusCode,
        jarTToken: jarTToken,
        sentTToken: sentTToken,
      );
      _resetStrikes();
      return;
    }

    // 冷却期内抑制
    if (_isInCooldown() && !isStrong) {
      LogWriter.instance.write({
        'timestamp': DateTime.now().toIso8601String(),
        'level': 'info',
        'type': 'auth',
        'event': 'auth_signal_suppressed_cooldown',
        'message': '处于 inconclusive 冷却期，暂时抑制弱 auth 信号',
        'source': source,
        'trigger': triggerInfo,
      });
      return;
    }

    // probe 进行中，不增加 strike（并发折叠）
    if (_activeProbe != null && _probeGeneration == AuthSession().generation) {
      LogWriter.instance.write({
        'timestamp': DateTime.now().toIso8601String(),
        'level': 'info',
        'type': 'auth',
        'event': 'auth_signal_folded',
        'message': 'probe 进行中，折叠此 auth 信号',
        'source': source,
        'trigger': triggerInfo,
      });
      return;
    }

    // 累加 strike
    final now = DateTime.now();
    if (_lastStrikeAt == null ||
        now.difference(_lastStrikeAt!) > _strikeWindow) {
      _authStrikeCount = 1;
    } else {
      _authStrikeCount += 1;
    }
    _lastStrikeAt = now;

    final threshold = isStrong ? 1 : 2;

    // 记录诊断日志
    LogWriter.instance.write({
      'timestamp': now.toIso8601String(),
      'level': _authStrikeCount >= threshold ? 'warning' : 'info',
      'type': 'auth',
      'event': 'auth_signal_reported',
      'message': _authStrikeCount >= threshold
          ? 'auth 信号达到阈值，准备执行 session probe'
          : 'auth 信号已记录，等待后续信号确认',
      'source': source,
      'trigger': triggerInfo,
      'isStrong': isStrong,
      'strike': _authStrikeCount,
      'threshold': threshold,
      'statusCode': statusCode,
      'memHasToken': _tToken != null && _tToken!.isNotEmpty,
      'memTLen': _tokenLength(_tToken),
      'memTHash': _safeTokenHash(_tToken),
      'jarHasToken': jarTToken != null && jarTToken.isNotEmpty,
      'jarTLen': _tokenLength(jarTToken),
      'jarTHash': _safeTokenHash(jarTToken),
      'sentHasT': sentTToken != null && sentTToken.isNotEmpty,
      'sentTLen': _tokenLength(sentTToken),
      'sentTHash': _safeTokenHash(sentTToken),
      'sentMatchesJarT': _sameNonEmptyToken(sentTToken, jarTToken),
      'sentMatchesMemT': _sameNonEmptyToken(sentTToken, _tToken),
    });

    if (_authStrikeCount >= threshold) {
      if (requestGeneration != null &&
          !AuthSession().isValid(requestGeneration)) {
        return;
      }
      await _probeSession(
        source: source,
        triggerInfo: triggerInfo,
        signalRequestOptions: requestOptions,
      );
    }
  }

  /// 同一次登录只发起一轮检查。切换账号后，不复用上一个账号的检查结果。
  Future<bool?> _probeSession({
    required String source,
    String? triggerInfo,
    RequestOptions? signalRequestOptions,
    String? startupUsername,
  }) {
    final generation =
        signalRequestOptions?.extra['_sessionGeneration'] as int? ??
        AuthSession().generation;
    if (!AuthSession().isValid(generation)) return Future.value(null);
    final inFlight = _activeProbe;
    if (inFlight != null && _probeGeneration == generation) return inFlight;

    final future = _probeSessionImpl(
      source: source,
      triggerInfo: triggerInfo,
      signalRequestOptions: signalRequestOptions,
      startupUsername: startupUsername,
      generation: generation,
    );
    _activeProbe = future;
    _probeGeneration = generation;
    return future.whenComplete(() {
      if (identical(_activeProbe, future)) _activeProbe = null;
    });
  }

  /// 启动和运行中共用同一套失效判定。只有原凭证、候选和自愈都不能恢复时，
  /// 才清理登录态。网络异常不等于服务端拒绝了候选。
  Future<bool?> _probeSessionImpl({
    required String source,
    required int generation,
    String? triggerInfo,
    RequestOptions? signalRequestOptions,
    String? startupUsername,
  }) async {
    bool stale() => !AuthSession().isValid(generation) || _isLoggingOut;
    final startup = startupUsername != null;
    final username =
        startupUsername ??
        _username ??
        await _storage.read(key: DiscourseService._usernameKey);
    final identity = currentUserNotifier.value;
    final sent = signalRequestOptions == null
        ? null
        : _sentTTokenFromRequest(signalRequestOptions);
    if (stale()) return null;

    Future<bool?> accept(User user, {String? recoveryEvent}) async {
      final token = await _cookieJar.getTToken();
      if (stale() || !_hasTokenValue(token)) return null;
      _tToken = token;
      if (user.username.isNotEmpty && user.username != _username) {
        await saveUsername(user.username);
        if (stale()) return null;
      }
      _resetStrikes();
      _clearPreviousTTokenFallback();
      if (!startup || recoveryEvent != null) {
        currentUserNotifier.value = user;
      }
      LogWriter.instance.write({
        'timestamp': DateTime.now().toIso8601String(),
        'level': 'info',
        'type': 'auth',
        'event': recoveryEvent ?? 'auth_probe_success',
        'message': '会话检查成功',
        'source': source,
        'trigger': ?triggerInfo,
      });
      return true;
    }

    Future<_CandidateProbeResult?> checkWebView(String? failedToken) =>
        _recoverWebViewSessionBeforeProbe(
          sentTToken: failedToken,
          requestGeneration: generation,
          expectedUsername: username,
          expectedUser: identity,
        );

    // 业务请求已经出现失效信号，先尝试浏览器中不同的凭证。
    _CandidateProbeResult? browser;
    if (!startup && _hasTokenValue(sent)) {
      browser = await checkWebView(sent);
      if (stale()) return null;
      if (browser?.user case final user?) {
        return accept(
          user,
          recoveryEvent: 'auth_probe_session_cookie_recovered',
        );
      }
    }
    if (!startup) {
      try {
        await BoundarySyncService.instance.syncFromWebView(
          cookieNames: {'cf_clearance'},
          requestGeneration: generation,
        );
      } catch (e) {
        debugPrint('[Auth] 检查会话前同步 cf_clearance 失败: $e');
      }
    }
    final token = await _cookieJar.getTToken();
    if (stale()) return null;
    final missing = !_hasTokenValue(token);
    if (!missing || !startup) {
      final result = await _checkCurrentSession(source, startup: startup);
      if (stale()) return null;
      if (result.user case final user?) {
        return accept(user);
      }
      if (!result.conclusive) {
        _lastInconclusiveAt = DateTime.now();
        return null;
      }
      // 检查过程中若已发生轮换，不能按旧凭证的结果清理新会话。
      final live = await _cookieJar.getTToken();
      if (stale() || (_hasTokenValue(live) && live != token)) return null;
    }

    // 冷启动时先检查本地凭证，缺失或被拒绝后才去浏览器查找。
    if (startup) {
      browser = await checkWebView(token);
      if (stale()) return null;
      if (browser?.user case final user?) {
        return accept(
          user,
          recoveryEvent: 'auth_probe_session_cookie_recovered',
        );
      }
    }
    final previous = await _recoverPreviousSessionBeforeLogout(
      sentTToken: sent,
      failedJarTToken: token,
      requestGeneration: generation,
      expectedUsername: username,
      expectedUser: identity,
    );
    if (stale()) return null;
    if (previous?.user case final user?) {
      return accept(
        user,
        recoveryEvent: 'auth_probe_previous_session_cookie_recovered',
      );
    }

    // 不确定的候选留到下次再试，不能把被明确拒绝的原凭证当成有效。
    if (browser?.conclusive == false || previous?.conclusive == false) {
      if (startup && browser?.conclusive == false) {
        // 首页预热也会重放暂缓的删除。浏览器凭证核实回写或切换账号后再放行。
        SessionCookieSentinel.instance.blockAuthForwardSyncUntilBackSynced(
          generation,
        );
      }
      if (_tToken == token) _tToken = null;
      _lastInconclusiveAt = DateTime.now();
      return false;
    }
    final healed = await _recoverViaUserApiKeySelfHeal(
      requestGeneration: generation,
    );
    if (stale()) return null;
    if (healed != null && _matchesAccount(healed, identity, username)) {
      return accept(healed, recoveryEvent: 'auth_probe_user_api_key_recovered');
    }
    if (startup &&
        missing &&
        browser == null &&
        previous == null &&
        healed == null) {
      return false;
    }

    await _handleAuthInvalid(
      S.current.auth_loginExpiredRelogin,
      source: source,
      triggerInfo: triggerInfo,
      sentHasT: _hasTokenValue(sent),
      sentTLen: _tokenLength(sent),
    );
    return false;
  }

  /// 当前凭证可以由服务器轮换。失败和候选验证使用同一分类规则。
  Future<_CandidateProbeResult> _checkCurrentSession(
    String source, {
    required bool startup,
  }) async {
    try {
      final response = await _dio.get(
        '/session/current.json',
        queryParameters: {'_': DateTime.now().millisecondsSinceEpoch},
        options: Options(
          extra: {
            FluxRequestKeys.skipAuthCheck: true,
            FluxRequestKeys.skipCsrf: true,
            // 启动先验证 Jar 本身。浏览器可能持有另一枚凭证，留给后续独立验证。
            if (startup) FluxRequestKeys.skipWebViewAdapter: true,
            if (startup) FluxRequestKeys.startupSessionCheck: true,
            // 复查结果由恢复流程处理，避免删除响应把失效值记成上一枚凭证。
            // CookieManager 仍正常处理服务器的删除和换发。
            FluxRequestKeys.skipSessionStateSync: true,
          },
        ),
      );
      final data = response.data;
      if (data is! Map<String, dynamic>) {
        return const _CandidateProbeResult.inconclusive();
      }
      final currentUser = data['current_user'];
      if (currentUser is Map<String, dynamic>) {
        return _CandidateProbeResult.accepted(User.fromJson(currentUser));
      }
      return const _CandidateProbeResult.rejected();
    } on DioException catch (e) {
      final verdict = classifySessionCheckFailure(e.response);
      final invalid = verdict == SessionCheckVerdict.sessionInvalid;
      LogWriter.instance.write({
        'timestamp': DateTime.now().toIso8601String(),
        'level': invalid ? 'warning' : 'info',
        'type': 'auth',
        'event': invalid
            ? 'auth_session_check_failed'
            : 'auth_session_check_inconclusive',
        'message': invalid ? '登录态被拒绝，尝试恢复' : '登录态检查暂无结论',
        'source': source,
        'statusCode': e.response?.statusCode,
        'verdict': verdict.name,
        ..._sentTDiagnostics(e.requestOptions),
      });
      if (invalid) return const _CandidateProbeResult.rejected();
    } catch (e) {
      debugPrint('[Auth] 登录态检查异常: $e');
    }
    return const _CandidateProbeResult.inconclusive();
  }

  /// 已知用户 ID 时允许同一用户改名。冷启动只有用户名时也必须核对。
  bool _matchesAccount(User candidate, User? expected, String? username) {
    if (expected != null && expected.id > 0) return candidate.id == expected.id;
    return username != null &&
        username.isNotEmpty &&
        candidate.username.toLowerCase() == username.toLowerCase();
  }

  /// 仅读取 WebView 中与请求或当前 Jar 不同的值，验证通过前不改变本地会话。
  Future<_CandidateProbeResult?> _recoverWebViewSessionBeforeProbe({
    required String? sentTToken,
    required int requestGeneration,
    required String? expectedUsername,
    required User? expectedUser,
  }) async {
    final before = await _cookieJar.getTToken();
    final boundary = BoundarySyncService.instance;
    Future<String?> read(String name) => boundary.readCookieValueFromWebView(
      currentUrl: AppConstants.baseUrl,
      name: name,
      allowLowConfidenceSessionCookies: true,
    );

    try {
      final candidate = await read('_t');
      if (!_hasTokenValue(candidate) ||
          candidate == before ||
          candidate == sentTToken) {
        return null;
      }
      final forumSession = await read('_forum_session');
      final cookies = <String, String>{
        '_t': candidate!,
        if (_hasTokenValue(forumSession)) '_forum_session': forumSession!,
      };
      final result = await _verifyCandidate(
        cookies,
        requestGeneration,
        expectedUsername,
        expectedUser,
      );
      if (result.user == null) return result;

      // 仅接受刚刚核实过的值。旧版 WebView 可能只能返回名称和值。
      if (await _cookieJar.getTToken() != before ||
          !AuthSession().isValid(requestGeneration)) {
        return const _CandidateProbeResult.inconclusive();
      }
      await boundary.syncFromWebView(
        currentUrl: AppConstants.baseUrl,
        cookieNames: cookies.keys.toSet(),
        acceptValues: cookies,
        requestGeneration: requestGeneration,
        allowLowConfidenceSessionCookies: true,
        trusted: true,
      );
      if (await _cookieJar.getTToken() == candidate) return result;
    } catch (e) {
      debugPrint('[Auth] 恢复 WebView 会话失败: $e');
    }
    return const _CandidateProbeResult.inconclusive();
  }

  Future<_CandidateProbeResult?> _recoverPreviousSessionBeforeLogout({
    required String? sentTToken,
    required String? failedJarTToken,
    required int requestGeneration,
    required String? expectedUsername,
    required User? expectedUser,
  }) async {
    final candidate = _readPreviousTTokenFallback(
      sentTToken: sentTToken,
      jarTToken: failedJarTToken,
    );
    if (candidate == null) return null;
    final result = await _verifyCandidate(
      {'_t': candidate},
      requestGeneration,
      expectedUsername,
      expectedUser,
    );
    if (result.user == null) return result;
    final live = await _cookieJar.getTToken();
    if (!AuthSession().isValid(requestGeneration) ||
        (_hasTokenValue(live) && live != failedJarTToken)) {
      return const _CandidateProbeResult.inconclusive();
    }
    await _cookieJar.setSessionTokenTrusted(
      candidate,
      requestGeneration: requestGeneration,
    );
    if (await _cookieJar.getTToken() != candidate) {
      return const _CandidateProbeResult.inconclusive();
    }
    return result;
  }

  Future<_CandidateProbeResult> _verifyCandidate(
    Map<String, String> cookies,
    int generation,
    String? expectedUsername,
    User? expectedUser,
  ) async {
    final token = cookies['_t']!;
    if (_isRejectedSessionCandidateInCooldown(token)) {
      return const _CandidateProbeResult.rejected();
    }
    final result = await _probeCandidateSessionDetailed(
      cookies,
      requestGeneration: generation,
    );
    if (!AuthSession().isValid(generation) || !result.conclusive) {
      return const _CandidateProbeResult.inconclusive();
    }
    final user = result.user;
    if (user == null) {
      _markRejectedSessionCandidate(token);
      return result;
    }
    // 用户不匹配不能自动切号，也不能将另一账号的凭证记为失效。
    if (!_matchesAccount(user, expectedUser, expectedUsername)) {
      return const _CandidateProbeResult.rejected();
    }
    _clearRejectedSessionCandidate();
    return result;
  }

  Future<User?> _recoverViaUserApiKeySelfHeal({
    required int requestGeneration,
  }) async {
    try {
      final json = await UserApiKeyService().selfHeal(_dio);
      if (json == null || !AuthSession().isValid(requestGeneration)) {
        return null;
      }
      _clearRejectedSessionCandidate();
      return User.fromJson(json);
    } catch (e) {
      debugPrint('[Auth] User API Key 自愈异常: $e');
      return null;
    }
  }

  /// 用候选会话 cookie 探测 `/session/current.json`。
  ///
  /// 只有服务端**明确**答复会话失效（404、带登出信号的 401/403，口径同
  /// [classifySessionCheckFailure]）才算有结论的拒绝；网关 502、超时、撞 CF
  /// 盾、非预期响应体一律是「无结论」。调用方不得把无结论当拒绝：不能把
  /// 候选打入冷却（以前一律返回 null，网络一抖就把 WebView 里活的 `_t`
  /// 冷却 5 分钟，期间只能被动登出）。
  Future<_CandidateProbeResult> _probeCandidateSessionDetailed(
    Map<String, String> candidateCookies, {
    required int requestGeneration,
  }) async {
    if (!AuthSession().isValid(requestGeneration)) {
      return const _CandidateProbeResult.inconclusive();
    }

    final cookieHeader = await _cookieHeaderReplacingSessionCookies(
      candidateCookies,
    );
    if (!AuthSession().isValid(requestGeneration)) {
      return const _CandidateProbeResult.inconclusive();
    }
    try {
      final response = await _dio.get(
        '/session/current.json',
        queryParameters: {'_': DateTime.now().millisecondsSinceEpoch},
        options: Options(
          headers: {
            HttpHeaders.cookieHeader: cookieHeader,
            'Discourse-Logged-In': 'true',
          },
          extra: const {
            'skipAuthCheck': true,
            'skipCsrf': true,
            'skipSessionStateSync': true,
            'skipWebViewAdapter': true,
            AppCookieManager.skipCookieManagerExtraKey: true,
            // 候选会话探测带手工 Cookie 头,绝不能被恢复层重放:
            // 重放会清掉这个手工头,让探测失去意义。
            FluxRequestKeys.noRecovery: true,
          },
        ),
      );
      final data = response.data;
      if (data is! Map<String, dynamic>) {
        return const _CandidateProbeResult.inconclusive();
      }
      final currentUser = data['current_user'];
      if (currentUser is! Map<String, dynamic>) {
        // Discourse 对匿名是 404，2xx 却没有 current_user 不是正常形态
        return const _CandidateProbeResult.inconclusive();
      }
      return _CandidateProbeResult.accepted(User.fromJson(currentUser));
    } on DioException catch (e) {
      final verdict = classifySessionCheckFailure(e.response);
      if (verdict == SessionCheckVerdict.sessionInvalid) {
        return const _CandidateProbeResult.rejected();
      }
      debugPrint(
        '[Auth] candidate session probe 无结论: '
        'status=${e.response?.statusCode} type=${e.type} verdict=$verdict',
      );
      return const _CandidateProbeResult.inconclusive();
    } catch (e) {
      debugPrint('[Auth] candidate session probe 异常: $e');
      return const _CandidateProbeResult.inconclusive();
    }
  }

  Future<String> _cookieHeaderReplacingSessionCookies(
    Map<String, String> replacements,
  ) async {
    final currentHeader = await _cookieJar.getCookieHeader() ?? '';
    final replacementNames = replacements.keys.toSet();
    final preserved = currentHeader
        .split(';')
        .map((part) => part.trim())
        .where((part) {
          final separator = part.indexOf('=');
          if (separator <= 0) return false;
          final name = part.substring(0, separator);
          return !replacementNames.contains(name);
        })
        .toList(growable: true);

    for (final entry in replacements.entries) {
      if (entry.value.isEmpty) continue;
      preserved.add('${entry.key}=${entry.value}');
    }
    return preserved.join('; ');
  }

  /// 初始化拦截器
  void _initInterceptors() {
    // 添加业务特定拦截器
    _dio.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          // 独立验证候选时保留手工 Cookie 和登录头，不加载或覆盖当前账号的凭证。
          if (options.spec.skipSessionStateSync &&
              options.extra[AppCookieManager.skipCookieManagerExtraKey] ==
                  true) {
            return handler.next(options);
          }
          if (!_credentialsLoaded) {
            await _loadStoredCredentials();
            _credentialsLoaded = true;
          }

          final sessionState = await _readSessionCookieState();
          final liveToken = sessionState.tToken;
          if (liveToken != _tToken) {
            _rememberPreviousTTokenFallback(
              _tToken,
              reason: 'request_cookie_jar_changed',
              replacementToken: liveToken,
              requestOptions: options,
            );
            if ((liveToken == null || liveToken.isEmpty) &&
                _tToken != null &&
                _tToken!.isNotEmpty) {
              LogWriter.instance.write({
                'timestamp': DateTime.now().toIso8601String(),
                'level': 'warning',
                'type': 'auth',
                'event': 'token_desync_before_request',
                'message': '请求前检测到内存 token 与 CookieJar 不一致，已按 CookieJar 修正',
                'method': options.method,
                'url': options.uri.toString(),
                'memTokenLen': _tToken?.length,
                'jarTokenLen': liveToken?.length,
              });
            }
            _tToken = (liveToken != null && liveToken.isNotEmpty)
                ? liveToken
                : null;
          }

          options.extra['_sessionCookieFingerprint'] = sessionState.fingerprint;

          if (_tToken != null && _tToken!.isNotEmpty) {
            if (!_isLoggingOut && !options.spec.startupSessionCheck) {
              // bootstrap 是站点风控的指纹上报，产物 _rt 是软依赖：
              // 服务端用 _t 已经能完成认证，首个请求漏掉 _rt 不会被拒。
              // 后台触发，不阻塞业务请求，避免冷启动后第一次点话题被
              // bootstrap (Mac 上 6~20s) 整段拖住。
              WebViewSessionCookieRefreshService.instance.ensureInBackground(
                reason: 'dio_request:${options.method}',
              );
            }
            options.headers['Discourse-Logged-In'] = 'true';
            if (UserPresenceService().isPresent) {
              options.headers['Discourse-Present'] = 'true';
            } else {
              options.headers.remove('Discourse-Present');
            }
          } else {
            options.headers.remove('Discourse-Logged-In');
            options.headers.remove('Discourse-Present');
          }

          debugPrint('[DIO] ${options.method} ${options.uri}');
          handler.next(options);
        },
        onResponse: (response, handler) async {
          if (_isStaleSession(response.requestOptions)) {
            return handler.next(response);
          }
          final skipAuthCheck = response.requestOptions.spec.skipAuthCheck;

          final loggedOut = response.headers.value('discourse-logged-out');
          if (!skipAuthCheck &&
              loggedOut != null &&
              loggedOut.isNotEmpty &&
              !_isLoggingOut) {
            // 2xx + discourse-logged-out 是弱信号（矛盾信号），异步处理不阻塞
            unawaited(
              _reportAuthSignal(
                isStrong: false,
                source: 'response_header',
                triggerInfo:
                    '${response.requestOptions.method} ${response.requestOptions.uri} → ${response.statusCode}',
                requestOptions: response.requestOptions,
                statusCode: response.statusCode,
              ),
            );
            return handler.next(response);
          }

          // 延迟删除时不要再按「已删除」同步内存，否则会用当前失效值覆盖上一枚凭证。
          if (!_isLoggingOut &&
              AppCookieManager.deferTokenDeletionForProbe(response)) {
            final request = response.requestOptions;
            unawaited(
              _reportAuthSignal(
                isStrong: true,
                source: 'response_t_deleted',
                triggerInfo:
                    '${request.method} ${request.uri} → ${response.statusCode}',
                requestOptions: request,
                statusCode: response.statusCode,
              ),
            );
            return handler.next(response);
          }

          final skipSessionStateSync =
              response.requestOptions.spec.skipSessionStateSync;
          if (!skipSessionStateSync) {
            final sessionState = await _syncSessionStateFromResponse(
              response.requestOptions,
              response: response,
              phase: 'response',
            );
            if (_isStaleSession(response.requestOptions)) {
              return handler.next(response);
            }
            _syncMemoryTokenFromSessionState(
              sessionState,
              logWhenCleared: true,
              requestOptions: response.requestOptions,
            );
          }

          final username = response.headers.value('x-discourse-username');
          if (!skipSessionStateSync &&
              username != null &&
              username.isNotEmpty &&
              username != _username) {
            _username = username;
            _storage.write(key: DiscourseService._usernameKey, value: username);
          }

          debugPrint(
            '[DIO] ${response.statusCode} ${response.requestOptions.uri}',
          );
          handler.next(response);
        },
        onError: (error, handler) async {
          if (_isStaleSession(error.requestOptions)) return handler.next(error);
          final skipAuthCheck = error.requestOptions.spec.skipAuthCheck;
          final data = error.response?.data;
          debugPrint('[DIO] Error: ${error.response?.statusCode}');

          // BAD CSRF 处理：对齐 Discourse 官方前端，只清空 token。
          // 下一次非 GET 请求会在 RequestHeaderInterceptor 中先刷新 CSRF。
          if (error.response?.statusCode == 403 && _isBadCsrfResponse(data)) {
            debugPrint('[DIO] BAD CSRF detected, clearing csrfToken');
            LogWriter.instance.write({
              'timestamp': DateTime.now().toIso8601String(),
              'level': 'warning',
              'type': 'auth',
              'event': 'csrf_bad_response_detected',
              'message': '收到 BAD CSRF，已清空 token，下次 POST 前刷新',
              'method': error.requestOptions.method,
              'url': error.requestOptions.uri.toString(),
              'statusCode': error.response?.statusCode,
            });
            _cookieSync.clearCsrfToken();
            return handler.next(error);
          }

          final loggedOut = error.response?.headers.value(
            'discourse-logged-out',
          );
          if (!skipAuthCheck &&
              loggedOut != null &&
              loggedOut.isNotEmpty &&
              !_isLoggingOut) {
            // 4xx + logged-out 是强信号，2xx/3xx 是弱信号
            final errorStatusCode = error.response?.statusCode;
            unawaited(
              _reportAuthSignal(
                isStrong: errorStatusCode == 401 || errorStatusCode == 403,
                source: 'error_response_header',
                triggerInfo:
                    '${error.requestOptions.method} ${error.requestOptions.uri} → $errorStatusCode',
                requestOptions: error.requestOptions,
                statusCode: errorStatusCode,
              ),
            );
            return handler.next(error);
          }

          final skipSessionStateSync =
              error.requestOptions.spec.skipSessionStateSync;
          final sessionState = skipSessionStateSync
              ? await _readSessionCookieState()
              : await _syncSessionStateFromResponse(
                  error.requestOptions,
                  response: error.response,
                  phase: 'error',
                );
          if (_isStaleSession(error.requestOptions)) return handler.next(error);
          if (!skipSessionStateSync) {
            _syncMemoryTokenFromSessionState(
              sessionState,
              requestOptions: error.requestOptions,
            );
          }

          if (!skipAuthCheck &&
              data is Map &&
              data['error_type'] == 'not_logged_in') {
            final jarTToken = sessionState.tToken;
            final sentTToken = _sentTTokenFromRequest(error.requestOptions);
            if (_isAlreadyLoggedOutSignal(
              jarTToken: jarTToken,
              sentTToken: sentTToken,
            )) {
              _logAuthSignalSuppressedAlreadyLoggedOut(
                source: 'error_response_body',
                triggerInfo:
                    '${error.requestOptions.method} ${error.requestOptions.uri} → ${error.response?.statusCode}, error_type=${data['error_type']}',
                statusCode: error.response?.statusCode,
                jarTToken: jarTToken,
                sentTToken: sentTToken,
              );
              return handler.next(error);
            }
            AppLogger.warning(
              '认证失效: source=error_response, reason=${data['error_type'] ?? 'not_logged_in'}',
              tag: 'Auth',
              fields: {
                'type': 'auth',
                'event': 'auth_invalid',
                'source': 'error_response',
                'reason': data['error_type']?.toString() ?? 'not_logged_in',
                'method': error.requestOptions.method,
                'url': error.requestOptions.uri.toString(),
                'statusCode': error.response?.statusCode,
                'errors': data['errors']?.toString(),
                'jarHasToken': jarTToken != null && jarTToken.isNotEmpty,
                'jarTokenLength': jarTToken?.length,
                'memHasToken': _tToken != null && _tToken!.isNotEmpty,
              },
            );
            // 服务端明确返回 not_logged_in 是强信号
            unawaited(
              _reportAuthSignal(
                isStrong: true,
                source: 'error_response_body',
                triggerInfo:
                    '${error.requestOptions.method} ${error.requestOptions.uri} → ${error.response?.statusCode}, error_type=${data['error_type']}',
                requestOptions: error.requestOptions,
                statusCode: error.response?.statusCode,
              ),
            );
          }

          handler.next(error);
        },
      ),
    );
  }

  // 此拦截器早于 SessionGuardInterceptor 执行，写入内存前也需要检查会话代。
  bool _isStaleSession(RequestOptions request) {
    final generation = request.extra['_sessionGeneration'] as int?;
    return generation != null && !AuthSession().isValid(generation);
  }

  Future<SessionSnapshot> _readSessionCookieState() async {
    final tToken = await _cookieJar.getTToken();
    final forumSession = await _cookieJar.getCookieValue('_forum_session');

    return SessionSnapshot.fromValues(
      tToken: tToken,
      forumSession: forumSession,
    );
  }

  Future<SessionSnapshot> _syncSessionStateFromResponse(
    RequestOptions requestOptions, {
    Response? response,
    required String phase,
  }) async {
    final sessionState = await _readSessionStateAfterResponse(response);
    final beforeFingerprint =
        requestOptions.extra['_sessionCookieFingerprint'] as String?;
    final afterFingerprint = sessionState.fingerprint;

    if (beforeFingerprint == afterFingerprint) {
      return sessionState;
    }

    final requestGeneration =
        requestOptions.extra['_sessionGeneration'] as int?;
    if (requestGeneration != null &&
        !AuthSession().isValid(requestGeneration)) {
      return sessionState;
    }

    _rememberPreviousTTokenFallback(
      beforeFingerprint,
      reason: 'response_session_cookie_changed',
      replacementToken: afterFingerprint,
      requestOptions: requestOptions,
    );
    requestOptions.extra['_sessionCookieFingerprint'] = afterFingerprint;

    LogWriter.instance.write({
      'timestamp': DateTime.now().toIso8601String(),
      'level': 'info',
      'type': 'auth',
      'event': 'session_cookie_rotated',
      'message': '检测到会话 Cookie 变化，后续请求将使用新的 _t',
      'phase': phase,
      'method': requestOptions.method,
      'url': requestOptions.uri.toString(),
      'hadSessionBefore':
          beforeFingerprint != null && beforeFingerprint.isNotEmpty,
      'hasSessionAfter':
          afterFingerprint != null && afterFingerprint.isNotEmpty,
      'beforeTLen': beforeFingerprint?.length,
      'beforeTHash': _safeTokenHash(beforeFingerprint),
      'afterTLen': afterFingerprint?.length,
      'afterTHash': _safeTokenHash(afterFingerprint),
      'hasForumSessionAfter': sessionState.hasForumSession,
    });

    return sessionState;
  }

  Future<SessionSnapshot> _readSessionStateAfterResponse(
    Response? response,
  ) async {
    final tTokenFromResponse = _extractTTokenFromSetCookie(response);
    if (tTokenFromResponse != null || _hasExplicitTDeletion(response)) {
      final forumSession = await _cookieJar.getCookieValue('_forum_session');
      return SessionSnapshot.fromValues(
        tToken: tTokenFromResponse,
        forumSession: forumSession,
      );
    }

    return _readSessionCookieState();
  }

  String? _extractTTokenFromSetCookie(Response? response) {
    final headers = _flattenSetCookieHeaders(response);
    String? token;

    for (final header in headers) {
      if (!header.toLowerCase().startsWith('_t=')) continue;
      final value = header.substring(3).split(';').first;
      if (value.isEmpty || value == 'del') {
        token = null;
      } else {
        token = value;
      }
    }

    return token;
  }

  bool _hasExplicitTDeletion(Response? response) {
    final headers = _flattenSetCookieHeaders(response);
    for (final header in headers) {
      if (!header.toLowerCase().startsWith('_t=')) continue;
      final value = header.substring(3).split(';').first;
      if (value.isEmpty || value == 'del') {
        return true;
      }
    }
    return false;
  }

  List<String> _flattenSetCookieHeaders(Response? response) {
    final rawHeaders = response?.headers[HttpHeaders.setCookieHeader];
    if (rawHeaders == null || rawHeaders.isEmpty) return const [];

    return rawHeaders
        .map((str) => str.split(RegExp('(?<=)(,)(?=[^;]+?=)')))
        .expand((cookie) => cookie)
        .where((cookie) => cookie.isNotEmpty)
        .toList(growable: false);
  }

  void _syncMemoryTokenFromSessionState(
    SessionSnapshot sessionState, {
    bool logWhenCleared = false,
    RequestOptions? requestOptions,
  }) {
    final tToken = sessionState.tToken;

    if (tToken != null && tToken.isNotEmpty) {
      _tToken = tToken;
      return;
    }

    if (_tToken != null && _tToken!.isNotEmpty) {
      if (logWhenCleared && requestOptions != null) {
        LogWriter.instance.write({
          'timestamp': DateTime.now().toIso8601String(),
          'level': 'warning',
          'type': 'auth',
          'event': 'token_missing_after_response',
          'message': '响应后会话 Cookie 已缺失，仅记录告警，不立即清空内存 token',
          'method': requestOptions.method,
          'url': requestOptions.uri.toString(),
          'memTokenLen': _tToken?.length,
        });
      }
      // 不再立即清空 _tToken，由 probe 确认失效后在 logout() 中统一清除
      // _tToken = null;
    }
  }

  /// 收到 discourse-logged-out header 时的处理
  ///
  /// 服务端在以下情况设置此 header（BAD_TOKEN）：
  /// 1. 有 _t cookie 但 UserAuthToken.lookup 找不到对应用户（token 已失效）
  /// 2. 没有 _t cookie 但请求带了 Discourse-Logged-In header
  ///
  /// Discourse 官方前端：弹对话框 → 无论点什么都刷新页面。
  /// 我们采用保守策略：通过 _reportAuthSignal → probe 机制二次验证，
  /// 避免因 cookie 传输瞬时问题或 token rotation 窗口导致误判。
  ///
  /// 此方法已不再被拦截器直接调用，保留仅供参考和未来扩展。
  // ignore: unused_element
  Future<void> _onDiscourseLoggedOut({
    required String source,
    required String triggerInfo,
    required RequestOptions requestOptions,
    int? statusCode,
  }) async {
    if (_isLoggingOut) return;

    debugPrint('[Auth] discourse-logged-out: $triggerInfo');

    final jarTToken = await _cookieJar.getTToken();
    final sentCookieHeader =
        requestOptions.headers[HttpHeaders.cookieHeader]?.toString() ??
        requestOptions.headers['Cookie']?.toString() ??
        '';
    final sentTToken = _sentTTokenFromRequest(requestOptions);

    AppLogger.warning(
      '认证失效: source=$source, reason=discourse-logged-out',
      tag: 'Auth',
      fields: {
        'type': 'auth',
        'event': 'auth_invalid',
        'source': source,
        'reason': 'discourse-logged-out',
        'method': requestOptions.method,
        'url': requestOptions.uri.toString(),
        'statusCode': statusCode,
        'jarHasToken': jarTToken != null && jarTToken.isNotEmpty,
        'jarTokenLen': jarTToken?.length,
        'jarTHash': _safeTokenHash(jarTToken),
        'memHasToken': _tToken != null && _tToken!.isNotEmpty,
        'memTLen': _tokenLength(_tToken),
        'memTHash': _safeTokenHash(_tToken),
        'sentHasT': sentTToken != null && sentTToken.isNotEmpty,
        'sentTLen': _tokenLength(sentTToken),
        'sentTHash': _safeTokenHash(sentTToken),
        'sentMatchesJarT': _sameNonEmptyToken(sentTToken, jarTToken),
        'sentMatchesMemT': _sameNonEmptyToken(sentTToken, _tToken),
        'sentCookieLen': sentCookieHeader.length,
      },
    );
  }

  /// 判断响应是否为 BAD CSRF
  /// Discourse 返回 403 + '["BAD CSRF"]' 表示 CSRF token 校验失败
  bool _isBadCsrfResponse(dynamic data) {
    if (data is String) return data == '["BAD CSRF"]';
    if (data is List) return data.length == 1 && data.first == 'BAD CSRF';
    return false;
  }

  /// 设置导航 context
  void setNavigatorContext(BuildContext context) {
    _cfChallenge.setContext(context);
  }

  /// 服务端主动踢下线（MessageBus `/logout/:user_id` 频道）
  ///
  /// 与 [_handleAuthInvalid] 的关键区别：不走 User API Key 自愈。
  /// 那条路径处理的是“疑似失效”（cookie 轮换窗口、传输抖动），所以要先尝试
  /// 静默恢复；而 /logout 是服务端明确撤销了这个会话（管理员登出设备、账号被
  /// 删除等），再拿 API Key 换一个新会话回来直接违背了服务端意图。
  ///
  /// 复用 [_isLoggingOut] 同一把锁：与接口 403 触发的登出互斥，避免两路并发
  /// 时重复清理、重复弹框。
  Future<void> handleServerForcedLogout({String source = 'message_bus'}) async {
    if (_isLoggingOut) {
      debugPrint('[Auth] 已在登出流程中，忽略 /logout 推送');
      return;
    }
    _isLoggingOut = true;

    AppLogger.warning(
      '服务端推送强制登出',
      tag: 'Auth',
      fields: {
        'type': 'auth',
        'event': 'logout_server_forced',
        'source': source,
      },
    );

    // 先切断在途请求，避免失效会话继续产生 403 噪声
    AuthSession().advance();

    try {
      // callApi: false —— 会话已被服务端撤销，再调 DELETE /session 只会 403
      await logout(callApi: false, refreshPreload: true);
    } finally {
      // 无论清理是否抛错都要释锁并广播，否则会卡在“凭证已清、UI 以为还
      // 登录着”的中间态（同 logout() 里第四~六步的 try/finally 理由）
      _isLoggingOut = false;
    }

    _authErrorController.add(S.current.auth_loggedOutByServer);
  }

  Future<void> _handleAuthInvalid(
    String message, {
    String? source,
    String? triggerInfo,
    bool? sentHasT,
    int? sentTLen,
  }) async {
    if (_isLoggingOut) return;
    _isLoggingOut = true;

    // 上层已完成本次 User API Key 恢复。先切断在途请求，记录诊断期间若用户
    // 又切换了账号，旧任务不能继续登出新账号。
    final generation = AuthSession().advance();
    try {
      // 收集 _t cookie 诊断信息（不含实际值，仅状态）
      final jarTToken = await _cookieJar.getTToken();
      final csrfToken = _cookieSync.csrfToken;
      final jarSessionCookies = await _cookieJar
          .getSessionCookieDiagnosticsForRequest(
            uri: Uri.parse(AppConstants.baseUrl),
          );

      if (!AuthSession().isValid(generation)) return;
      // 记录被动退出日志（含触发来源，方便排查）
      LogWriter.instance.write({
        'timestamp': DateTime.now().toIso8601String(),
        'level': 'warning',
        'type': 'lifecycle',
        'event': 'logout_passive',
        'message': '登录失效被动退出',
        'reason': message,
        'source': source,
        'trigger': triggerInfo,
        // _t cookie 诊断（仅记录有无和长度，不记录实际值）
        'memHasToken': _tToken != null && _tToken!.isNotEmpty,
        'memTLen': _tokenLength(_tToken),
        'memTHash': _safeTokenHash(_tToken),
        'jarHasToken': jarTToken != null && jarTToken.isNotEmpty,
        'jarTokenLen': jarTToken?.length,
        'jarTHash': _safeTokenHash(jarTToken),
        'hasCsrf': csrfToken != null && csrfToken.isNotEmpty,
        'jarSessionCookies': jarSessionCookies,
        // 实际请求中 Cookie header 的 _t 状态（仅 discourse-logged-out 触发时有值）
        'sentHasT': sentHasT,
        'sentTLen': sentTLen,
      });

      await AuthIssueNoticeService.instance.recordPassiveLogout();
      if (!AuthSession().isValid(generation)) return;
      await logout(callApi: false, refreshPreload: true);
      _authErrorController.add(message);
    } finally {
      _isLoggingOut = false;
    }
  }

  /// 仅允许保留检查前已有的凭证。不能用未验证的 WebView 候选建立登录态。
  Future<bool> isLoggedIn() async {
    final generation = AuthSession().generation;
    final username = await _storage.read(key: DiscourseService._usernameKey);
    if (username == null || username.isEmpty) return false;
    final original = await _cookieJar.getTToken();
    if (!AuthSession().isValid(generation) || _isLoggingOut) return false;

    // 本地凭证被拒时，删除指令可以清理 Jar，但不能抢在验证前清掉浏览器里的候选。
    final sentinel = SessionCookieSentinel.instance;
    final resume = sentinel.suspendAuthBackSync();
    final changes = AuthSession().generationChanges;
    changes.addListener(resume);
    final bool? result;
    try {
      result = await _probeSession(
        source: 'startup_session_check',
        startupUsername: username,
      );
    } finally {
      changes.removeListener(resume);
      resume();
    }
    if (!AuthSession().isValid(generation) || _isLoggingOut) return false;
    if (result == true) {
      // 只重放被拦下的同步，后台按最终凭证写入，避免阻塞正常启动。
      for (final (url, name) in sentinel.unresolvedAuthSyncTargetsForHost(
        CookieJarService.appBaseHost,
      )) {
        sentinel.scheduleSyncFromJar(url, [name]);
      }
      // 后台预热会从 WebView 同步凭证，等本次验证完成再触发。
      WebViewSessionCookieRefreshService.instance.ensureInBackground(
        reason: 'startup_session_check',
      );
    }
    if (result != null) return result;
    if (!_hasTokenValue(original) ||
        await _cookieJar.getTToken() != original ||
        !AuthSession().isValid(generation)) {
      return false;
    }

    _tToken = original;
    _username = username;
    return true;
  }

  /// 仅设置 token，不触发状态广播（登录流程中先设置 token，等数据就绪后再广播）
  void setToken(String tToken) {
    _clearPreviousTTokenFallback();
    _tToken = tToken;
    _credentialsLoaded = false;
  }

  /// 登录成功后通知监听者（应在预加载数据就绪后调用）
  /// 会话写入由显式边界同步统一处理。
  void onLoginSuccess(String tToken, {bool forceBrowserSessionSync = true}) {
    _clearPreviousTTokenFallback();
    _tToken = tToken;
    _credentialsLoaded = false;
    AuthIssueNoticeService.instance.clearSessionCookieRepairHint();
    WebViewSessionCookieRefreshService.instance.ensureInBackground(
      reason: 'login_success',
      force: forceBrowserSessionSync,
    );
    _authStateController.add(null);
  }

  /// 保存用户名
  Future<void> saveUsername(String username) async {
    _username = username;
    await _storage.write(key: DiscourseService._usernameKey, value: username);
  }

  /// 登出 API 调用的总超时。
  ///
  /// 撤销 User API Key + DELETE /session 两个请求合计。超时即放弃服务端
  /// 撤销、继续清本地——绝不让网络把登出 UI 卡住。
  static const Duration _logoutApiTimeout = Duration(seconds: 8);

  /// 登出后预加载刷新的超时。它只是为下一个匿名会话预热,不必久等。
  static const Duration _preloadRefreshTimeout = Duration(seconds: 10);

  /// 登出的服务端调用:撤销自愈凭证 + 删除会话。
  Future<void> _performLogoutApiCalls() async {
    // 显式登出:自愈凭证一并撤销,防止之后被自愈机制"复活"会话
    await UserApiKeyService().revokeAndClear(_dio);

    final usernameForLogout =
        _username ?? await _storage.read(key: DiscourseService._usernameKey);
    if (usernameForLogout == null || usernameForLogout.isEmpty) return;

    try {
      await _dio.delete(
        '/session/$usernameForLogout',
        options: Options(
          // 登出不该产生"会话失效"信号(它本来就是要失效)。
          // 自愈的豁免在策略侧按端点判定,见 SessionSelfHealPolicy。
          extra: const {FluxRequestKeys.skipAuthCheck: true},
        ),
      );
    } catch (e) {
      debugPrint('[DiscourseService] Logout API failed: $e');
    }
  }

  /// 登出
  Future<void> logout({bool callApi = true, bool refreshPreload = true}) async {
    // ===== 第一步：切断所有旧请求 =====
    AuthSession().advance();

    // ===== 第二步：主动停止后台 Service =====
    MessageBusService().stopAll();
    CfClearanceRefreshService().stopInBackground(reason: 'logout');
    WebViewAdapterSettingsService.instance.resetSessionFallback();
    CfChallengeService().resetSessionCompatibilityDecision();
    // 在位 cf_clearance 的「被撞」标记随登录会话失效，一并清空
    CfClearanceAuthority.instance.reset();

    // ===== 第三步：调用登出 API（可选，用新的 generation） =====
    //
    // 整段带超时兜底:登出是用户的明确意图,本地状态清理(第四步起)绝不能
    // 被网络卡住。服务端会话没撤销掉是可接受的降级——本地凭证清干净后,
    // 那个会话也无法再被这台设备使用。
    if (callApi) {
      try {
        await _performLogoutApiCalls().timeout(_logoutApiTimeout);
      } on TimeoutException {
        debugPrint(
          '[DiscourseService] 登出 API 超时 '
          '(${_logoutApiTimeout.inSeconds}s),继续清理本地状态',
        );
        LogWriter.instance.write({
          'timestamp': DateTime.now().toIso8601String(),
          'level': 'warning',
          'type': 'auth',
          'event': 'logout_api_timeout',
          'message': '登出 API 超时，已跳过并继续清理本地状态',
          'timeoutSeconds': _logoutApiTimeout.inSeconds,
        });
      }
    }

    // ===== 第四步：清除内存状态 =====
    //
    // 第四~六步用 try/finally 包住:凭证已经清掉、状态广播却没发出去是最坏
    // 的中间态(UI 仍以为在登录中)。secure storage 写入与 cookie 清理都是
    // 平台通道调用,理论上可能抛,那时也必须把广播补上。
    try {
      _clearPreviousTTokenFallback();
      _tToken = null;
      _username = null;
      _cachedUserSummary = null;
      _cachedUserSummaryUsername = null;
      _userSummaryCacheTime = null;
      await _storage.delete(key: DiscourseService._usernameKey);
      _credentialsLoaded = false;
      // bootstrap 成功态是「进程 × 登录会话」级(浏览器语义:每页面加载一次),
      // 换账号 = 新浏览器会话,这里复位让下一个会话重新跑一次。
      WebViewSessionCookieRefreshService.instance.resetSessionState();

      // ===== 第五步：清除 Cookie（保留 cf_clearance）=====
      await _cookieSync.reset();
      final cfClearanceCookie = await _cookieJar.getCfClearanceCookie();
      await _cookieJar.clearAll();
      if (cfClearanceCookie != null) {
        await _cookieJar.restoreCfClearance(cfClearanceCookie);
      }

      // ===== 第六步：刷新预加载数据（确保新状态就绪后再广播）=====
      //
      // 尽力而为:这一步是为下一个匿名会话预热站点数据,不是登出的必要条件。
      // 它发 GET / 拉首页 HTML,可能撞 CF 盾、被限流、或解析失败抛
      // FormatException —— 任何一种都不该让登出流程中断。
      PreloadedDataService().reset();
      if (refreshPreload) {
        try {
          await PreloadedDataService().refresh().timeout(
            _preloadRefreshTimeout,
          );
        } catch (e) {
          debugPrint('[DiscourseService] 登出后预加载刷新失败(忽略): $e');
          LogWriter.instance.write({
            'timestamp': DateTime.now().toIso8601String(),
            'level': 'warning',
            'type': 'auth',
            'event': 'logout_preload_refresh_failed',
            'message': '登出后预加载刷新失败，已忽略并继续',
            'error': e.toString(),
          });
        }
      }
    } finally {
      // ===== 第七步：广播状态变更（无论前面是否出错都必须执行）=====
      currentUserNotifier.value = null;
      _authStateController.add(null);

      // ===== 第八步：重置 auth strike 状态 =====
      _resetStrikes();
    }
  }
}

/// 候选会话探测的结果：接受 / 明确拒绝 / 无结论。
class _CandidateProbeResult {
  const _CandidateProbeResult._({this.user, required this.conclusive});

  /// 服务端返回了 current_user。
  const _CandidateProbeResult.accepted(User user)
    : this._(user: user, conclusive: true);

  /// 服务端明确答复会话失效（404 / 带登出信号的 401、403）。
  const _CandidateProbeResult.rejected() : this._(conclusive: true);

  /// 网关错误、超时、撞盾、会话代已变等，探测本身没结论。
  const _CandidateProbeResult.inconclusive() : this._(conclusive: false);

  final User? user;

  /// 服务端给出了明确答复（接受或拒绝）。
  final bool conclusive;
}
