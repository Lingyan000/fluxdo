//! 系统代理解析。
//!
//! 核心取代系统网络栈（Cronet / URLSession）之后，「跟随系统代理」要由自己实现，
//! 否则配了系统代理的用户 dio 会绕过代理直连，出口与 WebView 不一致（cf_clearance 绑 IP）。
//!
//! 各平台分工：
//! - 苹果：本模块按目标 URL 调 CFNetwork 求值，手动代理与 PAC 自动配置都覆盖，
//!   与 URLSession / WKWebView 读的是同一份设置；PAC 求值在 `spawn_blocking` 中串行执行，
//!   配合 Single-Flight 与有界缓存避免阻塞 Tokio worker；
//! - Linux：本模块读 `http_proxy` 等环境变量（与旧的 Dart IO 行为一致，无 PAC 概念）；
//! - 安卓 / Windows：宿主读取后经 [`crate::NetConfig::system_proxy`] 下发
//!   （安卓读 Java 系统属性，系统会把 PAC 转成本机代理；Windows 读注册表）。

use crate::UpstreamProxyConfig;

/// 某个目标该怎么出站。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ProxyChoice {
    /// 不经代理
    Direct,
    /// 经该代理
    Proxy(UpstreamProxyConfig),
}

/// 本平台是否由核心自行读取系统代理（宿主据此决定要不要下发）。
pub const fn resolves_locally() -> bool {
    cfg!(any(
        target_os = "macos",
        target_os = "ios",
        target_os = "linux"
    ))
}

/// 异步求值本机系统代理对 `host:port` 的决定。
///
/// 宿主下发的 `configured`（安卓 / Windows）及显式手动代理走零阻塞快速路径；
/// 苹果端遇到 PAC 自动配置时经 `spawn_blocking` + Single-Flight + 有界缓存非阻塞求值。
pub async fn choose_async(
    configured: Option<&UpstreamProxyConfig>,
    host: &str,
    port: u16,
) -> ProxyChoice {
    if let Some(proxy) = configured.filter(|proxy| proxy.is_valid()) {
        return ProxyChoice::Proxy(proxy.clone());
    }
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    {
        apple::choose_async(host, port).await
    }
    #[cfg(target_os = "linux")]
    {
        let _ = port;
        linux::choose(host)
    }
    #[cfg(not(any(target_os = "macos", target_os = "ios", target_os = "linux")))]
    {
        let _ = (host, port);
        ProxyChoice::Direct
    }
}

/// 同步求值本机系统代理对 `host:port` 的决定（保留兼容接口；异步出站请优先用 [`choose_async`]）。
pub fn choose(configured: Option<&UpstreamProxyConfig>, host: &str, port: u16) -> ProxyChoice {
    if let Some(proxy) = configured.filter(|proxy| proxy.is_valid()) {
        return ProxyChoice::Proxy(proxy.clone());
    }
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    {
        apple::choose(host, port)
    }
    #[cfg(target_os = "linux")]
    {
        let _ = port;
        linux::choose(host)
    }
    #[cfg(not(any(target_os = "macos", target_os = "ios", target_os = "linux")))]
    {
        let _ = (host, port);
        ProxyChoice::Direct
    }
}

/// 当前是否配置了系统代理（任意目标）。仅用于状态上报与日志。
pub fn configured() -> bool {
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    {
        apple::configured()
    }
    #[cfg(target_os = "linux")]
    {
        linux::any_env_proxy()
    }
    #[cfg(not(any(target_os = "macos", target_os = "ios", target_os = "linux")))]
    {
        false
    }
}

/// 代理地址字符串 → 上游配置。`scheme` 为 `http` 或 `socks5`。
#[cfg_attr(
    not(any(target_os = "macos", target_os = "ios", target_os = "linux")),
    allow(dead_code)
)]
fn proxy_config(scheme: &str, host: &str, port: u16) -> Option<UpstreamProxyConfig> {
    let host = host.trim();
    if host.is_empty() || port == 0 {
        return None;
    }
    let proxy = UpstreamProxyConfig {
        protocol: scheme.to_owned(),
        host: host.to_owned(),
        port,
        username: None,
        password: None,
        cipher: None,
    };
    proxy.is_valid().then_some(proxy)
}

/// 构造用于 PAC 求值与缓存键的目标 HTTPS URL（含主机规范化、IPv6 方括号与端口隔离）。
#[cfg_attr(
    not(any(target_os = "macos", target_os = "ios", test)),
    allow(dead_code)
)]
fn format_target_url(host: &str, port: u16) -> String {
    let normalized = host.trim().to_ascii_lowercase();
    let bracketed = if normalized.contains(':') && !normalized.starts_with('[') {
        format!("[{normalized}]")
    } else {
        normalized
    };
    format!("https://{bracketed}:{port}/")
}

/// 通用 PAC Single-Flight、有界排队与有界缓存调度器。
///
/// 苹果平台接入真实 CFNetwork `spawn_blocking` 求值；全平台测试直接覆盖其并发与内存界限不变量。
#[cfg_attr(
    not(any(target_os = "macos", target_os = "ios", test)),
    allow(dead_code)
)]
mod pac {
    use std::collections::HashMap;
    use std::ffi::c_void;
    use std::sync::{Arc, OnceLock};
    use std::time::{Duration, Instant};

    use parking_lot::Mutex;
    use tokio::sync::{OwnedSemaphorePermit, Semaphore, watch};

    use super::{ProxyChoice, UpstreamProxyConfig};

    /// 跨平台可验证的 `Arc::into_raw` 所有权守卫。
    ///
    /// Rust 规定 `Arc::increment_strong_count` / `Arc::decrement_strong_count` 只能接收
    /// `Arc::into_raw` 产出的原始指针（传 `Arc::as_ptr` 属 UB）。本守卫在构造时执行一次
    /// `Arc::into_raw(Arc::clone(arc))`，并在所有退出路径经 `Arc::from_raw` 恰好回收一次；
    /// C 侧（CFStreamClientContext）可安全对同一指针配对调用 `retain_raw` / `release_raw`。
    #[cfg_attr(not(any(target_os = "macos", target_os = "ios", test)), allow(dead_code))]
    pub struct RawArcContextGuard<T> {
        ptr: *const T,
    }

    #[cfg_attr(not(any(target_os = "macos", target_os = "ios", test)), allow(dead_code))]
    impl<T> RawArcContextGuard<T> {
        pub fn new(arc: &Arc<T>) -> Self {
            Self {
                ptr: Arc::into_raw(Arc::clone(arc)),
            }
        }

        pub fn as_mut_c_void(&self) -> *mut c_void {
            self.ptr as *mut c_void
        }

        /// 供 C 回调（如 `CFStreamClientContext.retain`）配对增加引用计数。
        pub unsafe fn retain_raw(info: *mut c_void) -> *mut c_void {
            if !info.is_null() {
                unsafe { Arc::increment_strong_count(info.cast::<T>()) };
            }
            info
        }

        /// 供 C 回调（如 `CFStreamClientContext.release`）配对减少引用计数。
        pub unsafe fn release_raw(info: *mut c_void) {
            if !info.is_null() {
                unsafe { Arc::decrement_strong_count(info.cast::<T>()) };
            }
        }
    }

    impl<T> Drop for RawArcContextGuard<T> {
        fn drop(&mut self) {
            unsafe {
                drop(Arc::from_raw(self.ptr));
            }
        }
    }

    /// 抽象 RunLoop Source 的失效、摘除与释放顺序，确保取得非空 source 后立刻受 RAII 保护。
    #[cfg_attr(not(any(target_os = "macos", target_os = "ios", test)), allow(dead_code))]
    pub trait PacSourceOps {
        type Source;
        type RunLoop;
        type Mode;

        fn invalidate(source: &Self::Source);
        fn remove_source(run_loop: &Self::RunLoop, source: &Self::Source, mode: &Self::Mode);
    }

    /// 严格按序清理 PAC source：先 invalidate，再在已挂载时 remove_source，最后释放 source 本身。
    #[cfg_attr(not(any(target_os = "macos", target_os = "ios", test)), allow(dead_code))]
    pub struct PacSourceGuard<O: PacSourceOps> {
        source: Option<O::Source>,
        attached: Option<(O::RunLoop, O::Mode)>,
    }

    #[cfg_attr(not(any(target_os = "macos", target_os = "ios", test)), allow(dead_code))]
    impl<O: PacSourceOps> PacSourceGuard<O> {
        /// 取得非空 source 后立即调用，关闭创建 mode / 挂载 run loop 之前的任何泄漏窗口。
        pub fn new(source: O::Source) -> Self {
            Self {
                source: Some(source),
                attached: None,
            }
        }

