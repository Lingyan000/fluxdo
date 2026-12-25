//! 出站：选址与握手的统一入口。
//!
//! 镜像（WebView）与客户端（dio）共用这里，保证两者出口一致。一次出站包含：
//!
//! 1. 选址：应用内上游代理 > 系统代理（按目标求值，含 PAC）> IP 字面量 >
//!    用户指定 IP > Cloudflare 优选 IP > 粘性 IP 与 DNS 解析结果（按 RTT 排序、双协议族交错）；
//! 2. 建连：候选地址按 Happy Eyeballs 并发竞速（TCP 层），先连上的先交付；
//! 3. 握手：由调用方传入（镜像要把入站一起握手，客户端只握上游），**串行**执行——
//!    镜像的入站句柄同一时刻只能交给一次握手，不能并发；
//! 4. 失败重试：可恢复的传输失败换下一个地址；只有经过 TLS 认证的 ECH 拒绝
//!    才允许按服务端返回的配置重连一次，普通网络错误不改变 ECH 策略。
//!
//! 证书校验走平台校验器（企业 / 用户安装的 CA、系统吊销策略都算数），
//! 没有平台校验器的 Linux 由 rama 自动退回系统信任库。

use std::{
    collections::{HashMap, HashSet, VecDeque},
    fmt,
    future::Future,
    net::{IpAddr, SocketAddr},
    pin::Pin,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering as AtomicOrdering},
    },
    time::{Duration, Instant},
};

use parking_lot::{Mutex, RwLock};
use tokio::net::TcpStream;
use tokio::sync::watch;
use tracing::{info, warn};

use crate::dns::DnsResolver;
use crate::edge_select::{EdgeSelect, SelectedEdge};
use crate::error::{NetError, PeerEndpoint, Result};
use crate::ipv6_probe::requires_ipv6_route;
use crate::system_proxy::{self, ProxyChoice};
use crate::upstream::establish_tunnel;
use crate::{BoxStream, IpPreference, UpstreamProxyConfig, ipv6_probe::Ipv6Route};

/// 单个地址的 TCP 连接超时。
const TCP_TIMEOUT: Duration = Duration::from_secs(5);
/// 单次 TLS 握手的超时，由调用方的握手实现负责遵守。
pub const EGRESS_TLS_TIMEOUT: Duration = Duration::from_secs(10);
/// 一次出站（含解析、全部候选与备用握手）的总时限，到期取消在途工作。
const EGRESS_BUDGET: Duration = Duration::from_secs(25);
/// 客户端 TLS 握手卡住多久后起备用握手，见 [`EgressConnector::connect_client`]。
const CLIENT_TLS_BACKUP_DELAY: Duration = Duration::from_millis(1500);
/// 不依赖 DoH 的路由记忆容量与有效期，与 DoH 粘性地址周期保持一致。
const ROUTE_HISTORY_MAX_HOSTS: usize = 256;
const ROUTE_HISTORY_MAX_IPS: usize = 512;
const ROUTE_PREFERENCE_TTL: Duration = Duration::from_secs(600);
const ROUTE_FAILURE_TTL: Duration = Duration::from_secs(120);
/// 出站 TCP 保活间隔。移动端不开，避免周期性唤醒射频。
pub(crate) const CLIENT_KEEPALIVE: Option<Duration> =
    if cfg!(any(target_os = "android", target_os = "ios")) {
        None
    } else {
        Some(Duration::from_secs(45))
    };

/// 出站 TCP 连接的通用选项，与 Chromium `SetDefaultOptionsForClient` 一致：
/// 关闭 Nagle，HTTP/2 帧与 TLS 记录这类小写入不必等上一段的 ACK；
/// 桌面端开 TCP 保活，防止中间设备静默丢弃空闲连接的映射后，复用时要等重传超时才发现。
pub(crate) fn configure_client_socket(stream: &TcpStream) {
    if let Err(error) = stream.set_nodelay(true) {
        warn!("Set TCP_NODELAY failed: {error}");
    }
    if let Some(interval) = CLIENT_KEEPALIVE {
        let keepalive = socket2::TcpKeepalive::new()
            .with_time(interval)
            .with_interval(interval);
        if let Err(error) = socket2::SockRef::from(stream).set_tcp_keepalive(&keepalive) {
            warn!("Set TCP keepalive failed: {error}");
        }
    }
}
/// 一个候选上游。代理项自带要用的配置：出口可能来自应用内代理，也可能来自
/// 按目标求值的系统代理（含 PAC），两者在这里统一。
#[derive(Debug, Clone)]
pub enum EgressTarget {
    /// 经代理隧道，由代理负责解析目标域名
    Proxy(Arc<UpstreamProxyConfig>),
    /// 插件经可信代理出站时仍固定目标 IP，不让代理重新解析域名。
    PinnedProxy(Arc<UpstreamProxyConfig>, IpAddr),
    /// 直连已解析的地址；`sticky` 表示来自最近一次成功记录
    Addr { addr: SocketAddr, sticky: bool },
    /// 经独立探测验证的直连地址，允许失败后回落到 DNS。
    Edge(SelectedEdge),
}

impl EgressTarget {
    pub(crate) fn direct_ip(&self) -> Option<IpAddr> {
        match self {
            Self::Addr { addr, .. } => Some(addr.ip()),
            Self::Edge(edge) => Some(edge.addr.ip()),
            _ => None,
        }
    }

    fn should_warn_tcp_failure(&self, error: &NetError) -> bool {
        !(self.direct_ip().is_some_and(requires_ipv6_route)
            && crate::error::is_route_unreachable(error))
    }

    fn peer(&self, port: u16) -> PeerEndpoint {
        match self {
            Self::Addr { addr, .. } => PeerEndpoint::direct(*addr),
            Self::Edge(edge) => PeerEndpoint::direct(edge.addr),
            Self::Proxy(proxy) => PeerEndpoint::proxy(format_proxy_host_port(proxy), None),
            Self::PinnedProxy(proxy, ip) => PeerEndpoint::proxy(
                format_proxy_host_port(proxy),
                Some(SocketAddr::new(*ip, port)),
            ),
        }
    }
}

fn format_proxy_host_port(proxy: &UpstreamProxyConfig) -> String {
    let host = proxy.host.trim();
    if host.contains(':') && !host.starts_with('[') {
        format!("[{host}]:{}", proxy.port)
    } else {
        format!("{host}:{}", proxy.port)
    }
}

impl fmt::Display for EgressTarget {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Proxy(_) | Self::PinnedProxy(_, _) => f.write_str("proxy [redacted]"),
            Self::Addr { addr, .. } => write!(f, "{addr}"),
            Self::Edge(edge) => write!(f, "{}", edge.addr),
        }
    }
}

/// 一次握手的失败。`retryable` 为真表示失败发生在出站一侧，可以换地址重试；
/// 为假时立即放弃（例如镜像的入站已经开始握手，换地址会把客户端的连接搞坏）。
#[derive(Debug)]
pub struct HandshakeFailure {
    pub error: NetError,
    pub retryable: bool,
    /// 仅由 TLS 后端认证过的 ECH_REJECTED 填入；空配置表示服务端指示禁用 ECH。
    ech_retry_configs: Option<Vec<u8>>,
}

impl HandshakeFailure {
    pub fn retry(error: NetError) -> Self {
        // 证书错误不能通过换地址或关闭 ECH 变成“可恢复”的握手失败。
        let retryable = !matches!(error, NetError::Certificate(_) | NetError::Cancelled);
        Self {
            error,
            retryable,
            ech_retry_configs: None,
        }
    }

    pub fn abort(error: NetError) -> Self {
        Self {
            error,
            retryable: false,
            ech_retry_configs: None,
        }
    }

    pub(crate) fn authenticated_ech_retry(configs: Vec<u8>) -> Self {
        Self {
            error: NetError::Proxy("Authenticated ECH rejection".into()),
            retryable: true,
            ech_retry_configs: Some(configs),
        }
    }

    #[cfg(test)]
    pub(crate) fn ech_retry_configs(&self) -> Option<&[u8]> {
        self.ech_retry_configs.as_deref()
    }
}

/// 出站连接器：所有出站共用一份，持有 DNS 解析器与代理配置。
pub struct EgressConnector {
    pinned: Option<Vec<IpAddr>>,
    proxy_resolves_host: bool,
    dns: Option<Arc<DnsResolver>>,
    /// 应用内代理设置（用户在设置页配置的）
    upstream_proxy: Option<UpstreamProxyConfig>,
    /// 宿主下发的系统代理（安卓 / Windows），苹果与 Linux 由 [`system_proxy`] 自行求值
    system_proxy: Option<UpstreamProxyConfig>,
    /// 用户指定的服务端 IP，跳过 DNS 解析
    server_ip: Option<IpAddr>,
    timeout: Duration,
    /// 不依赖 DoH 的地址选址记忆：在系统 DNS 与裸隧道场景下共享最近可用地址与失败降权。
    route_history: RouteHistory,
    edge_select: Option<Arc<EdgeSelect>>,
    probe_timeouts: Option<(Duration, Duration)>,
    /// 指定域名的备用 IP（小写域名 → 地址）。只在没有解析器、原本要问系统 DNS 的
    /// 路径上生效，目前用于 DoH 服务器自身的域名。
    bootstrap: HashMap<String, Vec<IpAddr>>,
}

#[derive(Default)]
struct RouteHistoryState {
    preferred: HashMap<String, (IpAddr, Instant)>,
    rtt: HashMap<IpAddr, (Duration, Instant)>,
    failed: HashMap<(String, IpAddr), Instant>,
    generation: u64,
}

#[derive(Clone, Copy)]
struct RouteEpoch {
    local: u64,
    dns: Option<u64>,
    ipv6: u64,
}

pub(crate) struct Established<T> {
    pub(crate) value: T,
    pub(crate) peer: PeerEndpoint,
    pub(crate) edge: Option<SelectedEdge>,
}

type EgressFuture<'a, T> = Pin<Box<dyn Future<Output = Result<T>> + Send + 'a>>;

#[derive(Default)]
struct RouteHistory {
    state: RwLock<RouteHistoryState>,
    preference: IpPreference,
    ipv6: Arc<Ipv6Route>,
}

impl RouteHistory {
    fn normalize(host: &str) -> String {
        host.trim().trim_end_matches('.').to_ascii_lowercase()
    }

    fn generation(&self) -> u64 {
        self.state.read().generation
    }

    #[cfg(test)]
    fn preferred_ip(&self, host: &str) -> Option<IpAddr> {
        let now = Instant::now();
        let key = Self::normalize(host);
        self.state
            .read()
            .preferred
            .get(&key)
            .filter(|(_, expires)| *expires > now)
            .map(|(ip, _)| *ip)
    }

    #[cfg(test)]
    fn record_success(&self, host: &str, ip: IpAddr, rtt: Duration) {
        self.record_success_for_generation(host, ip, rtt, self.generation());
    }

    fn record_success_for_generation(
        &self,
        host: &str,
        ip: IpAddr,
        rtt: Duration,
        expected_generation: u64,
    ) {
        let now = Instant::now();
        let key = Self::normalize(host);
        if key.is_empty() {
            return;
        }
        let mut state = self.state.write();
        if state.generation != expected_generation {
            return;
        }
        state.failed.remove(&(key.clone(), ip));
        state
            .preferred
            .insert(key, (ip, now + ROUTE_PREFERENCE_TTL));
        let smoothed = match state.rtt.get(&ip).filter(|(_, expires)| *expires > now) {
            Some((previous, _)) => (*previous + rtt) / 2,
            None => rtt,
        };
        state
            .rtt
            .insert(ip, (smoothed, now + ROUTE_PREFERENCE_TTL));
        Self::prune(&mut state, now);
    }

    #[cfg(test)]
    fn record_failure(&self, host: &str, ip: IpAddr) {
        self.record_failure_for_generation(host, ip, self.generation());
    }

    fn record_failure_for_generation(&self, host: &str, ip: IpAddr, expected_generation: u64) {
        let now = Instant::now();
        let key = Self::normalize(host);
        if key.is_empty() {
            return;
        }
        let mut state = self.state.write();
        if state.generation != expected_generation {
            return;
        }
        if state
            .preferred
            .get(&key)
            .is_some_and(|(preferred, _)| *preferred == ip)
        {
            state.preferred.remove(&key);
        }
        state
            .failed
            .insert((key, ip), now + ROUTE_FAILURE_TTL);
        Self::prune(&mut state, now);
    }

    /// 备用握手胜出时，在同一把锁下核对代次与当前偏好并对卡住的主路径地址降权。
    fn demote_stalled_primary(&self, host: &str, stalled_ip: IpAddr, expected_generation: u64) {
        let now = Instant::now();
        let key = Self::normalize(host);
        if key.is_empty() {
            return;
        }
        let mut state = self.state.write();
        if state.generation != expected_generation {
            return;
        }
        if state
            .preferred
            .get(&key)
            .filter(|(_, expires)| *expires > now)
            .is_some_and(|(preferred, _)| *preferred == stalled_ip)
        {
            return;
        }
        state
            .failed
            .insert((key, stalled_ip), now + ROUTE_FAILURE_TTL);
        Self::prune(&mut state, now);
    }

    fn order_system_targets(&self, host: &str, port: u16, ips: Vec<IpAddr>) -> Vec<EgressTarget> {
        let (ordered, sticky) = self.order_system_ips(host, ips);
        ordered
            .into_iter()
            .map(|ip| EgressTarget::Addr {
                addr: SocketAddr::new(ip, port),
                sticky: Some(ip) == sticky,
            })
            .collect()
    }

