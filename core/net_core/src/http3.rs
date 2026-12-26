//! Alt-Svc 驱动的有界 H3 建连：已知服务参与冷连接竞速，首次发现仍在后台升级。
//! 只采纳同 origin 主机的替代端口，跨主机 Alt-Svc 保守忽略。
use super::*;
#[path = "http3_cache.rs"]
mod cache;
use rama::http::headers::{AltSvc, HeaderMapExt};
use rama::quic::{
    Endpoint, TransportConfig,
    tls::{
        BoringEchConfigList, BoringEchObservation, BoringTlsProvider, QuicClientConfigProvider,
        TlsOptions,
    },
};
use rama::tls::client::NegotiatedTlsParameters;
use rama_http_backend::client::Http3Transport;
use rama_http_core::h3::{connection::Config, transport::BoxedConnection};

const MAX_ORIGINS: usize = 64;
const PROBE_TIMEOUT: Duration = Duration::from_secs(3);
const BACKOFF: Duration = Duration::from_secs(300);
#[derive(Clone)]
struct Alternative {
    id: u64,
    port: u16,
    expires: Instant,
    persist: bool,
    retry_after: Instant,
    probing: bool,
}

/// 单把短锁保护的全部 H3 生命周期状态：generation、取消令牌、普通 endpoint 槽与 profile endpoint 列表。
/// 所有代际推进与对象摘除在同一临界区内原子完成，彻底杜绝并发 reset 代际倒退或误关新代际 endpoint。
struct H3LifecycleState {
    generation: u64,
    cancel: tokio_util::sync::CancellationToken,
    v4: Option<Endpoint>,
    v6: Option<Endpoint>,
    profile_endpoints: Vec<std::sync::Weak<Endpoint>>,
}

impl Default for H3LifecycleState {
    fn default() -> Self {
        Self {
            generation: 0,
            cancel: tokio_util::sync::CancellationToken::new(),
            v4: None,
            v6: None,
            profile_endpoints: Vec::new(),
        }
    }
}

pub(super) struct DetachedH3Endpoints {
    endpoints: Vec<Endpoint>,
    profile_endpoints: Vec<Arc<Endpoint>>,
}

impl DetachedH3Endpoints {
    pub(super) fn is_empty(&self) -> bool {
        self.endpoints.is_empty() && self.profile_endpoints.is_empty()
    }

    pub(super) fn close_all(self) {
        for endpoint in self.profile_endpoints {
            endpoint.close(0u32, b"network reset");
        }
        for endpoint in self.endpoints {
            endpoint.close(0u32, b"network reset");
        }
    }
}

#[cfg(test)]
type BindHook = Arc<dyn Fn() -> Pin<Box<dyn Future<Output = ()> + Send>> + Send + Sync>;

pub(super) struct Http3Upgrade {
    /// 只管理响应返回后的后台升级，冷连接竞速仍随原请求结束。
    pub(super) background: crate::tasks::TaskGroup,
    alternatives: parking_lot::Mutex<HashMap<String, Alternative>>,
    lifecycle: parking_lot::Mutex<H3LifecycleState>,
    probes: Arc<Semaphore>,
    sessions: parking_lot::Mutex<Option<rama::extensions::Extensions>>,
    /// 供无锁只读查询的代际镜像；唯一写入点为持 `lifecycle` 锁的 `detach_for_reset`。
    generation: AtomicU64,
    pub(super) established: AtomicU64,
    next_alternative: AtomicU64,
    cache: Option<(Arc<cache::Store>, String)>,
    #[cfg(test)]
    test_tls: parking_lot::Mutex<Option<TlsClientConfig>>,
    #[cfg(test)]
    test_bind_hook: parking_lot::Mutex<Option<BindHook>>,
}
impl Default for Http3Upgrade {
    fn default() -> Self {
        Self {
            background: Default::default(),
            alternatives: Default::default(),
            lifecycle: parking_lot::Mutex::new(H3LifecycleState::default()),
            probes: Arc::new(Semaphore::new(2)),
            sessions: parking_lot::Mutex::new(BoringTlsProvider.session_defaults()),
            generation: AtomicU64::new(0),
            established: AtomicU64::new(0),
            next_alternative: AtomicU64::new(1),
            cache: None,
            #[cfg(test)]
            test_tls: Default::default(),
            #[cfg(test)]
            test_bind_hook: Default::default(),
        }
    }
}
impl Drop for Http3Upgrade {
    fn drop(&mut self) {
        let state = self.lifecycle.get_mut();
        state.cancel.cancel();
        for endpoint in state
            .profile_endpoints
            .drain(..)
            .filter_map(|weak| weak.upgrade())
        {
            endpoint.close(0u32, b"client dropped");
        }
        for endpoint in [state.v4.take(), state.v6.take()].into_iter().flatten() {
            endpoint.close(0u32, b"client dropped");
        }
    }
}
impl Http3Upgrade {
    pub(super) fn with_cache(path: std::path::PathBuf, namespace: &str) -> Self {
        let store = cache::Store::open(path);
        let scope = cache::scope(namespace);
        let mut state = Self::default();
        for (key, saved) in store.entries(&scope) {
            state.alternatives.get_mut().insert(
                key,
                Alternative {
                    id: state.next_alternative.fetch_add(1, Ordering::Relaxed),
                    port: saved.port,
                    expires: Instant::now()
                        + Duration::from_secs(saved.expires.saturating_sub(cache::now())),
                    persist: true,
                    retry_after: Instant::now(),
                    probing: false,
                },
            );
        }
        state.cache = Some((store, scope));
        state
    }

    /// 在同一把短锁临界区内原子推进代际、交换取消令牌、清空票据并摘下全部旧 QUIC endpoint；
    /// 取消触发与旧 endpoint 关闭均在锁外执行，不阻塞控制线程，也绝不误关新代际对象。
    pub(super) fn detach_for_reset(&self) -> DetachedH3Endpoints {
        let (old_cancel, endpoints, profile_endpoints) = {
            let mut state = self.lifecycle.lock();
            state.generation = state.generation.wrapping_add(1);
            self.generation.store(state.generation, Ordering::Release);
            let old_cancel = std::mem::replace(
                &mut state.cancel,
                tokio_util::sync::CancellationToken::new(),
            );
            *self.sessions.lock() = BoringTlsProvider.session_defaults();
            let now = Instant::now();
            self.alternatives.lock().retain(|_, alt| {
                alt.probing = false;
                alt.retry_after = now;
                alt.persist && alt.expires > now
            });
            let endpoints = [state.v4.take(), state.v6.take()]
                .into_iter()
                .flatten()
                .collect();
            let profile_endpoints = state
                .profile_endpoints
                .drain(..)
                .filter_map(|weak| weak.upgrade())
                .collect();
            (old_cancel, endpoints, profile_endpoints)
        };
        old_cancel.cancel();
        DetachedH3Endpoints {
            endpoints,
            profile_endpoints,
        }
    }

    pub(super) async fn reset(&self) {
        self.detach_for_reset().close_all();
    }
    pub(super) fn generation(&self) -> u64 {
        self.generation.load(Ordering::Acquire)
    }
    pub(super) fn failed(&self, key: &str, generation: u64) {
        let mut alternatives = self.alternatives.lock();
        if generation == self.generation()
            && let Some(alt) = alternatives.get_mut(origin(key))
        {
            alt.retry_after = Instant::now() + BACKOFF;
        }
    }
    #[cfg(test)]
    pub(super) fn observe(&self, key: &str, host: &str, headers: &HeaderMap) {
        self.observe_at(key, host, headers, self.generation());
    }
    pub(super) fn observe_at(
        &self,
        key: &str,
        host: &str,
        headers: &HeaderMap,
        generation: u64,
    ) -> bool {
        let Some(value) = headers.typed_get::<AltSvc>() else {
            return false;
        };
        let key = origin(key);
        let mut alternatives = self.alternatives.lock();
        if generation != self.generation() {
            return false;
        }
        let now = Instant::now();
        alternatives.retain(|_, alt| alt.expires > now || alt.probing);
        if value.is_clear() {
            alternatives.remove(key);
            self.persist(key, None);
            return false;
        }
        let candidate = value.alternatives().and_then(|mut values| {
            values.find(|alt| {
                alt.protocol() == &ApplicationProtocol::HTTP_3
                    && alt
                        .host()
                        .is_none_or(|name| name.to_string().eq_ignore_ascii_case(host))
            })
        });
        let Some(alt) = candidate else {
            // 新公告替换旧公告，即使新列表已不包含我们支持的同源 H3。
            alternatives.remove(key);
            self.persist(key, None);
            return false;
        };
        let age = headers
            .get("age")
            .and_then(|v| v.to_str().ok())
            .and_then(|v| v.parse::<u64>().ok())
            .unwrap_or(0);
        let ttl = alt
            .max_age()
            .saturating_sub(Duration::from_secs(age))
            .min(Duration::from_secs(86400));
        if ttl.is_zero() {
            alternatives.remove(key);
            self.persist(key, None);
            return false;
        }
        if let Some(old) = alternatives.get_mut(key) {
            // 同一端点重复公告不能绕过退避；端口变更令旧探针失效。
            if old.port != alt.port() {
                old.id = self.next_alternative.fetch_add(1, Ordering::Relaxed);
                old.retry_after = now;
                old.probing = false;
            }
            old.port = alt.port();
            old.expires = now + ttl;
            old.persist = alt.persist();
        } else if alternatives.len() < MAX_ORIGINS {
            alternatives.insert(
                key.to_owned(),
                Alternative {
                    id: self.next_alternative.fetch_add(1, Ordering::Relaxed),
                    port: alt.port(),
                    expires: now + ttl,
                    persist: alt.persist(),
                    retry_after: now,
                    probing: false,
                },
            );
        }
        self.persist(
            key,
            alt.persist().then(|| cache::Entry {
                port: alt.port(),
                expires: cache::now() + ttl.as_secs(),
            }),
        );
        true
    }