        #[cfg_attr(not(any(target_os = "macos", target_os = "ios")), allow(dead_code))]
        pub fn source(&self) -> &O::Source {
            self.source.as_ref().expect("source active until drop")
        }

        pub fn mark_attached(&mut self, run_loop: O::RunLoop, mode: O::Mode) {
            self.attached = Some((run_loop, mode));
        }
    }

    impl<O: PacSourceOps> Drop for PacSourceGuard<O> {
        fn drop(&mut self) {
            if let Some(source) = self.source.take() {
                O::invalidate(&source);
                if let Some((run_loop, mode)) = self.attached.take() {
                    O::remove_source(&run_loop, &source, &mode);
                }
                drop(source);
            }
        }
    }

    /// PAC 回调数组单条目的规范化中间表示（供跨平台测试与 Apple 回调共用解析规则）。
    #[derive(Debug, Clone, PartialEq, Eq)]
    #[cfg_attr(not(any(target_os = "macos", target_os = "ios", test)), allow(dead_code))]
    pub enum PacResolvedItem {
        /// 显式 `kCFProxyTypeNone`（即脚本明确返回 `DIRECT`）。
        Direct,
        /// 已校验合法的 HTTP/HTTPS/SOCKS 代理。
        Proxy(UpstreamProxyConfig),
        /// 未知类型、缺失字段或无效端口的条目。
        Unparseable,
    }

    /// 解析 PAC 回调代理列表：仅显式 `Direct` 或有效代理返回 `Some`；
    /// 空数组或全部不可解析条目一律返回 `None`，让外层继续检查系统代理列表下一项。
    #[cfg_attr(not(any(target_os = "macos", target_os = "ios", test)), allow(dead_code))]
    pub fn resolve_pac_callback_items<I>(items: I) -> Option<ProxyChoice>
    where
        I: IntoIterator<Item = PacResolvedItem>,
    {
        for item in items {
            match item {
                PacResolvedItem::Direct => return Some(ProxyChoice::Direct),
                PacResolvedItem::Proxy(proxy) => return Some(ProxyChoice::Proxy(proxy)),
                PacResolvedItem::Unparseable => continue,
            }
        }
        None
    }

    /// 成功求值结果的缓存时长。
    pub const PAC_CACHE_TTL: Duration = Duration::from_secs(300);
    /// 单次 PAC 求值总预算（含排队等待执行许可与脚本执行）。
    pub const PAC_TIMEOUT: Duration = Duration::from_secs(5);
    /// 缓存结果表硬上限。
    pub const PAC_MAX_CACHE_ENTRIES: usize = 256;
    /// 在途 flight 表硬上限。
    pub const PAC_MAX_INFLIGHT: usize = 64;
    /// 排队 + 执行中的独立 PAC 求值总数硬上限（首版同时只执行 1 个，其余有界排队）。
    pub const PAC_MAX_PENDING_EVALS: usize = 16;

    /// 从系统代理列表提取出的纯 owned Rust 项，不携带任何跨线程 CF 对象。
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub enum ProxyEntry {
        #[cfg_attr(not(any(target_os = "macos", target_os = "ios")), allow(dead_code))]
        Direct,
        Proxy(UpstreamProxyConfig),
        Pac(PacSpec),
    }

    /// PAC 来源说明（用于执行与生成来源身份键）。
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub enum PacSpec {
        Url(String),
        Script(String),
    }

    impl PacSpec {
        pub fn source_key(&self) -> PacSourceKey {
            match self {
                Self::Url(url) => PacSourceKey::Url(url.clone()),
                Self::Script(script) => {
                    let digest = rama_crypto::dep::boring::sha::sha256(script.as_bytes());
                    PacSourceKey::ScriptHash(digest)
                }
            }
        }
    }

    /// PAC 来源身份：URL 原文或内联脚本 SHA-256 摘要。
    #[derive(Debug, Clone, PartialEq, Eq, Hash)]
    pub enum PacSourceKey {
        Url(String),
        ScriptHash([u8; 32]),
    }

    #[derive(Debug, Clone, PartialEq, Eq, Hash)]
    struct PacCacheKey {
        source: PacSourceKey,
        target_url: String,
    }

    /// Single-Flight 完整键：`(PAC 来源身份, 实际目标 URL https://host:port/, 失效代数)`。
    #[derive(Debug, Clone, PartialEq, Eq, Hash)]
    struct PacFlightKey {
        source: PacSourceKey,
        target_url: String,
        generation: u64,
    }

    #[derive(Debug, Clone, Copy)]
    pub struct PacLimits {
        pub cache_ttl: Duration,
        pub timeout: Duration,
        pub max_entries: usize,
        pub max_inflight: usize,
        pub max_pending_evals: usize,
    }

    impl Default for PacLimits {
        fn default() -> Self {
            Self {
                cache_ttl: PAC_CACHE_TTL,
                timeout: PAC_TIMEOUT,
                max_entries: PAC_MAX_CACHE_ENTRIES,
                max_inflight: PAC_MAX_INFLIGHT,
                max_pending_evals: PAC_MAX_PENDING_EVALS,
            }
        }
    }

    struct PacFlight {
        /// `None` 表示进行中，`Some(Some(choice))` 表示成功，`Some(None)` 表示失败或超时。
        tx: watch::Sender<Option<Option<ProxyChoice>>>,
    }

    impl PacFlight {
        fn new() -> Self {
            let (tx, _) = watch::channel(None);
            Self { tx }
        }
    }

    #[derive(Default)]
    struct PacState {
        generation: u64,
        entries: HashMap<PacCacheKey, (ProxyChoice, Instant)>,
        inflight: HashMap<PacFlightKey, Arc<PacFlight>>,
        pending_evals: usize,
    }

    pub struct PacCoordinator {
        state: Arc<Mutex<PacState>>,
        /// 同一时刻严格串行执行一个 PAC，避免 CFRunLoop / JS 上下文并发抖动。
        exec_semaphore: Arc<Semaphore>,
        limits: PacLimits,
    }

    impl PacCoordinator {
        pub fn new(limits: PacLimits) -> Self {
            Self {
                state: Arc::new(Mutex::new(PacState::default())),
                exec_semaphore: Arc::new(Semaphore::new(1)),
                limits,
            }
        }

        #[cfg_attr(not(any(target_os = "macos", target_os = "ios")), allow(dead_code))]
        pub fn global() -> &'static Self {
            static INSTANCE: OnceLock<PacCoordinator> = OnceLock::new();
            INSTANCE.get_or_init(|| Self::new(PacLimits::default()))
        }

        /// 推进失效代数并清空缓存与在途索引。
        /// 正在执行的旧 flight 完成时核对代数不匹配，不会污染新缓存。
        pub fn clear(&self) {
            let mut state = self.state.lock();
            state.generation = state.generation.wrapping_add(1);
            state.entries.clear();
            state.inflight.clear();
        }

        /// 顺序求值系统代理列表：显式项走快速路径，PAC 项失败/超时/满载时不缓存为 Direct，
        /// 而是继续检查列表下一项；遍历完均无结果才回落 `Direct`。
        pub async fn evaluate_proxy_list<F, R>(
            &self,
            entries: Vec<ProxyEntry>,
            target_url: &str,
            mut make_runner: F,
        ) -> ProxyChoice
        where
            F: FnMut() -> R,
            R: FnOnce(PacSpec, String, Instant, OwnedSemaphorePermit) -> Option<ProxyChoice>
                + Send
                + 'static,
        {
            for entry in entries {
                match entry {
                    ProxyEntry::Direct => return ProxyChoice::Direct,
                    ProxyEntry::Proxy(proxy) => return ProxyChoice::Proxy(proxy),
                    ProxyEntry::Pac(spec) => {
                        if let Some(choice) = self
                            .evaluate_with(spec, target_url.to_owned(), make_runner())
                            .await
                        {
                            return choice;
                        }
                    }
                }
            }
            ProxyChoice::Direct
        }