    fn order_system_ips(&self, host: &str, ips: Vec<IpAddr>) -> (Vec<IpAddr>, Option<IpAddr>) {
        let now = Instant::now();
        let key = Self::normalize(host);
        let mut unique = Vec::with_capacity(ips.len());
        let mut seen = HashSet::with_capacity(ips.len());
        for ip in ips {
            if seen.insert(ip) {
                unique.push(ip);
            }
        }

        self.ipv6.filter_ips(&mut unique, self.preference);
        let mut state = self.state.write();
        let sticky = match state.preferred.get(&key).copied() {
            Some((ip, expires)) if expires > now => {
                let failed = state
                    .failed
                    .get(&(key.clone(), ip))
                    .is_some_and(|exp| *exp > now);
                if unique.contains(&ip) && !failed {
                    Some(ip)
                } else {
                    if !unique.contains(&ip) {
                        state.preferred.remove(&key);
                    }
                    None
                }
            }
            Some(_) => {
                state.preferred.remove(&key);
                None
            }
            None => None,
        };

        let mut healthy = Vec::with_capacity(unique.len());
        let mut demoted = Vec::new();
        for ip in unique {
            if Some(ip) == sticky {
                continue;
            }
            let failed = state
                .failed
                .get(&(key.clone(), ip))
                .is_some_and(|exp| *exp > now);
            if failed {
                demoted.push(ip);
            } else {
                healthy.push(ip);
            }
        }

        let rtt_of = |ip: &IpAddr| {
            state
                .rtt
                .get(ip)
                .filter(|(_, expires)| *expires > now)
                .map(|(rtt, _)| *rtt)
        };
        healthy.sort_by(|a, b| match (rtt_of(a), rtt_of(b)) {
            (Some(ra), Some(rb)) => ra.cmp(&rb),
            (Some(_), None) => std::cmp::Ordering::Less,
            (None, Some(_)) => std::cmp::Ordering::Greater,
            (None, None) => std::cmp::Ordering::Equal,
        });
        drop(state);

        let mut ordered = order_families(healthy, sticky, self.preference);
        ordered.extend(order_families(demoted, None, self.preference));
        (ordered, sticky)
    }

    fn demote_failed(&self, host: &str, targets: Vec<EgressTarget>) -> Vec<EgressTarget> {
        let now = Instant::now();
        let key = Self::normalize(host);
        let state = self.state.read();
        let mut healthy = Vec::with_capacity(targets.len());
        let mut demoted = Vec::new();
        for target in targets {
            let failed = match &target {
                EgressTarget::Addr { addr, .. } => state
                    .failed
                    .get(&(key.clone(), addr.ip()))
                    .is_some_and(|exp| *exp > now),
                _ => false,
            };
            if failed {
                demoted.push(target);
            } else {
                healthy.push(target);
            }
        }
        healthy.extend(demoted);
        healthy
    }

    fn prune(state: &mut RouteHistoryState, now: Instant) {
        if state.preferred.len() > ROUTE_HISTORY_MAX_HOSTS {
            state.preferred.retain(|_, (_, expires)| *expires > now);
            while state.preferred.len() > ROUTE_HISTORY_MAX_HOSTS {
                if let Some(oldest) = state
                    .preferred
                    .iter()
                    .min_by_key(|(_, (_, exp))| *exp)
                    .map(|(k, _)| k.clone())
                {
                    state.preferred.remove(&oldest);
                } else {
                    break;
                }
            }
        }
        if state.rtt.len() > ROUTE_HISTORY_MAX_IPS {
            state.rtt.retain(|_, (_, expires)| *expires > now);
            while state.rtt.len() > ROUTE_HISTORY_MAX_IPS {
                if let Some(oldest) = state
                    .rtt
                    .iter()
                    .min_by_key(|(_, (_, exp))| *exp)
                    .map(|(k, _)| *k)
                {
                    state.rtt.remove(&oldest);
                } else {
                    break;
                }
            }
        }
        if state.failed.len() > ROUTE_HISTORY_MAX_IPS {
            state.failed.retain(|_, expires| *expires > now);
            while state.failed.len() > ROUTE_HISTORY_MAX_IPS {
                if let Some(oldest) = state
                    .failed
                    .iter()
                    .min_by_key(|(_, exp)| *exp)
                    .map(|(k, _)| k.clone())
                {
                    state.failed.remove(&oldest);
                } else {
                    break;
                }
            }
        }
    }

    fn clear(&self) {
        let mut state = self.state.write();
        state.generation = state.generation.wrapping_add(1);
        state.preferred.clear();
        state.rtt.clear();
        state.failed.clear();
    }
}

impl EgressConnector {
    pub fn new(
        dns: Option<Arc<DnsResolver>>,
        upstream_proxy: Option<UpstreamProxyConfig>,
        system_proxy: Option<UpstreamProxyConfig>,
        server_ip: Option<&str>,
        timeout: Duration,
    ) -> Self {
        let server_ip = server_ip
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .and_then(|value| {
                value.parse::<IpAddr>().ok().or_else(|| {
                    warn!("Invalid server_ip '{value}', ignoring");
                    None
                })
            });
        Self {
            route_history: RouteHistory {
                ipv6: dns.as_ref().map(|r| r.ipv6.clone()).unwrap_or_default(),
                preference: dns.as_ref().map(|r| r.ip_preference).unwrap_or_default(),
                ..Default::default()
            },
            pinned: None,
            proxy_resolves_host: false,
            dns,
            upstream_proxy: upstream_proxy.filter(UpstreamProxyConfig::is_valid),
            system_proxy: system_proxy.filter(UpstreamProxyConfig::is_valid),
            server_ip,
            timeout,
            edge_select: None,
            probe_timeouts: None,
            bootstrap: HashMap::new(),
        }
    }

    /// 给指定域名配备用 IP：连接这些域名时直接拨备用 IP，全部失败才回到系统 DNS。
    /// TLS 的 SNI 与证书校验仍按域名进行。
    pub(crate) fn with_bootstrap_ips(mut self, hosts: HashMap<String, Vec<IpAddr>>) -> Self {
        self.bootstrap = hosts
            .into_iter()
            .filter(|(_, ips)| !ips.is_empty())
            .map(|(host, ips)| (host.to_ascii_lowercase(), ips))
            .collect();
        self
    }

    fn bootstrap_ips(&self, host: &str) -> Option<&[IpAddr]> {
        if self.bootstrap.is_empty() {
            return None;
        }
        self.bootstrap
            .get(&host.to_ascii_lowercase())
            .map(Vec::as_slice)
    }

    fn is_bootstrap_target(&self, host: &str, target: &EgressTarget) -> bool {
        matches!(target, EgressTarget::Addr { addr, .. }
            if self.bootstrap_ips(host).is_some_and(|ips| ips.contains(&addr.ip())))
    }

    pub(crate) fn with_edge_select(mut self, edge_select: Arc<EdgeSelect>) -> Self {
        self.edge_select = Some(edge_select);
        self
    }

    pub(crate) fn touch_edge_select(&self, host: &str) {
        if let Some(edge_select) = &self.edge_select {
            edge_select.touch(host);
        }
    }

    pub(crate) fn with_current_edge(&self, edge: SelectedEdge, register: impl FnOnce()) -> bool {
        self.edge_select
            .as_ref()
            .is_some_and(|selector| selector.with_current_edge(edge, register))
    }

    pub(crate) fn with_probe_timeouts(mut self, tcp: Duration, tls: Duration) -> Self {
        self.probe_timeouts = Some((tcp, tls));
        self
    }

    pub(crate) fn is_edge_probe(&self) -> bool {
        self.probe_timeouts.is_some()
    }

    pub(crate) fn tls_timeout(&self) -> Duration {
        self.probe_timeouts
            .map_or(EGRESS_TLS_TIMEOUT, |(_, tls)| tls)
    }

    pub(crate) fn with_ip_policy(mut self, preference: IpPreference, ipv6: Arc<Ipv6Route>) -> Self {
        self.route_history.preference = preference;
        self.route_history.ipv6 = ipv6;
        self
    }

    pub(crate) fn permits_address(&self, ip: IpAddr, has_alternative: bool) -> bool {
        self.ipv6_route()
            .permits(ip, has_alternative, self.route_history.preference)
    }

    pub(crate) fn ipv6_route(&self) -> &Ipv6Route {
        &self.route_history.ipv6
    }

    /// 固定 TCP 代理无需发起 QUIC 探测；PAC 仍保留逐目标出口检查。
    pub fn has_fixed_proxy(&self) -> bool {
        self.upstream_proxy.is_some() || self.system_proxy.is_some()
    }

    pub fn with_pins(mut self, ips: Vec<IpAddr>) -> Self {
        self.pinned = Some(ips);
        self
    }

    /// 宿主显式选择由用户配置的代理解析域名，直连仍限于 pins。
    pub fn with_proxy_resolution(mut self, enabled: bool) -> Self {
        self.proxy_resolves_host = enabled;
        self
    }

    pub fn is_pinned(&self) -> bool {
        self.pinned.is_some()
    }

    pub fn dns(&self) -> Option<&Arc<DnsResolver>> {
        self.dns.as_ref()
    }

    /// 清空不依赖 DoH 的系统 DNS 选址偏好、RTT 与失败降权记录。
    /// 仅在确认切网、断网重连或用户手动重置时调用；同一网络内前后台恢复保留已学路由。
    pub fn clear_route_history(&self) {
        self.route_history.clear();
        self.ipv6_route().reset();
    }

    fn route_epoch(&self) -> RouteEpoch {
        RouteEpoch {
            local: self.route_history.generation(),
            ipv6: self.ipv6_route().generation(),
            dns: self.dns.as_ref().map(|resolver| resolver.route_generation()),
        }
    }

    /// 站点的 ECHConfigList（HTTPS 记录）；未启用 DoH 或无配置时为 None。
    pub async fn ech_config_list(&self, host: &str) -> Option<Vec<u8>> {
        let resolver = self.dns.as_ref()?;
        match resolver.lookup_ech_config(host).await {
            Ok(config) => config,
            Err(e) => {
                warn!("ECH lookup failed for {host}, proceeding without ECH: {e}");
                None
            }
        }
    }

    /// 建立到 `host:port` 的裸 TCP 出站（不做 TLS）。CF 验证域的隧道直连走这里：
    /// 选址与代理跟随规则同普通出站，但两端 TLS 保持端到端，中间不插手。
    ///
    /// 裸 TCP 在 TUN/Fake-IP 代理下会 1ms 本地建连成功，不能据此覆盖经过真实 TLS
    /// 验证的路由偏好，只消费已有偏好并在 TCP 失败时记录降权。
    pub async fn connect_raw(&self, host: &str, port: u16) -> Result<BoxStream> {
        self.connect_raw_route(host, port)
            .await
            .map(|connection| connection.value)
    }

    pub(crate) async fn connect_raw_route(
        &self,
        host: &str,
        port: u16,
    ) -> Result<Established<BoxStream>> {
        let last_peer = Arc::new(Mutex::new(None::<PeerEndpoint>));
        let tracked = last_peer.clone();
        self.with_budget(host, port, async move {
            let route_epoch = self.route_epoch();
            let (_, ech, connected, first) = self
                .prepare_egress(host, port, route_epoch, Some(tracked.clone()))
                .await?;
            self.connect_ready_inner(
                host,
                port,
                connected,
                first,
                ech,
                route_epoch,
                false,
                false,
                None,
                Some(tracked),
                |stream, _, _| async move { Ok(stream) },
            )
            .await
        })
        .await
        .map_err(|error| attach_last_peer(error, &last_peer))
    }