    fn persist(&self, key: &str, value: Option<cache::Entry>) {
        if let Some((store, scope)) = &self.cache {
            store.update(scope, key, value);
        }
    }

    fn reserve(self: &Arc<Self>, key: &str) -> Option<Probe> {
        let permit = self.probes.clone().try_acquire_owned().ok()?;
        // 与 reset 使用相同的锁顺序（lifecycle -> alternatives），防止新探针取得旧取消令牌。
        let state = self.lifecycle.lock();
        let token = state.cancel.clone();
        let generation = state.generation;
        let mut alternatives = self.alternatives.lock();
        let key = origin(key);
        let alt = alternatives.get_mut(key)?;
        let now = Instant::now();
        if alt.probing || alt.expires <= now || alt.retry_after > now {
            return None;
        }
        alt.probing = true;
        // TCP 胜出或调用取消也结束本次探测，短期不再为每张图片重复开 UDP。
        // 这是探测冷却，不把竞速落败误报成 QUIC 故障。
        alt.retry_after = now + BACKOFF;
        Some(Probe {
            state: self.clone(),
            key: key.to_owned(),
            alternative: alt.clone(),
            generation,
            token,
            _permit: permit,
        })
    }

    pub(super) async fn connect_or_tcp<F>(
        self: &Arc<Self>,
        target: &Target<'_>,
        egress: &EgressConnector,
        pool: &PoolState,
        exec: Executor,
        tcp: F,
    ) -> Result<Sender, BoxError>
    where
        F: Future<Output = Result<Sender, BoxError>>,
    {
        if blocks_uncalibrated_h3(target) || egress.has_fixed_proxy() || egress.is_edge_probe() {
            return tcp.await;
        }
        // 竞速的第二条连接也要占全局容量；已饱和时直接使用原 TCP 路径。
        let Ok(_capacity) = pool.capacity.clone().try_acquire_owned() else {
            return tcp.await;
        };
        let Some(probe) = self.reserve(target.key) else {
            return tcp.await;
        };
        let fallback_tls = target.h3_template.is_none().then(|| {
            target
                .template
                .map(|t| (t.hello.clone(), t.tls_permute_extensions == Some(true)))
        }).flatten();
        let h3 = async {
            let result = tokio::select! {
                _ = probe.token.cancelled() => Err(NetError::Cancelled.into()),
                // QUIC 配置和建连状态只在实际启动 H3 探测时分配。
                value = tokio::time::timeout(PROBE_TIMEOUT,
                    Box::pin(self.connect_profile(egress, target.host, target.port, probe.alternative.port, exec, target.h3_template.as_deref(), fallback_tls.as_ref()))) =>
                    value.map_err(|_| BoxError::from("H3 connect timeout")).and_then(|r| r),
            };
            if result.is_ok() {
                probe.succeeded();
            }
            result
        };
        // TCP 不等待 QUIC 探测截止；仅连接竞速，不在两条连接上发送业务请求。
        race_protocols(tcp, h3).await
    }
    pub(super) fn observe_and_upgrade(
        self: &Arc<Self>,
        target: &Target<'_>,
        headers: &HeaderMap,
        egress: Arc<EgressConnector>,
        pool: Arc<PoolState>,
        exec: Executor,
        generation: u64,
    ) {
        // TLS/TCP 与 H2 模板不包含 QUIC 传输参数、H3 SETTINGS 或 QPACK。
        // 除非用户显式开启无模板强制 HTTP/3，否则浏览器模板请求不能升级为默认 QUIC 指纹。
        // 固定代理同样不支持直接 UDP；两者都不启动后台探测。
        if blocks_uncalibrated_h3(target) || egress.has_fixed_proxy() || egress.is_edge_probe() {
            return;
        }
        if self.background.is_closed()
            || !self.observe_at(target.key, target.host, headers, generation)
        {
            return;
        }
        let Ok(capacity) = pool.capacity.clone().try_acquire_owned() else {
            return;
        };
        let Some(probe) = self.reserve(target.key) else {
            return;
        };
        let state = self.clone();
        let key = target.key.to_owned();
        let host = target.host.to_owned();
        let origin_port = target.port;
        let epoch = pool.epoch_for(&key);
        let expected_identity = target.pool_identity();
        let h3_profile = target.h3_template.clone();
        let fallback_tls = h3_profile.is_none().then(|| {
            target
                .template
                .map(|t| (t.hello.clone(), t.tls_permute_extensions == Some(true)))
        }).flatten();
        // 后台升级和冷建连共用两个探测名额；超时、切网和 RAII 负责清理。
        let _ = self.background.spawn_on(&tokio::runtime::Handle::current(), async move {
            let started = Instant::now();
            let result = tokio::select! {
                _ = probe.token.cancelled() => return,
                result = tokio::time::timeout(PROBE_TIMEOUT, state.connect_profile(&egress, &host, origin_port, probe.alternative.port, exec, h3_profile.as_deref(), fallback_tls.as_ref())) =>
                    result.map_err(|_| BoxError::from("H3 probe timeout")).and_then(|r| r),
            };
            let mut alternatives = state.alternatives.lock();
            if state.background.is_closed()
                || probe.generation != state.generation.load(Ordering::Acquire)
            {
                return;
            }
            let Some(alt) = alternatives
                .get_mut(&probe.key)
                .filter(|a| a.id == probe.alternative.id)
            else {
                return;
            };
            alt.probing = false;
            match result {
                Ok(mut conn)
                    if alt.expires > Instant::now() && alt.port == probe.alternative.port =>
                {
                    Arc::get_mut(&mut conn)
                        .expect("new H3 connection")
                        ._capacity = Some(capacity);
                    alt.retry_after = Instant::now();
                    if pool.admit_h3_upgrade(&key, conn, epoch, &expected_identity) {
                        state.established.fetch_add(1, Ordering::Relaxed);
                        info!(
                            "HTTP/3 upgrade for {host}:{origin_port} ready in {}ms",
                            started.elapsed().as_millis()
                        );
                    }
                }
                Ok(_) => (),
                Err(error) => {
                    alt.retry_after = Instant::now() + BACKOFF;
                    info!(
                        "HTTP/3 upgrade for {host}:{origin_port} unavailable; keep TCP, retry after {}s: {error}",
                        BACKOFF.as_secs()
                    );
                }
            }
        });
    }
    async fn endpoint(&self, v6: bool, exec: Executor) -> Result<Endpoint, BoxError> {
        let expected_generation = {
            let state = self.lifecycle.lock();
            let slot = if v6 { &state.v6 } else { &state.v4 };
            if let Some(endpoint) = slot.as_ref().filter(|e| !e.is_closed()) {
                return Ok(endpoint.clone());
            }
            state.generation
        };
        #[cfg(test)]
        let bind_hook = self.test_bind_hook.lock().clone();
        #[cfg(test)]
        if let Some(hook) = bind_hook {
            hook().await;
        }
        let bind: std::net::SocketAddr = if v6 { "[::]:0" } else { "0.0.0.0:0" }.parse()?;
        let endpoint = Endpoint::bind_client(exec, bind).await?;
        let outcome = {
            let mut state = self.lifecycle.lock();
            if state.generation != expected_generation {
                Err(endpoint)
            } else {
                let slot = if v6 { &mut state.v6 } else { &mut state.v4 };
                if let Some(existing) = slot.as_ref().filter(|e| !e.is_closed()) {
                    Ok((existing.clone(), Some(endpoint)))
                } else {
                    *slot = Some(endpoint.clone());
                    Ok((endpoint, None))
                }
            }
        };
        match outcome {
            Ok((active, duplicate)) => {
                if let Some(duplicate) = duplicate {
                    duplicate.close(0u32, b"duplicate endpoint");
                }
                Ok(active)
            }
            Err(stale) => {
                stale.close(0u32, b"stale network reset");
                Err(NetError::Cancelled.into())
            }
        }
    }