        /// 对单个 PAC 项执行 Single-Flight + 有界排队 + 有界缓存求值。
        ///
        /// - 命中有效缓存直接返回 `Some(choice)`；
        /// - 同键并发共享单次执行与结果（成功或失败）；
        /// - 单等待者取消或超时仅结束自身等待，不撤销驱动任务，也不提前释放执行许可；
        /// - 绝对 `deadline` 透传至工作闭包，超时后迟到完成的结果绝不写入缓存；
        /// - 失败、超时或队列/表满载一律返回 `None`，绝不缓存为 `Direct`。
        pub async fn evaluate_with<R>(
            &self,
            spec: PacSpec,
            target_url: String,
            runner: R,
        ) -> Option<ProxyChoice>
        where
            R: FnOnce(PacSpec, String, Instant, OwnedSemaphorePermit) -> Option<ProxyChoice>
                + Send
                + 'static,
        {
            let now = Instant::now();
            let deadline = now + self.limits.timeout;
            let source_key = spec.source_key();
            let cache_key = PacCacheKey {
                source: source_key.clone(),
                target_url: target_url.clone(),
            };

            let (mut rx, start_flight) = {
                let mut state = self.state.lock();
                if let Some((choice, stored_at)) = state.entries.get(&cache_key) {
                    if stored_at.elapsed() < self.limits.cache_ttl {
                        return Some(choice.clone());
                    }
                    state.entries.remove(&cache_key);
                }

                let flight_key = PacFlightKey {
                    source: source_key,
                    target_url: target_url.clone(),
                    generation: state.generation,
                };
                if let Some(existing) = state.inflight.get(&flight_key) {
                    (existing.tx.subscribe(), None)
                } else {
                    if state.inflight.len() >= self.limits.max_inflight
                        || state.pending_evals >= self.limits.max_pending_evals
                    {
                        tracing::warn!(
                            "PAC evaluation queue saturated (inflight={}, pending={}); skipping PAC entry",
                            state.inflight.len(),
                            state.pending_evals
                        );
                        return None;
                    }
                    let flight = Arc::new(PacFlight::new());
                    let rx = flight.tx.subscribe();
                    state.inflight.insert(flight_key.clone(), flight.clone());
                    state.pending_evals += 1;
                    (rx, Some((flight_key, flight)))
                }
            };

            if let Some((flight_key, flight)) = start_flight {
                let state = self.state.clone();
                let exec_semaphore = self.exec_semaphore.clone();
                let limits = self.limits;
                tokio::spawn(async move {
                    struct FlightFinishGuard {
                        state: Arc<Mutex<PacState>>,
                        flight_key: PacFlightKey,
                        flight: Arc<PacFlight>,
                        completed: bool,
                    }

                    impl Drop for FlightFinishGuard {
                        fn drop(&mut self) {
                            if self.completed {
                                return;
                            }
                            {
                                let mut guard = self.state.lock();
                                guard.pending_evals = guard.pending_evals.saturating_sub(1);
                                if guard
                                    .inflight
                                    .get(&self.flight_key)
                                    .is_some_and(|existing| Arc::ptr_eq(existing, &self.flight))
                                {
                                    guard.inflight.remove(&self.flight_key);
                                }
                            }
                            self.flight.tx.send_replace(Some(None));
                        }
                    }

                    let mut finish_guard = FlightFinishGuard {
                        state: state.clone(),
                        flight_key: flight_key.clone(),
                        flight: flight.clone(),
                        completed: false,
                    };

                    // 排队等待串行执行许可也计入总超时预算。
                    let permit = match tokio::time::timeout_at(
                        tokio::time::Instant::from_std(deadline),
                        exec_semaphore.acquire_owned(),
                    )
                    .await
                    {
                        Ok(Ok(permit)) => permit,
                        _ => return,
                    };

                    let outcome = if Instant::now() >= deadline {
                        drop(permit);
                        None
                    } else {
                        // 绝对 deadline 与许可一并移交工作闭包：线程池排队与初始化耗时均计入预算，
                        // 且即便调用者超时或取消，许可仍持有到清理完毕。
                        tokio::task::spawn_blocking(move || {
                            if Instant::now() >= deadline {
                                drop(permit);
                                return None;
                            }
                            runner(spec, target_url, deadline, permit)
                        })
                        .await
                        .ok()
                        .flatten()
                    };

                    let within_budget = Instant::now() < deadline;
                    let published = if within_budget { outcome } else { None };

                    {
                        let mut guard = state.lock();
                        guard.pending_evals = guard.pending_evals.saturating_sub(1);
                        if guard
                            .inflight
                            .get(&flight_key)
                            .is_some_and(|existing| Arc::ptr_eq(existing, &flight))
                        {
                            guard.inflight.remove(&flight_key);
                        }
                        // 仅在成功、仍处于本次绝对超时预算内且失效代数一致时回填缓存；
                        // 超预算迟到结果绝不写入成功缓存，也绝不把失败/超时缓存为 Direct。
                        let now = Instant::now();
                        if let Some(choice) = &published
                            && now < deadline
                            && guard.generation == flight_key.generation
                        {
                            guard
                                .entries
                                .retain(|_, (_, at)| now.saturating_duration_since(*at) < limits.cache_ttl);
                            if limits.max_entries > 0 {
                                while guard.entries.len() >= limits.max_entries {
                                    if let Some(oldest_key) = guard
                                        .entries
                                        .iter()
                                        .min_by_key(|(_, (_, at))| *at)
                                        .map(|(k, _)| k.clone())
                                    {
                                        guard.entries.remove(&oldest_key);
                                    } else {
                                        break;
                                    }
                                }
                                guard
                                    .entries
                                    .insert(cache_key, (choice.clone(), now));
                            }
                        }
                    }

                    finish_guard.completed = true;
                    flight.tx.send_replace(Some(published));
                });
            }

            // 锁外等待结果；调用者超时或被 drop 仅结束自身等待，不影响同键其他等待者。
            match tokio::time::timeout_at(
                tokio::time::Instant::from_std(deadline),
                rx.wait_for(|value| value.is_some()),
            )
            .await
            {
                Ok(Ok(value)) => value.clone().flatten(),
                _ => None,
            }
        }

        #[cfg(test)]
        pub fn cache_len(&self) -> usize {
            self.state.lock().entries.len()
        }

        #[cfg(test)]
        pub fn inflight_len(&self) -> usize {
            self.state.lock().inflight.len()
        }

        #[cfg(test)]
        pub fn pending_evals(&self) -> usize {
            self.state.lock().pending_evals
        }

        #[cfg(test)]
        pub fn available_exec_permits(&self) -> usize {
            self.exec_semaphore.available_permits()
        }
    }
}

#[cfg(target_os = "linux")]
mod linux {
    use super::{ProxyChoice, proxy_config};

    const PROXY_VARS: [&str; 3] = ["https_proxy", "http_proxy", "all_proxy"];

    pub fn any_env_proxy() -> bool {
        PROXY_VARS
            .iter()
            .flat_map(|name| [name.to_string(), name.to_uppercase()])
            .any(|name| std::env::var(name).is_ok_and(|value| !value.trim().is_empty()))
    }

    pub fn choose(host: &str) -> ProxyChoice {
        if no_proxy_matches(host) {
            return ProxyChoice::Direct;
        }
        for name in PROXY_VARS {
            for name in [name.to_string(), name.to_uppercase()] {
                let Ok(value) = std::env::var(&name) else {
                    continue;
                };
                if let Some(proxy) = parse_proxy_url(value.trim()) {
                    return ProxyChoice::Proxy(proxy);
                }
            }
        }
        ProxyChoice::Direct
    }

    /// `no_proxy` 的常见约定：逗号分隔，`*` 全部直连，`.suffix` 或 `suffix` 匹配域名后缀。
    fn no_proxy_matches(host: &str) -> bool {
        let Some(value) = ["no_proxy", "NO_PROXY"]
            .iter()
            .find_map(|name| std::env::var(name).ok())
        else {
            return false;
        };
        let host = host.trim_end_matches('.').to_ascii_lowercase();
        value.split(',').any(|entry| {
            let entry = entry.trim().trim_end_matches('.').to_ascii_lowercase();
            if entry.is_empty() {
                return false;
            }
            if entry == "*" {
                return true;
            }
            let entry = entry.strip_prefix('.').unwrap_or(&entry);
            host == entry || host.ends_with(&format!(".{entry}"))
        })
    }