    /// 建立到 `host:port` 的出站连接，握手由 `handshake` 完成。
    ///
    /// 返回显式 `Send` 的装箱 future：调用方（镜像、客户端）的 future 叠在 rama 服务里，
    /// 由自动 trait 推断时编译器无法证明它们对所有生命周期 Send。
    pub fn connect_with_handshake<'a, T, F, Fut>(
        &'a self,
        host: &'a str,
        port: u16,
        handshake: F,
    ) -> Pin<Box<dyn Future<Output = Result<T>> + Send + 'a>>
    where
        T: Send + 'a,
        F: FnMut(BoxStream, Option<Vec<u8>>) -> Fut + Send + 'a,
        Fut: Future<Output = std::result::Result<T, HandshakeFailure>> + Send + 'a,
    {
        Box::pin(async move {
            self.with_budget(host, port, self.connect_inner(host, port, handshake))
                .await
                .map(|connection| connection.value)
        })
    }

    pub(crate) fn connect_with_handshake_edge<'a, T, F, Fut>(
        &'a self,
        host: &'a str,
        port: u16,
        handshake: F,
    ) -> EgressFuture<'a, (T, Option<SelectedEdge>)>
    where
        T: Send + 'a,
        F: FnMut(BoxStream, Option<Vec<u8>>) -> Fut + Send + 'a,
        Fut: Future<Output = std::result::Result<T, HandshakeFailure>> + Send + 'a,
    {
        Box::pin(async move {
            self.with_budget(host, port, self.connect_inner(host, port, handshake))
                .await
                .map(|connection| (connection.value, connection.edge))
        })
    }

    /// 客户端出站：在 [`Self::connect_with_handshake`] 的基础上，TLS 握手卡住
    /// [`CLIENT_TLS_BACKUP_DELAY`] 后再起一路备用握手，先成功的胜出。
    ///
    /// 握手回调的第三个参数指示本次尝试是否允许复用缓存的 TLS 会话票据（PSK）：
    /// 主路径首次握手允许复用；切入备用握手或前序地址失败后重试均强制走完整握手。
    ///
    /// 建连慢由 TCP 层的 Happy Eyeballs 兜（250ms 错开），这里只兜「TCP 通了、握手丢包
    /// 卡住」的情形。备用要等主路径进入握手阶段后才计时，且远长于 TCP 错开间隔：
    /// 高 RTT 网络下一次 TCP+TLS 本就要几百毫秒，提前起备用会让每个冷连接都握两次。
    /// 镜像不能用这个入口：它的入站句柄同一时刻只能交给一次握手。
    pub fn connect_client<'a, T, F, Fut>(
        &'a self,
        host: &'a str,
        port: u16,
        handshake: F,
    ) -> Pin<Box<dyn Future<Output = Result<T>> + Send + 'a>>
    where
        T: Send + 'a,
        F: FnMut(BoxStream, Option<Vec<u8>>, bool) -> Fut + Clone + Send + 'a,
        Fut: Future<Output = std::result::Result<T, HandshakeFailure>> + Send + 'a,
    {
        Box::pin(async move {
            self.connect_client_inner(host, port, handshake, None)
                .await
                .map(|(value, _)| value)
        })
    }

    pub(crate) fn connect_client_with_peer<'a, T, F, Fut>(
        &'a self,
        host: &'a str,
        port: u16,
        handshake: F,
    ) -> Pin<Box<dyn Future<Output = Result<(T, PeerEndpoint)>> + Send + 'a>>
    where
        T: Send + 'a,
        F: FnMut(BoxStream, Option<Vec<u8>>, bool) -> Fut + Clone + Send + 'a,
        Fut: Future<Output = std::result::Result<T, HandshakeFailure>> + Send + 'a,
    {
        Box::pin(async move {
            let last_peer = Arc::new(Mutex::new(None::<PeerEndpoint>));
            self.connect_client_inner(host, port, handshake, Some(last_peer.clone()))
                .await
                .map_err(|error| attach_last_peer(error, &last_peer))
        })
    }

    fn connect_client_inner<'a, T, F, Fut>(
        &'a self,
        host: &'a str,
        port: u16,
        handshake: F,
        last_peer: Option<Arc<Mutex<Option<PeerEndpoint>>>>,
    ) -> Pin<Box<dyn Future<Output = Result<(T, PeerEndpoint)>> + Send + 'a>>
    where
        T: Send + 'a,
        F: FnMut(BoxStream, Option<Vec<u8>>, bool) -> Fut + Clone + Send + 'a,
        Fut: Future<Output = std::result::Result<T, HandshakeFailure>> + Send + 'a,
    {
        Box::pin(self.with_budget(host, port, async move {
            let route_epoch = self.route_epoch();
            let (targets, ech, connected, first) = self
                .prepare_egress(host, port, route_epoch, last_peer.clone())
                .await?;
            let edge = match targets.first() {
                Some(EgressTarget::Edge(edge)) => Some(*edge),
                _ => None,
            };
            let (handshaking_tx, mut handshaking) = watch::channel(false);
            let primary_ip = Arc::new(Mutex::new(None::<IpAddr>));
            let primary = {
                let mut handshake = handshake.clone();
                let primary_ip = primary_ip.clone();
                let last_peer = last_peer.clone();
                self.connect_ready_inner(
                    host,
                    port,
                    connected,
                    first,
                    ech.clone(),
                    route_epoch,
                    true,
                    true,
                    Some(primary_ip),
                    last_peer,
                    move |stream, ech, resume_session| {
                        handshaking_tx.send_replace(true);
                        handshake(stream, ech, resume_session)
                    },
                )
            };
            let backup_started = AtomicBool::new(false);
            let backup = async {
                // 主路径连 TCP 都没连上时不起备用，交给它自己的地址竞速与超时
                if handshaking.wait_for(|started| *started).await.is_err() {
                    std::future::pending::<()>().await;
                }
                tokio::time::sleep(CLIENT_TLS_BACKUP_DELAY).await;
                backup_started.store(true, AtomicOrdering::Relaxed);
                info!(
                    "TLS to {host}:{port} still pending after {CLIENT_TLS_BACKUP_DELAY:?}, starting backup handshake"
                );
                let targets = if let Some(EgressTarget::Edge(edge)) = targets.first() {
                    self.edge_fallback_targets(host, port, edge.addr.ip()).await?
                } else {
                    targets
                };
                let backup_targets = self.backup_targets(targets, *primary_ip.lock());
                let backup_race = self.race_connect(host, port, backup_targets);
                self.connect_ready_inner(
                    host,
                    port,
                    backup_race,
                    None,
                    ech,
                    route_epoch,
                    true,
                    false,
                    None,
                    last_peer.clone(),
                    handshake,
                )
                .await
            };
            race_client_handshakes(primary, backup, &backup_started, edge.is_some(), || {
                info!("Backup handshake to {host}:{port} won");
                // 备用胜出时给卡住的主地址记一次降权，切网后旧代次自动忽略。
                if let Some(stalled_ip) = *primary_ip.lock() {
                    if let Some(edge) = edge.filter(|edge| edge.addr.ip() == stalled_ip) {
                        self.record_edge(edge, false);
                    }
                    self.route_history.demote_stalled_primary(
                        host,
                        stalled_ip,
                        route_epoch.local,
                    );
                }
            })
            .await
            .map(|connection| (connection.value, connection.peer))
        }))
    }

    /// 在最外层约束整次出站，备用连接和换地址不能重新获得完整预算。
    /// future 被取消时，其持有的 socket、ConnectRace 与握手任务一起释放。
    async fn with_budget<T>(
        &self,
        host: &str,
        port: u16,
        work: impl Future<Output = Result<T>>,
    ) -> Result<T> {
        let budget = self.timeout.min(EGRESS_BUDGET);
        tokio::time::timeout(budget, work).await.map_err(|_| {
            warn!("Egress to {host}:{port} exceeded total budget {budget:?}");
            NetError::Timeout
        })?
    }

    async fn connect_inner<T, F, Fut>(
        &self,
        host: &str,
        port: u16,
        handshake: F,
    ) -> Result<Established<T>>
    where
        F: FnMut(BoxStream, Option<Vec<u8>>) -> Fut,
        Fut: Future<Output = std::result::Result<T, HandshakeFailure>>,
    {
        let route_epoch = self.route_epoch();
        let (_, ech, connected, first) = self.prepare_egress(host, port, route_epoch, None).await?;
        self.connect_ready(host, port, connected, first, ech, route_epoch, handshake)
            .await
    }

    /// 地址就绪即可建 TCP；ECH 查询与 TCP 重叠，TLS 仍等待 ECH 完成。
    /// race 与已连接 socket 由本 future 持有，取消会同时关闭它们。
    async fn prepare_egress(
        &self,
        host: &str,
        port: u16,
        route_epoch: RouteEpoch,
        last_peer: Option<Arc<Mutex<Option<PeerEndpoint>>>>,
    ) -> Result<(
        Vec<EgressTarget>,
        Option<Vec<u8>>,
        ConnectRace,
        Option<(EgressTarget, Result<(BoxStream, PeerEndpoint)>)>,
    )> {
        self.prepare_egress_with_ech(
            host,
            port,
            route_epoch,
            last_peer,
            self.ech_config_list(host),
        )
        .await
    }
    async fn prepare_egress_with_ech<F: Future<Output = Option<Vec<u8>>>>(
        &self,
        host: &str,
        port: u16,
        route_epoch: RouteEpoch,
        last_peer: Option<Arc<Mutex<Option<PeerEndpoint>>>>,
        lookup: F,
    ) -> Result<(
        Vec<EgressTarget>,
        Option<Vec<u8>>,
        ConnectRace,
        Option<(EgressTarget, Result<(BoxStream, PeerEndpoint)>)>,
    )> {
        let started = Instant::now();
        let transport = async {
            let targets = self.egress_targets(host, port).await?;
            if let (Some(slot), Some(first_target)) = (&last_peer, targets.first()) {
                *slot.lock() = Some(first_target.peer(port));
            }
            let address_ms = started.elapsed().as_millis();
            let mut connected = self.race_connect(host, port, targets.clone());
            let first = connected.next(self, route_epoch).await;
            info!(
                "Egress TCP for {host}:{port}: address_ms={address_ms}, ready_ms={}",
                started.elapsed().as_millis()
            );
            Ok::<_, NetError>((targets, connected, first))
        };
        let ech = async {
            let ech = lookup.await;
            info!(
                "Egress ECH for {host}:{port}: ready_ms={}, available={}",
                started.elapsed().as_millis(),
                ech.is_some()
            );
            ech
        };
        let (transport, ech) = tokio::join!(transport, ech);
        let (targets, connected, first) = transport?;
        Ok((targets, ech, connected, first))
    }

    pub(crate) async fn resolve_egress(
        &self,
        host: &str,
        port: u16,
    ) -> Result<(Vec<EgressTarget>, Option<Vec<u8>>)> {
        let started = Instant::now();
        let (targets, ech) =
            tokio::join!(self.egress_targets(host, port), self.ech_config_list(host));
        let targets = targets?;
        info!(
            "Egress resolution for {host}:{port} completed in {}ms (candidates: {}, ECH: {})",
            started.elapsed().as_millis(),
            targets.len(),
            ech.is_some()
        );
        Ok((targets, ech))
    }

    /// 按候选地址依次握手，见 [`Self::connect_with_handshake`]。
    pub(crate) async fn connect_targets<T, F, Fut>(
        &self,
        host: &str,
        port: u16,
        targets: Vec<EgressTarget>,
        ech: Option<Vec<u8>>,
        handshake: F,
    ) -> Result<T>
    where
        F: FnMut(BoxStream, Option<Vec<u8>>) -> Fut,
        Fut: Future<Output = std::result::Result<T, HandshakeFailure>>,
    {
        let route_epoch = self.route_epoch();
        self.connect_ready(
            host,
            port,
            self.race_connect(host, port, targets),
            None,
            ech,
            route_epoch,
            handshake,
        )
        .await
        .map(|connection| connection.value)
    }

    #[allow(clippy::too_many_arguments)]
    async fn connect_ready<T, F, Fut>(
        &self,
        host: &str,
        port: u16,
        connected: ConnectRace,
        first: Option<(EgressTarget, Result<(BoxStream, PeerEndpoint)>)>,
        ech: Option<Vec<u8>>,
        route_epoch: RouteEpoch,
        mut handshake: F,
    ) -> Result<Established<T>>
    where
        F: FnMut(BoxStream, Option<Vec<u8>>) -> Fut,
        Fut: Future<Output = std::result::Result<T, HandshakeFailure>>,
    {
        self.connect_ready_inner(
            host,
            port,
            connected,
            first,
            ech,
            route_epoch,
            true,
            true,
            None,
            None,
            move |stream, ech, _| handshake(stream, ech),
        )
        .await
    }

    #[allow(clippy::too_many_arguments)]
    async fn connect_ready_inner<T, F, Fut>(
        &self,
        host: &str,
        port: u16,
        mut connected: ConnectRace,
        mut first: Option<(EgressTarget, Result<(BoxStream, PeerEndpoint)>)>,
        ech: Option<Vec<u8>>,
        route_epoch: RouteEpoch,
        record_route_success: bool,
        allow_initial_resumption: bool,
        active_ip: Option<Arc<Mutex<Option<IpAddr>>>>,
        last_peer: Option<Arc<Mutex<Option<PeerEndpoint>>>>,
        mut handshake: F,
    ) -> Result<Established<T>>
    where
        F: FnMut(BoxStream, Option<Vec<u8>>, bool) -> Fut,
        Fut: Future<Output = std::result::Result<T, HandshakeFailure>>,
    {
        let started = Instant::now();
        let mut ech = ech;
        let mut ech_retried = false;
        let mut attempt_index = 0usize;
        let mut last_error = None;
        // TCP 并发竞速、TLS 串行：镜像的入站句柄同一时刻只能交给一次握手
        while let Some((target, stream)) = match first.take() {
            Some(first) => Some(first),
            None => connected.next(self, route_epoch).await,
        } {
            let target = &target;
            match stream {
                Ok((stream, peer)) => {
                    let mut stream = Some((stream, peer));
                    let mut attempt_ech = ech.clone();
                    if let (Some(slot), Some(ip)) = (&active_ip, target.direct_ip()) {
                        *slot.lock() = Some(ip);
                    }
                    // 整次建连只接受一次经过认证的 ECH 配置更新。
                    while let Some((ready, peer)) = stream.take() {
                        if let Some(slot) = &last_peer {
                            *slot.lock() = Some(peer.clone());
                        }
                        let attempt_started = Instant::now();
                        let used_ech = attempt_ech.is_some();
                        let resume_session =
                            allow_initial_resumption && attempt_index == 0 && !ech_retried;
                        attempt_index += 1;
                        match handshake(ready, attempt_ech.clone(), resume_session).await {
                            Ok(value) => {
                                info!(
                                    "Egress {host}:{port} via {target} ready in {}ms (handshake {}ms, ECH requested: {used_ech})",
                                    started.elapsed().as_millis(),
                                    attempt_started.elapsed().as_millis()
                                );
                                if record_route_success {
                                    self.record_success(
                                        host,
                                        target,
                                        attempt_started.elapsed(),
                                        route_epoch,
                                    );
                                }
                                return Ok(Established {
                                    value,
                                    peer,
                                    edge: match target {
                                        EgressTarget::Edge(edge) => Some(*edge),
                                        _ => None,
                                    },
                                });
                            }
                            // 优选地址和备用 IP 仍须通过证书校验。拒绝该地址后，用同一校验策略
                            // 尝试其余候选。
                            Err(failure)
                                if !failure.retryable
                                    && !((matches!(target, EgressTarget::Edge(_))
                                        || self.is_bootstrap_target(host, target))
                                        && matches!(&failure.error, NetError::Certificate(_))) =>
                            {
                                if matches!(&failure.error, NetError::Certificate(_)) {
                                    // 证书拒绝以前在记录目标地址之前直接返回，无法对比 Wi-Fi/蜂窝出口。
                                    // 代理场景不输出代理主机或凭据，目标站点地址族也不能猜测。
                                    let (route, peer, family, sticky) = match target {
                                        EgressTarget::Addr { addr, sticky } => (
                                            "direct", addr.to_string(),
                                            if addr.is_ipv4() { "ipv4" } else { "ipv6" }, *sticky,
                                        ),
                                        EgressTarget::Edge(edge) => (
                                            "direct",
                                            edge.addr.to_string(),
                                            if edge.addr.is_ipv4() { "ipv4" } else { "ipv6" },
                                            true,
                                        ),
                                        EgressTarget::Proxy(_) | EgressTarget::PinnedProxy(_, _) => ("proxy", "unknown".into(), "unknown", false),
                                    };
                                    warn!(
                                        event = "egress_tls_rejected", host, port,
                                        route, peerAddr = peer.as_str(), addressFamily = family,
                                        stickyCandidate = sticky, echRequested = used_ech,
                                        error = %failure.error,
                                        "Egress TLS handshake rejected; no retry"
                                    );
                                }
                                return Err(failure.error);
                            }
                            Err(failure) => {
                                warn!(
                                    "Egress TLS to {host}:{port} via {target} failed (ECH requested: {used_ech}): {}",
                                    failure.error
                                );
                                last_error = Some(failure.error);
                                if used_ech
                                    && !ech_retried
                                    && let Some(configs) = failure.ech_retry_configs
                                {
                                    ech_retried = true;
                                    ech = (!configs.is_empty()).then_some(configs);
                                    attempt_ech = ech.clone();
                                    info!(
                                        "Authenticated ECH retry for {host}:{port} (ECH requested: {})",
                                        attempt_ech.is_some()
                                    );
                                    match self.open_target(target, host, port, route_epoch).await {
                                        Ok(retry) => stream = Some(retry),
                                        Err(e) => last_error = Some(e),
                                    }
                                }
                            }
                        }
                    }
                    if let Some(active_ip) = &active_ip {
                        *active_ip.lock() = None;
                    }
                    self.record_failure(host, target, route_epoch);
                }
                Err(e) => {
                    if let Some(slot) = &last_peer {
                        *slot.lock() = Some(target.peer(port));
                    }
                    last_error = Some(e);
                }
            }
        }

        Err(last_error
            .unwrap_or_else(|| NetError::Dns(format!("No reachable upstream for {host}:{port}"))))
    }

    fn backup_targets(
        &self,
        mut targets: Vec<EgressTarget>,
        primary: Option<IpAddr>,
    ) -> Vec<EgressTarget> {
        // 先按当前网络过滤，再排除正在握手的地址，保留仅存的可用候选。
        let has_alternative = has_route_alternative(&targets);
        targets.retain(|t| {
            t.direct_ip()
                .is_none_or(|ip| self.permits_address(ip, has_alternative))
        });
        if let Some(primary) = primary
            && targets
                .iter()
                .any(|t| matches!(t, EgressTarget::Addr { addr, .. } if addr.ip() != primary))
        {
            targets
                .retain(|t| !matches!(t, EgressTarget::Addr { addr, .. } if addr.ip() == primary));
            return arrange_families(
                targets,
                self.route_history.preference,
                !primary.is_ipv6(),
                |t| matches!(t, EgressTarget::Addr { addr, .. } if addr.is_ipv6()),
            );
        }
        targets
    }

    fn race_connect(&self, host: &str, port: u16, targets: Vec<EgressTarget>) -> ConnectRace {
        ConnectRace {
            host: host.to_owned(),
            port,
            has_alternative: has_route_alternative(&targets),
            fallback: match targets.first() {
                Some(EgressTarget::Edge(edge)) => Some(RaceFallback::Edge(edge.addr.ip())),
                // 候选全部来自备用 IP 时，失败后才去问系统 DNS。
                Some(EgressTarget::Addr { .. })
                    if !targets.is_empty()
                        && targets
                            .iter()
                            .all(|target| self.is_bootstrap_target(host, target)) =>
                {
                    Some(RaceFallback::SystemDns(
                        targets.iter().filter_map(EgressTarget::direct_ip).collect(),
                    ))
                }
                _ => None,
            },
            pending: targets.into(),
        }
    }

    /// 候选上游，按优先级排列。
    async fn egress_targets(&self, host: &str, port: u16) -> Result<Vec<EgressTarget>> {
        if let Some(ips) = &self.pinned {
            let proxy = match self.upstream_proxy.clone() {
                Some(proxy) => Some(Arc::new(proxy)),
                None => match system_proxy::choose_async(self.system_proxy.as_ref(), host, port).await {
                    ProxyChoice::Proxy(proxy) => Some(Arc::new(proxy)),
                    ProxyChoice::Direct => None,
                },
            };
            if self.is_edge_probe() && proxy.is_some() {
                return Err(NetError::Proxy("Edge probe host uses a proxy".into()));
            }
            if self.proxy_resolves_host
                && let Some(proxy) = &proxy
            {
                return Ok(vec![EgressTarget::Proxy(proxy.clone())]);
            }
            if ips.is_empty() {
                return Err(NetError::Dns(format!(
                    "No approved direct address for {host}"
                )));
            }
            let mut ips = ips.clone();
            if proxy.is_none() {
                self.ipv6_route().filter_ips(&mut ips, self.route_history.preference);
            }
            let ordered = if proxy.is_some() && self.route_history.preference == IpPreference::Auto
            {
                let start_v6 = ips.first().is_some_and(IpAddr::is_ipv6);
                interleave_families(ips, start_v6)
            } else {
                order_families(ips, None, self.route_history.preference)
            };
            return Ok(ordered
                .into_iter()
                .map(|ip| match &proxy {
                    Some(proxy) => EgressTarget::PinnedProxy(proxy.clone(), ip),
                    None => EgressTarget::Addr {
                        addr: SocketAddr::new(ip, port),
                        sticky: false,
                    },
                })
                .collect());
        }
        // 应用内代理优先：用户显式配置的出口
        if let Some(proxy) = self.upstream_proxy.clone() {
            return Ok(vec![EgressTarget::Proxy(Arc::new(proxy))]);
        }
        // 系统代理：WebView 跟随它，dio 也必须跟随，否则两者出口 IP 不同
        if let ProxyChoice::Proxy(proxy) =
            system_proxy::choose_async(self.system_proxy.as_ref(), host, port).await
        {
            return Ok(vec![EgressTarget::Proxy(Arc::new(proxy))]);
        }

        let addr = |ip: IpAddr, sticky: bool| EgressTarget::Addr {
            addr: SocketAddr::new(ip, port),
            sticky,
        };
        if let Ok(ip) = host.parse::<IpAddr>() {
            return Ok(vec![addr(ip, false)]);
        }
        if let Some(ip) = self.server_ip {
            return Ok(vec![addr(ip, false)]);
        }

        self.touch_edge_select(host);
        if let Some(edge) = self
            .edge_select
            .as_ref()
            .and_then(|select| select.target(host, port))
            && self.permits_address(edge.addr.ip(), true)
        {
            // DNS 只在优选地址失败或 TLS 备用路径启动时查询。
            return Ok(vec![EgressTarget::Edge(edge)]);
        }
        self.dns_egress_targets(host, port).await
    }

    pub(crate) async fn edge_fallback_targets(
        &self,
        host: &str,
        port: u16,
        edge_ip: IpAddr,
    ) -> Result<Vec<EgressTarget>> {
        let mut targets = self.dns_egress_targets(host, port).await?;
        targets.retain(|target| target.direct_ip() != Some(edge_ip));
        Ok(targets)
    }

    async fn dns_egress_targets(&self, host: &str, port: u16) -> Result<Vec<EgressTarget>> {
        let Some(resolver) = self.dns.as_ref() else {
            if let Some(ips) = self.bootstrap_ips(host) {
                let targets = self
                    .route_history
                    .order_system_targets(host, port, ips.to_vec());
                // 当前网络下一个备用 IP 都用不了（例如全是 IPv6 而没有 IPv6 路由）时照旧问系统 DNS。
                if !targets.is_empty() {
                    return Ok(targets);
                }
            }
            let ips = self.system_dns(host, port).await?;
            return Ok(self.route_history.order_system_targets(host, port, ips));
        };

        let ips = match resolver.lookup_ip(host).await {
            Ok(ips) if !ips.is_empty() => ips,
            Ok(_) => {
                warn!("DoH returned no IP for {host}, falling back to system DNS");
                self.system_dns(host, port).await?
            }
            Err(e) => {
                warn!("DoH lookup failed for {host} ({e}), falling back to system DNS");
                self.system_dns(host, port).await?
            }
        };

        // 粘性 IP 排头，其余按 RTT 排序后双协议族交错（RFC 8305），近期失败地址降权至末尾
        Ok(self
            .route_history
            .demote_failed(host, dns_targets(resolver, host, port, ips)))
    }

    /// 备用 IP 全部失败后的候选：系统 DNS 的结果里去掉已经试过的地址。
    async fn bootstrap_fallback_targets(
        &self,
        host: &str,
        port: u16,
        tried: &[IpAddr],
    ) -> Result<Vec<EgressTarget>> {
        warn!("Bootstrap addresses for {host} all failed, falling back to system DNS");
        let mut ips = self.system_dns(host, port).await?;
        ips.retain(|ip| !tried.contains(ip));
        Ok(self.route_history.order_system_targets(host, port, ips))
    }

    async fn system_dns(&self, host: &str, port: u16) -> Result<Vec<IpAddr>> {
        let addrs = tokio::time::timeout(self.timeout, tokio::net::lookup_host((host, port)))
            .await
            .map_err(|_| NetError::Timeout)?
            .map_err(NetError::Io)?;
        let addrs: Vec<_> = addrs.map(|addr| addr.ip()).collect();
        if addrs.is_empty() {
            return Err(NetError::Dns(format!("No IP found for {host}")));
        }
        Ok(addrs)
    }

    pub(crate) fn record_edge(&self, edge: SelectedEdge, success: bool) {
        if let Some(selector) = &self.edge_select {
            selector.record(edge, success);
        }
    }

    fn record_success(
        &self,
        host: &str,
        target: &EgressTarget,
        rtt: Duration,
        route_epoch: RouteEpoch,
    ) {
        if self.is_edge_probe() {
            return;
        }
        if let EgressTarget::Edge(edge) = target {
            self.record_edge(*edge, true);
        }
        if let EgressTarget::Addr { addr, .. } = target {
            self.route_history
                .record_success_for_generation(host, addr.ip(), rtt, route_epoch.local);
            if let (Some(resolver), Some(dns_gen)) = (self.dns.as_ref(), route_epoch.dns) {
                resolver.record_route_success_for_generation(host, addr.ip(), rtt, dns_gen);
            }
        }
    }

    fn record_failure(&self, host: &str, target: &EgressTarget, route_epoch: RouteEpoch) {
        if self.is_edge_probe() {
            return;
        }
        if let EgressTarget::Edge(edge) = target {
            self.record_edge(*edge, false);
        }
        if let EgressTarget::Addr { addr, sticky } = target {
            self.route_history
                .record_failure_for_generation(host, addr.ip(), route_epoch.local);
            if *sticky
                && let (Some(resolver), Some(dns_gen)) = (self.dns.as_ref(), route_epoch.dns)
            {
                resolver.clear_preferred_host_ip_for_generation(host, dns_gen);
            }
        }
    }
}