    fn register_profile_endpoint(&self, endpoint: &Arc<Endpoint>, expected_generation: u64) -> bool {
        let mut state = self.lifecycle.lock();
        if state.generation != expected_generation {
            return false;
        }
        state.profile_endpoints.retain(|weak| weak.strong_count() > 0);
        state.profile_endpoints.push(Arc::downgrade(endpoint));
        true
    }
    async fn connect_profile(
        &self,
        egress: &EgressConnector,
        host: &str,
        origin_port: u16,
        alt_port: u16,
        exec: Executor,
        profile: Option<&crate::h3_template::Profile>,
        fallback_tls: Option<&(rama::tls::client::ClientHello, bool)>,
    ) -> Result<Sender, BoxError> {
        // Resolve using origin policy first. A proxy route never becomes direct QUIC.
        let generation = egress.ipv6_route().generation();
        let (targets, ech) = egress.resolve_egress(host, origin_port).await?;
        if targets
            .iter()
            .any(|target| matches!(target, crate::egress::EgressTarget::Proxy(_)))
        {
            return Err(BoxError::from("configured proxy uses TCP"));
        }
        let selected = match targets.first() {
            Some(crate::egress::EgressTarget::Edge(edge)) => Some(*edge),
            _ => None,
        };
        let addresses = |targets: Vec<crate::egress::EgressTarget>| {
            let addresses = targets
                .iter()
                .filter_map(|target| target.direct_ip())
                .map(|ip| std::net::SocketAddr::new(ip, alt_port))
                .collect::<Vec<_>>();
            select_addresses(&addresses)
        };
        let connect = |address: std::net::SocketAddr| {
            let ech = ech.clone();
            let exec = exec.clone();
            async move {
                let mut tls = if let Some(profile) = profile {
                    use rama::tls::boring::client::BoringClientConfigExt as _;
                    let mut tls = TlsClientConfig::new_from_client_hello(&profile.sample.hello);
                    tls.set_permute_extensions(profile.permute_tls);
                    tls
                } else if let Some((hello, permute)) = fallback_tls {
                    use rama::tls::boring::{
                        client::BoringClientConfigExt as _,
                        core::ssl::UnknownValues,
                    };
                    // 无 H3 模板但用户强制启用 HTTP/3 时，复用已采样的 TLS ClientHello
                    // 与扩展乱序策略（ALPN 随后覆写为 h3），避免退化为裸默认 TLS 握手。
                    let mut tls = TlsClientConfig::new_from_client_hello(hello)
                        .with_unknown_values(UnknownValues::Drop);
                    tls.set_permute_extensions(*permute);
                    tls
                } else {
                    TlsClientConfig::default()
                };
                tls.set_platform_verifier();
                #[cfg(test)]
                if let Some(test_tls) = self.test_tls.lock().clone() {
                    tls = test_tls;
                }
                tls.set_server_name(host.parse::<Host>()?);
                tls.set_alpn([ApplicationProtocol::HTTP_3].into_iter().collect());
                if let Some(ech) = &ech {
                    tls.insert(BoringEchConfigList(ech.clone()));
                }
                // 同一 origin 的端口、模板和 ECH 政策分别隔离票据；网络重置另换缓存域。
                let fingerprint = profile
                    .map(|p| crate::mirror::profile_hash(&p.sample.hello))
                    .or_else(|| fallback_tls.map(|(hello, _)| crate::mirror::profile_hash(hello)))
                    .unwrap_or_default();
                let ech_digest = ech
                    .as_ref()
                    .map(|bytes| rama::tls::boring::core::sha::sha256(bytes));
                tls.set_session_profile_scope(rama::tls::client::TlsSessionProfileScope(
                    format!("{origin_port}:{alt_port}:{fingerprint}:{ech_digest:?}").into(),
                ));
                let result = self.connect_tls_profile(
                    host,
                    origin_port,
                    address,
                    tls,
                    ech.is_some(),
                    exec,
                    profile,
                )
                .await;
                if let Err(error) = &result {
                    egress.ipv6_route().record_error(address.ip(), error.as_ref(), generation);
                }
                result
            }
        };
        if let Some(edge) = selected {
            let address = std::net::SocketAddr::new(edge.addr.ip(), alt_port);
            let preferred = async {
                let result = connect(address).await;
                egress.record_edge(edge, result.is_ok());
                result
            };
            let fallback = async {
                let targets = egress
                    .edge_fallback_targets(host, origin_port, address.ip())
                    .await?;
                race_addresses(addresses(targets), egress, connect).await
            };
            tokio::pin!(preferred);
            // QUIC 的整轮预算较短，优选先起跑，错开后让 DNS 候选一起竞速。
            return tokio::select! {
                biased;
                result = &mut preferred => match result {
                    Ok(connection) => Ok(connection),
                    Err(error) => fallback.await.or(Err(error)),
                },
                _ = tokio::time::sleep(crate::address_race::STAGGER) => race_protocols(preferred, fallback).await,
            };
        }
        race_addresses(addresses(targets), egress, connect).await
    }
    #[cfg(test)]
    async fn connect_tls(
        &self,
        host: &str,
        origin_port: u16,
        address: std::net::SocketAddr,
        tls: TlsClientConfig,
        ech_applied: bool,
        exec: Executor,
    ) -> Result<Sender, BoxError> {
        self.connect_tls_profile(host, origin_port, address, tls, ech_applied, exec, None)
            .await
    }
    async fn connect_tls_profile(
        &self,
        host: &str,
        origin_port: u16,
        address: std::net::SocketAddr,
        tls: TlsClientConfig,
        ech_applied: bool,
        exec: Executor,
        profile: Option<&crate::h3_template::Profile>,
    ) -> Result<Sender, BoxError> {
        crate::ipv6_probe::check_quic_route(address)?;
        let mut transport = TransportConfig::default();
        transport.set_max_concurrent_bidi_streams(64u32);
        transport.set_max_concurrent_uni_streams(8u32);
        transport.set_stream_receive_window(2u32 * 1024 * 1024);
        transport.set_receive_window(8u32 * 1024 * 1024);
        transport.set_send_window(2 * 1024 * 1024);
        transport.set_max_idle_timeout(Duration::from_secs(60).try_into()?);
        transport.unset_datagram_receive_buffer_size();
        // Fresh peer-bound config: generic Rama TLS cache does not include our ECH extension.
        let ech_observation = Arc::new(std::sync::atomic::AtomicU8::new(0));
        tls.insert(BoringEchObservation(ech_observation.clone()));
        if let Some(defaults) = self.sessions.lock().as_ref() {
            tls.as_extensions().extend(defaults);
        }
        let mut config = BoringTlsProvider
            .client_config(&tls, TlsOptions::default().with_early_data(false))?
            .with_transport_config(Arc::new(transport));
        let expected_generation = self.generation();
        let endpoint = if let Some(profile) = profile {
            let quic = profile.connection_quic()?;
            config.apply_quic_profile(&quic)?;
            config.set_transport_config(Arc::new(
                TransportConfig::from_quic_profile(&quic)?.with_initial_packet_number_lengths(
                    profile.sample.flight.packet_number_lengths.clone(),
                )?.with_initial_cross_packet_chaos(profile.sample.cross_packet_initial())
                    .with_initial_crypto_chunk_size(profile.sample.ordered_initial_chunk_size())?,
            ));
            let mut endpoint_config =
                rama::quic::EndpointConfig::new(rama_crypto::hmac::HmacSha2::try_rand_256()?);
            endpoint_config.apply_quic_profile(&quic)?;
            let bind: std::net::SocketAddr = if address.is_ipv6() {
                "[::]:0"
            } else {
                "0.0.0.0:0"
            }
            .parse()?;
            rama::quic::EndpointBuilder::new(exec.clone())
                .with_config(endpoint_config)
                .bind_client_address(bind)
                .await?
        } else {
            self.endpoint(address.is_ipv6(), exec.clone()).await?
        };
        let endpoint = Arc::new(endpoint);
        if profile.is_some() && !self.register_profile_endpoint(&endpoint, expected_generation) {
            endpoint.close(0u32, b"stale network reset");
            return Err(NetError::Cancelled.into());
        }
        let connection = endpoint.connect_with(config, address, host)?.await?;
        let ech_status = ech_observation.load(Ordering::Acquire);
        if ech_status == 0 {
            return Err("H3 TLS completion observation is missing".into());
        }
        let ech_accepted = ech_status == 2;
        if ech_applied && !ech_accepted {
            return Err("H3 ECH acceptance was not confirmed by TLS backend".into());
        }
        rama::tls::client::TlsConnectionReuse::new(BoringTlsProvider, tls.as_extensions())
            .publish(connection.extensions());
        connection
            .extensions()
            .insert(rama::tls::client::TlsServerAuthentication(Some(
                host.parse::<Host>()?,
            )));
        let negotiated = connection
            .extensions()
            .get_ref::<NegotiatedTlsParameters>()
            .cloned();
        let resumed = negotiated.and_then(|n| n.resumed).unwrap_or(false);
        // ECH acceptance above is observed directly from the completed native handshake.
        let input = ConnectRequest::new(HostWithPort::new(host.parse::<Host>()?, origin_port));
        let established = http_connect(
            Http3Transport {
                connection: BoxedConnection::new(connection),
                config: Arc::new(if let Some(profile) = profile {
                    profile.connection_config()?
                } else {
                    Config {
                        max_requests: 64,
                        max_pending_uni_streams: 8,
                        datagrams: None,
                        ..Config::default()
                    }
                }),
            },
            input,
            exec,
        )
        .await?;
        Ok(Arc::new(Conn {
            _h3_endpoint: Some(endpoint),
            tls_backend: "QUIC",
            id: NEXT_CONNECTION_ID.fetch_add(1, Ordering::Relaxed),
            retired: std::sync::atomic::AtomicBool::new(false),
            consecutive_head_timeouts: std::sync::atomic::AtomicU32::new(0),
            service: established.conn,
            version: Version::HTTP_3,
            resumed,
            ech_applied,
            ech_accepted,
            peer: crate::error::PeerEndpoint::direct(address),
            _capacity: None,
        }))
    }
}