    fn parse_proxy_url(value: &str) -> Option<super::UpstreamProxyConfig> {
        if value.is_empty() {
            return None;
        }
        let (scheme, rest) = match value.split_once("://") {
            Some((scheme, rest)) => (scheme.to_ascii_lowercase(), rest),
            None => ("http".to_owned(), value),
        };
        let scheme = match scheme.as_str() {
            "http" | "https" => "http",
            "socks5" | "socks5h" | "socks" => "socks5",
            _ => return None,
        };
        // 代理 URL 里的认证信息（user:pass@host）暂不支持，交由用户配应用内代理
        let rest = rest.rsplit_once('@').map_or(rest, |(_, host)| host);
        let rest = rest.split('/').next().unwrap_or(rest);
        let (host, port) = rest.rsplit_once(':')?;
        proxy_config(scheme, host.trim_matches(['[', ']']), port.parse().ok()?)
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn parses_common_proxy_url_forms() {
            let http = parse_proxy_url("http://127.0.0.1:7890").unwrap();
            assert!(http.is_http() && http.port == 7890);
            assert!(parse_proxy_url("127.0.0.1:7890").unwrap().is_http());
            assert!(
                parse_proxy_url("socks5://127.0.0.1:7891")
                    .unwrap()
                    .is_socks5()
            );
            assert_eq!(
                parse_proxy_url("http://user:pass@10.0.0.1:3128")
                    .unwrap()
                    .host,
                "10.0.0.1"
            );
            // 缺端口或协议不认识时不猜
            assert!(parse_proxy_url("http://127.0.0.1").is_none());
            assert!(parse_proxy_url("ftp://127.0.0.1:21").is_none());
            assert!(parse_proxy_url("").is_none());
        }
    }
}