impl EgressConnector {
    async fn open_target(
        &self,
        target: &EgressTarget,
        host: &str,
        port: u16,
        epoch: RouteEpoch,
    ) -> Result<(BoxStream, PeerEndpoint)> {
        let (proxy, target_host, pinned_target) = match target {
            EgressTarget::Addr { addr, .. } | EgressTarget::Edge(SelectedEdge { addr, .. }) => {
                return self
                    .open_tcp(*addr, epoch)
                    .await
                    .map(|s| (Box::new(s) as BoxStream, PeerEndpoint::direct(*addr)));
            }
            EgressTarget::Proxy(proxy) => (proxy, host.to_owned(), None),
            EgressTarget::PinnedProxy(proxy, ip) => {
                (proxy, ip.to_string(), Some(SocketAddr::new(*ip, port)))
            }
        };
        // 只在本地选择代理服务器的 IP，CONNECT 的目标域名原样交给代理。
        tokio::time::timeout(self.timeout, async {
            let (stream, proxy_addr) = match proxy.host.parse::<IpAddr>() {
                Ok(ip) => {
                    let addr = SocketAddr::new(ip, proxy.port);
                    (self.open_tcp(addr, epoch).await?, addr)
                }
                Err(_) => {
                    let ips = self.system_dns(&proxy.host, proxy.port).await?;
                    self.open_proxy_tcp(proxy, ips, epoch).await?
                }
            };
            let tunnel = establish_tunnel(proxy, &target_host, port, Some(stream)).await?;
            Ok((
                tunnel,
                PeerEndpoint::proxy(proxy_addr.to_string(), pinned_target),
            ))
        })
        .await
        .map_err(|_| NetError::Timeout)?
    }

    async fn open_proxy_tcp(
        &self,
        proxy: &UpstreamProxyConfig,
        ips: Vec<IpAddr>,
        epoch: RouteEpoch,
    ) -> Result<(TcpStream, SocketAddr)> {
        // 代理监听地址按端口独立记忆，与目标站点的 TLS 路由记录隔离。
        let key = format!("{}:{}", RouteHistory::normalize(&proxy.host), proxy.port);
        let (ips, _) = self.route_history.order_system_ips(&key, ips);
        let has_alternative = ips.iter().any(|ip| !requires_ipv6_route(*ip));
        let (ip, result) = crate::address_race::race(
            &mut ips.into(),
            |ip| self.permits_address(*ip, has_alternative),
            |ip| {
                let key = &key;
                async move {
                    let started = Instant::now();
                    let result = self.open_tcp(SocketAddr::new(ip, proxy.port), epoch).await;
                    match &result {
                        Ok(_) => self.route_history.record_success_for_generation(
                            key,
                            ip,
                            started.elapsed(),
                            epoch.local,
                        ),
                        Err(_) => {
                            self.route_history
                                .record_failure_for_generation(key, ip, epoch.local)
                        }
                    }
                    result
                }
            },
        )
        .await
        .ok_or_else(|| NetError::Dns("No proxy server address".into()))?;
        Ok((result?, SocketAddr::new(ip, proxy.port)))
    }

    async fn open_tcp(&self, addr: SocketAddr, epoch: RouteEpoch) -> Result<TcpStream> {
        let timeout = self.probe_timeouts.map_or(TCP_TIMEOUT, |(tcp, _)| tcp);
        let result = tokio::time::timeout(timeout, TcpStream::connect(addr))
            .await
            .map_err(|_| NetError::Timeout)?;
        match result {
            Ok(stream) => {
                configure_client_socket(&stream);
                Ok(stream)
            }
            Err(error) => {
                self.ipv6_route()
                    .record_error(addr.ip(), &error, epoch.ipv6);
                Err(error.into())
            }
        }
    }
}

/// 双协议族交错（RFC 8305）：首选族一个、另一族一个，轮流排列。
/// 某一族整体不通时，不必把它的地址全试完才轮到另一族。
fn dns_targets(
    resolver: &DnsResolver,
    host: &str,
    port: u16,
    ips: Vec<IpAddr>,
) -> Vec<EgressTarget> {
    // DNS 答案已改变时不再优先尝试旧地址；粘性地址之后先试另一协议族。
    let sticky = resolver.preferred_host_ip_for_addrs(host, &ips);
    let mut ordered = resolver.order_addrs_by_rtt(ips);
    resolver
        .ipv6
        .filter_ips(&mut ordered, resolver.ip_preference);
    let sticky = sticky.filter(|ip| ordered.contains(ip));
    order_families(ordered, sticky, resolver.ip_preference)
        .into_iter()
        .map(|ip| EgressTarget::Addr {
            addr: SocketAddr::new(ip, port),
            sticky: Some(ip) == sticky,
        })
        .collect()
}