fn blocks_uncalibrated_h3(target: &Target<'_>) -> bool {
    (target.uses_browser_fingerprint || target.template.is_some())
        && target.h3_template.is_none()
        && !target.allow_uncalibrated_http3
}

/// 服务能力按 origin 保存；连接池仍按模板版本隔离。
fn origin(key: &str) -> &str {
    key.split_once('#').map_or(key, |(origin, _)| origin)
}

struct Probe {
    state: Arc<Http3Upgrade>,
    key: String,
    alternative: Alternative,
    generation: u64,
    token: tokio_util::sync::CancellationToken,
    _permit: OwnedSemaphorePermit,
}
impl Probe {
    fn succeeded(&self) {
        let mut alternatives = self.state.alternatives.lock();
        if self.generation == self.state.generation.load(Ordering::Acquire)
            && let Some(alt) = alternatives
                .get_mut(&self.key)
                .filter(|a| a.id == self.alternative.id)
        {
            alt.retry_after = Instant::now();
        }
    }
}
impl Drop for Probe {
    fn drop(&mut self) {
        let mut alternatives = self.state.alternatives.lock();
        if self.generation == self.state.generation.load(Ordering::Acquire)
            && let Some(alt) = alternatives
                .get_mut(&self.key)
                .filter(|a| a.id == self.alternative.id)
        {
            alt.probing = false;
        }
    }
}

/// 首个成功连接胜出，首个失败不会取消仍可能成功的另一条路径。
async fn race_protocols<T>(
    tcp: impl Future<Output = Result<T, BoxError>>,
    h3: impl Future<Output = Result<T, BoxError>>,
) -> Result<T, BoxError> {
    tokio::pin!(tcp, h3);
    tokio::select! {
        result = &mut tcp => match result { Ok(conn) => Ok(conn), Err(tcp_error) => h3.await.or(Err(tcp_error)) },
        result = &mut h3 => match result { Ok(conn) => Ok(conn), Err(_) => tcp.await },
    }
}

/// 保留出口按网络状态、协议偏好与粘性排序后的候选，只去掉重复地址。
fn select_addresses(addresses: &[std::net::SocketAddr]) -> Vec<std::net::SocketAddr> {
    let mut seen = std::collections::HashSet::new();
    addresses
        .iter()
        .copied()
        .filter(|addr| seen.insert(*addr))
        .collect()
}