#[cfg(any(target_os = "macos", target_os = "ios"))]
mod apple {
    use std::ffi::c_void;
    use std::sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    };
    use std::time::{Duration, Instant};

    use core_foundation::{
        array::{CFArray, CFArrayRef},
        base::{CFType, TCFType},
        dictionary::{CFDictionary, CFDictionaryRef},
        error::CFErrorRef,
        number::CFNumber,
        runloop::{CFRunLoop, CFRunLoopSource, CFRunLoopSourceRef},
        string::{CFString, CFStringRef},
        url::{CFURL, CFURLRef},
    };
    use parking_lot::Mutex;
    use tokio::sync::OwnedSemaphorePermit;
    use tracing::{debug, warn};

    use super::pac::{
        PAC_TIMEOUT, PacCoordinator, PacResolvedItem, PacSourceGuard, PacSourceOps, PacSpec,
        ProxyEntry, RawArcContextGuard, resolve_pac_callback_items,
    };
    use super::{ProxyChoice, format_target_url, proxy_config};

    #[link(name = "CoreFoundation", kind = "framework")]
    unsafe extern "C" {
        fn CFRunLoopSourceInvalidate(source: CFRunLoopSourceRef);
    }

    // 参数名沿用 CFNetwork 头文件的拼写，便于与苹果文档对照
    #[allow(non_snake_case)]
    #[link(name = "CFNetwork", kind = "framework")]
    unsafe extern "C" {
        fn CFNetworkCopySystemProxySettings() -> CFDictionaryRef;
        fn CFNetworkCopyProxiesForURL(url: CFURLRef, proxySettings: CFDictionaryRef) -> CFArrayRef;
        fn CFNetworkExecuteProxyAutoConfigurationURL(
            proxyAutoConfigURL: CFURLRef,
            targetURL: CFURLRef,
            cb: PacCallback,
            clientContext: *mut CFStreamClientContext,
        ) -> CFRunLoopSourceRef;
        fn CFNetworkExecuteProxyAutoConfigurationScript(
            proxyAutoConfigurationScript: CFStringRef,
            targetURL: CFURLRef,
            cb: PacCallback,
            clientContext: *mut CFStreamClientContext,
        ) -> CFRunLoopSourceRef;

        static kCFProxyTypeKey: CFStringRef;
        static kCFProxyHostNameKey: CFStringRef;
        static kCFProxyPortNumberKey: CFStringRef;
        static kCFProxyAutoConfigurationURLKey: CFStringRef;
        static kCFProxyAutoConfigurationJavaScriptKey: CFStringRef;
        static kCFProxyTypeNone: CFStringRef;
        static kCFProxyTypeHTTP: CFStringRef;
        static kCFProxyTypeHTTPS: CFStringRef;
        static kCFProxyTypeSOCKS: CFStringRef;
        static kCFProxyTypeAutoConfigurationURL: CFStringRef;
        static kCFProxyTypeAutoConfigurationJavaScript: CFStringRef;
    }

    type PacCallback =
        extern "C" fn(client: *mut c_void, proxy_list: CFArrayRef, error: CFErrorRef);

    type ContextRetain = unsafe extern "C" fn(*mut c_void) -> *mut c_void;
    type ContextRelease = unsafe extern "C" fn(*mut c_void);

    #[repr(C)]
    struct CFStreamClientContext {
        version: isize,
        info: *mut c_void,
        retain: Option<ContextRetain>,
        release: Option<ContextRelease>,
        copy_description: *const c_void,
    }

    /// 与 URLSession / WKWebView 读取同一份系统代理设置。
    const ENABLE_KEYS: [&str; 5] = [
        "HTTPEnable",
        "HTTPSEnable",
        "SOCKSEnable",
        "ProxyAutoConfigEnable",
        "ProxyAutoDiscoveryEnable",
    ];

    fn settings() -> Option<CFDictionary<CFString, CFType>> {
        let raw = unsafe { CFNetworkCopySystemProxySettings() };
        (!raw.is_null()).then(|| unsafe { CFDictionary::wrap_under_create_rule(raw) })
    }

    pub fn configured() -> bool {
        let Some(settings) = settings() else {
            return false;
        };
        ENABLE_KEYS.iter().any(|key| {
            settings
                .find(CFString::from_static_string(key))
                .and_then(|value| value.downcast::<CFNumber>())
                .and_then(|number| number.to_i32())
                .is_some_and(|enabled| enabled != 0)
        })
    }

    /// 一次性将 CFNetwork 返回的系统代理列表提取为纯 owned Rust 结构，
    /// 确保没有任何 CF 对象跨越线程或 await 点。
    fn extract_proxy_entries(target_url: &str) -> Vec<ProxyEntry> {
        let Some(settings) = settings() else {
            return Vec::new();
        };
        let Some(url) = cf_url(target_url) else {
            return Vec::new();
        };
        let raw = unsafe {
            CFNetworkCopyProxiesForURL(url.as_concrete_TypeRef(), settings.as_concrete_TypeRef())
        };
        if raw.is_null() {
            return Vec::new();
        }
        let proxies: CFArray<CFType> = unsafe { CFArray::wrap_under_create_rule(raw) };
        let mut entries = Vec::with_capacity(proxies.len() as usize);
        for proxy in proxies.iter() {
            let Some(proxy) = proxy.downcast::<CFDictionary>() else {
                continue;
            };
            let Some(kind) = dict_string(&proxy, unsafe { kCFProxyTypeKey }) else {
                continue;
            };
            match kind.as_str() {
                t if t == static_string(unsafe { kCFProxyTypeNone }) => {
                    entries.push(ProxyEntry::Direct);
                }
                t if t == static_string(unsafe { kCFProxyTypeHTTP })
                    || t == static_string(unsafe { kCFProxyTypeHTTPS }) =>
                {
                    if let Some(proxy) = endpoint(&proxy, "http") {
                        entries.push(ProxyEntry::Proxy(proxy));
                    }
                }
                t if t == static_string(unsafe { kCFProxyTypeSOCKS }) => {
                    if let Some(proxy) = endpoint(&proxy, "socks5") {
                        entries.push(ProxyEntry::Proxy(proxy));
                    }
                }
                t if t == static_string(unsafe { kCFProxyTypeAutoConfigurationURL })
                    || t == static_string(unsafe { kCFProxyTypeAutoConfigurationJavaScript }) =>
                {
                    if let Some(script) =
                        dict_value(&proxy, unsafe { kCFProxyAutoConfigurationJavaScriptKey })
                            .and_then(|value| value.downcast::<CFString>())
                    {
                        entries.push(ProxyEntry::Pac(PacSpec::Script(script.to_string())));
                    } else if let Some(pac_url) =
                        dict_value(&proxy, unsafe { kCFProxyAutoConfigurationURLKey })
                            .and_then(|value| value.downcast::<CFURL>())
                    {
                        entries.push(ProxyEntry::Pac(PacSpec::Url(
                            pac_url.get_string().to_string(),
                        )));
                    }
                }
                _ => {}
            }
        }
        entries
    }

    pub async fn choose_async(host: &str, port: u16) -> ProxyChoice {
        let target_url = format_target_url(host, port);
        let entries = extract_proxy_entries(&target_url);
        // 显式代理快速路径：列表首项不是 PAC 时零阻塞直接返回，不触碰 PAC 信号量或 spawn_blocking。
        match entries.first() {
            None | Some(ProxyEntry::Direct) => return ProxyChoice::Direct,
            Some(ProxyEntry::Proxy(proxy)) => return ProxyChoice::Proxy(proxy.clone()),
            Some(ProxyEntry::Pac(_)) => {}
        }

        PacCoordinator::global()
            .evaluate_proxy_list(entries, &target_url, || {
                |spec: PacSpec, url: String, deadline: Instant, permit: OwnedSemaphorePermit| {
                    let result = execute_pac_on_current_thread(&spec, &url, deadline);
                    // 显式确保在 CFRunLoopSource 失效/释放、context 清理完毕后才释放串行许可。
                    drop(permit);
                    result
                }
            })
            .await
    }

    /// 同步回退入口（供非异步调用点兼容使用）。
    pub fn choose(host: &str, port: u16) -> ProxyChoice {
        let target_url = format_target_url(host, port);
        let entries = extract_proxy_entries(&target_url);
        let deadline = Instant::now() + PAC_TIMEOUT;
        for entry in entries {
            match entry {
                ProxyEntry::Direct => return ProxyChoice::Direct,
                ProxyEntry::Proxy(proxy) => return ProxyChoice::Proxy(proxy),
                ProxyEntry::Pac(spec) => {
                    if let Some(choice) = execute_pac_on_current_thread(&spec, &target_url, deadline) {
                        return choice;
                    }
                }
            }
        }
        ProxyChoice::Direct
    }

    /// 堆上地址稳定的 PAC 回调上下文。
    ///
    /// 配合 `RawArcContextGuard`（`Arc::into_raw` / `Arc::from_raw`）与
    /// `CFStreamClientContext` 的 `retain`/`release` 钩子，保证满足 Rust `Arc` 原始指针契约，
    /// 无论回调同步触发、超时失效还是 CFNetwork 内部延迟释放，都不会出现 UB 或悬垂指针。
    #[derive(Default)]
    struct PacContext {
        done: AtomicBool,
        result: Mutex<Option<ProxyChoice>>,
    }

    unsafe extern "C" fn pac_context_retain(info: *mut c_void) -> *mut c_void {
        unsafe { RawArcContextGuard::<PacContext>::retain_raw(info) }
    }

    unsafe extern "C" fn pac_context_release(info: *mut c_void) {
        unsafe { RawArcContextGuard::<PacContext>::release_raw(info) }
    }

    struct ApplePacSourceOps;

    impl PacSourceOps for ApplePacSourceOps {
        type Source = CFRunLoopSource;
        type RunLoop = CFRunLoop;
        type Mode = CFString;

        fn invalidate(source: &Self::Source) {
            unsafe { CFRunLoopSourceInvalidate(source.as_concrete_TypeRef()) };
        }

        fn remove_source(run_loop: &Self::RunLoop, source: &Self::Source, mode: &Self::Mode) {
            run_loop.remove_source(source, mode.as_concrete_TypeRef());
        }
    }

    /// 在当前 OS 线程（生产由 `spawn_blocking` 提供）内完成整次 CF PAC 求值与清理。
    fn execute_pac_on_current_thread(
        spec: &PacSpec,
        target_url: &str,
        deadline: Instant,
    ) -> Option<ProxyChoice> {
        if Instant::now() >= deadline {
            return None;
        }
        let url = cf_url(target_url)?;
        let ctx = Arc::new(PacContext::default());
        // 由 RawArcContextGuard 独占持有 Arc::into_raw 产出的所有权，并在所有退出路径经 Arc::from_raw 精确回收一次。
        let ctx_raw_guard = RawArcContextGuard::new(&ctx);
        let mut client_context = CFStreamClientContext {
            version: 0,
            info: ctx_raw_guard.as_mut_c_void(),
            retain: Some(pac_context_retain),
            release: Some(pac_context_release),
            copy_description: std::ptr::null(),
        };

        let raw_source = match spec {
            PacSpec::Script(script) => {
                let cf_script = CFString::new(script);
                unsafe {
                    CFNetworkExecuteProxyAutoConfigurationScript(
                        cf_script.as_concrete_TypeRef(),
                        url.as_concrete_TypeRef(),
                        pac_callback,
                        &mut client_context,
                    )
                }
            }
            PacSpec::Url(pac_url) => {
                let cf_pac_url = cf_url(pac_url)?;
                unsafe {
                    CFNetworkExecuteProxyAutoConfigurationURL(
                        cf_pac_url.as_concrete_TypeRef(),
                        url.as_concrete_TypeRef(),
                        pac_callback,
                        &mut client_context,
                    )
                }
            }
        };
        if raw_source.is_null() {
            warn!("PAC execution could not be started");
            return None;
        }

        // 取得非空 source 后立刻移交 PacSourceGuard 托管，关闭创建 mode 与挂载 run loop 之间的泄漏窗口。
        let mut source_guard = PacSourceGuard::<ApplePacSourceOps>::new(unsafe {
            CFRunLoopSource::wrap_under_create_rule(raw_source)
        });
        let mode = CFString::from_static_string("FluxdoPacMode");
        let run_loop = CFRunLoop::get_current();
        run_loop.add_source(source_guard.source(), mode.as_concrete_TypeRef());
        source_guard.mark_attached(run_loop, mode.clone());

        while !ctx.done.load(Ordering::Acquire) {
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                break;
            }
            CFRunLoop::run_in_mode(mode.as_concrete_TypeRef(), remaining, true);
        }

        let timed_out = !ctx.done.load(Ordering::Acquire) || Instant::now() >= deadline;
        let outcome = if timed_out {
            warn!("PAC execution timed out before deadline");
            None
        } else {
            ctx.result.lock().take()
        };

        // 严格按序清理：Invalidate -> remove_source -> CFRelease(source) -> 回收 into_raw -> 释放本地 ctx。
        drop(source_guard);
        drop(ctx_raw_guard);
        drop(ctx);

        if let Some(choice) = &outcome {
            debug!("PAC resolved {target_url} -> {choice:?}");
        }
        outcome
    }

    extern "C" fn pac_callback(client: *mut c_void, proxy_list: CFArrayRef, error: CFErrorRef) {
        let Some(ctx) = (unsafe { client.cast::<PacContext>().as_ref() }) else {
            return;
        };
        if !error.is_null() {
            warn!("PAC execution failed");
            ctx.done.store(true, Ordering::Release);
            return;
        }
        if !proxy_list.is_null() {
            // 回调拿到的 proxy_list 为借用引用：先通过 wrap_under_get_rule (CFRetain) 保留所有权，
            // 解析为纯 owned Rust Option<ProxyChoice> 后在此线程内立即对称释放 CFArray。
            let retained: CFArray<CFType> = unsafe { CFArray::wrap_under_get_rule(proxy_list) };
            let resolved = choose_from_resolved_list(&retained);
            drop(retained);
            *ctx.result.lock() = resolved;
        }
        ctx.done.store(true, Ordering::Release);
    }

    /// 解析 PAC 回调返回的代理列表：仅显式 `kCFProxyTypeNone` 返回 `Some(Direct)`；
    /// 空数组或全部条目均不可解析时返回 `None`，保留外层继续检查系统代理列表下一项。
    fn choose_from_resolved_list(proxies: &CFArray<CFType>) -> Option<ProxyChoice> {
        let mut items = Vec::with_capacity(proxies.len() as usize);
        for proxy in proxies.iter() {
            let Some(proxy) = proxy.downcast::<CFDictionary>() else {
                items.push(PacResolvedItem::Unparseable);
                continue;
            };
            let Some(kind) = dict_string(&proxy, unsafe { kCFProxyTypeKey }) else {
                items.push(PacResolvedItem::Unparseable);
                continue;
            };
            match kind.as_str() {
                t if t == static_string(unsafe { kCFProxyTypeNone }) => {
                    items.push(PacResolvedItem::Direct);
                }
                t if t == static_string(unsafe { kCFProxyTypeHTTP })
                    || t == static_string(unsafe { kCFProxyTypeHTTPS }) =>
                {
                    if let Some(proxy) = endpoint(&proxy, "http") {
                        items.push(PacResolvedItem::Proxy(proxy));
                    } else {
                        items.push(PacResolvedItem::Unparseable);
                    }
                }
                t if t == static_string(unsafe { kCFProxyTypeSOCKS }) => {
                    if let Some(proxy) = endpoint(&proxy, "socks5") {
                        items.push(PacResolvedItem::Proxy(proxy));
                    } else {
                        items.push(PacResolvedItem::Unparseable);
                    }
                }
                _ => items.push(PacResolvedItem::Unparseable),
            }
        }
        resolve_pac_callback_items(items)
    }

    /// 系统代理设置变化或网络重置后作废 PAC 缓存。
    pub fn clear_pac_cache() {
        PacCoordinator::global().clear();
    }

    fn endpoint(proxy: &CFDictionary, scheme: &str) -> Option<super::UpstreamProxyConfig> {
        let host = dict_string(proxy, unsafe { kCFProxyHostNameKey })?;
        let port = dict_value(proxy, unsafe { kCFProxyPortNumberKey })?
            .downcast::<CFNumber>()?
            .to_i32()?;
        proxy_config(scheme, &host, u16::try_from(port).ok()?)
    }

    /// 无类型 CFDictionary 的取值：拿到裸指针后按 get 规则包成 CFType。
    fn dict_value(dict: &CFDictionary, key: CFStringRef) -> Option<CFType> {
        let raw = *dict.find(key.cast::<c_void>())?;
        (!raw.is_null()).then(|| unsafe { CFType::wrap_under_get_rule(raw.cast()) })
    }

    fn dict_string(dict: &CFDictionary, key: CFStringRef) -> Option<String> {
        dict_value(dict, key)
            .and_then(|value| value.downcast::<CFString>())
            .map(|value| value.to_string())
    }

    fn static_string(value: CFStringRef) -> String {
        unsafe { CFString::wrap_under_get_rule(value) }.to_string()
    }

    fn cf_url(url: &str) -> Option<CFURL> {
        use core_foundation::base::kCFAllocatorDefault;
        let text = CFString::new(url);
        let raw = unsafe {
            core_foundation::url::CFURLCreateWithString(
                kCFAllocatorDefault,
                text.as_concrete_TypeRef(),
                std::ptr::null(),
            )
        };
        (!raw.is_null()).then(|| unsafe { CFURL::wrap_under_create_rule(raw) })
    }
}