pub(crate) fn order_families(
    mut ips: Vec<IpAddr>,
    sticky: Option<IpAddr>,
    preference: IpPreference,
) -> Vec<IpAddr> {
    let start_v6 = sticky.is_none_or(|ip| ip.is_ipv6());
    if let Some(ip) = sticky {
        ips.retain(|addr| *addr != ip);
        ips.insert(0, ip);
    }
    arrange_families(ips, preference, start_v6, IpAddr::is_ipv6)
}

fn interleave_families(addrs: Vec<IpAddr>, prefer_ipv6: bool) -> Vec<IpAddr> {
    arrange_families(addrs, IpPreference::Auto, prefer_ipv6, IpAddr::is_ipv6)
}

fn arrange_families<T>(
    items: Vec<T>,
    preference: IpPreference,
    start_v6: bool,
    is_v6: impl Fn(&T) -> bool,
) -> Vec<T> {
    let (v6, v4): (Vec<_>, Vec<_>) = items.into_iter().partition(is_v6);
    if preference == IpPreference::PreferIpv4 {
        return v4.into_iter().chain(v6).collect();
    }
    let (preferred, other) = if start_v6 { (v6, v4) } else { (v4, v6) };
    let mut interleaved = Vec::with_capacity(preferred.len() + other.len());
    let (mut preferred, mut other) = (preferred.into_iter(), other.into_iter());
    loop {
        match (preferred.next(), other.next()) {
            (None, None) => break,
            (first, second) => interleaved.extend(first.into_iter().chain(second)),
        }
    }
    interleaved
}

fn has_route_alternative(targets: &[EgressTarget]) -> bool {
    targets
        .iter()
        .filter_map(EgressTarget::direct_ip)
        .any(|ip| !requires_ipv6_route(ip))
}

#[allow(
    clippy::result_large_err,
    reason = "沿用主路径和备用连接的结构化出站错误"
)]
async fn race_client_handshakes<T>(
    primary: impl Future<Output = Result<T>>,
    backup: impl Future<Output = Result<T>>,
    backup_started: &AtomicBool,
    edge_route: bool,
    on_backup_win: impl FnOnce(),
) -> Result<T> {
    tokio::pin!(primary, backup);
    tokio::select! {
        result = &mut primary => match result {
            Ok(value) => Ok(value),
            Err(error @ (NetError::Certificate(_) | NetError::Cancelled)) => Err(error),
            // 备用已启动，主路径普通失败时仍可等待备用验证完成。
            Err(error) if backup_started.load(AtomicOrdering::Relaxed) => {
                backup.await.map_err(|_| error)
            }
            Err(error) => Err(error),
        },
        result = &mut backup => match result {
            Ok(value) => {
                on_backup_win();
                Ok(value)
            }
            Err(error @ NetError::Cancelled) => Err(error),
            Err(error @ NetError::Certificate(_)) if !edge_route => Err(error),
            // DNS 备用的证书拒绝只结束这条连接，主路径仍受整次建连截止时间约束。
            Err(_) => primary.await,
        },
    }
}

fn attach_last_peer(error: NetError, last_peer: &Mutex<Option<PeerEndpoint>>) -> NetError {
    match last_peer.lock().clone() {
        Some(peer) => error.with_peer(peer),
        None => error,
    }
}

/// 每次成功交付时只保留待选地址，TLS 重试再启动下一轮。
/// 首批候选全部失败后再取的后备候选。
enum RaceFallback {
    /// 优选地址失败后查 DNS，结果里排除该地址
    Edge(IpAddr),
    /// 备用 IP 全部失败后问系统 DNS，结果里排除已经试过的地址
    SystemDns(Vec<IpAddr>),
}

struct ConnectRace {
    host: String,
    port: u16,
    has_alternative: bool,
    fallback: Option<RaceFallback>,
    pending: VecDeque<EgressTarget>,
}

impl ConnectRace {
    async fn next(
        &mut self,
        connector: &EgressConnector,
        epoch: RouteEpoch,
    ) -> Option<(EgressTarget, Result<(BoxStream, PeerEndpoint)>)> {
        if self.pending.is_empty()
            && let Some(fallback) = self.fallback.take()
        {
            let targets = match fallback {
                RaceFallback::Edge(edge_ip) => {
                    connector
                        .edge_fallback_targets(&self.host, self.port, edge_ip)
                        .await
                }
                RaceFallback::SystemDns(tried) => {
                    connector
                        .bootstrap_fallback_targets(&self.host, self.port, &tried)
                        .await
                }
            }
            .ok()?;
            self.has_alternative = has_route_alternative(&targets);
            self.pending = targets.into();
        }
        let host = self.host.as_str();
        let port = self.port;
        let has_alternative = self.has_alternative;
        crate::address_race::race(
            &mut self.pending,
            |t| {
                t.direct_ip()
                    .is_none_or(|ip| connector.permits_address(ip, has_alternative))
            },
            |target| async move {
                let result = connector.open_target(&target, host, port, epoch).await;
                if let Err(error) = &result {
                    if target.should_warn_tcp_failure(error) {
                        warn!("Egress TCP to {host}:{port} via {target} failed: {error}");
                    }
                    connector.record_failure(host, &target, epoch);
                }
                result
            },
        )
        .await
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    #[tokio::test]
    async fn edge_selection_precedes_dns_but_yields_to_pins_proxies_and_server_ip() {
        let host = "covered.example";
        let ip: IpAddr = "104.18.1.2".parse().unwrap();
        let selected = crate::edge_select::test_selector(true);
        selected.install_test_winner(&[host], ip);
        let egress = connector().with_edge_select(selected.clone());
        let targets = egress.egress_targets(host, 443).await.unwrap();
        assert!(matches!(targets.as_slice(), [EgressTarget::Edge(edge)] if edge.addr.ip() == ip));

        let pinned: IpAddr = "192.0.2.1".parse().unwrap();
        let egress = connector()
            .with_pins(vec![pinned])
            .with_edge_select(selected.clone());
        assert_eq!(
            egress.egress_targets(host, 443).await.unwrap()[0].direct_ip(),
            Some(pinned)
        );

        let proxy = UpstreamProxyConfig {
            protocol: "http".to_owned(),
            host: "127.0.0.1".to_owned(),
            port: 8080,
            username: None,
            password: None,
            cipher: None,
        };
        for (app, system) in [(Some(proxy.clone()), None), (None, Some(proxy))] {
            let egress = EgressConnector::new(None, app, system, None, Duration::from_secs(5))
                .with_edge_select(selected.clone());
            assert!(matches!(
                egress.egress_targets(host, 443).await.unwrap().as_slice(),
                [EgressTarget::Proxy(_)]
            ));
        }

        let egress =
            EgressConnector::new(None, None, None, Some("192.0.2.1"), Duration::from_secs(5))
                .with_edge_select(selected);
        assert_eq!(
            egress.egress_targets(host, 443).await.unwrap()[0].direct_ip(),
            Some(pinned)
        );
    }

    #[tokio::test]
    async fn unavailable_ipv6_filters_edge_in_auto_but_not_prefer_ipv6() {
        let selector = crate::edge_select::test_selector(true);
        let edge_ip = "2606:4700::6812:1".parse().unwrap();
        selector.install_test_winner(&["localhost"], edge_ip);
        let ipv6 = Arc::new(Ipv6Route::default());
        ipv6.set_test_result(false);

        let auto = connector()
            .with_edge_select(selector.clone())
            .with_ip_policy(IpPreference::Auto, ipv6.clone());
        let dns = auto.egress_targets("localhost", 443).await.unwrap();
        assert!(!dns.is_empty());
        assert!(
            dns.iter()
                .all(|target| matches!(target, EgressTarget::Addr { .. }))
        );

        let prefer = connector()
            .with_edge_select(selector)
            .with_ip_policy(IpPreference::PreferIpv6, ipv6);
        let selected = prefer.egress_targets("localhost", 443).await.unwrap();
        assert!(
            matches!(selected.as_slice(), [EgressTarget::Edge(edge)] if edge.addr.ip() == edge_ip)
        );
    }

    #[tokio::test]
    async fn edge_certificate_rejection_falls_back_to_dns_and_keeps_ech() {
        let winner = TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
        let addr = winner.local_addr().unwrap();
        let dns = TcpListener::bind(("::1", addr.port())).await.unwrap();
        let selector = crate::edge_select::test_selector(true);
        selector.install_test_winner(&["localhost"], addr.ip());
        let egress = connector().with_edge_select(selector);
        let targets = egress
            .egress_targets("localhost", addr.port())
            .await
            .unwrap();
        let servers = tokio::spawn(async move {
            let (mut first, _) = winner.accept().await.unwrap();
            first.write_all(b"x").await.unwrap();
            let (mut second, _) = dns.accept().await.unwrap();
            second.write_all(b"!").await.unwrap();
        });
        egress
            .connect_targets(
                "localhost",
                addr.port(),
                targets,
                Some(vec![1, 2, 3]),
                |mut stream, ech| async move {
                    assert_eq!(ech, Some(vec![1, 2, 3]));
                    let byte = stream.read_u8().await.unwrap();
                    if byte == b'!' {
                        Ok(())
                    } else {
                        Err(HandshakeFailure::abort(NetError::Certificate(
                            "synthetic edge failure".into(),
                        )))
                    }
                },
            )
            .await
            .unwrap();
        servers.await.unwrap();
    }

    fn bootstrap(host: &str, ips: &[&str]) -> HashMap<String, Vec<IpAddr>> {
        HashMap::from([(
            host.to_owned(),
            ips.iter().map(|ip| ip.parse().unwrap()).collect(),
        )])
    }

    fn direct_ips(targets: &[EgressTarget]) -> Vec<IpAddr> {
        targets.iter().filter_map(EgressTarget::direct_ip).collect()
    }

    /// 配了备用 IP 的域名不问系统 DNS：这个域名系统 DNS 根本解析不了，仍能拿到候选。
    #[tokio::test]
    async fn bootstrap_addresses_replace_system_dns_for_their_host_only() {
        let host = "doh-bootstrap.invalid";
        let egress =
            connector().with_bootstrap_ips(bootstrap("DoH-Bootstrap.Invalid", &["192.0.2.1", "192.0.2.2"]));
        let targets = egress.egress_targets(host, 443).await.unwrap();
        assert!(
            targets
                .iter()
                .all(|target| matches!(target, EgressTarget::Addr { addr, .. } if addr.port() == 443))
        );
        let expected: Vec<IpAddr> = vec!["192.0.2.1".parse().unwrap(), "192.0.2.2".parse().unwrap()];
        assert_eq!(direct_ips(&targets), expected);

        // 没配的域名照旧走系统 DNS。
        let other = egress.egress_targets("localhost", 443).await.unwrap();
        assert!(!other.is_empty());
        assert!(direct_ips(&other).iter().all(|ip| !expected.contains(ip)));
        assert!(connector().egress_targets(host, 443).await.is_err());
    }

    /// 备用 IP 的选用沿用线路记忆：失败过的排到后面，网络切换清掉记忆后恢复原顺序。
    #[tokio::test]
    async fn bootstrap_order_follows_route_history_and_resets_on_network_switch() {
        let host = "doh-bootstrap.invalid";
        let first: IpAddr = "192.0.2.1".parse().unwrap();
        let second: IpAddr = "192.0.2.2".parse().unwrap();
        let egress = connector().with_bootstrap_ips(bootstrap(host, &["192.0.2.1", "192.0.2.2"]));
        assert_eq!(
            direct_ips(&egress.egress_targets(host, 443).await.unwrap()),
            [first, second]
        );

        egress.route_history.record_failure(host, first);
        assert_eq!(
            direct_ips(&egress.egress_targets(host, 443).await.unwrap()),
            [second, first]
        );

        egress.clear_route_history();
        assert_eq!(
            direct_ips(&egress.egress_targets(host, 443).await.unwrap()),
            [first, second]
        );
    }

    /// 备用 IP 仍按域名校验证书；被拒后不终止，回到系统 DNS 给出的其余地址。
    #[tokio::test]
    async fn bootstrap_rejection_falls_back_to_system_dns_without_retrying_tried_addresses() {
        let bootstrap_peer = TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
        let addr = bootstrap_peer.local_addr().unwrap();
        let system_peer = TcpListener::bind(("::1", addr.port())).await.unwrap();
        let egress = connector().with_bootstrap_ips(bootstrap("localhost", &["127.0.0.1"]));
        let targets = egress
            .egress_targets("localhost", addr.port())
            .await
            .unwrap();
        assert_eq!(direct_ips(&targets), [addr.ip()]);

        let servers = tokio::spawn(async move {
            let (mut first, _) = bootstrap_peer.accept().await.unwrap();
            first.write_all(b"x").await.unwrap();
            let (mut second, _) = system_peer.accept().await.unwrap();
            second.write_all(b"!").await.unwrap();
            // 已经试过的备用地址不会被系统 DNS 的结果带回来再连一次。
            assert!(
                tokio::time::timeout(Duration::from_millis(200), bootstrap_peer.accept())
                    .await
                    .is_err()
            );
        });
        egress
            .connect_targets(
                "localhost",
                addr.port(),
                targets,
                None,
                |mut stream, _| async move {
                    let byte = stream.read_u8().await.unwrap();
                    if byte == b'!' {
                        Ok(())
                    } else {
                        Err(HandshakeFailure::abort(NetError::Certificate(
                            "synthetic bootstrap certificate mismatch".into(),
                        )))
                    }
                },
            )
            .await
            .unwrap();
        servers.await.unwrap();
    }

    /// 没配备用 IP 的普通地址被证书拒绝时仍然立即终止，不因为这次改动变松。
    #[tokio::test]
    async fn certificate_rejection_without_bootstrap_still_aborts() {
        let peer = TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
        let addr = peer.local_addr().unwrap();
        let egress = connector();
        let targets = vec![EgressTarget::Addr { addr, sticky: false }];
        let server = tokio::spawn(async move {
            let (mut stream, _) = peer.accept().await.unwrap();
            stream.write_all(b"x").await.unwrap();
        });
        let result = egress
            .connect_targets("localhost", addr.port(), targets, None, |mut stream, _| async move {
                stream.read_u8().await.unwrap();
                Err::<(), _>(HandshakeFailure::abort(NetError::Certificate(
                    "synthetic certificate mismatch".into(),
                )))
            })
            .await;
        assert!(matches!(result, Err(NetError::Certificate(_))));
        server.await.unwrap();
    }

    #[tokio::test]
    async fn dns_backup_certificate_rejection_allows_pending_edge_handshake_to_succeed() {
        for edge_route in [true, false] {
            let (rejected, wait) = tokio::sync::oneshot::channel();
            let result = connector()
                .with_budget(
                    "example.com",
                    443,
                    race_client_handshakes(
                        async {
                            wait.await.unwrap();
                            Ok(200)
                        },
                        async {
                            rejected.send(()).unwrap();
                            Err(NetError::Certificate("备用证书不受信任".into()))
                        },
                        &AtomicBool::new(true),
                        edge_route,
                        || panic!("证书校验失败的连接不能胜出"),
                    ),
                )
                .await;
            if edge_route {
                assert_eq!(result.unwrap(), 200);
            } else {
                assert!(matches!(result, Err(NetError::Certificate(_))));
            }
        }

        let egress = EgressConnector::new(None, None, None, None, Duration::from_millis(30));
        let result = egress
            .with_budget(
                "example.com",
                443,
                race_client_handshakes(
                    std::future::pending::<Result<()>>(),
                    std::future::ready(Err(NetError::Certificate("备用证书不受信任".into()))),
                    &AtomicBool::new(true),
                    true,
                    || panic!("证书校验失败的连接不能胜出"),
                ),
            )
            .await;
        assert!(matches!(result, Err(NetError::Timeout)));
    }

    #[tokio::test]
    async fn probe_handshake_feedback_cannot_change_business_route_memory() {
        let host = "example.com";
        let business_ip = IpAddr::from([104, 18, 1, 1]);
        let probe_ip = IpAddr::from([104, 18, 1, 2]);
        let dns = Arc::new(
            DnsResolver::new(
                "https://1.1.1.1/dns-query",
                None,
                IpPreference::Auto,
                None,
                None,
            )
            .await
            .unwrap(),
        );
        let egress =
            || EgressConnector::new(Some(dns.clone()), None, None, None, Duration::from_secs(5));
        let business = egress();
        let probe = egress()
            .with_pins(vec![probe_ip])
            .with_probe_timeouts(Duration::from_secs(2), Duration::from_secs(3));
        let rtt = Duration::from_millis(25);
        let business_target = EgressTarget::Addr {
            addr: (business_ip, 443).into(),
            sticky: true,
        };
        let probe_target = EgressTarget::Addr {
            addr: (probe_ip, 443).into(),
            sticky: false,
        };
        business.record_success(host, &business_target, rtt, business.route_epoch());

        // 测速的 HTTP 响应尚未验证时，TLS 成功就会到达这里。
        probe.record_success(host, &probe_target, rtt, probe.route_epoch());
        assert_eq!(dns.preferred_host_ip(host), Some(business_ip));
        probe.record_failure(host, &business_target, probe.route_epoch());
        assert_eq!(dns.preferred_host_ip(host), Some(business_ip));
        assert_eq!(probe.route_history.preferred_ip(host), None);
        assert!(probe.route_history.state.read().failed.is_empty());
    }

    #[tokio::test]
    async fn tcp_starts_while_ech_is_pending() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let (ready, wait) = tokio::sync::oneshot::channel();
        let server = tokio::spawn(async move {
            let (stream, _) = tokio::time::timeout(Duration::from_millis(300), listener.accept())
                .await
                .expect("TCP must not wait for ECH")
                .unwrap();
            ready.send(()).unwrap();
            stream
        });
        let egress = connector();
        let result = egress
            .prepare_egress_with_ech("127.0.0.1", port, egress.route_epoch(), None, async {
                wait.await.unwrap();
                Some(vec![1, 2, 3])
            })
            .await
            .unwrap();
        assert_eq!(result.1, Some(vec![1, 2, 3]));
        assert!(result.3.unwrap().1.is_ok());
        drop(server.await.unwrap());
    }