async fn race_addresses<T, F, Fut>(
    addresses: Vec<std::net::SocketAddr>,
    egress: &EgressConnector,
    connect: F,
) -> Result<T, BoxError>
where
    F: FnMut(std::net::SocketAddr) -> Fut,
    Fut: std::future::Future<Output = Result<T, BoxError>>,
{
    let has_alternative = addresses
        .iter()
        .any(|addr| !crate::ipv6_probe::requires_ipv6_route(addr.ip()));
    crate::address_race::race(
        &mut addresses.into(),
        |addr| egress.permits_address(addr.ip(), has_alternative),
        connect,
    )
    .await
    .ok_or("no H3 address")?
    .1
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn real_cold_h3_bypasses_tls_blackhole_without_duplicate_requests() {
        use rama::http::body::util::BodyExt;
        use rama::tls::server::{GeneratedServerAuthConfig, ServerAuthData, TlsServerConfig};
        use tokio::io::AsyncReadExt;
        let identity = ServerAuthData::new_generated(GeneratedServerAuthConfig::default()).unwrap();
        let anchor = identity.cert_chain.last().unwrap().clone();
        let server_tls = TlsServerConfig::new()
            .with_server_auth(identity)
            .with_alpn([ApplicationProtocol::HTTP_3].into_iter().collect());
        let config = rama::quic::tls::QuicServerConfigProvider::server_config(
            &BoringTlsProvider,
            &server_tls,
            TlsOptions::default(),
        )
        .unwrap();
        let endpoint = Endpoint::bind_server(
            Executor::new(),
            config,
            "127.0.0.1:0".parse::<std::net::SocketAddr>().unwrap(),
        )
        .await
        .unwrap();
        let tcp = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let origin_port = tcp.local_addr().unwrap().port();
        let tcp_closed = tokio::spawn(async move {
            let (mut socket, _) = tcp.accept().await.unwrap();
            let mut data = Vec::new();
            tokio::time::timeout(Duration::from_secs(2), socket.read_to_end(&mut data))
                .await
                .unwrap()
                .unwrap();
            assert!(!data.is_empty(), "收到 TLS ClientHello 后应关闭落败连接");
        });
        let server = tokio::spawn({
            let endpoint = endpoint.clone();
            async move {
                let connection = endpoint.accept().await.unwrap().await.unwrap();
                let (mut requests, driver) =
                    rama_http_core::h3::server::handshake(connection, Config::default()).unwrap();
                let _driver = tokio_util::task::AbortOnDropHandle::new(tokio::spawn(driver.run()));
                for _ in 0..2 {
                    let (request, respond) =
                        requests.accept().await.unwrap().resolve().await.unwrap();
                    assert_eq!(request.version(), Version::HTTP_3);
                    assert_eq!(
                        request
                            .into_body()
                            .collect()
                            .await
                            .unwrap()
                            .to_bytes()
                            .as_ref(),
                        b"one write"
                    );
                    respond
                        .send_response(Response::new(Body::from("ok")))
                        .await
                        .unwrap();
                }
                // 保持连接直到测试结束，确保两次写请求使用同一条已建立的连接。
                std::future::pending::<()>().await;
            }
        });
        let client = HttpEgressClient::new(
            Arc::new(EgressConnector::new(
                None,
                None,
                None,
                Some("127.0.0.1"),
                Duration::from_secs(3),
            )),
            None,
        );
        *client.h3.test_tls.lock() = Some(
            TlsClientConfig::new()
                .try_with_server_trust_anchors([anchor])
                .unwrap(),
        );
        let key = format!("https://localhost:{origin_port}#0");
        let mut headers = HeaderMap::new();
        headers.insert(
            "alt-svc",
            format!("h3=\":{}\"; ma=600", endpoint.local_addr().unwrap().port())
                .parse()
                .unwrap(),
        );
        client.h3.observe(&key, "localhost", &headers);
        let send = || async {
            let request = Request::builder()
                .method("POST")
                .uri(format!("https://localhost:{origin_port}/write"))
                .body(Body::from("one write"))
                .unwrap();
            let response = client
                .send(
                    request,
                    Some(Duration::from_secs(2)),
                    Some(Duration::from_secs(2)),
                )
                .await
                .unwrap();
            let info = response
                .extensions()
                .get_ref::<ExchangeInfo>()
                .unwrap()
                .clone();
            assert_eq!(
                response
                    .into_body()
                    .collect()
                    .await
                    .unwrap()
                    .to_bytes()
                    .as_ref(),
                b"ok"
            );
            info
        };
        let (first, second) = tokio::join!(send(), send());
        assert_eq!(first.version, Version::HTTP_3);
        assert_eq!(first.connection_id, second.connection_id);
        assert_eq!(client.established_connections(), 1);
        assert_eq!(client.h3.probes.available_permits(), 2);
        assert_eq!(
            client.pool.capacity.available_permits(),
            MAX_CONNECTIONS - 1
        );
        tcp_closed.await.unwrap();
        client.reset_connections().await;
        endpoint.close(0u32, b"test complete");
        server.abort();
    }

    #[tokio::test]
    async fn real_tls_succeeds_without_waiting_for_udp_blackhole() {
        use rama::http::body::util::BodyExt;
        use rama::tls::boring::core::{
            pkey::PKey,
            ssl::{SslAcceptor, SslMethod},
            tokio::accept,
            x509::X509,
        };
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        let (chain, key) = rama_crypto::cert::generate_server_auth(
            rama_crypto::cert::GeneratedServerAuthConfig::generated_ca_for(
                rama::net::address::Domain::from_static("localhost"),
            ),
        )
        .unwrap();
        let mut acceptor = SslAcceptor::mozilla_intermediate_v5(SslMethod::tls()).unwrap();
        acceptor
            .set_certificate(&X509::from_der(chain[0].as_ref()).unwrap())
            .unwrap();
        acceptor
            .set_private_key(&PKey::private_key_from_der(key.secret_der()).unwrap())
            .unwrap();
        let acceptor = acceptor.build();
        let tcp = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let origin_port = tcp.local_addr().unwrap().port();
        let udp = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let udp_port = udp.local_addr().unwrap().port();
        let server = tokio::spawn(async move {
            let (socket, _) = tcp.accept().await.unwrap();
            let mut stream = accept(&acceptor, socket).await.unwrap();
            let mut bytes = Vec::new();
            loop {
                let byte = stream.read_u8().await.unwrap();
                bytes.push(byte);
                if bytes.ends_with(b"\r\n\r\n") {
                    break;
                }
            }
            stream
                .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok")
                .await
                .unwrap();
            stream.shutdown().await.unwrap();
        });
        let client = HttpEgressClient::new(
            Arc::new(EgressConnector::new(
                None,
                None,
                None,
                Some("127.0.0.1"),
                Duration::from_secs(3),
            )),
            None,
        );
        *client.test_tls.lock() = Some(
            TlsClientConfig::new()
                .try_with_server_trust_anchors([chain.last().unwrap().clone()])
                .unwrap(),
        );
        let key = format!("https://localhost:{origin_port}#0");
        let mut headers = HeaderMap::new();
        headers.insert(
            "alt-svc",
            format!("h3=\":{udp_port}\"; ma=600").parse().unwrap(),
        );
        client.h3.observe(&key, "localhost", &headers);
        let request = Request::builder()
            .uri(format!("https://localhost:{origin_port}/image"))
            .body(Body::empty())
            .unwrap();
        let response = tokio::time::timeout(
            Duration::from_secs(1),
            client.send(
                request,
                Some(Duration::from_secs(3)),
                Some(Duration::from_secs(1)),
            ),
        )
        .await
        .unwrap()
        .unwrap();
        assert_eq!(response.version(), Version::HTTP_11);
        assert_eq!(
            response
                .into_body()
                .collect()
                .await
                .unwrap()
                .to_bytes()
                .as_ref(),
            b"ok"
        );
        assert_eq!(client.h3.probes.available_permits(), 2);
        assert!(
            client.h3.reserve(&key).is_none(),
            "TCP 胜出后不要为下一张图片立即重复探测"
        );
        server.await.unwrap();
        client.reset_connections().await;
    }

    #[tokio::test]
    async fn persistent_capabilities_survive_reload_without_network_failure_state() {
        let directory = std::env::temp_dir().join(format!(
            "fluxdo-alt-svc-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let path = directory.join("services.json");
        let state = Arc::new(Http3Upgrade::with_cache(path.clone(), "direct"));
        let mut headers = HeaderMap::new();
        headers.insert(
            "alt-svc",
            "h3=\":8443\"; ma=600; persist=1".parse().unwrap(),
        );
        state.observe("https://example.com:443#1", "example.com", &headers);
        state.failed("https://example.com:443#1", state.generation());
        state.cache.as_ref().unwrap().0.flush().unwrap();
        let reloaded_path = directory.join("reloaded.json");
        std::fs::copy(&path, &reloaded_path).unwrap();
        let reloaded = Arc::new(Http3Upgrade::with_cache(reloaded_path, "direct"));
        let probe = reloaded.reserve("https://example.com:443#99").unwrap();
        assert_eq!(probe.alternative.port, 8443);
        assert!(probe.alternative.expires < Instant::now() + Duration::from_secs(601));
        assert!(
            Http3Upgrade::with_cache(path.clone(), "other proxy")
                .alternatives
                .lock()
                .is_empty()
        );
        headers.insert("alt-svc", "clear".parse().unwrap());
        state.observe("https://example.com:443#1", "example.com", &headers);
        assert!(
            Http3Upgrade::with_cache(path.clone(), "direct")
                .alternatives
                .lock()
                .is_empty()
        );
        headers.insert("alt-svc", "h3=\":443\"; ma=600".parse().unwrap());
        state.observe("https://example.com:443#1", "example.com", &headers);
        assert!(
            Http3Upgrade::with_cache(path, "direct")
                .alternatives
                .lock()
                .is_empty()
        );
        state.reset().await;
        assert!(state.alternatives.lock().is_empty());
        std::fs::remove_dir_all(directory).unwrap();
    }

    #[tokio::test]
    async fn cold_race_uses_h3_when_tcp_stalls_and_cancels_loser() {
        use std::sync::atomic::AtomicBool;
        struct Dropped(Arc<AtomicBool>);
        impl Drop for Dropped {
            fn drop(&mut self) {
                self.0.store(true, Ordering::Relaxed);
            }
        }
        let dropped = Arc::new(AtomicBool::new(false));
        let guard = Dropped(dropped.clone());
        let tcp = async move {
            let _guard = guard;
            std::future::pending::<Result<u8, BoxError>>().await
        };
        let h3 = async {
            tokio::task::yield_now().await;
            Ok(3)
        };
        assert_eq!(
            tokio::time::timeout(Duration::from_secs(1), race_protocols(tcp, h3))
                .await
                .unwrap()
                .unwrap(),
            3
        );
        assert!(dropped.load(Ordering::Relaxed));
        assert_eq!(
            race_protocols(async { Err("tcp failed".into()) }, async { Ok(3) })
                .await
                .unwrap(),
            3
        );
        assert_eq!(
            race_protocols(async { Ok(2) }, async { Err("udp failed".into()) })
                .await
                .unwrap(),
            2
        );
    }

    #[tokio::test]
    async fn cancelled_cold_race_releases_probe_and_capacity() {
        let blackhole = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let state = Arc::new(Http3Upgrade::default());
        let pool = PoolState::default();
        let mut headers = HeaderMap::new();
        headers.insert(
            "alt-svc",
            format!("h3=\":{}\"; ma=600", blackhole.local_addr().unwrap().port())
                .parse()
                .unwrap(),
        );
        let target = Target {
            key: "https://127.0.0.1:443#1",
            host: "127.0.0.1",
            port: 443,
            template: None,
            uses_browser_fingerprint: false,
            allow_uncalibrated_http3: false,
            h3_template: None,
            h3_revision: None,
            h3_ua: None,
            secure: true,
        };
        state.observe(target.key, target.host, &headers);
        let egress = EgressConnector::new(None, None, None, None, Duration::from_secs(2));
        // 用真实 UDP 收包确认 QUIC 已启动，再取消整个调用。
        let mut future = Box::pin(state.connect_or_tcp(
            &target,
            &egress,
            &pool,
            Executor::new(),
            std::future::pending(),
        ));
        let mut bytes = [0; 1500];
        tokio::select! {
            _ = &mut future => panic!("both paths should be pending"),
            packet = tokio::time::timeout(Duration::from_secs(1), blackhole.recv_from(&mut bytes)) => { assert!(packet.unwrap().unwrap().0 > 0); }
        }
        assert_eq!(state.probes.available_permits(), 1);
        drop(future);
        assert_eq!(state.probes.available_permits(), 2);
        assert_eq!(pool.capacity.available_permits(), MAX_CONNECTIONS);
        assert!(!state.alternatives.lock()[origin(target.key)].probing);
        assert!(state.reserve(target.key).is_none());
        let endpoint = state.lifecycle.lock().v4.clone().unwrap();
        tokio::time::timeout(Duration::from_secs(4), async {
            while endpoint.open_connections() != 0 {
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .expect("取消的 QUIC 握手应离开端点连接表");
        state.reset().await;
    }

    #[tokio::test]
    async fn advertisement_replacement_reset_and_probe_drop_are_generation_safe() {
        let state = Arc::new(Http3Upgrade::default());
        let mut headers = HeaderMap::new();
        headers.insert("alt-svc", "h3=\":443\"; ma=600; persist=1".parse().unwrap());
        state.observe("https://example.com:443#1", "example.com", &headers);
        let old = state.reserve("https://example.com:443#2").unwrap();
        let old_generation = state.generation();
        state.reset().await;
        assert!(old.token.is_cancelled());
        state.failed("https://example.com:443#2", old_generation);
        let mut clear = HeaderMap::new();
        clear.insert("alt-svc", "clear".parse().unwrap());
        assert!(!state.observe_at(
            "https://example.com:443#2",
            "example.com",
            &clear,
            old_generation
        ));
        let new = state.reserve("https://example.com:443#3").unwrap();
        drop(old);
        assert!(state.alternatives.lock()["https://example.com:443"].probing);
        drop(new);
        assert!(!state.alternatives.lock()["https://example.com:443"].probing);
        headers.insert("alt-svc", "h2=\":443\"".parse().unwrap());
        state.observe("https://example.com:443#3", "example.com", &headers);
        assert!(state.alternatives.lock().is_empty());
        assert_eq!(state.probes.available_permits(), 2);
    }
    #[tokio::test]
    async fn fixed_proxy_skips_quic_before_dns_or_probe_allocation() {
        let state = Arc::new(Http3Upgrade::default());
        let pool = Arc::new(PoolState::default());
        let proxy: crate::UpstreamProxyConfig = serde_json::from_value(serde_json::json!({
            "host": "127.0.0.1", "port": 7890, "protocol": "http"
        }))
        .unwrap();
        let egress = Arc::new(EgressConnector::new(
            None,
            None,
            Some(proxy),
            None,
            Duration::from_secs(1),
        ));
        let target = Target {
            key: "proxy",
            template: None,
            uses_browser_fingerprint: false,
            allow_uncalibrated_http3: false,
            h3_template: None,
            h3_revision: None,
            h3_ua: None,
            host: "not-resolved.invalid",
            port: 443,
            secure: true,
        };
        let mut headers = HeaderMap::new();
        headers.insert("alt-svc", "h3=\":443\"; ma=600".parse().unwrap());
        let permits = state.probes.available_permits();
        state.observe_and_upgrade(
            &target,
            &headers,
            egress.clone(),
            pool.clone(),
            Executor::new(),
            state.generation(),
        );
        assert!(state.alternatives.lock().is_empty());
        assert_eq!(state.probes.available_permits(), permits);
        assert!(pool.hosts.lock().is_empty());
        state.observe(target.key, target.host, &headers);
        let result = state
            .connect_or_tcp(&target, &egress, &pool, Executor::new(), async {
                Err::<Sender, BoxError>("TCP sentinel".into())
            })
            .await;
        assert_eq!(result.err().unwrap().to_string(), "TCP sentinel");
        assert_eq!(state.probes.available_permits(), permits);
        assert!(state.lifecycle.lock().v4.is_none());
        assert!(!state.alternatives.lock()[target.key].probing);
    }

    #[tokio::test]
    async fn h3_race_keeps_loopback_without_public_ipv6() {
        let egress = EgressConnector::new(None, None, None, None, Duration::from_secs(2));
        egress.ipv6_route().set_test_result(false);
        let local = "[::1]:443".parse().unwrap();
        let global = "[2001:db8::1]:443".parse().unwrap();
        let v4 = "127.0.0.1:443".parse().unwrap();
        let result = race_addresses(vec![global, v4, local], &egress, |ip| async move {
            assert_ne!(ip, global);
            if ip == v4 {
                Err("refused".into())
            } else {
                Ok(ip)
            }
        })
        .await
        .unwrap();
        assert_eq!(result, local);
    }

    #[tokio::test]
    async fn bounded_h3_race_bypasses_stalled_first_address() {
        let egress = EgressConnector::new(None, None, None, None, Duration::from_secs(2));
        let first = "[::1]:443".parse().unwrap();
        let second = "127.0.0.1:443".parse().unwrap();
        assert_eq!(
            select_addresses(&[first, first, second]),
            vec![first, second]
        );
        let value = tokio::time::timeout(
            Duration::from_secs(1),
            race_addresses(vec![first, second], &egress, |address| async move {
                if address == first {
                    std::future::pending::<()>().await;
                }
                Ok(address)
            }),
        )
        .await
        .unwrap()
        .unwrap();
        assert_eq!(value, second);
        let error = race_addresses(vec![first, second], &egress, |_| async {
            Err::<(), BoxError>("unreachable".into())
        })
        .await;
        assert!(error.is_err());
    }

    #[tokio::test]
    async fn dropping_client_releases_background_probe_capacity_with_h3_state_still_alive() {
        let egress = Arc::new(EgressConnector::new(
            None,
            None,
            None,
            None,
            Duration::from_secs(1),
        ));
        let client = HttpEgressClient::new(egress.clone(), None);
        let state = client.h3.clone();
        let pool = client.pool.clone();
        let target = Target {
            key: "key",
            template: None,
            uses_browser_fingerprint: false,
            allow_uncalibrated_http3: false,
            h3_template: None,
            h3_revision: None,
            h3_ua: None,
            host: "127.0.0.1",
            port: 443,
            secure: true,
        };
        let mut headers = HeaderMap::new();
        headers.insert("alt-svc", "h3=\":443\"; ma=600".parse().unwrap());
        let upgrade = || {
            state.observe_and_upgrade(
                &target,
                &headers,
                egress.clone(),
                pool.clone(),
                Executor::new(),
                state.generation(),
            );
        };
        upgrade();
        assert_eq!(state.background.len(), 1);
        assert_eq!(pool.capacity.available_permits(), MAX_CONNECTIONS - 1);
        drop(client);
        state.background.wait("test").await;
        assert_eq!(state.background.len(), 0);
        assert!(!state.alternatives.lock()["key"].probing);
        assert_eq!(pool.capacity.available_permits(), MAX_CONNECTIONS);
        assert_eq!(state.probes.available_permits(), 2);
        upgrade();
        assert_eq!(state.background.len(), 0);
    }

    #[tokio::test]
    async fn blocked_udp_backs_off_and_reset_cancels_probe() {
        // Bound but never read: packets are silently dropped, rather than an ICMP refusal.
        let blackhole = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let port = blackhole.local_addr().unwrap().port();
        let state = Arc::new(Http3Upgrade::default());
        let pool = Arc::new(PoolState::default());
        pool.hosts.lock().insert("key".into(), HostPool::default());
        let egress = Arc::new(EgressConnector::new(
            None,
            None,
            None,
            None,
            Duration::from_secs(1),
        ));
        let target = Target {
            key: "key",
            template: None,
            uses_browser_fingerprint: false,
            allow_uncalibrated_http3: false,
            h3_template: None,
            h3_revision: None,
            h3_ua: None,
            host: "127.0.0.1",
            port,
            secure: true,
        };
        let mut headers = HeaderMap::new();
        headers.insert(
            "alt-svc",
            format!("h3=\":{port}\"; ma=600").parse().unwrap(),
        );
        state.observe_and_upgrade(
            &target,
            &headers,
            egress.clone(),
            pool.clone(),
            Executor::new(),
            state.generation(),
        );
        assert!(state.alternatives.lock()["key"].probing);
        tokio::time::timeout(PROBE_TIMEOUT + Duration::from_secs(2), async {
            while state.alternatives.lock()["key"].probing {
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        })
        .await
        .unwrap();
        assert!(state.alternatives.lock()["key"].retry_after > Instant::now());
        assert_eq!(pool.capacity.available_permits(), MAX_CONNECTIONS);
        state.observe_and_upgrade(
            &target,
            &headers,
            egress.clone(),
            pool.clone(),
            Executor::new(),
            state.generation(),
        );
        assert!(!state.alternatives.lock()["key"].probing);
        state
            .alternatives
            .lock()
            .get_mut("key")
            .unwrap()
            .retry_after = Instant::now();
        state.observe_and_upgrade(
            &target,
            &headers,
            egress,
            pool.clone(),
            Executor::new(),
            state.generation(),
        );
        state.reset().await;
        tokio::time::timeout(Duration::from_secs(1), async {
            while pool.capacity.available_permits() != MAX_CONNECTIONS {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
        assert!(state.alternatives.lock().is_empty());
        assert!(pool.hosts.lock()["key"].shared.is_none());
    }

    #[tokio::test]
    async fn real_h3_requests_share_connection_and_reject_untrusted_certificate() {
        use rama::http::body::util::BodyExt;
        use rama::tls::server::{GeneratedServerAuthConfig, ServerAuthData, TlsServerConfig};
        let identity = ServerAuthData::new_generated(GeneratedServerAuthConfig::default()).unwrap();
        let anchor = identity.cert_chain.last().unwrap().clone();
        let server_tls = TlsServerConfig::new()
            .with_server_auth(identity)
            .with_alpn([ApplicationProtocol::HTTP_3].into_iter().collect());
        let config = rama::quic::tls::QuicServerConfigProvider::server_config(
            &BoringTlsProvider,
            &server_tls,
            TlsOptions::default(),
        )
        .unwrap();
        let endpoint = Endpoint::bind_server(
            Executor::new(),
            config,
            "127.0.0.1:0".parse::<std::net::SocketAddr>().unwrap(),
        )
        .await
        .unwrap();
        let address = endpoint.local_addr().unwrap();
        let server = tokio::spawn({
            let endpoint = endpoint.clone();
            async move {
                while let Some(incoming) = endpoint.accept().await {
                    tokio::spawn(async move {
                        let Ok(connection) = incoming.await else {
                            return;
                        };
                        let (mut requests, driver) =
                            rama_http_core::h3::server::handshake(connection, Config::default())
                                .unwrap();
                        let driver = tokio::spawn(driver.run());
                        while let Ok(request) = requests.accept().await {
                            let (request, respond) = request.resolve().await.unwrap();
                            assert_eq!(request.version(), Version::HTTP_3);
                            assert_eq!(
                                request.uri().authority().unwrap().host().to_string(),
                                "localhost"
                            );
                            respond
                                .send_response(Response::new(Body::from(vec![42u8; 256 * 1024])))
                                .await
                                .unwrap();
                        }
                        driver.abort();
                    });
                }
            }
        });
        let state = Http3Upgrade::default();
        let tls = TlsClientConfig::new()
            .with_alpn([ApplicationProtocol::HTTP_3].into_iter().collect())
            .try_with_server_trust_anchors([anchor])
            .unwrap();
        let conn = tokio::time::timeout(
            Duration::from_secs(5),
            state.connect_tls(
                "localhost",
                address.port(),
                address,
                tls,
                false,
                Executor::new(),
            ),
        )
        .await
        .unwrap()
        .unwrap();
        for _ in 0..2 {
            assert!(is_alive(&conn));
            let request = Request::builder()
                .uri(format!("https://localhost:{}/image", address.port()))
                .version(Version::HTTP_3)
                .body(Body::empty())
                .unwrap();
            let response = conn.service.serve(request).await.unwrap();
            assert_eq!(response.version(), Version::HTTP_3);
            assert_eq!(
                response
                    .into_body()
                    .collect()
                    .await
                    .unwrap()
                    .to_bytes()
                    .as_ref(),
                vec![42u8; 256 * 1024]
            );
        }
        let mut untrusted = TlsClientConfig::default();
        untrusted.set_platform_verifier();
        untrusted.set_alpn([ApplicationProtocol::HTTP_3].into_iter().collect());
        let failure = tokio::time::timeout(
            Duration::from_secs(5),
            state.connect_tls(
                "localhost",
                address.port(),
                address,
                untrusted,
                false,
                Executor::new(),
            ),
        )
        .await
        .unwrap();
        assert!(failure.is_err());
        state.reset().await;
        endpoint.close(0u32, b"test complete");
        server.abort();
    }

    #[test]
    fn alt_svc_ttl_origin_clear_and_backoff() {
        let state = Http3Upgrade::default();
        let mut headers = HeaderMap::new();
        headers.insert("alt-svc", HeaderValue::from_static("h3=\":443\"; ma=600"));
        state.observe("key", "example.com", &headers);
        assert_eq!(state.alternatives.lock()["key"].port, 443);
        let retry = Instant::now() + BACKOFF;
        state
            .alternatives
            .lock()
            .get_mut("key")
            .unwrap()
            .retry_after = retry;
        state.observe("key", "example.com", &headers);
        assert_eq!(state.alternatives.lock()["key"].retry_after, retry);
        headers.insert("alt-svc", HeaderValue::from_static("clear"));
        state.observe("key", "example.com", &headers);
        assert!(state.alternatives.lock().is_empty());
        headers.insert("alt-svc", HeaderValue::from_static("h3=\"other.test:443\""));
        state.observe("key", "example.com", &headers);
        assert!(state.alternatives.lock().is_empty());
        headers.insert("alt-svc", HeaderValue::from_static("h3=\":443\"; ma=1"));
        headers.insert("age", HeaderValue::from_static("2"));
        state.observe("key", "example.com", &headers);
        assert!(state.alternatives.lock().is_empty());
    }

    #[tokio::test]
    async fn browser_template_neither_starts_h3_probe_nor_uses_cached_alternative() {
        let template = PreparedTemplate::new(crate::presets::by_id("android-webview133").unwrap());
        // 缓存缺失/清空后的采样窗口也必须保持相同限制。
        for sample in [Some(&template), None] {
            let state = Arc::new(Http3Upgrade::default());
            let target = Target {
                key: "https://localhost:443#1",
                template: sample,
                uses_browser_fingerprint: true,
                allow_uncalibrated_http3: false,
                h3_template: None,
                h3_revision: None,
                h3_ua: None,
                host: "localhost",
                port: 443,
                secure: true,
            };
            let egress = Arc::new(EgressConnector::new(
                None,
                None,
                None,
                None,
                Duration::from_secs(1),
            ));
            let pool = Arc::new(PoolState::default());
            let mut headers = HeaderMap::new();
            headers.insert("alt-svc", "h3=\":443\"; ma=600".parse().unwrap());
            state.observe_and_upgrade(
                &target,
                &headers,
                egress.clone(),
                pool.clone(),
                Executor::new(),
                state.generation(),
            );
            assert!(state.alternatives.lock().is_empty());
            // 模拟升级前已经保存的 Alt-Svc；不能绕过浏览器模板限制。
            state.observe(target.key, target.host, &headers);
            let result = state
                .connect_or_tcp(&target, &egress, &pool, Executor::new(), async {
                    Err::<Sender, BoxError>("tcp-only-marker".into())
                })
                .await;
            assert_eq!(result.err().unwrap().to_string(), "tcp-only-marker");
            assert_eq!(state.probes.available_permits(), 2);
            assert!(
                !state
                    .alternatives
                    .lock()
                    .get(origin(target.key))
                    .unwrap()
                    .probing
            );
        }
    }

    #[tokio::test]
    async fn allow_uncalibrated_http3_unblocks_browser_template_and_keeps_proxy_guard() {
        let blackhole = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let port = blackhole.local_addr().unwrap().port();
        let template = PreparedTemplate::new(crate::presets::by_id("android-webview133").unwrap());
        // 确认从 TCP 浏览器模板构造的 TLS 配置可经 BoringSSL QUIC 构造器通过。
        let mut fallback_tls = {
            use rama::tls::boring::{client::BoringClientConfigExt as _, core::ssl::UnknownValues};
            let mut tls = TlsClientConfig::new_from_client_hello(&template.hello)
                .with_unknown_values(UnknownValues::Drop);
            tls.set_permute_extensions(template.tls_permute_extensions == Some(true));
            tls
        };
        fallback_tls.set_platform_verifier();
        fallback_tls.set_server_name("example.test".parse::<Host>().unwrap());
        fallback_tls.set_alpn([ApplicationProtocol::HTTP_3].into_iter().collect());
        BoringTlsProvider
            .client_config(&fallback_tls, TlsOptions::default().with_early_data(false))
            .expect("TCP 浏览器模板的 TLS ClientHello 应能构造 QUIC TLS 配置");

        let state = Arc::new(Http3Upgrade::default());
        let pool = Arc::new(PoolState::default());
        pool.hosts
            .lock()
            .insert("https://127.0.0.1:443#1".into(), HostPool::default());
        let egress = Arc::new(EgressConnector::new(
            None,
            None,
            None,
            None,
            Duration::from_secs(1),
        ));
        let target = Target {
            key: "https://127.0.0.1:443#1",
            template: Some(&template),
            uses_browser_fingerprint: true,
            allow_uncalibrated_http3: true,
            h3_template: None,
            h3_revision: None,
            h3_ua: None,
            host: "127.0.0.1",
            port: 443,
            secure: true,
        };
        let mut headers = HeaderMap::new();
        headers.insert(
            "alt-svc",
            format!("h3=\":{port}\"; ma=600").parse().unwrap(),
        );
        state.observe_and_upgrade(
            &target,
            &headers,
            egress.clone(),
            pool.clone(),
            Executor::new(),
            state.generation(),
        );
        assert!(
            state
                .alternatives
                .lock()
                .contains_key(origin(target.key))
        );
        let mut bytes = [0; 1500];
        let packet = tokio::time::timeout(Duration::from_secs(1), blackhole.recv_from(&mut bytes))
            .await
            .expect("允许无模板 H3 后应发出真实 QUIC 探测包")
            .unwrap();
        assert!(packet.0 > 0);
        state.reset().await;

        // 即使开启无模板强制 H3，固定代理仍禁止直连 UDP。
        let proxy: crate::UpstreamProxyConfig = serde_json::from_value(serde_json::json!({
            "host": "127.0.0.1", "port": 7890, "protocol": "http"
        }))
        .unwrap();
        let proxied_egress = Arc::new(EgressConnector::new(
            None,
            None,
            Some(proxy),
            None,
            Duration::from_secs(1),
        ));
        let proxied_state = Arc::new(Http3Upgrade::default());
        proxied_state.observe_and_upgrade(
            &target,
            &headers,
            proxied_egress,
            pool,
            Executor::new(),
            proxied_state.generation(),
        );
        assert!(proxied_state.alternatives.lock().is_empty());
    }

    #[tokio::test]
    async fn host_pool_eviction_preserves_inflight_http3_response_and_reconnects_target_host() {
        use rama::futures::StreamExt;
        use rama::http::body::util::BodyExt;
        use rama::tls::server::{GeneratedServerAuthConfig, ServerAuthData, TlsServerConfig};

        let identity = ServerAuthData::new_generated(GeneratedServerAuthConfig::default()).unwrap();
        let anchor = identity.cert_chain.last().unwrap().clone();
        let server_tls = TlsServerConfig::new()
            .with_server_auth(identity)
            .with_alpn([ApplicationProtocol::HTTP_3].into_iter().collect());
        let config = rama::quic::tls::QuicServerConfigProvider::server_config(
            &BoringTlsProvider,
            &server_tls,
            TlsOptions::default(),
        )
        .unwrap();
        let endpoint = Endpoint::bind_server(
            Executor::new(),
            config,
            "127.0.0.1:0".parse::<std::net::SocketAddr>().unwrap(),
        )
        .await
        .unwrap();
        let tcp = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let origin_port = tcp.local_addr().unwrap().port();
        let release_second_chunk = Arc::new(tokio::sync::Notify::new());

        let server = tokio::spawn({
            let endpoint = endpoint.clone();
            let release = release_second_chunk.clone();
            async move {
                // 接受两次 QUIC 连接：第一次用于流式读到一半的在途请求，
                // 第二次用于按站点驱逐后重建连接的新请求。
                for conn_idx in 0..2 {
                    let connection = endpoint.accept().await.unwrap().await.unwrap();
                    let release = release.clone();
                    tokio::spawn(async move {
                        let (mut requests, driver) =
                            rama_http_core::h3::server::handshake(connection, Config::default())
                                .unwrap();
                        let _driver =
                            tokio_util::task::AbortOnDropHandle::new(tokio::spawn(driver.run()));
                        while let Ok(incoming) = requests.accept().await {
                            let (request, respond) = incoming.resolve().await.unwrap();
                            assert_eq!(request.version(), Version::HTTP_3);
                            if conn_idx == 0 {
                                let (tx, rx) = tokio::sync::mpsc::channel::<
                                    std::result::Result<bytes::Bytes, std::io::Error>,
                                >(2);
                                let body = Body::from_stream(
                                    tokio_stream::wrappers::ReceiverStream::new(rx),
                                );
                                let release = release.clone();
                                tokio::spawn(async move {
                                    tx.send(Ok(bytes::Bytes::from_static(b"part1-")))
                                        .await
                                        .unwrap();
                                    release.notified().await;
                                    let _ = tx
                                        .send(Ok(bytes::Bytes::from_static(b"part2")))
                                        .await;
                                });
                                respond.send_response(Response::new(body)).await.unwrap();
                            } else {
                                respond
                                    .send_response(Response::new(Body::from("fresh")))
                                    .await
                                    .unwrap();
                            }
                        }
                    });
                }
            }
        });

        let client = HttpEgressClient::new(
            Arc::new(EgressConnector::new(
                None,
                None,
                None,
                Some("127.0.0.1"),
                Duration::from_secs(3),
            )),
            None,
        );
        *client.h3.test_tls.lock() = Some(
            TlsClientConfig::new()
                .try_with_server_trust_anchors([anchor])
                .unwrap(),
        );
        let key = format!("https://localhost:{origin_port}#0");
        let mut headers = HeaderMap::new();
        headers.insert(
            "alt-svc",
            format!("h3=\":{}\"; ma=600", endpoint.local_addr().unwrap().port())
                .parse()
                .unwrap(),
        );
        client.h3.observe(&key, "localhost", &headers);

        // 第 1 个请求建立 HTTP/3 连接并读出首块响应体，此时响应仍在途。
        let first_response = client
            .send(
                Request::builder()
                    .uri(format!("https://localhost:{origin_port}/stream"))
                    .body(Body::empty())
                    .unwrap(),
                Some(Duration::from_secs(3)),
                Some(Duration::from_secs(3)),
            )
            .await
            .unwrap();
        let first_info = first_response
            .extensions()
            .get_ref::<ExchangeInfo>()
            .unwrap()
            .clone();
        assert_eq!(first_info.version, Version::HTTP_3);
        let mut first_body = first_response.into_body().into_data_stream();
        let first_chunk = tokio::time::timeout(Duration::from_secs(2), first_body.next())
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        assert_eq!(first_chunk.as_ref(), b"part1-");

        // 驱逐无关域名不影响 localhost 连接池，也不影响在途 HTTP/3 响应。
        assert_eq!(client.reset_connections_for_host("other.example"), (0, 0));
        assert_eq!(client.pooled_http3_connections(), 1);

        // 驱逐主站 localhost 连接池：不关闭 QUIC 端点，不中断正在读取的响应。
        assert_eq!(client.reset_connections_for_host("localhost"), (1, 0));
        assert_eq!(client.pooled_http3_connections(), 0);

        // 放行在途响应的剩余内容，确认仍能完整读完。
        release_second_chunk.notify_one();
        let mut remaining = Vec::new();
        while let Some(chunk) = tokio::time::timeout(Duration::from_secs(2), first_body.next())
            .await
            .unwrap()
        {
            remaining.extend_from_slice(&chunk.unwrap());
        }
        assert_eq!(remaining.as_slice(), b"part2");

        // 后续发往 localhost 的新请求必须建立全新连接。
        let second_response = client
            .send(
                Request::builder()
                    .uri(format!("https://localhost:{origin_port}/after"))
                    .body(Body::empty())
                    .unwrap(),
                Some(Duration::from_secs(3)),
                Some(Duration::from_secs(3)),
            )
            .await
            .unwrap();
        let second_info = second_response
            .extensions()
            .get_ref::<ExchangeInfo>()
            .unwrap()
            .clone();
        assert_eq!(second_info.version, Version::HTTP_3);
        assert!(!second_info.reused);
        assert_ne!(second_info.connection_id, first_info.connection_id);
        assert_eq!(
            second_response
                .into_body()
                .collect()
                .await
                .unwrap()
                .to_bytes()
                .as_ref(),
            b"fresh"
        );

        client.reset_connections().await;
        endpoint.close(0u32, b"test complete");
        server.abort();
        drop(tcp);
    }

    #[tokio::test]
    async fn stale_bind_client_behind_barrier_never_blocks_reset_and_closes_on_completion() {
        let state = Arc::new(Http3Upgrade::default());
        let entered = Arc::new(tokio::sync::Notify::new());
        let release = Arc::new(tokio::sync::Notify::new());
        let armed = Arc::new(AtomicBool::new(true));

        *state.test_bind_hook.lock() = Some(Arc::new({
            let entered = entered.clone();
            let release = release.clone();
            let armed = armed.clone();
            move || {
                let entered = entered.clone();
                let release = release.clone();
                let should_block = armed.swap(false, Ordering::AcqRel);
                Box::pin(async move {
                    if should_block {
                        entered.notify_one();
                        release.notified().await;
                    }
                })
            }
        }));

        // 1. 发起并发 H3 endpoint bind，并卡在锁外 bind_client 屏障处。
        let old_bind = tokio::spawn({
            let state = state.clone();
            async move { state.endpoint(false, Executor::new()).await }
        });
        tokio::time::timeout(Duration::from_secs(1), entered.notified())
            .await
            .expect("旧 bind 应进入屏障");

        // 2. 在裸线程（模拟 FFI 线程）同步执行 reset：绝不被卡住的旧 bind 阻塞！
        let started = Instant::now();
        let state_for_reset = state.clone();
        std::thread::spawn(move || {
            let detached = state_for_reset.detach_for_reset();
            detached.close_all();
        })
        .join()
        .unwrap();
        assert!(
            started.elapsed() < Duration::from_millis(200),
            "同步 reset 不得被并发 bind_client 阻塞"
        );

        // 3. reset 后立即发起新 bind：直接拿到新代次活跃 endpoint。
        let fresh = tokio::time::timeout(Duration::from_secs(1), state.endpoint(false, Executor::new()))
            .await
            .expect("reset 后新 bind 不应被旧 bind 阻塞")
            .expect("新代次 bind 应成功");
        assert!(!fresh.is_closed());
        let fresh_addr = fresh.local_addr().unwrap();

        // 4. 放行卡住的旧 bind：核对代际过期立即关闭，绝不覆盖新槽。
        release.notify_one();
        let old_result = tokio::time::timeout(Duration::from_secs(1), old_bind)
            .await
            .unwrap()
            .unwrap();
        assert!(old_result.is_err(), "过期 bind_client 结果必须被拒绝并关闭");

        let slot_ep = state.lifecycle.lock().v4.clone().expect("新槽应保持活跃");
        assert_eq!(slot_ep.local_addr().unwrap(), fresh_addr);
        assert!(!slot_ep.is_closed());

        state.reset().await;
    }

    #[tokio::test]
    async fn concurrent_resets_keep_monotonic_generation_and_never_close_fresh_profile_endpoint() {
        let state = Arc::new(Http3Upgrade::default());

        // 1. 多线程并发执行 detach_for_reset，验证单锁临界区内 generation 严格单调递增无倒退。
        let start_barrier = Arc::new(std::sync::Barrier::new(8));
        let mut threads = Vec::new();
        for _ in 0..8 {
            let state = state.clone();
            let barrier = start_barrier.clone();
            threads.push(std::thread::spawn(move || {
                barrier.wait();
                for _ in 0..16 {
                    let detached = state.detach_for_reset();
                    detached.close_all();
                }
            }));
        }
        for handle in threads {
            handle.join().unwrap();
        }
        let expected_total = 8 * 16;
        assert_eq!(state.generation(), expected_total);
        assert_eq!(state.lifecycle.lock().generation, expected_total);

        // 2. reset 前后代际 profile endpoint 登记：
        // 旧代际登记必须被拒并关闭；新代际紧随 reset 登记的 profile endpoint 绝不被旧 reset 误关。
        let g_old = state.generation();
        let detached_old = state.detach_for_reset();
        let g_new = state.generation();
        assert_eq!(g_new, g_old + 1);

        let exec = Executor::new();
        let bind_addr: std::net::SocketAddr = "0.0.0.0:0".parse().unwrap();
        let fresh_profile = Arc::new(Endpoint::bind_client(exec.clone(), bind_addr).await.unwrap());
        let stale_profile = Arc::new(Endpoint::bind_client(exec, bind_addr).await.unwrap());

        assert!(state.register_profile_endpoint(&fresh_profile, g_new));
        assert!(!state.register_profile_endpoint(&stale_profile, g_old));
        stale_profile.close(0u32, b"stale network reset");

        // 关闭旧 reset 摘下的对象，不得伤及新代际刚刚注册的 fresh_profile。
        detached_old.close_all();
        assert!(!fresh_profile.is_closed(), "新代际刚登记的 profile endpoint 不得被旧 reset 误关");
        assert!(stale_profile.is_closed());

        // 仅当下一次 reset 推进代际后，fresh_profile 才被摘除并关闭。
        state.reset().await;
        assert!(fresh_profile.is_closed());
    }
}