#[cfg(any(target_os = "macos", target_os = "ios"))]
pub use apple::clear_pac_cache;

/// 非苹果平台没有系统 PAC 缓存，保持同一套调用接口。
#[cfg(not(any(target_os = "macos", target_os = "ios")))]
pub fn clear_pac_cache() {}

#[cfg(test)]
mod tests {
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };
    use std::time::Duration;

    use super::pac::{PacCoordinator, PacLimits, PacSpec, ProxyEntry};
    use super::*;

    fn test_proxy(port: u16) -> UpstreamProxyConfig {
        UpstreamProxyConfig {
            protocol: "http".to_owned(),
            host: "127.0.0.1".to_owned(),
            port,
            username: None,
            password: None,
            cipher: None,
        }
    }

    #[test]
    fn host_config_takes_precedence_over_local_lookup() {
        let proxy = test_proxy(7890);
        assert_eq!(
            choose(Some(&proxy), "linux.do", 443),
            ProxyChoice::Proxy(proxy.clone())
        );
        // 无效配置不生效，退回本平台求值
        let invalid = UpstreamProxyConfig { port: 0, ..proxy };
        assert!(matches!(
            choose(Some(&invalid), "linux.do", 443),
            ProxyChoice::Direct | ProxyChoice::Proxy(_)
        ));
    }

    #[tokio::test]
    async fn choose_async_keeps_explicit_proxy_fast_path() {
        let proxy = test_proxy(7890);
        assert_eq!(
            choose_async(Some(&proxy), "linux.do", 443).await,
            ProxyChoice::Proxy(proxy)
        );
    }

    #[test]
    fn rejects_incomplete_endpoints() {
        assert!(proxy_config("http", "", 7890).is_none());
        assert!(proxy_config("http", "127.0.0.1", 0).is_none());
        assert!(proxy_config("socks5", "127.0.0.1", 7891).is_some());
    }

    #[tokio::test]
    async fn pac_single_flight_shares_result_and_cancelling_one_waiter_does_not_abort_others() {
        let coord = Arc::new(PacCoordinator::new(PacLimits {
            timeout: Duration::from_secs(2),
            ..Default::default()
        }));
        let calls = Arc::new(AtomicUsize::new(0));
        let entered = Arc::new(std::sync::Barrier::new(2));
        let release = Arc::new(std::sync::Barrier::new(2));
        let spec = PacSpec::Url("http://pac.local/proxy.pac".to_owned());
        let target = format_target_url("linux.do", 443);

        let mut handles = Vec::new();
        for idx in 0..4 {
            let coord = coord.clone();
            let calls = calls.clone();
            let entered = entered.clone();
            let release = release.clone();
            let spec = spec.clone();
            let target = target.clone();
            handles.push(tokio::spawn(async move {
                coord
                    .evaluate_with(spec, target, move |_, _, _, _permit| {
                        calls.fetch_add(1, Ordering::SeqCst);
                        entered.wait();
                        release.wait();
                        Some(ProxyChoice::Proxy(test_proxy(7890)))
                    })
                    .await
                    .map(|choice| (idx, choice))
            }));
        }

        // 等 leader 进入阻塞求值，再额外等其他 follower 均挂到同一个 inflight。
        tokio::task::spawn_blocking({
            let entered = entered.clone();
            move || entered.wait()
        })
        .await
        .unwrap();
        tokio::time::sleep(Duration::from_millis(20)).await;
        assert_eq!(coord.inflight_len(), 1);
        assert_eq!(calls.load(Ordering::SeqCst), 1);

        // 取消第一个等待者，不能撤销正在执行的 PAC 与其他等待者。
        handles.remove(0).abort();
        tokio::task::spawn_blocking(move || release.wait())
            .await
            .unwrap();

        for handle in handles {
            let (_, choice) = handle.await.unwrap().expect("其余等待者应共享成功结果");
            assert_eq!(choice, ProxyChoice::Proxy(test_proxy(7890)));
        }
        assert_eq!(calls.load(Ordering::SeqCst), 1);
        assert_eq!(coord.cache_len(), 1);
        assert_eq!(coord.available_exec_permits(), 1);

        // 后续同键请求直接命中缓存，不再执行 PAC。
        let cached = coord
            .evaluate_with(spec, target, |_, _, _, _| {
                panic!("缓存命中不应重新执行 PAC")
            })
            .await;
        assert_eq!(cached, Some(ProxyChoice::Proxy(test_proxy(7890))));
    }

    #[tokio::test]
    async fn pac_cache_isolates_ports_and_pac_sources() {
        let coord = PacCoordinator::new(PacLimits::default());
        let calls = Arc::new(AtomicUsize::new(0));
        let spec_a = PacSpec::Script("function FindProxyForURL(){return 'PROXY 127.0.0.1:7001';}".into());
        let spec_b = PacSpec::Script("function FindProxyForURL(){return 'PROXY 127.0.0.1:7002';}".into());

        let r1 = coord
            .evaluate_with(spec_a.clone(), format_target_url("linux.do", 443), {
                let calls = calls.clone();
                move |_, _, _, _| {
                    calls.fetch_add(1, Ordering::SeqCst);
                    Some(ProxyChoice::Proxy(test_proxy(7001)))
                }
            })
            .await;
        let r2 = coord
            .evaluate_with(spec_a.clone(), format_target_url("linux.do", 8443), {
                let calls = calls.clone();
                move |_, _, _, _| {
                    calls.fetch_add(1, Ordering::SeqCst);
                    Some(ProxyChoice::Proxy(test_proxy(8443)))
                }
            })
            .await;
        let r3 = coord
            .evaluate_with(spec_b, format_target_url("linux.do", 443), {
                let calls = calls.clone();
                move |_, _, _, _| {
                    calls.fetch_add(1, Ordering::SeqCst);
                    Some(ProxyChoice::Proxy(test_proxy(7002)))
                }
            })
            .await;

        assert_eq!(r1, Some(ProxyChoice::Proxy(test_proxy(7001))));
        assert_eq!(r2, Some(ProxyChoice::Proxy(test_proxy(8443))));
        assert_eq!(r3, Some(ProxyChoice::Proxy(test_proxy(7002))));
        assert_eq!(calls.load(Ordering::SeqCst), 3);
        assert_eq!(coord.cache_len(), 3);
    }

    #[tokio::test]
    async fn pac_clear_cache_blocks_stale_flight_from_backfilling_cache() {
        let coord = Arc::new(PacCoordinator::new(PacLimits {
            timeout: Duration::from_secs(2),
            ..Default::default()
        }));
        let entered = Arc::new(std::sync::Barrier::new(2));
        let release = Arc::new(std::sync::Barrier::new(2));
        let spec = PacSpec::Url("http://pac.local/a.pac".into());
        let target = format_target_url("linux.do", 443);

        let old_task = tokio::spawn({
            let coord = coord.clone();
            let entered = entered.clone();
            let release = release.clone();
            let spec = spec.clone();
            let target = target.clone();
            async move {
                coord
                    .evaluate_with(spec, target, move |_, _, _, _permit| {
                        entered.wait();
                        release.wait();
                        Some(ProxyChoice::Proxy(test_proxy(7001)))
                    })
                    .await
            }
        });

        tokio::task::spawn_blocking({
            let entered = entered.clone();
            move || entered.wait()
        })
        .await
        .unwrap();

        // 在旧 flight 完成前清缓存并推进代数。
        coord.clear();

        // 放行旧 flight：它虽可返回结果给旧调用者，但绝不能写回新代次缓存。
        tokio::task::spawn_blocking(move || release.wait())
            .await
            .unwrap();
        assert_eq!(
            old_task.await.unwrap(),
            Some(ProxyChoice::Proxy(test_proxy(7001)))
        );
        assert_eq!(coord.cache_len(), 0, "旧代次迟到结果不能回填新缓存");

        // 新请求必须按新代次重新求值并缓存新结果。
        let fresh = coord
            .evaluate_with(spec, target, |_, _, _, _| {
                Some(ProxyChoice::Proxy(test_proxy(7002)))
            })
            .await;
        assert_eq!(fresh, Some(ProxyChoice::Proxy(test_proxy(7002))));
        assert_eq!(coord.cache_len(), 1);
    }

    #[tokio::test]
    async fn pac_failure_or_timeout_never_caches_direct_and_continues_proxy_list() {
        let coord = PacCoordinator::new(PacLimits {
            timeout: Duration::from_millis(80),
            ..Default::default()
        });
        let spec = PacSpec::Url("http://pac.local/fail.pac".into());
        let fallback = test_proxy(7899);
        let target = format_target_url("linux.do", 443);

        // 1. PAC 失败：绝不缓存为 Direct，外层继续检查下一项代理并命中 fallback。
        let calls = Arc::new(AtomicUsize::new(0));
        let chosen = coord
            .evaluate_proxy_list(
                vec![
                    ProxyEntry::Pac(spec.clone()),
                    ProxyEntry::Proxy(fallback.clone()),
                ],
                &target,
                || {
                    let calls = calls.clone();
                    move |_, _, _, _| {
                        calls.fetch_add(1, Ordering::SeqCst);
                        None
                    }
                },
            )
            .await;
        assert_eq!(chosen, ProxyChoice::Proxy(fallback.clone()));
        assert_eq!(coord.cache_len(), 0, "失败不得写入缓存");
        assert_eq!(calls.load(Ordering::SeqCst), 1);

        // 2. 下一次同键请求恢复成功，不能被上次失败误缓存为 Direct。
        let recovered = coord
            .evaluate_proxy_list(
                vec![
                    ProxyEntry::Pac(spec.clone()),
                    ProxyEntry::Proxy(fallback.clone()),
                ],
                &target,
                || move |_, _, _, _| Some(ProxyChoice::Proxy(test_proxy(7890))),
            )
            .await;
        assert_eq!(recovered, ProxyChoice::Proxy(test_proxy(7890)));

        // 3. 超时场景：调用者超时仅结束自身等待，许可仍由工作闭包持有至清理完成；超时也不缓存为 Direct。
        coord.clear();
        let coord = Arc::new(coord);
        let release_worker = Arc::new(std::sync::Barrier::new(2));
        let worker_entered = Arc::new(std::sync::Barrier::new(2));
        let timed_out_task = tokio::spawn({
            let coord = coord.clone();
            let fallback = fallback.clone();
            let entered = worker_entered.clone();
            let release = release_worker.clone();
            let target = target.clone();
            async move {
                coord
                    .evaluate_proxy_list(
                        vec![ProxyEntry::Pac(spec), ProxyEntry::Proxy(fallback)],
                        &target,
                        || {
                            let entered = entered.clone();
                            let release = release.clone();
                            move |_, _, _, _permit| {
                                entered.wait();
                                release.wait();
                                Some(ProxyChoice::Proxy(test_proxy(9999)))
                            }
                        },
                    )
                    .await
            }
        });
        tokio::task::spawn_blocking(move || worker_entered.wait())
            .await
            .unwrap();
        let timed_out_choice = timed_out_task.await.unwrap();
        assert_eq!(timed_out_choice, ProxyChoice::Proxy(fallback));
        assert_eq!(coord.cache_len(), 0);
        // 工作闭包尚未释放，串行许可仍被其持有。
        assert_eq!(coord.available_exec_permits(), 0);
        tokio::task::spawn_blocking(move || release_worker.wait())
            .await
            .unwrap();
        tokio::time::timeout(Duration::from_secs(1), async {
            while coord.available_exec_permits() != 1 {
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .expect("工作闭包清理完成后必须释放串行许可");
    }

    #[tokio::test]
    async fn pac_enforces_cache_inflight_queue_bounds_and_counts_queue_wait_in_timeout() {
        // 1. 结果表硬上限
        let cache_coord = PacCoordinator::new(PacLimits {
            max_entries: 3,
            ..Default::default()
        });
        let spec = PacSpec::Url("http://pac.local/bound.pac".into());
        for i in 0..8 {
            let res = cache_coord
                .evaluate_with(
                    spec.clone(),
                    format_target_url(&format!("h{i}.example"), 443),
                    move |_, _, _, _| Some(ProxyChoice::Proxy(test_proxy(7000 + i as u16))),
                )
                .await;
            assert!(res.is_some());
        }
        assert!(cache_coord.cache_len() <= 3);

        // 2. 等待队列上限 + 排队计入超时预算 + 满载不擅自改 Direct 而继续检查下一项
        let queue_coord = Arc::new(PacCoordinator::new(PacLimits {
            timeout: Duration::from_millis(120),
            max_inflight: 2,
            max_pending_evals: 2,
            ..Default::default()
        }));
        let entered = Arc::new(std::sync::Barrier::new(2));
        let release = Arc::new(std::sync::Barrier::new(2));

        let first = tokio::spawn({
            let coord = queue_coord.clone();
            let spec = spec.clone();
            let entered = entered.clone();
            let release = release.clone();
            async move {
                coord
                    .evaluate_with(
                        spec,
                        format_target_url("first.example", 443),
                        move |_, _, _, _permit| {
                            entered.wait();
                            release.wait();
                            Some(ProxyChoice::Proxy(test_proxy(7101)))
                        },
                    )
                    .await
            }
        });
        tokio::task::spawn_blocking({
            let entered = entered.clone();
            move || entered.wait()
        })
        .await
        .unwrap();

        // 第二个不同键排队等信号量 1，且其排队时间计入 120ms 总超时预算。
        let second = tokio::spawn({
            let coord = queue_coord.clone();
            let spec = spec.clone();
            async move {
                coord
                    .evaluate_with(
                        spec,
                        format_target_url("second.example", 443),
                        move |_, _, _, _| Some(ProxyChoice::Proxy(test_proxy(7102))),
                    )
                    .await
            }
        });
        tokio::time::timeout(Duration::from_secs(1), async {
            while queue_coord.pending_evals() < 2 {
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .unwrap();

        // 第三个不同键命中队列硬上限（max_pending_evals=2），满载不擅自改 Direct，继续走列表下一项。
        let fallback = test_proxy(7999);
        let third = queue_coord
            .evaluate_proxy_list(
                vec![
                    ProxyEntry::Pac(spec.clone()),
                    ProxyEntry::Proxy(fallback.clone()),
                ],
                &format_target_url("third.example", 443),
                || |_, _, _, _| panic!("满载拒绝不应启动新的 PAC 执行"),
            )
            .await;
        assert_eq!(third, ProxyChoice::Proxy(fallback));

        // 第二个排队任务因为排队超过 120ms 预算应当超时返回 None，不会无限等待。
        assert_eq!(second.await.unwrap(), None);

        // 放行第一个任务并等待回收。
        tokio::task::spawn_blocking(move || release.wait())
            .await
            .unwrap();
        let _ = first.await.unwrap();
        tokio::time::timeout(Duration::from_secs(1), async {
            while queue_coord.pending_evals() != 0 || queue_coord.available_exec_permits() != 1 {
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .unwrap();
    }

    #[test]
    fn raw_arc_context_guard_and_source_lifecycle_preserve_ownership_and_drop_order() {
        use parking_lot::Mutex;
        use super::pac::{PacSourceGuard, PacSourceOps, RawArcContextGuard};

        struct TraceCtx {
            events: Arc<Mutex<Vec<&'static str>>>,
        }
        impl Drop for TraceCtx {
            fn drop(&mut self) {
                self.events.lock().push("drop_ctx");
            }
        }

        struct FakeSource {
            events: Arc<Mutex<Vec<&'static str>>>,
            raw_ctx: *mut std::ffi::c_void,
        }
        impl Drop for FakeSource {
            fn drop(&mut self) {
                self.events.lock().push("release_source");
                unsafe { RawArcContextGuard::<TraceCtx>::release_raw(self.raw_ctx) };
            }
        }

        struct FakeOps;
        impl PacSourceOps for FakeOps {
            type Source = FakeSource;
            type RunLoop = Arc<Mutex<Vec<&'static str>>>;
            type Mode = ();

            fn invalidate(source: &Self::Source) {
                source.events.lock().push("invalidate");
            }

            fn remove_source(run_loop: &Self::RunLoop, _source: &Self::Source, _mode: &Self::Mode) {
                run_loop.lock().push("remove_source");
            }
        }

        // 1. 已挂载正常路径：按 invalidate -> remove_source -> release_source -> 回收 into_raw -> drop_ctx 严格析构。
        let events = Arc::new(Mutex::new(Vec::new()));
        {
            let ctx = Arc::new(TraceCtx {
                events: events.clone(),
            });
            let raw_guard = RawArcContextGuard::new(&ctx);
            assert_eq!(Arc::strong_count(&ctx), 2);
            let retained_ptr =
                unsafe { RawArcContextGuard::<TraceCtx>::retain_raw(raw_guard.as_mut_c_void()) };
            assert_eq!(Arc::strong_count(&ctx), 3);

            let mut source_guard = PacSourceGuard::<FakeOps>::new(FakeSource {
                events: events.clone(),
                raw_ctx: retained_ptr,
            });
            source_guard.mark_attached(events.clone(), ());
            drop(source_guard);
            // source 释放时已配对调用 release_raw，仅剩 raw_guard 与局部 ctx
            assert_eq!(Arc::strong_count(&ctx), 2);
            drop(raw_guard);
            assert_eq!(Arc::strong_count(&ctx), 1);
            drop(ctx);
        }
        assert_eq!(
            *events.lock(),
            vec!["invalidate", "remove_source", "release_source", "drop_ctx"]
        );

        // 2. 拿到非空 source 后尚未挂载即提前退出：不调 remove_source，但仍 invalidate 并释放 source 与 context。
        let early_events = Arc::new(Mutex::new(Vec::new()));
        {
            let ctx = Arc::new(TraceCtx {
                events: early_events.clone(),
            });
            let raw_guard = RawArcContextGuard::new(&ctx);
            let retained_ptr =
                unsafe { RawArcContextGuard::<TraceCtx>::retain_raw(raw_guard.as_mut_c_void()) };
            let _source_guard = PacSourceGuard::<FakeOps>::new(FakeSource {
                events: early_events.clone(),
                raw_ctx: retained_ptr,
            });
        }
        assert_eq!(
            *early_events.lock(),
            vec!["invalidate", "release_source", "drop_ctx"]
        );
    }

    #[tokio::test]
    async fn pac_late_worker_after_deadline_never_populates_cache_for_direct_or_proxy() {
        for late_choice in [ProxyChoice::Direct, ProxyChoice::Proxy(test_proxy(7890))] {
            let coord = Arc::new(PacCoordinator::new(PacLimits {
                timeout: Duration::from_millis(60),
                ..Default::default()
            }));
            let spec = PacSpec::Url("http://pac.local/late.pac".into());
            let target = format_target_url("late.example", 443);
            let entered = Arc::new(std::sync::Barrier::new(2));
            let release = Arc::new(std::sync::Barrier::new(2));

            let first_task = tokio::spawn({
                let coord = coord.clone();
                let spec = spec.clone();
                let target = target.clone();
                let entered = entered.clone();
                let release = release.clone();
                let late_choice = late_choice.clone();
                async move {
                    coord
                        .evaluate_with(spec, target, move |_, _, _deadline, _permit| {
                            entered.wait();
                            release.wait();
                            // 故意在超过 deadline 后仍返回成功结果，测试协调器绝不回填缓存。
                            Some(late_choice)
                        })
                        .await
                }
            });

            tokio::task::spawn_blocking(move || entered.wait())
                .await
                .unwrap();

            // 等待调用者超时返回 None（确保已超过绝对 deadline）。
            assert_eq!(first_task.await.unwrap(), None);
            tokio::time::sleep(Duration::from_millis(20)).await;

            // 放行超时 worker，让它返回迟到的 Direct/Proxy。
            tokio::task::spawn_blocking(move || release.wait())
                .await
                .unwrap();
            tokio::time::timeout(Duration::from_secs(1), async {
                while coord.pending_evals() != 0 || coord.available_exec_permits() != 1 {
                    tokio::time::sleep(Duration::from_millis(5)).await;
                }
            })
            .await
            .unwrap();

            assert_eq!(coord.cache_len(), 0, "超时迟到的结果绝不能写入 5 分钟成功缓存");

            // 再次查询同一 key 不得命中缓存，必须重新执行 PAC 求值。
            let second_calls = Arc::new(AtomicUsize::new(0));
            let fresh = coord
                .evaluate_with(spec, target, {
                    let second_calls = second_calls.clone();
                    move |_, _, _, _| {
                        second_calls.fetch_add(1, Ordering::SeqCst);
                        Some(ProxyChoice::Proxy(test_proxy(7895)))
                    }
                })
                .await;
            assert_eq!(second_calls.load(Ordering::SeqCst), 1);
            assert_eq!(fresh, Some(ProxyChoice::Proxy(test_proxy(7895))));
        }
    }

    #[tokio::test]
    async fn pac_empty_or_unparseable_callback_list_falls_through_to_next_system_proxy() {
        use super::pac::{PacResolvedItem, resolve_pac_callback_items};

        // 1. 仅显式 Direct 返回 Some(Direct)；空数组与全不可解析数组返回 None。
        assert_eq!(resolve_pac_callback_items(Vec::new()), None);
        assert_eq!(
            resolve_pac_callback_items(vec![
                PacResolvedItem::Unparseable,
                PacResolvedItem::Unparseable,
            ]),
            None
        );
        assert_eq!(
            resolve_pac_callback_items(vec![PacResolvedItem::Unparseable, PacResolvedItem::Direct]),
            Some(ProxyChoice::Direct)
        );
        assert_eq!(
            resolve_pac_callback_items(vec![
                PacResolvedItem::Unparseable,
                PacResolvedItem::Proxy(test_proxy(7891)),
            ]),
            Some(ProxyChoice::Proxy(test_proxy(7891)))
        );

        // 2. 外层系统代理列表：PAC 返回空/不可解析项时继续尝试下一项显式代理，不缓存 Direct。
        let coord = PacCoordinator::new(PacLimits::default());
        let fallback = test_proxy(7990);
        let spec_empty = PacSpec::Url("http://pac.local/empty.pac".into());
        let target = format_target_url("fallback.example", 443);

        let chosen_empty = coord
            .evaluate_proxy_list(
                vec![
                    ProxyEntry::Pac(spec_empty),
                    ProxyEntry::Proxy(fallback.clone()),
                ],
                &target,
                || |_, _, _, _| resolve_pac_callback_items(Vec::new()),
            )
            .await;
        assert_eq!(chosen_empty, ProxyChoice::Proxy(fallback.clone()));
        assert_eq!(coord.cache_len(), 0);

        let spec_bad = PacSpec::Url("http://pac.local/unparseable.pac".into());
        let chosen_bad = coord
            .evaluate_proxy_list(
                vec![
                    ProxyEntry::Pac(spec_bad),
                    ProxyEntry::Proxy(fallback.clone()),
                ],
                &target,
                || |_, _, _, _| resolve_pac_callback_items(vec![PacResolvedItem::Unparseable]),
            )
            .await;
        assert_eq!(chosen_bad, ProxyChoice::Proxy(fallback));
        assert_eq!(coord.cache_len(), 0);

        // 3. PAC 显式返回 Direct 时，立即返回 Direct 并阻断后续代理。
        let spec_direct = PacSpec::Url("http://pac.local/direct.pac".into());
        let chosen_direct = coord
            .evaluate_proxy_list(
                vec![
                    ProxyEntry::Pac(spec_direct),
                    ProxyEntry::Proxy(test_proxy(7991)),
                ],
                &target,
                || |_, _, _, _| resolve_pac_callback_items(vec![PacResolvedItem::Direct]),
            )
            .await;
        assert_eq!(chosen_direct, ProxyChoice::Direct);
        assert_eq!(coord.cache_len(), 1);
    }
}