    #[tokio::test]
    async fn sticky_addresses_must_still_be_in_dns_and_alternate_families() {
        let resolver = DnsResolver::new(
            "https://127.0.0.1/dns-query",
            None,
            IpPreference::PreferIpv6,
            None,
            None,
        )
        .await
        .unwrap();
        let v4a: IpAddr = "192.0.2.1".parse().unwrap();
        let v4b: IpAddr = "192.0.2.2".parse().unwrap();
        let v6: IpAddr = "2001:db8::1".parse().unwrap();
        resolver.record_host_success("example.com", v4a);
        let addresses = |targets: Vec<EgressTarget>| {
            targets
                .into_iter()
                .map(|target| match target {
                    EgressTarget::Addr { addr, .. } => addr.ip(),
                    _ => panic!("direct addresses expected"),
                })
                .collect::<Vec<_>>()
        };
        assert_eq!(
            addresses(dns_targets(
                &resolver,
                "example.com",
                443,
                vec![v4a, v4b, v6]
            )),
            vec![v4a, v6, v4b]
        );
        assert_eq!(
            addresses(dns_targets(&resolver, "example.com", 443, vec![v4b, v6])),
            vec![v6, v4b]
        );
        assert!(resolver.preferred_host_ip("example.com").is_none());
    }

    fn connector() -> EgressConnector {
        EgressConnector::new(None, None, None, None, Duration::from_secs(5))
    }

    /// 模拟上游：`good` 为真时回一个字节（视为握手成功），否则接受后立即断开
    /// （TCP 通、TLS 被掐，正是大陆网络下常见的形态）。
    async fn upstream(good: bool) -> EgressTarget {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            loop {
                let Ok((mut stream, _)) = listener.accept().await else {
                    return;
                };
                if good {
                    let _ = stream.write_all(b"!").await;
                }
            }
        });
        EgressTarget::Addr {
            addr,
            sticky: false,
        }
    }

    async fn read_marker(mut stream: BoxStream) -> std::result::Result<(), HandshakeFailure> {
        let mut byte = [0u8; 1];
        match stream.read(&mut byte).await {
            Ok(1) => Ok(()),
            _ => Err(HandshakeFailure::retry(NetError::Proxy("reset".into()))),
        }
    }

    #[tokio::test]
    async fn client_backup_bypasses_stalled_handshake() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let server = tokio::spawn(async move {
            while let Ok((mut stream, _)) = listener.accept().await {
                use tokio::io::AsyncWriteExt;
                let _ = stream.write_all(b"ok").await;
            }
        });
        let calls = Arc::new(AtomicUsize::new(0));
        let seen = calls.clone();
        let resumed_flags = Arc::new(Mutex::new(Vec::new()));
        let seen_resumed = resumed_flags.clone();
        let egress = connector();
        tokio::time::timeout(
            CLIENT_TLS_BACKUP_DELAY + Duration::from_secs(1),
            egress.connect_client("127.0.0.1", port, move |stream, _, resume_session| {
                let first = seen.fetch_add(1, Ordering::Relaxed) == 0;
                seen_resumed.lock().push(resume_session);
                async move {
                    if first {
                        tokio::time::sleep(Duration::from_secs(30)).await;
                    }
                    read_marker(stream).await
                }
            }),
        )
        .await
        .expect("备用握手应绕过慢握手")
        .unwrap();
        assert_eq!(calls.load(Ordering::Relaxed), 2);
        assert_eq!(
            *resumed_flags.lock(),
            vec![true, false],
            "首次主握手允许复用票据，备用握手必须跳过 PSK 走完整握手"
        );
        server.abort();
    }

    #[tokio::test]
    async fn client_handshake_within_backup_delay_is_not_duplicated() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        let good = upstream(true).await;
        let EgressTarget::Addr { addr, .. } = good else {
            unreachable!()
        };
        let calls = Arc::new(AtomicUsize::new(0));
        let seen = calls.clone();
        // 高 RTT 网络下的正常握手：慢，但没到备用阈值
        connector()
            .connect_client("127.0.0.1", addr.port(), move |stream, _, resume_session| {
                seen.fetch_add(1, Ordering::Relaxed);
                assert!(resume_session);
                async move {
                    tokio::time::sleep(Duration::from_millis(600)).await;
                    read_marker(stream).await
                }
            })
            .await
            .unwrap();
        assert_eq!(calls.load(Ordering::Relaxed), 1, "不该为正常握手起备用");
    }

    #[tokio::test]
    async fn certificate_failure_aborts_an_already_running_backup() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        let EgressTarget::Addr { addr, .. } = upstream(true).await else {
            unreachable!()
        };
        let calls = Arc::new(AtomicUsize::new(0));
        let seen = calls.clone();
        let result: Result<()> = tokio::time::timeout(
            Duration::from_secs(3),
            connector().connect_client("127.0.0.1", addr.port(), move |stream, _, _| {
                let first = seen.fetch_add(1, Ordering::Relaxed) == 0;
                async move {
                    let _stream = stream;
                    if first {
                        tokio::time::sleep(CLIENT_TLS_BACKUP_DELAY + Duration::from_millis(100))
                            .await;
                        Err(HandshakeFailure::retry(NetError::Certificate(
                            "untrusted".into(),
                        )))
                    } else {
                        std::future::pending().await
                    }
                }
            }),
        )
        .await
        .expect("不能在证书失败后继续等备用超时");
        assert!(matches!(result, Err(NetError::Certificate(_))));
        assert_eq!(calls.load(Ordering::Relaxed), 2);
    }

    #[tokio::test]
    async fn total_budget_cancels_stalled_handshake_and_closes_socket() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let server = tokio::spawn(async move {
            let (mut socket, _) = listener.accept().await.unwrap();
            let mut byte = [0];
            socket.read(&mut byte).await.unwrap()
        });
        let mut connector = connector();
        connector.timeout = Duration::from_millis(100);
        let result: Result<()> = connector
            .connect_client("127.0.0.1", port, |stream, _, _| async move {
                let _held = stream;
                std::future::pending().await
            })
            .await;
        assert!(matches!(result, Err(NetError::Timeout)));
        assert_eq!(
            tokio::time::timeout(Duration::from_secs(1), server)
                .await
                .unwrap()
                .unwrap(),
            0,
            "截止必须关闭 socket，不能只向调用方报告超时"
        );
    }

    #[tokio::test]
    async fn total_budget_includes_pending_ech_and_releases_ready_tcp() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let server = tokio::spawn(async move {
            let (mut socket, _) = listener.accept().await.unwrap();
            socket.read(&mut [0]).await.unwrap()
        });
        let mut connector = connector();
        connector.timeout = Duration::from_millis(100);
        let result = connector
            .with_budget(
                "127.0.0.1",
                port,
                connector.prepare_egress_with_ech(
                    "127.0.0.1",
                    port,
                    connector.route_epoch(),
                    None,
                    std::future::pending(),
                ),
            )
            .await;
        assert!(matches!(result, Err(NetError::Timeout)));
        assert_eq!(
            tokio::time::timeout(Duration::from_secs(1), server)
                .await
                .unwrap()
                .unwrap(),
            0
        );
    }

    #[tokio::test]
    async fn backup_shares_primary_deadline_and_both_sockets_close() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let server = tokio::spawn(async move {
            let (mut primary, _) = listener.accept().await.unwrap();
            let (mut backup, _) = listener.accept().await.unwrap();
            let mut a_buf = [0];
            let mut b_buf = [0];
            let (a, b) = tokio::join!(primary.read(&mut a_buf), backup.read(&mut b_buf));
            (a.unwrap(), b.unwrap())
        });
        let mut connector = connector();
        connector.timeout = CLIENT_TLS_BACKUP_DELAY + Duration::from_millis(200);
        let start = Instant::now();
        let result: Result<()> = connector
            .connect_client("127.0.0.1", port, |stream, _, _| async move {
                let _held = stream;
                std::future::pending().await
            })
            .await;
        assert!(matches!(result, Err(NetError::Timeout)));
        assert!(start.elapsed() < connector.timeout + Duration::from_millis(500));
        assert_eq!(
            tokio::time::timeout(Duration::from_secs(1), server)
                .await
                .unwrap()
                .unwrap(),
            (0, 0)
        );
    }

    #[tokio::test]
    async fn certificate_failure_does_not_try_another_address_or_remove_ech() {
        let good = upstream(true).await;
        let mut attempts = 0;
        let result: Result<()> = connector()
            .connect_targets(
                "example.com",
                443,
                vec![good.clone(), good],
                Some(vec![1]),
                |_, ech| {
                    attempts += 1;
                    assert!(ech.is_some());
                    async {
                        Err(HandshakeFailure::retry(NetError::Certificate(
                            "untrusted".into(),
                        )))
                    }
                },
            )
            .await;
        assert!(matches!(result, Err(NetError::Certificate(_))));
        assert_eq!(attempts, 1);
    }

    #[tokio::test]
    async fn falls_through_to_next_address_after_tls_stage_reset() {
        let bad = upstream(false).await;
        let good = upstream(true).await;
        let mut attempts = 0;
        connector()
            .connect_targets("example.com", 443, vec![bad, good], None, |stream, _| {
                attempts += 1;
                read_marker(stream)
            })
            .await
            .expect("second address should succeed");
        assert_eq!(attempts, 2);
    }

    #[tokio::test]
    async fn authenticated_empty_ech_retry_is_call_local() {
        let good = upstream(true).await;
        let connector = connector();
        let mut seen = Vec::new();
        connector
            .connect_targets(
                "example.com",
                443,
                vec![good.clone()],
                Some(vec![1]),
                |stream, ech| {
                    seen.push(ech.is_some());
                    async move {
                        if ech.is_some() {
                            return Err(HandshakeFailure::authenticated_ech_retry(Vec::new()));
                        }
                        read_marker(stream).await
                    }
                },
            )
            .await
            .expect("plain retry should succeed");
        assert_eq!(seen, [true, false]);
        // 服务器的本次禁用指示不变成跨请求、跨网络的猜测性降级缓存。
        let mut seen = Vec::new();
        connector
            .connect_targets(
                "example.com",
                443,
                vec![good.clone()],
                Some(vec![1]),
                |stream, ech| {
                    seen.push(ech.is_some());
                    read_marker(stream)
                },
            )
            .await
            .unwrap();
        assert_eq!(seen, [true]);
    }

    #[tokio::test]
    async fn transport_failure_keeps_ech_on_the_next_address() {
        let first = upstream(true).await;
        let second = upstream(true).await;
        let mut seen = Vec::new();
        connector()
            .connect_targets(
                "example.com",
                443,
                vec![first, second],
                Some(vec![1]),
                |stream, ech| {
                    seen.push(ech);
                    let first = seen.len() == 1;
                    async move {
                        if first {
                            Err(HandshakeFailure::retry(NetError::Timeout))
                        } else {
                            read_marker(stream).await
                        }
                    }
                },
            )
            .await
            .unwrap();
        assert_eq!(seen, [Some(vec![1]), Some(vec![1])]);
    }

    #[tokio::test]
    async fn authenticated_ech_retry_config_is_applied_once() {
        let target = upstream(true).await;
        let mut seen = Vec::new();
        let result: Result<()> = connector()
            .connect_targets("example.com", 443, vec![target], Some(vec![1]), |_, ech| {
                seen.push(ech);
                async { Err(HandshakeFailure::authenticated_ech_retry(vec![2])) }
            })
            .await;
        assert!(result.is_err());
        assert_eq!(seen, [Some(vec![1]), Some(vec![2])]);
    }

    #[tokio::test]
    async fn abort_stops_without_trying_other_addresses() {
        let good = upstream(true).await;
        let mut attempts = 0;
        let result: Result<()> = connector()
            .connect_targets(
                "example.com",
                443,
                vec![good.clone(), good],
                None,
                |_, _| {
                    attempts += 1;
                    async {
                        Err(HandshakeFailure::abort(NetError::Proxy(
                            "client gone".into(),
                        )))
                    }
                },
            )
            .await;
        assert!(result.is_err());
        assert_eq!(attempts, 1);
    }

    /// 接受连接但永不回应的监听端口。作为 HTTP 代理时，CONNECT 响应永远等不到，
    /// 以此模拟「连接卡住」——不可路由地址在本机不可靠（TUN 设备会直接接受）。
    async fn silent_listener() -> EgressTarget {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            let mut held = Vec::new();
            while let Ok((stream, _)) = listener.accept().await {
                held.push(stream);
            }
        });
        EgressTarget::Proxy(Arc::new(UpstreamProxyConfig {
            protocol: "http".to_owned(),
            host: addr.ip().to_string(),
            port: addr.port(),
            username: None,
            password: None,
            cipher: None,
        }))
    }

    #[tokio::test]
    async fn pinned_plugin_proxy_uses_only_approved_addresses() {
        let EgressTarget::Proxy(proxy) = silent_listener().await else {
            unreachable!()
        };
        let ips: Vec<IpAddr> = ["1.1.1.1", "2606:4700:4700::1111"]
            .map(|s| s.parse().unwrap())
            .into();
        let connector = EgressConnector::new(
            None,
            Some((*proxy).clone()),
            None,
            Some("127.0.0.1"),
            TCP_TIMEOUT,
        )
        .with_pins(ips.clone());
        let targets = connector
            .egress_targets("service.example", 443)
            .await
            .unwrap();
        let actual: Vec<_> = targets
            .into_iter()
            .map(|t| match t {
                EgressTarget::PinnedProxy(p, ip) if p.port == proxy.port => ip,
                _ => panic!("插件应通过指定代理连接已校验的 IP"),
            })
            .collect();
        assert_eq!(actual, ips);
    }

    #[tokio::test]
    async fn plugin_proxy_receives_original_hostname_even_without_local_addresses() {
        for use_system_proxy in [false, true] {
            let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
            let proxy = UpstreamProxyConfig {
                protocol: "http".into(),
                host: "localhost".into(),
                port: listener.local_addr().unwrap().port(),
                username: None,
                password: None,
                cipher: None,
            };
            let listener_port = proxy.port;
            let server = tokio::spawn(async move {
                let (mut stream, _) = listener.accept().await.unwrap();
                let mut header = Vec::new();
                while !header.ends_with(b"\r\n\r\n") {
                    header.push(stream.read_u8().await.unwrap());
                }
                assert!(header.starts_with(b"CONNECT service.example:443 HTTP/1.1\r\n"));
                stream
                    .write_all(b"HTTP/1.1 200 Connection Established\r\n\r\n")
                    .await
                    .unwrap();
            });
            let connector = EgressConnector::new(
                None,
                (!use_system_proxy).then(|| proxy.clone()),
                use_system_proxy.then_some(proxy),
                None,
                TCP_TIMEOUT,
            )
            .with_pins(Vec::new())
            .with_proxy_resolution(true);
            let targets = connector
                .egress_targets("service.example", 443)
                .await
                .unwrap();
            assert_eq!(targets.len(), 1);
            assert!(matches!(targets[0], EgressTarget::Proxy(_)));
            connector
                .open_target(&targets[0], "service.example", 443, connector.route_epoch())
                .await
                .unwrap();
            assert_eq!(
                connector
                    .route_history
                    .preferred_ip(&format!("localhost:{}", listener_port)),
                Some("127.0.0.1".parse().unwrap()),
            );
            server.await.unwrap();
        }
    }

    #[tokio::test]
    async fn plugin_direct_keeps_fake_ip_candidates_and_rejects_empty_addresses() {
        let addresses: Vec<IpAddr> = ["2001:2::6", "198.18.0.6", "2606:4700::1111"]
            .map(|s| s.parse().unwrap())
            .into();
        let connector = EgressConnector::new(None, None, None, None, TCP_TIMEOUT)
            .with_pins(addresses.clone())
            .with_proxy_resolution(true);
        let targets = connector
            .egress_targets("service.example", 443)
            .await
            .unwrap();
        let actual: Vec<_> = targets
            .into_iter()
            .map(|target| match target {
                EgressTarget::Addr { addr, .. } => addr.ip(),
                _ => panic!("直连候选必须保留宿主传入的地址"),
            })
            .collect();
        assert_eq!(actual, addresses);
        let connector = connector.with_pins(Vec::new());
        assert!(matches!(
            connector.egress_targets("service.example", 443).await,
            Err(NetError::Dns(_))
        ));
    }

    #[tokio::test]
    async fn stalled_target_does_not_block_the_reachable_one() {
        let stalled = silent_listener().await;
        let good = upstream(true).await;
        let started = Instant::now();
        connector()
            .connect_targets(
                "example.com",
                443,
                vec![stalled, good],
                None,
                |stream, _| read_marker(stream),
            )
            .await
            .expect("reachable target should win the race");
        // 第二个候选错开 250ms 发起，拿到它不该等第一个走完超时
        let elapsed = started.elapsed();
        assert!(elapsed < Duration::from_secs(1), "waited {elapsed:?}");
    }

    #[test]
    fn families_alternate_starting_with_the_preferred_one() {
        let v4: Vec<IpAddr> = vec!["1.1.1.1".parse().unwrap(), "2.2.2.2".parse().unwrap()];
        let v6: Vec<IpAddr> = vec!["::1".parse().unwrap()];
        let mixed = [v4.clone(), v6.clone()].concat();

        let ordered = interleave_families(mixed.clone(), false);
        assert_eq!(ordered, vec![v4[0], v6[0], v4[1]]);

        let ordered = interleave_families(mixed, true);
        assert_eq!(ordered, vec![v6[0], v4[0], v4[1]]);
    }

    fn target_ips(targets: &[EgressTarget]) -> Vec<IpAddr> {
        targets.iter().map(|t| t.direct_ip().unwrap()).collect()
    }

    #[tokio::test]
    async fn unavailable_public_route_allows_ipv6_only_listener_on_loopback() {
        let listener = TcpListener::bind("[::1]:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let [v4, local, global] = ["127.0.0.1", "::1", "2001:db8::1"].map(|s| s.parse().unwrap());
        let egress = connector();
        egress.ipv6_route().set_test_result(false);
        let targets =
            egress
                .route_history
                .order_system_targets("localhost", port, vec![v4, global, local]);
        assert_eq!(target_ips(&targets), [local, v4]);
        let backups = egress.backup_targets(targets.clone(), Some(v4));
        assert_eq!(target_ips(&backups), [local]);

        let mut race = egress.race_connect("localhost", port, targets);
        let (winner, result) = race.next(&egress, egress.route_epoch()).await.unwrap();
        result.unwrap();
        assert_eq!(winner.direct_ip(), Some(local));
    }

    #[test]
    fn only_direct_non_loopback_ipv6_route_errors_skip_tcp_warning() {
        let proxy = Arc::new(UpstreamProxyConfig {
            protocol: "http".into(),
            host: "127.0.0.1".into(),
            port: 7890,
            username: None,
            password: None,
            cipher: None,
        });
        let unreachable = NetError::Io(std::io::ErrorKind::NetworkUnreachable.into());
        let refused = NetError::Io(std::io::ErrorKind::ConnectionRefused.into());
        for (target, should_warn) in [
            (EgressTarget::Proxy(proxy.clone()), true),
            (
                EgressTarget::PinnedProxy(proxy, "::1".parse().unwrap()),
                true,
            ),
            (direct("127.0.0.1:443"), true),
            (direct("[::1]:443"), true),
            (direct("[2001:db8::1]:443"), false),
        ] {
            assert_eq!(target.should_warn_tcp_failure(&unreachable), should_warn);
            assert!(target.should_warn_tcp_failure(&refused));
        }
    }

    fn direct(address: &str) -> EgressTarget {
        EgressTarget::Addr {
            addr: address.parse().unwrap(),
            sticky: false,
        }
    }

    #[test]
    fn backup_tries_other_family_unless_ipv4_explicitly_preferred() {
        let [a, b, x, y] =
            ["192.0.2.1", "192.0.2.2", "2001:db8::1", "2001:db8::2"].map(|s| s.parse().unwrap());
        for preference in [
            IpPreference::Auto,
            IpPreference::PreferIpv6,
            IpPreference::PreferIpv4,
        ] {
            let egress = connector().with_ip_policy(preference, Arc::default());
            let targets = egress
                .route_history
                .order_system_targets("host", 443, vec![a, b, x, y]);
            let backup =
                |primary| target_ips(&egress.backup_targets(targets.clone(), Some(primary)));
            if preference == IpPreference::PreferIpv4 {
                assert_eq!(backup(a), [b, x, y]);
                assert_eq!(backup(x), [a, b, y]);
            } else {
                assert_eq!(backup(a), [x, b, y]);
                assert_eq!(backup(x), [a, y, b]);
            }
        }
    }

    #[tokio::test]
    async fn healthy_routes_precede_failed_routes_in_system_and_doh_order() {
        let [failed, healthy, v6] =
            ["192.0.2.1", "192.0.2.2", "2001:db8::1"].map(|s| s.parse().unwrap());
        let resolver = DnsResolver::new(
            "https://127.0.0.1/query",
            None,
            IpPreference::PreferIpv4,
            None,
            None,
        )
        .await
        .unwrap();
        let history = &connector()
            .with_ip_policy(IpPreference::PreferIpv4, Arc::default())
            .route_history;
        history.record_failure("host", failed);
        history.record_success("host", v6, Duration::from_millis(1));
        resolver.record_host_success("host", v6);
        let ips = vec![failed, v6, healthy];
        for targets in [
            history.order_system_targets("host", 443, ips.clone()),
            history.demote_failed("host", dns_targets(&resolver, "host", 443, ips)),
        ] {
            assert_eq!(target_ips(&targets), [healthy, v6, failed]);
        }
    }

    #[tokio::test]
    async fn proxy_tcp_remembers_listener_and_ignores_old_network_generation() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let proxy = UpstreamProxyConfig {
            protocol: "http".into(),
            host: "localhost".into(),
            port: listener.local_addr().unwrap().port(),
            username: None,
            password: None,
            cipher: None,
        };
        let ips = ["::1", "127.0.0.1"].map(|s| s.parse().unwrap());
        let egress = connector();
        let epoch = egress.route_epoch();
        let key = format!("localhost:{}", proxy.port);
        egress
            .open_proxy_tcp(&proxy, ips.to_vec(), epoch)
            .await
            .unwrap();
        let (ordered, sticky) = egress.route_history.order_system_ips(&key, ips.to_vec());
        assert_eq!(ordered, [ips[1], ips[0]]);
        assert_eq!(sticky, Some(ips[1]));
        // 慢拒绝可能被胜出的 IPv4 取消，单独等待一次完整的失败。
        assert!(
            egress
                .open_proxy_tcp(&proxy, vec![ips[0]], epoch)
                .await
                .is_err()
        );
        assert!(
            egress
                .route_history
                .state
                .read()
                .failed
                .contains_key(&(key.clone(), ips[0]))
        );
        assert_eq!(egress.route_history.preferred_ip("localhost"), None);

        egress.clear_route_history();
        egress
            .open_proxy_tcp(&proxy, ips.to_vec(), epoch)
            .await
            .unwrap();
        assert_eq!(egress.route_history.preferred_ip(&key), None);
        assert!(egress.route_history.state.read().failed.is_empty());
    }

    #[test]
    fn policies_share_ipv6_cooldown_across_hosts_and_backup_selection() {
        let ips: Vec<IpAddr> = ["192.0.2.1", "192.0.2.2", "2001:db8::1", "2001:db8::2"]
            .map(|ip| ip.parse().unwrap())
            .into();
        let [a, b, x, y] = ips[..] else {
            unreachable!()
        };
        for (policy, healthy, cooled) in [
            (IpPreference::Auto, vec![x, a, y, b], vec![a, b]),
            (IpPreference::PreferIpv4, vec![a, b, x, y], vec![a, b]),
            (IpPreference::PreferIpv6, vec![x, a, y, b], vec![x, a, y, b]),
        ] {
            let connector = connector().with_ip_policy(policy, Arc::default());
            let order = |host: &str, ips: Vec<IpAddr>| {
                connector.route_history.order_system_targets(host, 443, ips)
            };
            let addresses = |targets: Vec<EgressTarget>| {
                targets
                    .into_iter()
                    .map(|t| match t {
                        EgressTarget::Addr { addr, .. } => addr.ip(),
                        _ => unreachable!(),
                    })
                    .collect::<Vec<_>>()
            };
            let before = order("one.test", ips.clone());
            assert_eq!(addresses(before.clone()), healthy);
            let epoch = connector.route_epoch().ipv6;
            connector.ipv6_route().record_error(
                x,
                &std::io::Error::from_raw_os_error(10051),
                epoch,
            );
            assert_eq!(addresses(order("two.test", ips.clone())), cooled);
            assert_eq!(addresses(order("v6.test", vec![x])), [x]);
            let backup = addresses(connector.backup_targets(before, Some(a)));
            assert_eq!(
                backup,
                if policy == IpPreference::PreferIpv6 {
                    vec![x, b, y]
                } else {
                    vec![b]
                }
            );
            connector.clear_route_history();
            assert_eq!(addresses(order("two.test", ips.clone())), healthy);
        }
    }

    #[test]
    fn system_dns_route_history_remembers_winner_and_demotes_failures() {
        let history = RouteHistory::default();
        let v4: IpAddr = "198.18.0.23".parse().unwrap();
        let v6: IpAddr = "2001:2::17".parse().unwrap();
        let ips = |targets: Vec<EgressTarget>| {
            targets
                .into_iter()
                .map(|target| match target {
                    EgressTarget::Addr { addr, .. } => addr.ip(),
                    _ => panic!("direct addresses expected"),
                })
                .collect::<Vec<_>>()
        };

        // 双栈健康且尚无记录时先试 IPv6
        assert_eq!(
            ips(history.order_system_targets("linux.do", 443, vec![v4, v6])),
            vec![v6, v4]
        );

        // IPv4 失败、IPv6 成功后，后续选址直接优先 IPv6 并将 IPv4 降权
        history.record_failure("linux.do", v4);
        history.record_success("linux.do", v6, Duration::from_millis(220));
        assert_eq!(
            ips(history.order_system_targets("linux.do", 443, vec![v4, v6])),
            vec![v6, v4]
        );

        // 若 IPv6 随后失败，自动切回 IPv4
        history.record_failure("linux.do", v6);
        history.record_success("linux.do", v4, Duration::from_millis(180));
        assert_eq!(
            ips(history.order_system_targets("linux.do", 443, vec![v4, v6])),
            vec![v4, v6]
        );
    }

    #[tokio::test]
    async fn connect_raw_does_not_overwrite_learned_tls_route_preference() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let server = tokio::spawn(async move {
            let _ = listener.accept().await;
        });
        let egress = connector();
        let preferred_v6: IpAddr = "2001:2::17".parse().unwrap();
        egress
            .route_history
            .record_success("127.0.0.1", preferred_v6, Duration::from_millis(100));
        let _stream = egress.connect_raw("127.0.0.1", port).await.unwrap();
        assert_eq!(
            egress.route_history.preferred_ip("127.0.0.1"),
            Some(preferred_v6),
            "裸 TCP 隧道建连不得覆盖经真实握手验证的路由偏好"
        );
        server.abort();
    }

    #[tokio::test]
    async fn retry_on_next_target_disables_tls_session_resumption() {
        let bad = upstream(false).await;
        let good = upstream(true).await;
        let seen = Arc::new(Mutex::new(Vec::new()));
        let seen_clone = seen.clone();
        let egress = connector();
        let route_epoch = egress.route_epoch();
        let race = egress.race_connect("example.com", 443, vec![bad, good]);
        egress
            .connect_ready_inner(
                "example.com",
                443,
                race,
                None,
                None,
                route_epoch,
                true,
                true,
                None,
                None,
                move |stream, _, resume_session| {
                    seen_clone.lock().push(resume_session);
                    read_marker(stream)
                },
            )
            .await
            .expect("second target should succeed");
        assert_eq!(
            *seen.lock(),
            vec![true, false],
            "首个候选失败切换到下一地址时，必须跳过 PSK 走完整握手"
        );
    }

    #[tokio::test]
    async fn connect_client_with_peer_reports_endpoint_on_success_and_failure() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server = tokio::spawn(async move {
            let _ = listener.accept().await;
            let _ = listener.accept().await;
        });
        let egress = connector();
        let (_, peer) = egress
            .connect_client_with_peer("127.0.0.1", addr.port(), |_, _, _| async {
                Ok::<_, HandshakeFailure>(())
            })
            .await
            .unwrap();
        assert_eq!(peer, PeerEndpoint::direct(addr));

        let err = egress
            .connect_client_with_peer("127.0.0.1", addr.port(), |_, _, _| async {
                Err::<(), _>(HandshakeFailure::abort(NetError::Certificate(
                    "bad cert".into(),
                )))
            })
            .await
            .unwrap_err();
        assert_eq!(err.kind(), "certificate");
        let details = err.transport().expect("失败应保留尝试的远端端点");
        assert_eq!(details.connection_id, 0);
        assert_eq!(details.peer, PeerEndpoint::direct(addr));
        let _ = server.await;
    }

    #[tokio::test]
    async fn same_network_reset_preserves_route_history_while_network_switch_clears_it() {
        let egress = Arc::new(connector());
        let client = crate::client::HttpEgressClient::new(egress.clone(), None);
        let v4: IpAddr = "198.18.0.23".parse().unwrap();
        let v6: IpAddr = "2001:2::17".parse().unwrap();
        let ips = |targets: Vec<EgressTarget>| {
            targets
                .into_iter()
                .map(|target| match target {
                    EgressTarget::Addr { addr, .. } => addr.ip(),
                    _ => panic!("direct addresses expected"),
                })
                .collect::<Vec<_>>()
        };

        // 模拟当前网络中 v6 失败、v4 握手成功
        egress.route_history.record_failure("linux.do", v6);
        egress
            .route_history
            .record_success("linux.do", v4, Duration::from_millis(80));
        assert_eq!(
            ips(egress.route_history.order_system_targets("linux.do", 443, vec![v6, v4])),
            vec![v4, v6]
        );

        // 同一网络内的普通清池（如从后台恢复）保留已验证路由偏好
        client.reset_connections().await;
        assert_eq!(
            ips(egress.route_history.order_system_targets("linux.do", 443, vec![v6, v4])),
            vec![v4, v6],
            "同一网络清池后应保留客户端验证过的路由偏好"
        );

        // 确认切网 / 断网重连时失效旧网络路由记忆，即使 DNS 返回相同地址也恢复当前 DNS 顺序
        client.reset_connections_with_options(true).await;
        assert_eq!(
            ips(egress.route_history.order_system_targets("linux.do", 443, vec![v6, v4])),
            vec![v6, v4],
            "切网重置后必须失效旧网络选址记忆"
        );
    }

    #[tokio::test]
    async fn connect_raw_follows_same_network_preference_and_reselects_after_network_switch() {
        // 仅在宿主同时具备 IPv4/IPv6 回环且 localhost 同时解析到双栈时运行端到端裸隧道断言
        let resolved = match tokio::net::lookup_host(("localhost", 80)).await {
            Ok(addrs) => addrs.map(|a| a.ip()).collect::<Vec<_>>(),
            Err(_) => return,
        };
        let mut unique = Vec::new();
        for ip in resolved {
            if !unique.contains(&ip) {
                unique.push(ip);
            }
        }
        let v4: IpAddr = "127.0.0.1".parse().unwrap();
        let v6: IpAddr = "::1".parse().unwrap();
        if unique.len() < 2 || !unique.contains(&v4) || !unique.contains(&v6) {
            return;
        }
        let initial_ip = v6;
        let alternate_ip = if initial_ip == v6 { v4 } else { v6 };

        // 在 IPv4 与 IPv6 回环地址上绑定同一端口
        let mut pair = None;
        for _ in 0..8 {
            let Ok(l4) = TcpListener::bind((v4, 0)).await else {
                continue;
            };
            let port = l4.local_addr().unwrap().port();
            if let Ok(l6) = TcpListener::bind((v6, port)).await {
                pair = Some((port, l4, l6));
                break;
            }
        }
        let Some((port, l4, l6)) = pair else {
            return;
        };

        async fn accept_one(l4: &TcpListener, l6: &TcpListener) -> IpAddr {
            tokio::select! {
                res = l4.accept() => {
                    let _ = res.unwrap();
                    "127.0.0.1".parse().unwrap()
                }
                res = l6.accept() => {
                    let _ = res.unwrap();
                    "::1".parse().unwrap()
                }
            }
        }

        let egress = Arc::new(connector());
        let client = crate::client::HttpEgressClient::new(egress.clone(), None);

        // 1. 客户端学到 alternate_ip 可用且 initial_ip 失败
        egress.route_history.record_failure("localhost", initial_ip);
        egress
            .route_history
            .record_success("localhost", alternate_ip, Duration::from_millis(50));

        // 2. 同一网络清池后，WebView 裸隧道仍沿用客户端验证过的 alternate_ip
        client.reset_connections().await;
        let (stream, accepted) = tokio::join!(
            egress.connect_raw("localhost", port),
            accept_one(&l4, &l6),
        );
        drop(stream.unwrap());
        assert_eq!(
            accepted, alternate_ip,
            "同一网络内 WebView 裸隧道应沿用客户端验证过的地址"
        );

        // 3. 切网重置后，即使 DNS 仍返回相同双栈地址，第一条新隧道也恢复按当前 DNS 顺序选址
        client.reset_connections_with_options(true).await;
        let (stream, accepted) = tokio::join!(
            egress.connect_raw("localhost", port),
            accept_one(&l4, &l6),
        );
        drop(stream.unwrap());
        assert_eq!(
            accepted, initial_ip,
            "切网后即使 DNS 答案相同，首条新隧道也应重新按当前网络 DNS 顺序选址"
        );
    }

    #[tokio::test]
    async fn inflight_handshake_before_network_switch_cannot_write_route_history_back() {
        let egress = Arc::new(connector());
        let client = crate::client::HttpEgressClient::new(egress.clone(), None);
        let good_v4 = upstream(true).await;
        let v4 = match &good_v4 {
            EgressTarget::Addr { addr, .. } => addr.ip(),
            _ => panic!("direct address expected"),
        };
        let v6: IpAddr = "::1".parse().unwrap();
        let ips = |targets: Vec<EgressTarget>| {
            targets
                .into_iter()
                .map(|target| match target {
                    EgressTarget::Addr { addr, .. } => addr.ip(),
                    _ => panic!("direct addresses expected"),
                })
                .collect::<Vec<_>>()
        };

        // 1. 切网前发起两条在途握手：一条最终成功（v4），一条最终失败（v6），均暂停在握手阶段
        let (started_ok_tx, started_ok_rx) = tokio::sync::oneshot::channel();
        let (release_ok_tx, release_ok_rx) = tokio::sync::oneshot::channel::<()>();
        let started_ok_tx = Arc::new(Mutex::new(Some(started_ok_tx)));
        let release_ok_rx = Arc::new(tokio::sync::Mutex::new(Some(release_ok_rx)));
        let old_ok = {
            let egress = egress.clone();
            let target = good_v4.clone();
            tokio::spawn(async move {
                egress
                    .connect_targets("linux.do", 443, vec![target], None, move |stream, _| {
                        let started = started_ok_tx.clone();
                        let release = release_ok_rx.clone();
                        async move {
                            if let Some(tx) = started.lock().take() {
                                let _ = tx.send(());
                            }
                            if let Some(rx) = release.lock().await.take() {
                                let _ = rx.await;
                            }
                            read_marker(stream).await
                        }
                    })
                    .await
            })
        };

        let bad_v6_target = EgressTarget::Addr {
            addr: SocketAddr::new(v6, 443),
            sticky: false,
        };
        let (started_fail_tx, started_fail_rx) = tokio::sync::oneshot::channel();
        let (release_fail_tx, release_fail_rx) = tokio::sync::oneshot::channel::<()>();
        let started_fail_tx = Arc::new(Mutex::new(Some(started_fail_tx)));
        let release_fail_rx = Arc::new(tokio::sync::Mutex::new(Some(release_fail_rx)));
        let old_fail = {
            let egress = egress.clone();
            let epoch = egress.route_epoch();
            let race = egress.race_connect("linux.do", 443, vec![good_v4.clone()]);
            tokio::spawn(async move {
                egress
                    .connect_ready_inner(
                        "linux.do",
                        443,
                        race,
                        None,
                        None,
                        epoch,
                        true,
                        true,
                        None,
                        None,
                        move |_, _, _| {
                            let started = started_fail_tx.clone();
                            let release = release_fail_rx.clone();
                            async move {
                                if let Some(tx) = started.lock().take() {
                                    let _ = tx.send(());
                                }
                                if let Some(rx) = release.lock().await.take() {
                                    let _ = rx.await;
                                }
                                Err::<(), _>(HandshakeFailure::retry(NetError::Timeout))
                            }
                        },
                    )
                    .await
            })
        };

        // 等两条旧握手均已进入握手阶段
        started_ok_rx.await.unwrap();
        started_fail_rx.await.unwrap();
        let stale_epoch = egress.route_epoch();

        // 2. 触发切网重置：清空旧表并推进路由代次
        client.reset_connections_with_options(true).await;
        assert_eq!(
            ips(egress.route_history.order_system_targets("linux.do", 443, vec![v6, v4])),
            vec![v6, v4]
        );

        // 3. 放行旧握手：旧成功请求照常完成，旧失败请求照常返回错误，但均不得改写新网络路由记忆
        let _ = release_ok_tx.send(());
        let _ = release_fail_tx.send(());
        old_ok.await.unwrap().expect("切网前发起的在途请求仍应能完成");
        assert!(old_fail.await.unwrap().is_err());
        // 顺带验证旧代次的备用胜出降权与目标失败同样被拦截
        egress
            .route_history
            .demote_stalled_primary("linux.do", v6, stale_epoch.local);
        egress.record_failure("linux.do", &bad_v6_target, stale_epoch);

        assert_eq!(
            egress.route_history.preferred_ip("linux.do"),
            None,
            "旧代次握手成功不得写回新网络路由偏好"
        );
        assert_eq!(
            ips(egress.route_history.order_system_targets("linux.do", 443, vec![v6, v4])),
            vec![v6, v4],
            "旧代次握手成败不得改变新网络选址顺序"
        );

        // 4. 新网络自身发起的握手正常更新路由偏好
        egress
            .connect_targets("linux.do", 443, vec![good_v4], None, |stream, _| {
                read_marker(stream)
            })
            .await
            .expect("新网络握手应成功");
        assert_eq!(
            egress.route_history.preferred_ip("linux.do"),
            Some(v4),
            "新网络自身握手应正常更新偏好"
        );
        assert_eq!(
            ips(egress.route_history.order_system_targets("linux.do", 443, vec![v6, v4])),
            vec![v4, v6]
        );
    }
}
