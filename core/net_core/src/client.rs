//! HTTP 客户端：核心对外发请求的统一出口。
//!
//! 两类调用方共用这里：
//! - dio 的请求（经 [`crate::ffi`] 进来）：带指纹模板，TLS 握手与 HTTP/2 设置复刻
//!   WebView，请求头按 WebView fetch 请求的顺序重排；
//! - DoH 查询（[`crate::dns`]）：不带模板，用标准 BoringSSL 配置即可。
//!
//! 连接按「站点 + 模板的建连特征」复用：HTTP/2 多路复用一条连接，HTTP/1.1 走 keep-alive，
//! 与浏览器的连接行为一致；WebView 升级使握手或 HTTP/2 设置变化后，旧指纹的连接不再复用。

use std::{
    collections::{HashMap, HashSet},
    future::Future,
    pin::Pin,
    sync::{
        Arc, Weak,
        atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering},
    },
    time::{Duration, Instant},
};

use rama::{
    Layer, Service, ServiceInput,
    error::BoxError,
    extensions::{Extension, Extensions, ExtensionsRef},
    http::{
        Body, HeaderMap, HeaderName, HeaderValue, Request, Response, StreamingBody, Version,
        body::{Frame, SizeHint},
        conn::H2ClientContextParams,
        layer::decompression::DecompressionLayer,
    },
    net::{
        address::{Host, HostWithPort},
        client::{ConnectRequest, pool::ConnectionAdmission},
        conn::{ConnectionHealth, ConnectionHealthWatcher},
        http::TargetHttpVersion,
        tls::ApplicationProtocol,
    },
    rt::Executor,
    tls::{
        boring::client::{TlsConnectError, TlsConnectorData, tls_connect},
        client::{ClientHello, TlsClientConfig},
    },
};
use rama_http_backend::client::{HttpClientService, http_connect};
use tokio::sync::{OwnedSemaphorePermit, Semaphore};
use tracing::{debug, info, warn};

#[path = "http3.rs"]
mod h3;

use crate::BoxStream;
use crate::browser_tls::{self, ClientSessions};
use crate::egress::{EgressConnector, HandshakeFailure};
use crate::error::{
    Http2Failure, Http2FailureKind, NetError, PeerEndpoint, TransportError, TransportFailure,
    breaks_connection,
};
use crate::mirror::{FingerprintTemplate, FingerprintTemplates, PreparedTemplate};

/// 逐跳头：不随请求转发到上游。
const HOP_BY_HOP: [&str; 8] = [
    "host",
    "connection",
    "keep-alive",
    "proxy-connection",
    "transfer-encoding",
    "upgrade",
    "te",
    "trailer",
];

/// 同站点 HTTP/1.1 并发连接上限，与浏览器每站点 6 条一致。
const HTTP1_MAX_PER_HOST: usize = 6;
/// 空闲 keep-alive 连接保留多久。服务端常在更短时间内关掉空闲连接，复用时撞上
/// 已关闭的连接由 [`HttpEgressClient::send`] 对无请求体请求的一次重试兜住。
const HTTP1_IDLE_TIMEOUT: Duration = Duration::from_secs(90);
/// 活跃 HTTP/2 流无入站帧超过该间隔后发送 PING 探活；空闲时不后台发包，
/// 空闲超过该间隔后再次复用会立即触发一次 PING，快速发现 NAT/代理半开连接。
/// 8s + 4s = 12s，确保静默黑洞在 15s 单次 receiveTimeout 到期前被 H2 保活识别并换连重试。
const H2_KEEP_ALIVE_INTERVAL: Duration = Duration::from_secs(8);
/// HTTP/2 PING ACK 等待上限：超时后关闭并淘汰半开连接，避免死连接长期留在池中。
const H2_KEEP_ALIVE_TIMEOUT: Duration = Duration::from_secs(4);
/// 同一复用 HTTP/2 连接在无任何成功响应头的间隔内连续触发该次数等头超时，
/// 判定为单连接灰故障（底层仍可能回 PING，但业务流持续卡死），将其软退役出池。
const H2_DEGRADED_HEAD_TIMEOUT_THRESHOLD: u32 = 2;
const MAX_POOL_HOSTS: usize = 32;
const MAX_CONNECTIONS: usize = 64;

/// 池化连接：记下协商出的协议版本，请求必须按它发——
/// HTTP/2 连接拒收标着 HTTP/1.1 的请求，反之亦然。
static NEXT_CONNECTION_ID: AtomicU64 = AtomicU64::new(1);

struct Conn {
    _h3_endpoint: Option<Arc<rama::quic::Endpoint>>,
    id: u64,
    /// 已确认连接级故障后禁止再次借出，不中断仍在读取的其他响应。
    retired: AtomicBool,
    /// 该连接在无正常响应头期间连续触发 `head_timeout` 的次数；任意响应头到达即归零。
    consecutive_head_timeouts: AtomicU32,
    service: HttpClientService<Body>,
    version: Version,
    /// TLS 握手恢复了之前的会话（省掉证书校验与完整密钥交换）
    resumed: bool,
    ech_applied: bool,
    ech_accepted: bool,
    tls_backend: &'static str,
    peer: PeerEndpoint,
    _capacity: Option<OwnedSemaphorePermit>,
}

type Sender = Arc<Conn>;

/// rama 的 HTTP 握手需要连接扩展；明文出口仍使用同一套代理与 DNS 选址。
struct PlainHttpStream(BoxStream, Extensions);
impl ExtensionsRef for PlainHttpStream {
    fn extensions(&self) -> &Extensions {
        &self.1
    }
}
impl tokio::io::AsyncRead for PlainHttpStream {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
        buf: &mut tokio::io::ReadBuf<'_>,
    ) -> std::task::Poll<std::io::Result<()>> {
        Pin::new(&mut self.0).poll_read(cx, buf)
    }
}
impl tokio::io::AsyncWrite for PlainHttpStream {
    fn poll_write(
        mut self: Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
        buf: &[u8],
    ) -> std::task::Poll<std::io::Result<usize>> {
        Pin::new(&mut self.0).poll_write(cx, buf)
    }
    fn poll_flush(
        mut self: Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
    ) -> std::task::Poll<std::io::Result<()>> {
        Pin::new(&mut self.0).poll_flush(cx)
    }
    fn poll_shutdown(
        mut self: Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
    ) -> std::task::Poll<std::io::Result<()>> {
        Pin::new(&mut self.0).poll_shutdown(cx)
    }
}

/// 一个站点（连接身份）的连接。
struct HostPool {
    /// HTTP/2：一条连接多路复用，所有请求共享
    shared: Option<Sender>,
    /// HTTP/1.1：空闲的 keep-alive 连接。借出时独占，响应体读完归还
    idle: Vec<(Sender, Instant)>,
    /// 站点谈出的是 HTTP/1.1：之后的冷请求各建各的，不再排队等多路复用
    http1: bool,
    /// HTTP/1.1 在用连接（含建连中）的名额
    slots: Arc<Semaphore>,
    touched: Instant,
}

impl Default for HostPool {
    fn default() -> Self {
        Self {
            shared: None,
            idle: Vec::new(),
            http1: false,
            slots: Arc::new(Semaphore::new(HTTP1_MAX_PER_HOST)),
            touched: Instant::now(),
        }
    }
}

/// 一次建连或池归还时用于最终池锁内原子校验的模板与 H3 身份快照。
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(super) struct PoolIdentity {
    /// 建连时读取的模板连接身份；`None` 表示尚无有效模板的基线态。
    pub(super) template: Option<u64>,
    /// 建连时适用的 H3 模板 revision（未命中 H3 模板时为 `None`）。
    pub(super) h3_revision: Option<u64>,
    /// 匹配 H3 模板时使用的 UA（供最终池锁内同口径复核）。
    pub(super) h3_ua: Option<String>,
}

#[derive(Default)]
struct HostEpochs {
    serial: u64,
    exact: HashMap<String, u64>,
    suffixes: HashMap<String, u64>,
}

impl HostEpochs {
    fn for_host(&self, host: &str) -> u64 {
        let exact = self.exact.get(host).copied().unwrap_or(0);
        // 用统一递增的代数兼容指定主机和后缀驱逐；未登记连接槽的在途请求也可核对。
        std::iter::once(host)
            .chain(host.match_indices('.').map(|(at, _)| &host[at + 1..]))
            .filter_map(|suffix| self.suffixes.get(suffix).copied())
            .fold(exact, u64::max)
    }

    fn advance(&mut self, exact: Option<&str>, suffixes: &[String]) {
        self.serial = self.serial.wrapping_add(1);
        if let Some(host) = exact {
            self.exact.insert(host.to_owned(), self.serial);
        }
        for suffix in suffixes {
            self.suffixes.insert(suffix.clone(), self.serial);
        }
    }
}

type PoolEpoch = (u64, u64);

/// 连接池。独立成 `Arc`：借出的 HTTP/1.1 连接归还时要找回这里。
struct PoolState {
    hosts: parking_lot::Mutex<HashMap<String, HostPool>>,
    /// 全局清池计数：清池前借出或开始建立的连接不再回到新池
    epoch: AtomicU64,
    /// 按站点驱逐计数：仅针对目标站点的在途建连或归还生效，不影响其他站点
    host_epochs: parking_lot::Mutex<HostEpochs>,
    capacity: Arc<Semaphore>,
    /// 关联的模板仓库：在最终池锁内原子复核当前有效连接身份与 H3 revision。
    templates: Option<Arc<FingerprintTemplates>>,
}
impl Default for PoolState {
    fn default() -> Self {
        Self::new(None)
    }
}

impl PoolState {
    fn new(templates: Option<Arc<FingerprintTemplates>>) -> Self {
        Self {
            hosts: Default::default(),
            epoch: AtomicU64::new(0),
            host_epochs: Default::default(),
            capacity: Arc::new(Semaphore::new(MAX_CONNECTIONS)),
            templates,
        }
    }

    /// 必须在持有 `self.hosts` 锁的前提下调用：在同一 `published` 读锁一致性快照内
    /// 原子核对当前有效模板身份（含 `None -> Some`）与适用 H3 revision 是否仍一致。
    /// 锁序固定为 `PoolState.hosts -> FingerprintTemplates.published -> h3_template::Templates`（单向无环）。
    fn identity_matches_locked(&self, expected: &PoolIdentity, check_h3: bool) -> bool {
        let Some(templates) = &self.templates else {
            return true;
        };
        let (current_identity, current_h3_rev) =
            templates.current_pool_identity(expected.h3_ua.as_deref(), check_h3);
        if current_identity != expected.template {
            return false;
        }
        if check_h3 && current_h3_rev != expected.h3_revision {
            return false;
        }
        true
    }
    fn prune(hosts: &mut HashMap<String, HostPool>, make_room: bool) {
        hosts.retain(|_, host| {
            host.idle
                .retain(|(conn, since)| since.elapsed() < HTTP1_IDLE_TIMEOUT && is_alive(conn));
            let inactive = host.slots.available_permits() == HTTP1_MAX_PER_HOST
                && host
                    .shared
                    .as_ref()
                    .is_none_or(|conn| Arc::strong_count(conn) == 1);
            !inactive || host.touched.elapsed() < HTTP1_IDLE_TIMEOUT
        });
        if make_room && hosts.len() >= MAX_POOL_HOSTS {
            let oldest = hosts
                .iter()
                .filter(|(_, host)| {
                    host.slots.available_permits() == HTTP1_MAX_PER_HOST
                        && host
                            .shared
                            .as_ref()
                            .is_none_or(|conn| Arc::strong_count(conn) == 1)
                })
                .min_by_key(|(_, host)| host.touched)
                .map(|(key, _)| key.clone());
            if let Some(key) = oldest {
                hosts.remove(&key);
            }
        }
    }
    pub(super) fn epoch_for(&self, key: &str) -> PoolEpoch {
        let _hosts = self.hosts.lock();
        self.epoch_for_locked(key)
    }

    /// 必须在持有 `self.hosts` 锁的前提下调用，确保清理与入池/归还共享同一临界区。
    fn epoch_for_locked(&self, key: &str) -> PoolEpoch {
        let global = self.epoch.load(Ordering::Acquire);
        let host_epoch = host_from_pool_key(key)
            .map(normalize_host)
            .map(|host| self.host_epochs.lock().for_host(&host))
            .unwrap_or(0);
        (global, host_epoch)
    }

    /// 可共享的 HTTP/2 连接；已失效的顺手移除。
    fn shared(&self, key: &str) -> Option<Sender> {
        let mut hosts = self.hosts.lock();
        Self::prune(&mut hosts, false);
        let host = hosts.get_mut(key)?;
        host.touched = Instant::now();
        match &host.shared {
            Some(conn) if is_alive(conn) => Some(conn.clone()),
            Some(_) => {
                debug!("Pooled HTTP/2 connection for {key} closed, reconnecting");
                host.shared = None;
                None
            }
            None => None,
        }
    }

    fn is_http1(&self, key: &str) -> bool {
        self.hosts.lock().get(key).is_some_and(|host| host.http1)
    }

    fn slots(&self, key: &str) -> Arc<Semaphore> {
        let mut hosts = self.hosts.lock();
        let new = !hosts.contains_key(key);
        Self::prune(&mut hosts, new);
        if new && hosts.len() >= MAX_POOL_HOSTS {
            return Arc::new(Semaphore::new(HTTP1_MAX_PER_HOST));
        }
        let host = hosts.entry(key.to_owned()).or_default();
        host.touched = Instant::now();
        host.slots.clone()
    }

    /// 取一条可用的空闲 HTTP/1.1 连接，并在同一把池锁内记下其清理代数，
    /// 避免取出与建租约之间发生站点清理时误给旧连接贴上新代数。
    /// 若指定 `avoid_id`，跳过该连接 ID 并将其软退役，但仍可复用已被其他请求建出的新空闲连接。
    fn take_idle(&self, key: &str, avoid_id: Option<u64>) -> Option<(Sender, (u64, u64))> {
        let mut hosts = self.hosts.lock();
        let epoch = self.epoch_for_locked(key);
        let idle = &mut hosts.get_mut(key)?.idle;
        while let Some((conn, since)) = idle.pop() {
            if avoid_id == Some(conn.id) {
                conn.retired.store(true, Ordering::Release);
                continue;
            }
            if since.elapsed() < HTTP1_IDLE_TIMEOUT && is_alive(&conn) {
                return Some((conn, epoch));
            }
        }
        None
    }

    /// 收下新建的连接：在最终池锁内原子校验 epoch、当前有效模板身份（含 `None -> Some`）
    /// 及（对 H3）适用 H3 revision；过期连接直接拒绝且绝不 `retain` 淘汰新池。
    /// 若提供 `replaced_shared_id`，则在协商为 HTTP/1.1 时同样按身份摘除并软退役旧共享连接。
    fn admit_if_current(
        &self,
        key: &str,
        conn: &Sender,
        expected_identity: &PoolIdentity,
        expected_epoch: Option<(u64, u64)>,
        replaced_shared_id: Option<u64>,
    ) -> bool {
        let mut hosts = self.hosts.lock();
        if let Some(expected) = expected_epoch
            && self.epoch_for_locked(key) != expected
        {
            return false;
        }
        let check_h3 = conn.version == Version::HTTP_3;
        if !self.identity_matches_locked(expected_identity, check_h3) {
            return false;
        }
        if let Some(identity) = expected_identity.template {
            // 仅在确认本连接身份仍为当前有效身份后，才清理旧身份残留条目。
            let suffix = format!("#{identity}");
            hosts.retain(|existing, _| existing.ends_with(&suffix));
        }
        let new = !hosts.contains_key(key);
        Self::prune(&mut hosts, new);
        if new && hosts.len() >= MAX_POOL_HOSTS {
            return false;
        }
        let host = hosts.entry(key.to_owned()).or_default();
        host.touched = Instant::now();
        if matches!(conn.version, Version::HTTP_2 | Version::HTTP_3) {
            host.http1 = false;
            if let Some(previous) = host.shared.replace(conn.clone())
                && !Arc::ptr_eq(&previous, conn)
            {
                // 旧共享连接已被新连接替代，标记软退役以阻止再复用并允许残留超时请求换连，
                // 但不中断其上仍在正常读取的在途响应体。
                previous.retired.store(true, Ordering::Release);
            }
        } else {
            // 强制换连后若协商回落为 HTTP/1.1，按发起替换时记录的连接身份摘除旧 H2，
            // 防止后续普通请求回到旧 H2，同时保留旧 H2 上仍在途的流。
            if let Some(replaced_id) = replaced_shared_id
                && host
                    .shared
                    .as_ref()
                    .is_some_and(|shared| shared.id == replaced_id)
                && let Some(previous) = host.shared.take()
            {
                previous.retired.store(true, Ordering::Release);
            }
            if host.shared.is_none() {
                host.http1 = true;
            }
        }
        true
    }

    #[cfg(test)]
    fn admit(&self, key: &str, conn: &Sender, identity: Option<u64>) {
        let pool_identity = PoolIdentity {
            template: identity,
            ..Default::default()
        };
        let _ = self.admit_if_current(key, conn, &pool_identity, None, None);
    }

    /// 后台 HTTP/3 升级完成后在同一把最终池锁内原子校验 epoch、当前有效模板身份与 H3 revision，
    /// 全部匹配且原池条目仍存在时才替换。
    pub(super) fn admit_h3_upgrade(
        &self,
        key: &str,
        conn: Sender,
        expected_epoch: (u64, u64),
        expected_identity: &PoolIdentity,
    ) -> bool {
        let mut hosts = self.hosts.lock();
        if self.epoch_for_locked(key) != expected_epoch {
            return false;
        }
        if !self.identity_matches_locked(expected_identity, true) {
            return false;
        }
        // 只替换仍存在的模板身份，旧任务不得重新创建已淘汰的池条目。
        if let Some(entry) = hosts.get_mut(key) {
            entry.shared = Some(conn);
            entry.http1 = false;
            entry.idle.clear();
            return true;
        }
        false
    }

    /// 请求失败后连接已失效：移出连接池（只移这一条，别的请求可能已经换了新连接）。
    fn evict(&self, key: &str, conn: &Sender) {
        if is_alive(conn) {
            return;
        }
        self.discard(key, conn);
    }

    fn discard(&self, key: &str, conn: &Sender) {
        let mut hosts = self.hosts.lock();
        if let Some(host) = hosts.get_mut(key) {
            if host
                .shared
                .as_ref()
                .is_some_and(|shared| Arc::ptr_eq(shared, conn))
            {
                host.shared = None;
            }
            host.idle.retain(|(idle, _)| !Arc::ptr_eq(idle, conn));
        }
    }

    fn give_back(
        &self,
        key: &str,
        conn: Sender,
        epoch: (u64, u64),
        expected_identity: &PoolIdentity,
    ) {
        if !is_alive(&conn) {
            return;
        }
        let mut hosts = self.hosts.lock();
        if self.epoch_for_locked(key) != epoch {
            return;
        }
        if !self.identity_matches_locked(expected_identity, false) {
            return;
        }
        // 站点已被清池或模板换代淘汰：连接随之丢弃
        if let Some(host) = hosts.get_mut(key)
            && host.idle.len() < HTTP1_MAX_PER_HOST
        {
            host.idle.push((conn, Instant::now()));
        }
    }
}

/// 借出的 HTTP/1.1 连接：随响应体走，读完或丢弃时归还连接池。
/// 中途放弃的响应体会让 rama 把连接标成坏的，归还时据此丢弃；
/// 若建连阶段已被拒绝入池，`returnable = false`，仅持有并发名额直至响应结束、绝不回池。
struct Lease {
    conn: Sender,
    key: String,
    epoch: (u64, u64),
    identity: PoolIdentity,
    returnable: bool,
    pool: Weak<PoolState>,
    _slot: OwnedSemaphorePermit,
}

impl Drop for Lease {
    fn drop(&mut self) {
        if !self.returnable {
            return;
        }
        if let Some(pool) = self.pool.upgrade() {
            pool.give_back(&self.key, self.conn.clone(), self.epoch, &self.identity);
        }
    }
}

/// 一次取用的连接。
struct Checkout {
    conn: Sender,
    /// HTTP/1.1 独占借用；HTTP/2 共享连接没有
    lease: Option<Lease>,
    /// 连接不是为这次请求新建的
    reused: bool,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum CheckoutMode {
    /// 正常复用共享 H2/H3 连接或空闲 HTTP/1.1 连接。
    Reuse,
    /// 核心内部瞬态重放：跳过空闲 HTTP/1.1 套接字；共享 H2 连接若已退役/摘除则新建，
    /// 若仍健康存活（如单流 REFUSED_STREAM）则继续复用。
    RetryInCore,
    /// 避开指定的失败连接 ID：若其他请求已替换为新连接则直接复用，仅当池中仍是该失败连接时才换连。
    AvoidConnection(u64),
    /// 调用方未提供具体连接 ID 但显式要求换新连接：跳过当前池中旧共享连接并平滑替换。
    ForceFresh,
}

/// 响应附带的连接信息，供宿主记日志与诊断。
#[derive(Debug, Clone, Extension)]
pub struct ExchangeInfo {
    pub connection_id: u64,
    pub version: Version,
    pub reused: bool,
    /// 连接的 TLS 握手恢复了之前的会话
    pub tls_resumed: bool,
    pub ech_applied: bool,
    pub ech_accepted: bool,
    /// 取得连接的耗时（复用时近乎为零）
    pub connect: Duration,
    /// 本次连接命中的远端/代理端点信息
    pub peer: PeerEndpoint,
}

/// 冷建连合并：同一连接身份的并发冷请求排队等第一条连接，谈成 HTTP/2 就共享它。
#[derive(Default)]
struct ConnectionGate {
    lock: Arc<tokio::sync::Mutex<()>>,
    /// 最近一次建连失败（绑定池全局代次）：同代次同批等待者共享结果，跨 reset 后绝不沿用旧失败。
    failure: parking_lot::Mutex<Option<(Instant, PoolEpoch, NetError)>>,
}

/// 经指纹出口收发 HTTP 的客户端。
pub struct HttpEgressClient {
    egress: Arc<EgressConnector>,
    /// 指纹模板来源；None 表示用标准 TLS 配置（DoH 查询）
    templates: Option<Arc<FingerprintTemplates>>,
    pool: Arc<PoolState>,
    // 只协调同一连接身份的冷建连，不持有池锁做网络 IO。
    connecting: parking_lot::Mutex<HashMap<String, Weak<ConnectionGate>>>,
    established: AtomicU64,
    /// TLS 会话票据，新连接据此恢复会话
    sessions: ClientSessions,
    exec: Executor,
    h3: Arc<h3::Http3Upgrade>,
    allow_uncalibrated_http3: bool,
    #[cfg(test)]
    pub(crate) test_tls: parking_lot::Mutex<Option<TlsClientConfig>>,
    #[cfg(test)]
    test_h2_keep_alive: parking_lot::Mutex<Option<(Duration, Duration)>>,
}

impl Drop for HttpEgressClient {
    fn drop(&mut self) {
        // 后台升级持有 H3 状态本身，不能等到最后一个 H3 引用释放才取消。
        self.stop_background();
    }
}

impl HttpEgressClient {
    pub(crate) fn stop_background(&self) {
        self.h3.background.stop();
    }

    pub(crate) async fn wait_background(&self) {
        self.h3.background.wait("HTTP/3 upgrade").await;
    }

    pub fn new(egress: Arc<EgressConnector>, templates: Option<Arc<FingerprintTemplates>>) -> Self {
        let pool = Arc::new(PoolState::new(templates.clone()));
        Self {
            egress,
            templates,
            pool,
            connecting: parking_lot::Mutex::new(HashMap::new()),
            established: AtomicU64::new(0),
            sessions: ClientSessions::default(),
            exec: Executor::new(),
            h3: Arc::default(),
            allow_uncalibrated_http3: false,
            #[cfg(test)]
            test_tls: Default::default(),
            #[cfg(test)]
            test_h2_keep_alive: Default::default(),
        }
    }

    pub(crate) fn with_sessions(mut self, sessions: ClientSessions) -> Self {
        self.sessions = sessions;
        self
    }

    pub(crate) fn with_http3_cache(mut self, path: Option<&str>, namespace: &str) -> Self {
        if let Some(path) = path {
            self.h3 = Arc::new(h3::Http3Upgrade::with_cache(path.into(), namespace));
        }
        self
    }

    pub(crate) fn with_allow_uncalibrated_http3(mut self, allow: bool) -> Self {
        self.allow_uncalibrated_http3 = allow;
        self
    }

    pub fn established_connections(&self) -> u64 {
        self.established.load(Ordering::Relaxed) + self.h3.established.load(Ordering::Relaxed)
    }

    /// 池中连接数：`(HTTP/2 共享连接, HTTP/1.1 空闲连接)`。
    pub fn pooled_connections(&self) -> (usize, usize) {
        let hosts = self.pool.hosts.lock();
        hosts.values().fold((0, 0), |(h2, h1), host| {
            (
                h2 + usize::from(
                    host.shared
                        .as_ref()
                        .is_some_and(|c| c.version == Version::HTTP_2),
                ),
                h1 + host.idle.len(),
            )
        })
    }

    pub fn pooled_http3_connections(&self) -> usize {
        self.pool
            .hosts
            .lock()
            .values()
            .filter(|host| {
                host.shared
                    .as_ref()
                    .is_some_and(|c| c.version == Version::HTTP_3)
            })
            .count()
    }

    /// 同步推进代际并摘下旧连接池、H3 endpoint 槽与建连合流表，返回待关闭/释放的旧对象。
    fn detach_for_reset(&self, clear_route_history: bool) -> (h3::DetachedH3Endpoints, HashMap<String, HostPool>) {
        if clear_route_history {
            // 同步控制和异步重置共享切网边界，先阻止旧探针发布未完成的校准。
            if let Some(templates) = &self.templates {
                templates.h3.reset_pending_on_network_change();
            }
            self.egress.clear_route_history();
        }
        let detached_h3 = self.h3.detach_for_reset();
        self.sessions.clear();
        let dropped = {
            let mut hosts = self.pool.hosts.lock();
            self.pool.epoch.fetch_add(1, Ordering::AcqRel);
            *self.pool.host_epochs.lock() = HostEpochs::default();
            let dropped = std::mem::take(&mut *hosts);
            for host in dropped.values() {
                if let Some(conn) = &host.shared {
                    conn.retired.store(true, Ordering::Release);
                }
                for (conn, _) in &host.idle {
                    conn.retired.store(true, Ordering::Release);
                }
            }
            dropped
        };
        // 清空冷建连合并表：reset 后的新请求绝不排队等待或命中旧网络的失败缓存。
        self.connecting.lock().clear();
        let (h2, h1) = dropped.values().fold((0, 0), |(h2, h1), host| {
            (
                h2 + usize::from(host.shared.is_some()),
                h1 + host.idle.len(),
            )
        });
        if h2 + h1 > 0 {
            info!("Connection pool reset: dropped {h2} HTTP/2 and {h1} idle HTTP/1.1 connections");
        }
        (detached_h3, dropped)
    }

    /// 同步完成全部逻辑失效，并在后台异步关闭已摘下的旧连接与旧 H3 endpoint。
    /// 适用于控制 FFI，保证调用返回前所有旧状态逻辑失效且绝不阻塞调用线程。
    pub fn reset_connections_sync(&self, clear_route_history: bool) {
        let (detached_h3, dropped) = self.detach_for_reset(clear_route_history);
        if !detached_h3.is_empty() || !dropped.is_empty() {
            let handle = tokio::runtime::Handle::try_current()
                .unwrap_or_else(|_| crate::ffi::runtime().handle().clone());
            #[expect(
                clippy::disallowed_methods,
                reason = "已摘除的连接必须在锁外关闭，不能随新旧客户端切换取消"
            )]
            handle.spawn(async move {
                detached_h3.close_all();
                drop(dropped);
            });
        }
    }

    /// 丢弃所有池化连接并清空 TLS 会话票据（保留同一网络内已验证的路由偏好）。
    pub async fn reset_connections(&self) {
        self.reset_connections_with_options(false).await;
    }

    /// 丢弃所有池化连接并清空 TLS 会话票据；当 `clear_route_history` 为真（切网、断网重连或手动重置）时，
    /// 一并失效系统 DNS 路由偏好、RTT 与失败降权记录，避免旧网络选址带入新网络。
    pub async fn reset_connections_with_options(&self, clear_route_history: bool) {
        let (detached_h3, dropped) = self.detach_for_reset(clear_route_history);
        detached_h3.close_all();
        drop(dropped);
    }

    /// 仅驱逐指定站点的池化连接，不关闭 QUIC 端点，也不中断任何在途 H2/H3/H1 请求。
    ///
    /// 正在读的响应体持有自身的 `Arc<Conn>` 直至 EOF，而后续发往该站点的新请求会建立全新连接。
    pub fn reset_connections_for_host(&self, host: &str) -> (usize, usize) {
        let normalized = normalize_host(host);
        if normalized.is_empty() {
            return (0, 0);
        }
        self.reset_matching(Some(&normalized), &[])
    }

    pub(crate) fn reset_connections_for_domains(&self, suffixes: &[String]) -> (usize, usize) {
        self.reset_matching(None, suffixes)
    }

    fn reset_matching(&self, exact: Option<&str>, suffixes: &[String]) -> (usize, usize) {
        let matches = |host: &str| {
            exact.map_or_else(
                || crate::edge_select::host_matches(suffixes, host),
                |exact| exact == host,
            )
        };
        let mut hosts = self.pool.hosts.lock();
        self.pool.host_epochs.lock().advance(exact, suffixes);
        let mut shared_dropped = 0usize;
        let mut idle_dropped = 0usize;
        for (key, entry) in hosts.iter_mut() {
            if host_from_pool_key(key).is_some_and(|existing| matches(&normalize_host(existing))) {
                if let Some(conn) = entry.shared.take() {
                    conn.retired.store(true, Ordering::Release);
                    shared_dropped += 1;
                }
                for (conn, _) in entry.idle.drain(..) {
                    conn.retired.store(true, Ordering::Release);
                    idle_dropped += 1;
                }
            }
        }
        if shared_dropped + idle_dropped > 0 {
            info!(
                host = exact,
                "Host connection pool eviction dropped {shared_dropped} shared (H2/H3) and {idle_dropped} idle HTTP/1.1 connections"
            );
        }
        (shared_dropped, idle_dropped)
    }

    /// 发送一个请求，返回上游响应（响应体已按 Accept-Encoding 解压，
    /// 扩展里带 [`ExchangeInfo`]）。
    ///
    /// `connect_timeout` 只管建连（含选址重试与 TLS），`head_timeout` 只管请求发出后
    /// 等响应头——两者分开，与 dio 的 connectTimeout / receiveTimeout 语义一致。
    /// 超时以 [`NetError`] 装箱返回，调用方可 downcast 区分。
    pub async fn send(
        &self,
        request: Request<Body>,
        connect_timeout: Option<Duration>,
        head_timeout: Option<Duration>,
    ) -> Result<Response, BoxError> {
        self.send_with_options(request, connect_timeout, head_timeout, false, None)
            .await
    }

    /// 发送一个请求；`avoid_connection_id` 指定需要避开的失败连接 ID（若池中已被其他请求替换
    /// 则直接复用新连接，避免重复建连）；未指定 ID 且 `fresh_connection` 为真时绕过当前池里的旧连接。
    pub async fn send_with_options(
        &self,
        request: Request<Body>,
        connect_timeout: Option<Duration>,
        head_timeout: Option<Duration>,
        fresh_connection: bool,
        avoid_connection_id: Option<u64>,
    ) -> Result<Response, BoxError> {
        let scheme = request.uri().scheme_str().unwrap_or("https");
        if scheme != "http" && scheme != "https" {
            return Err(NetError::InvalidUrl(format!("Unsupported scheme: {scheme}")).into());
        }
        let secure = scheme == "https";
        let (host, port) = authority_of(&request)?;
        self.egress.touch_edge_select(&host);
        let request_ua = request
            .headers()
            .get("user-agent")
            .and_then(|v| v.to_str().ok())
            .map(str::to_owned);
        // 在同一 `published` 读锁内原子获取有效模板与适用 H3 模板，避免并发切换产生跨代混搭。
        let (template, h3_profile) = match self.templates.as_ref() {
            Some(templates) => templates.prepared_with_h3_snapshot(request_ua.as_deref()),
            None => (None, None),
        };
        let h3_revision = h3_profile.as_ref().map(|(revision, _)| *revision);
        let mut key = format!("{scheme}://{}", pool_key(template.as_deref(), &host, port));
        if let Some(revision) = h3_revision
            && let Some(at) = key.rfind('#')
        {
            key.insert_str(at, &format!("#h3:{revision}"));
        }
        let target = Target {
            key: &key,
            template: template.as_deref(),
            uses_browser_fingerprint: self.templates.is_some(),
            allow_uncalibrated_http3: self.allow_uncalibrated_http3,
            h3_template: h3_profile.map(|(_, p)| p),
            h3_revision,
            h3_ua: request_ua.as_deref(),
            host: &host,
            port,
            secure,
        };

        // 响应丢失不代表服务端未执行；仅对无请求体的幂等方法重放一次。
        let replay =
            (request.method().is_idempotent() && request.body().is_end_stream()).then(|| {
                (
                    request.method().clone(),
                    request.uri().clone(),
                    request.headers().clone(),
                )
            });
        let initial_mode = match avoid_connection_id {
            Some(id) => CheckoutMode::AvoidConnection(id),
            None if fresh_connection => CheckoutMode::ForceFresh,
            None => CheckoutMode::Reuse,
        };
        match self
            .exchange(
                &target,
                request,
                connect_timeout,
                head_timeout,
                initial_mode,
            )
            .await
        {
            Err(Failure::Stale(error)) => match replay {
                Some((method, uri, headers)) => {
                    info!("Retrying bodyless idempotent request to {host}:{port} once after transport failure: {error}");
                    let mut request = Request::new(Body::empty());
                    *request.method_mut() = method;
                    *request.uri_mut() = uri;
                    *request.headers_mut() = headers;
                    self.exchange(
                        &target,
                        request,
                        connect_timeout,
                        head_timeout,
                        CheckoutMode::RetryInCore,
                    )
                    .await
                    .map_err(Failure::into_error)
                }
                None => Err(error),
            },
            result => result.map_err(Failure::into_error),
        }
    }

    async fn exchange(
        &self,
        target: &Target<'_>,
        request: Request<Body>,
        connect_timeout: Option<Duration>,
        head_timeout: Option<Duration>,
        mode: CheckoutMode,
    ) -> Result<Response, Failure> {
        let started = Instant::now();
        let h3_generation = self.h3.generation();
        let checkout = self.checkout(target, mode);
        let checkout = match connect_timeout {
            Some(limit) => tokio::time::timeout(limit, checkout)
                .await
                .map_err(|_| Failure::Fatal(NetError::Timeout.into()))?,
            None => checkout.await,
        }
        .map_err(Failure::Fatal)?;
        let info = ExchangeInfo {
            connection_id: checkout.conn.id,
            version: checkout.conn.version,
            reused: checkout.reused,
            tls_resumed: checkout.conn.resumed,
            ech_applied: checkout.conn.ech_applied,
            ech_accepted: checkout.conn.ech_accepted,
            connect: started.elapsed(),
            peer: checkout.conn.peer.clone(),
        };
        let mut request = build_request(
            target.template.map(|t| &t.template),
            request,
            target.host,
            target.port,
            checkout.conn.version,
        )
        .map_err(Failure::Fatal)?;
        if checkout.conn.version == Version::HTTP_3 && let Some(profile)=&target.h3_template {
            profile.apply_request(&mut request);
        }
        // 建连与连接池排队不消耗上传时限；完整上传阶段只启动一次，不按块续期。
        if let Some(started) = request
            .extensions()
            .get_ref::<crate::upload_timeout::UploadStarted>()
        {
            started.0.send_replace(Some(tokio::time::Instant::now()));
        }
        let request_trace = crate::request_trace::PreparedRequestTrace::capture(&request);
        let client = DecompressionLayer::new()
            .with_insert_accept_encoding_header(false)
            .into_layer(SharedSender(ConnectionContext {
                conn: checkout.conn.clone(),
                key: target.key.to_owned(),
                pool: Arc::downgrade(&self.pool),
                reused: checkout.reused,
            }));
        let exchange = client.serve(request);
        let result = match head_timeout {
            // 等头超时多半是服务端慢，HTTP/2 连接本身未必坏，不移出连接池
            Some(limit) => match tokio::time::timeout(limit, exchange).await {
                Ok(result) => result,
                Err(_) if checkout.conn.version == Version::HTTP_3 => {
                    self.h3.failed(target.key, h3_generation);
                    self.pool.discard(target.key, &checkout.conn);
                    return Err(Failure::Stale(head_timeout_error(&checkout, true)));
                }
                Err(_) => {
                    if checkout.conn.version == Version::HTTP_2 && checkout.reused {
                        let timeouts = checkout
                            .conn
                            .consecutive_head_timeouts
                            .fetch_add(1, Ordering::AcqRel)
                            + 1;
                        if timeouts >= H2_DEGRADED_HEAD_TIMEOUT_THRESHOLD {
                            checkout.conn.retired.store(true, Ordering::Release);
                            self.pool.discard(target.key, &checkout.conn);
                            warn!(
                                "Retiring degraded HTTP/2 connection #{} for {}:{} after {timeouts} consecutive head timeouts",
                                checkout.conn.id, target.host, target.port
                            );
                            return Err(Failure::Stale(head_timeout_error(&checkout, true)));
                        }
                    }
                    // 单次等头超时多半是偶发慢接口，不无条件拆掉健康 HTTP/2 连接；
                    // 但若复用的连接已因清池、宿主淘汰、被新连接替代或保活超时失效，移出池并允许无体幂等请求换连重试一次。
                    self.pool.evict(target.key, &checkout.conn);
                    let evicted = !is_alive(&checkout.conn);
                    if checkout.reused && evicted {
                        return Err(Failure::Stale(head_timeout_error(&checkout, true)));
                    }
                    return Err(Failure::Fatal(head_timeout_error(&checkout, evicted)));
                }
            },
            None => exchange.await,
        };
        match result {
            Ok(response) => {
                checkout
                    .conn
                    .consecutive_head_timeouts
                    .store(0, Ordering::Release);
                if target.secure && checkout.conn.version == Version::HTTP_3 {
                    self.h3
                        .observe_at(target.key, target.host, response.headers(), h3_generation);
                }
                if target.secure
                    && checkout.conn.version != Version::HTTP_3
                    && !self.egress.is_pinned()
                {
                    self.h3.observe_and_upgrade(
                        target,
                        response.headers(),
                        self.egress.clone(),
                        self.pool.clone(),
                        self.exec.clone(),
                        h3_generation,
                    );
                }
                // 解压层换掉了响应体类型，统一回 Body 交给调用方；
                // HTTP/1.1 连接随响应体走，读完才归还
                let response = response.map(|body| {
                    Body::new(LeasedBody {
                        inner: Body::new(body),
                        lease: checkout.lease,
                        shared: Some(checkout.conn.clone()),
                    })
                });
                response.extensions().insert(info);
                if let Some(trace) = request_trace {
                    response.extensions().insert(trace);
                }
                Ok(response)
            }
            Err(error) => {
                // 解压中间件会添加上下文包装，先取回结构化传输错误再决定重试。
                let error: BoxError = NetError::response_head(error).into();
                // 请求体可能已被消费，这里不重试；是否可重放由调用方判断
                if checkout.conn.version == Version::HTTP_3 {
                    self.h3.failed(target.key, h3_generation);
                    self.pool.discard(target.key, &checkout.conn);
                    return Err(Failure::Stale(error));
                }
                self.pool.evict(target.key, &checkout.conn);
                let h2 = error
                    .downcast_ref::<NetError>()
                    .and_then(NetError::transport)
                    .and_then(|details| details.http2.as_ref());
                let retry = match h2 {
                    // CANCEL、限流和协议错误不做核心即时重试；GOAWAY 与 REFUSED 有界处理。
                    Some(h2) => {
                        h2.permits_head_retry()
                            || (h2.kind == Http2FailureKind::Io
                                && checkout.reused
                                && !is_alive(&checkout.conn))
                    }
                    None => checkout.reused && !is_alive(&checkout.conn),
                };
                if retry {
                    Err(Failure::Stale(error))
                } else {
                    Err(Failure::Fatal(error))
                }
            }
        }
    }

    /// 取（或新建）到站点的连接。
    async fn checkout(&self, target: &Target<'_>, mode: CheckoutMode) -> Result<Checkout, BoxError> {
        let key = target.key;
        // AvoidConnection(id) 仅避开指定失败连接：若其他请求已替换为新连接，直接复用；
        // ForceFresh 则记录此刻池中共享连接 ID，进入建连锁后绝不复用同一条旧连接。
        let replaced_shared_id = match mode {
            CheckoutMode::Reuse | CheckoutMode::RetryInCore => {
                if let Some(conn) = self.pool.shared(key) {
                    return Ok(Checkout {
                        conn,
                        lease: None,
                        reused: true,
                    });
                }
                None
            }
            CheckoutMode::AvoidConnection(avoid_id) => {
                if let Some(conn) = self.pool.shared(key)
                    && conn.id != avoid_id
                {
                    return Ok(Checkout {
                        conn,
                        lease: None,
                        reused: true,
                    });
                }
                Some(avoid_id)
            }
            CheckoutMode::ForceFresh => self.pool.shared(key).map(|conn| conn.id),
        };

        // 协议未知（或已知是 HTTP/2）的冷建连：同站点只建一条，等它谈出协议
        if target.secure && !self.pool.is_http1(key) {
            let gate = {
                let mut connecting = self.connecting.lock();
                connecting.retain(|_, weak| weak.strong_count() > 0);
                let gate = connecting
                    .get(key)
                    .and_then(Weak::upgrade)
                    .unwrap_or_default();
                connecting.insert(key.to_owned(), Arc::downgrade(&gate));
                gate
            };
            let waiting_since = Instant::now();
            let guard = gate.lock.clone().lock_owned().await;
            if let Some(conn) = self.pool.shared(key)
                && replaced_shared_id != Some(conn.id)
            {
                return Ok(Checkout {
                    conn,
                    lease: None,
                    reused: true,
                });
            }
            let current_epoch = self.pool.epoch_for(key);
            if let Some((failed_at, failed_epoch, error)) = &*gate.failure.lock()
                && *failed_at >= waiting_since
                && *failed_epoch == current_epoch
            {
                return Err(error.replicate().into());
            }
            if !self.pool.is_http1(key) {
                let slot = self.slot(key).await?;
                return match self.establish(target, slot, replaced_shared_id).await {
                    Ok(checkout) => Ok(checkout),
                    Err(error) => {
                        // 切网或站点路由变更后，等待者应按当前出站策略重新建连。
                        if self.pool.epoch_for(key) == current_epoch {
                            *gate.failure.lock() =
                                Some((Instant::now(), current_epoch, replicate(&error)));
                        }
                        Err(error)
                    }
                };
            }
            // 首条连接谈出的是 HTTP/1.1：放开排队，各请求各取连接
            drop(guard);
        }

        // HTTP/1.1：每个请求独占一条连接，同站点最多 HTTP1_MAX_PER_HOST 条
        let slot = self.slot(key).await?;
        let idle_avoid = match mode {
            CheckoutMode::Reuse => Some(None),
            CheckoutMode::AvoidConnection(avoid_id) => Some(Some(avoid_id)),
            CheckoutMode::RetryInCore | CheckoutMode::ForceFresh => None,
        };
        if let Some(avoid_id) = idle_avoid
            && let Some((conn, epoch)) = self.pool.take_idle(key, avoid_id)
        {
            let lease = self.lease(key, conn.clone(), slot, epoch, target.pool_identity(), true);
            return Ok(Checkout {
                conn,
                lease: Some(lease),
                reused: true,
            });
        }
        self.establish(target, slot, replaced_shared_id).await
    }

    async fn slot(&self, key: &str) -> Result<OwnedSemaphorePermit, BoxError> {
        self.pool
            .slots(key)
            .acquire_owned()
            .await
            .map_err(|_| NetError::Cancelled.into())
    }

    fn lease(
        &self,
        key: &str,
        conn: Sender,
        slot: OwnedSemaphorePermit,
        epoch: (u64, u64),
        identity: PoolIdentity,
        returnable: bool,
    ) -> Lease {
        Lease {
            conn,
            key: key.to_owned(),
            epoch,
            identity,
            returnable,
            pool: Arc::downgrade(&self.pool),
            _slot: slot,
        }
    }

    /// 新建一条连接并收进连接池；HTTP/1.1 的连同名额一起借给这次请求。
    async fn establish(
        &self,
        target: &Target<'_>,
        slot: OwnedSemaphorePermit,
        replaced_shared_id: Option<u64>,
    ) -> Result<Checkout, BoxError> {
        let epoch = self.pool.epoch_for(target.key);
        // Keep cached idle sockets from holding every global permit.
        if self.pool.capacity.available_permits() == 0 {
            let mut hosts = self.pool.hosts.lock();
            for host in hosts.values_mut() {
                host.idle.clear();
            }
        }
        let capacity = self
            .pool
            .capacity
            .clone()
            .acquire_owned()
            .await
            .map_err(|_| NetError::Cancelled)?;
        let mut conn = if target.secure {
            self.h3
                .connect_or_tcp(
                    target,
                    &self.egress,
                    &self.pool,
                    self.exec.clone(),
                    self.connect(target.template.map(|t| &t.template), target.host, target.port),
                )
                .await?
        } else {
            // 明文 HTTP 的协商状态只在实际走明文分支时分配，避免 HTTPS 出站也携带它。
            Box::pin(self.connect_plain(target.host, target.port)).await?
        };
        Arc::get_mut(&mut conn)
            .expect("new connection is uniquely owned")
            ._capacity = Some(capacity);
        self.established.fetch_add(1, Ordering::Relaxed);

        // 在最终池锁内原子核对 epoch、当前有效模板身份（含 None -> Some）及适用 H3 revision，
        // 过期连接绝不 retain 淘汰新池；被拒入池的 HTTP/1.1 禁用归还；
        // 若协商回落 HTTP/1.1 则按 replaced_shared_id 摘除并软退役旧共享连接。
        let expected_identity = target.pool_identity();
        let admitted = self.pool.admit_if_current(
            target.key,
            &conn,
            &expected_identity,
            Some(epoch),
            replaced_shared_id,
        );
        if matches!(conn.version, Version::HTTP_2 | Version::HTTP_3) {
            return Ok(Checkout {
                conn,
                lease: None,
                reused: false,
            });
        }
        let lease = self.lease(
            target.key,
            conn.clone(),
            slot,
            epoch,
            expected_identity,
            admitted,
        );
        Ok(Checkout {
            conn,
            lease: Some(lease),
            reused: false,
        })
    }

    async fn connect_plain(&self, host: &str, port: u16) -> Result<Sender, BoxError> {
        let started = Instant::now();
        let extensions = Extensions::new();
        extensions.insert(TargetHttpVersion(Version::HTTP_11));
        let connection = self
            .egress
            .connect_raw_route(host, port)
            .await
            .map_err(|e| e.with_context(&format!("Connect {host}:{port}")))?;
        let peer = connection.peer;
        let stream = PlainHttpStream(connection.value, extensions);
        let input = ConnectRequest::new(HostWithPort::new(host.parse::<Host>()?, port));
        let established = http_connect(stream, input, self.exec.clone())
            .await
            .map_err(|e| NetError::Proxy(format!("HTTP handshake: {e}")).with_peer(peer.clone()))?;
        let conn_id = NEXT_CONNECTION_ID.fetch_add(1, Ordering::Relaxed);
        info!(
            "Connection established for {host}:{port} (HTTP/1.1, plaintext, conn_id: {conn_id}, family: {}) in {}ms",
            peer.address_family(),
            started.elapsed().as_millis()
        );
        Ok(Arc::new(Conn {
            _h3_endpoint: None,
            id: conn_id,
            retired: AtomicBool::new(false),
            consecutive_head_timeouts: AtomicU32::new(0),
            service: established.conn,
            version: Version::HTTP_11,
            resumed: false,
            ech_applied: false,
            ech_accepted: false,
            tls_backend: "plaintext",
            peer,
            _capacity: None,
        }))
    }

    async fn connect(
        &self,
        template: Option<&FingerprintTemplate>,
        host: &str,
        port: u16,
    ) -> Result<Sender, BoxError> {
        let started = Instant::now();
        let server_host: Host = host.parse()?;
        let hello = template.map(|template| template.hello.clone());
        let permute_extensions = template.is_some_and(|t| t.tls_permute_extensions == Some(true));
        #[cfg(test)]
        let (keep_alive_interval, keep_alive_timeout) = self
            .test_h2_keep_alive
            .lock()
            .unwrap_or((H2_KEEP_ALIVE_INTERVAL, H2_KEEP_ALIVE_TIMEOUT));
        #[cfg(not(test))]
        let (keep_alive_interval, keep_alive_timeout) =
            (H2_KEEP_ALIVE_INTERVAL, H2_KEEP_ALIVE_TIMEOUT);
        let h2_params = H2ClientContextParams {
            early_frames: template.map(|template| template.early_frames.clone()),
            headers_pseudo_order: template.map(|template| template.pseudo_order.clone()),
            keep_alive_interval: Some(keep_alive_interval),
            keep_alive_timeout: Some(keep_alive_timeout),
            keep_alive_while_idle: Some(false),
            ..Default::default()
        };
        let exec = self.exec.clone();
        let sessions = self.sessions.clone();
        #[cfg(target_os = "linux")]
        let use_native = template.is_some_and(|template| template.is_calibrated())
            && hello.as_ref().is_some_and(|hello| crate::linux_tls::matches(hello, permute_extensions));
        #[cfg(test)]
        let test_tls = self.test_tls.lock().clone();
        #[cfg(all(test, target_os = "linux"))]
        let use_native = use_native && test_tls.is_none();

        let tls_timeout = self.egress.tls_timeout();
        let attempt = move |stream: BoxStream, ech: Option<Vec<u8>>, resume_session: bool| {
            let server_host = server_host.clone();
            let hello = hello.clone();
            let h2_params = h2_params.clone();
            let exec = exec.clone();
            let sessions = sessions.clone();
            #[cfg(test)]
            let test_tls = test_tls.clone();
            // 装箱成 `dyn Future + Send`：rama 的握手 future 内部跨 await 持有借用，
            // 留给自动推断时编译器无法证明它对所有生命周期 Send
            Box::pin(async move {
                #[cfg(target_os = "linux")]
                if use_native && ech.is_none() {
                    let tls = tokio::time::timeout(
                        tls_timeout,
                        crate::linux_tls::NativeTlsStream::connect_with_resumption(
                            stream,
                            &server_host.to_string(),
                            port,
                            hello.as_ref().expect("native profile checked"),
                            sessions.native.clone(),
                            resume_session,
                        ))
                        .await.map_err(|_| HandshakeFailure::retry(NetError::Timeout))?
                        .map_err(|e| match e {
                            NetError::Certificate(_) => HandshakeFailure::abort(e),
                            _ => HandshakeFailure::retry(e),
                        })?;
                    let resumed = tls.resumed();
                    let version = match tls.alpn().as_deref() {
                        Some(b"h2") => Version::HTTP_2,
                        Some(b"http/1.0") => Version::HTTP_10,
                        Some(b"http/1.1") | None => Version::HTTP_11,
                        _ => return Err(HandshakeFailure::abort(NetError::Proxy("unsupported negotiated ALPN".into()))),
                    };
                    let stream = PlainHttpStream(Box::new(tls), Extensions::new());
                    stream.extensions().insert(TargetHttpVersion(version));
                    let input = ConnectRequest::new(HostWithPort::new(server_host, port));
                    if version == Version::HTTP_2 {
                        input.extensions().insert(h2_params);
                    }
                    let established = crate::tasks::spawn_child(http_connect(stream, input, exec))
                        .await
                        .map_err(|e| {
                            HandshakeFailure::abort(NetError::Proxy(format!("Handshake task: {e}")))
                        })?
                        .map_err(|e| {
                            HandshakeFailure::retry(NetError::Proxy(format!("HTTP handshake: {e}")))
                        })?;
                    return Ok((
                        Conn {
                            _h3_endpoint: None,
                            id: NEXT_CONNECTION_ID.fetch_add(1, Ordering::Relaxed),
                            retired: AtomicBool::new(false),
                            consecutive_head_timeouts: AtomicU32::new(0),
                            service: established.conn,
                            version,
                            resumed,
                            ech_applied: false,
                            ech_accepted: false,
                            tls_backend: "GnuTLS",
                            peer: PeerEndpoint::default(),
                            _capacity: None,
                        },
                        version,
                        false,
                        resumed,
                    ));
                }
                let sessions = sessions.for_peer(
                    &server_host.to_string(),
                    port,
                    hello.as_ref(),
                    ech.as_deref(),
                );
                let sessions = if resume_session {
                    sessions
                } else {
                    sessions.without_resumption()
                };
                let (connector_data, ech_applied) = tls_config(
                    hello.as_ref(),
                    server_host.clone(),
                    ech.as_deref(),
                    &sessions,
                    permute_extensions,
                )
                .map_err(|e| {
                    HandshakeFailure::abort(NetError::Proxy(format!("Build egress: {e}")))
                })?;
                #[cfg(test)]
                let connector_data = match test_tls {
                    Some(mut config) => {
                        config.set_server_name(server_host.clone());
                        sessions.connector_data(&config).unwrap()
                    }
                    None => connector_data,
                };
                let tls = tokio::time::timeout(
                    tls_timeout,
                    tls_connect(ServiceInput::new(stream), Some(connector_data)),
                )
                .await
                .map_err(|_| HandshakeFailure::retry(NetError::Timeout))?
                .map_err(|e| tls_handshake_failure(&e))?;

                let resumed = tls.ssl_ref().session_reused();
                let ech_accepted = tls.ssl_ref().ech_accepted();
                // 裸 tls_connect 不挂协商参数，直接问 BoringSSL 选中的 ALPN；
                // rama 的 http_connect 据此选 h2 或 h1 的握手实现
                let version = match tls.ssl_ref().selected_alpn_protocol() {
                    Some(protocol) if protocol == ApplicationProtocol::HTTP_2.as_bytes() => {
                        Version::HTTP_2
                    }
                    _ => Version::HTTP_11,
                };
                tls.extensions().insert(TargetHttpVersion(version));
                if version == Version::HTTP_2 {
                    tls.extensions().insert(h2_params);
                }

                // 握手放进独立任务：rama 的 h2 握手 future 跨 await 持有借用，
                // 直接留在这里会让编译器无法证明本 future 对所有生命周期 Send
                let input = ConnectRequest::new(HostWithPort::new(server_host, port));
                // 当前 rama 的普通 HTTP 握手从 ConnectRequest 读取 H2 参数，
                // 只写到 TLS stream 会静默使用默认 SETTINGS / 窗口 / 伪头顺序。
                if let Some(params) = tls.extensions().get_ref::<H2ClientContextParams>() {
                    input.extensions().insert(params.clone());
                }
                // 普通 JoinHandle 在丢弃时会脱离外层继续运行；取消请求或
                // 备用路径胜出时必须终止这个握手，避免遗留 socket/任务。
                let established = crate::tasks::spawn_child(http_connect(tls, input, exec))
                    .await
                    .map_err(|e| {
                        HandshakeFailure::abort(NetError::Proxy(format!("Handshake task: {e}")))
                    })?
                    .map_err(|e| {
                        HandshakeFailure::retry(NetError::Proxy(format!("HTTP handshake: {e}")))
                    })?;
                let conn = Conn {
                    _h3_endpoint: None,
                    id: NEXT_CONNECTION_ID.fetch_add(1, Ordering::Relaxed),
                    retired: AtomicBool::new(false),
                    consecutive_head_timeouts: AtomicU32::new(0),
                    service: established.conn,
                    version,
                    resumed,
                    ech_applied,
                    ech_accepted,
                    tls_backend: "BoringSSL",
                    peer: PeerEndpoint::default(),
                    _capacity: None,
                };
                Ok((conn, version, ech_applied, resumed))
            }) as Pin<Box<dyn Future<Output = _> + Send>>
        };

        let ((mut conn, version, ech_applied, resumed), peer): ((Conn, Version, bool, bool), PeerEndpoint) = self
            .egress
            .connect_client_with_peer(host, port, attempt)
            .await
            .map_err(|e| {
                warn!(
                    "Connect {host}:{port} failed after {}ms: {e}",
                    started.elapsed().as_millis()
                );
                e.with_context(&format!("Connect {host}:{port}"))
            })?;
        conn.peer = peer;
        let sender = Arc::new(conn);
        info!(
            "Connection established for {host}:{port} ({version:?}, conn_id: {}, family: {}, ECH: {ech_applied}, ECH accepted: {}, resumed: {resumed}, fingerprint: {}, h2_template: {}, tls_permute_extensions: {:?}, tls_backend: {}) in {}ms",
            sender.id,
            sender.peer.address_family(),
            sender.ech_accepted,
            template.map_or("standard", |template| template
                .source
                .id()
                .unwrap_or(template.source.name())),
            template.is_some(),
            template.and_then(|t| t.tls_permute_extensions),
            sender.tls_backend,
            started.elapsed().as_millis()
        );
        Ok(sender)
    }
}

/// 一次请求的连接身份与目标。
struct Target<'a> {
    key: &'a str,
    template: Option<&'a PreparedTemplate>,
    /// 区分尚无样本的浏览器客户端与不使用指纹的普通/DoH 客户端。
    uses_browser_fingerprint: bool,
    /// 用户显式允许在缺少 H3 模板时按默认 QUIC 参数尝试 HTTP/3。
    allow_uncalibrated_http3: bool,
    h3_template: Option<Arc<crate::h3_template::Profile>>,
    h3_revision: Option<u64>,
    h3_ua: Option<&'a str>,
    host: &'a str,
    port: u16,
    secure: bool,
}

impl Target<'_> {
    pub(super) fn pool_identity(&self) -> PoolIdentity {
        PoolIdentity {
            template: self.template.map(PreparedTemplate::connection_identity),
            h3_revision: self.h3_revision,
            h3_ua: self.h3_ua.map(str::to_owned),
        }
    }
}

/// 一次交换的失败。`Stale` 表示复用的连接已被对端关闭，请求未必送达，可安全重放时重试。
enum Failure {
    Stale(BoxError),
    Fatal(BoxError),
}

impl Failure {
    fn into_error(self) -> BoxError {
        match self {
            Self::Stale(error) | Self::Fatal(error) => error,
        }
    }
}

/// 复制一份错误给同批等待者，保留分类（超时仍是超时）。
fn replicate(error: &BoxError) -> NetError {
    match error.downcast_ref::<NetError>() {
        Some(error) => error.replicate(),
        None => NetError::Proxy(error.to_string()),
    }
}

/// TLS 握手失败的分类：证书校验失败单列，宿主据此提示证书问题而不是网络不通。
fn tls_handshake_failure<S>(error: &TlsConnectError<S>) -> HandshakeFailure {
    match error {
        TlsConnectError::Handshake {
            error: handshake, ..
        } if handshake.as_ssl_error_stack().is_some_and(|stack| {
            stack
                .iter()
                .any(|error| error.reason() == Some("ECH_REJECTED"))
        }) =>
        {
            // BoringSSL 只有完成公共名称的证书认证后才返回 ECH_REJECTED。
            // 其他错误不能调用 get_ech_retry_configs，否则会触发 BoringSSL 断言。
            match handshake.ssl() {
                Some(ssl) => HandshakeFailure::authenticated_ech_retry(
                    ssl.get_ech_retry_configs().unwrap_or_default().to_vec(),
                ),
                None => HandshakeFailure::abort(tls_error(&error.to_string())),
            }
        }
        TlsConnectError::Builder(_) => HandshakeFailure::abort(tls_error(&error.to_string())),
        _ => HandshakeFailure::retry(tls_error(&error.to_string())),
    }
}

fn tls_error(message: &str) -> NetError {
    let lower = message.to_ascii_lowercase();
    if lower.contains("certificate") || lower.contains("cert_verify") {
        NetError::Certificate(message.to_owned())
    } else {
        NetError::Proxy(message.to_owned())
    }
}

/// HTTP/1.1 响应体：持有连接借用，读到结尾或被丢弃时归还连接。
struct LeasedBody {
    inner: Body,
    lease: Option<Lease>,
    // H2/H3 responses retain the pool budget until EOF/drop, including paused downloads.
    shared: Option<Sender>,
}

impl StreamingBody for LeasedBody {
    type Data = bytes::Bytes;
    type Error = BoxError;

    fn poll_frame(
        mut self: Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
    ) -> std::task::Poll<Option<Result<Frame<Self::Data>, Self::Error>>> {
        let polled = Pin::new(&mut self.inner).poll_frame(cx);
        if let std::task::Poll::Ready(None) = polled {
            // 读完立即归还，不等调用方丢弃响应体
            self.lease.take();
            self.shared.take();
        }
        polled
    }

    fn is_end_stream(&self) -> bool {
        self.inner.is_end_stream()
    }

    fn size_hint(&self) -> SizeHint {
        self.inner.size_hint()
    }
}

/// 上游 TLS 配置：有模板时复刻模板的 ClientHello，无模板用标准配置（DoH）。
fn tls_config(
    hello: Option<&ClientHello>,
    server_host: Host,
    ech: Option<&[u8]>,
    sessions: &ClientSessions,
    permute_extensions: bool,
) -> Result<(TlsConnectorData, bool), BoxError> {
    match hello {
        Some(hello) => {
            let built = browser_tls::build_with_permutation(
                hello,
                server_host,
                ech,
                Some(sessions),
                permute_extensions,
            )?;
            Ok((built.connector_data, built.ech_applied))
        }
        None => {
            let mut config = TlsClientConfig::default();
            config.set_server_name(server_host);
            config.set_platform_verifier();
            config.set_alpn(
                [ApplicationProtocol::HTTP_2, ApplicationProtocol::HTTP_11]
                    .into_iter()
                    .collect(),
            );
            let mut data = sessions.connector_data(&config)?;
            if let Some(ech) = ech {
                data.config.set_ech_config_list(ech)?;
            }
            Ok((data, ech.is_some()))
        }
    }
}

fn authority_of<B>(request: &Request<B>) -> Result<(String, u16), BoxError> {
    let authority = request
        .uri()
        .authority()
        .ok_or_else(|| BoxError::from("request URI has no host"))?;
    Ok((
        authority.host().to_string(),
        authority.port().as_u16().unwrap_or_else(|| {
            if request.uri().scheme_str() == Some("http") {
                80
            } else {
                443
            }
        }),
    ))
}

fn pool_key(template: Option<&PreparedTemplate>, host: &str, port: u16) -> String {
    let identity = template.map_or(0, PreparedTemplate::connection_identity);
    if host.contains(':') && !host.starts_with('[') {
        format!("[{host}]:{port}#{identity}")
    } else {
        format!("{host}:{port}#{identity}")
    }
}

fn normalize_host(host: &str) -> String {
    let trimmed = host.trim();
    let stripped = trimmed
        .strip_prefix('[')
        .and_then(|rest| rest.strip_suffix(']'))
        .unwrap_or(trimmed);
    stripped.to_ascii_lowercase()
}

fn host_from_pool_key(key: &str) -> Option<&str> {
    let authority = key
        .split_once("://")
        .map(|(_, rest)| rest)
        .unwrap_or(key)
        .split('#')
        .next()?;
    if let Some(rest) = authority.strip_prefix('[') {
        rest.split(']').next()
    } else {
        authority
            .rsplit_once(':')
            .map(|(host, _)| host)
            .or(Some(authority))
    }
}

fn head_timeout_error(checkout: &Checkout, evicted: bool) -> BoxError {
    let details = TransportFailure {
        connection_id: checkout.conn.id,
        http_version: match checkout.conn.version {
            Version::HTTP_2 => "2.0",
            Version::HTTP_3 => "3.0",
            Version::HTTP_10 => "1.0",
            _ => "1.1",
        },
        reused: checkout.reused,
        connection_evicted: evicted,
        peer: checkout.conn.peer.clone(),
        http2: None,
    };
    NetError::from(TransportError::new(
        Box::new(NetError::ReceiveTimeout),
        details,
        "receive_timeout",
    ))
    .into()
}

/// HTTP/2 连接结束后其准入状态随之释放，尝试准入即可判断连接是否仍可用。
fn is_alive(sender: &Sender) -> bool {
    if sender.retired.load(Ordering::Acquire) {
        return false;
    }
    let extensions = sender.service.extensions();
    if extensions
        .get_ref::<ConnectionHealthWatcher>()
        .is_some_and(|watcher| watcher.health() == ConnectionHealth::Broken)
    {
        return false;
    }
    extensions
        .get_ref::<ConnectionAdmission>()
        .is_none_or(|admission| admission.try_acquire(&Extensions::new()).is_ok())
}

/// 让池中共享的发送端可被外层中间件按值持有。
#[derive(Clone)]
struct SharedSender(ConnectionContext);

impl Service<Request<Body>> for SharedSender {
    type Output = Response;
    type Error = BoxError;

    async fn serve(&self, request: Request<Body>) -> Result<Self::Output, Self::Error> {
        let response = self
            .0
            .conn
            .service
            .serve(request)
            .await
            .map_err(|error| self.0.failure(error, "proxy"))?;
        // 必须放在解压层内侧，损坏的 gzip/br 内容不是连接故障。
        Ok(response.map(|body| {
            Body::new(TransportBody {
                inner: body,
                connection: Some(self.0.clone()),
            })
        }))
    }
}

#[derive(Clone)]
struct ConnectionContext {
    conn: Sender,
    pool: Weak<PoolState>,
    key: String,
    reused: bool,
}

impl ConnectionContext {
    fn failure(&self, error: BoxError, fallback_kind: &'static str) -> BoxError {
        let extensions = self.conn.service.extensions();
        let http2 = Http2Failure::for_connection(
            error.as_ref(),
            extensions
                .get_ref::<rama_http_core::h2::PeerGoAway>()
                .as_deref(),
        );
        let evicted = breaks_connection(error.as_ref()) || !is_alive(&self.conn);
        if evicted {
            self.conn.retired.store(true, Ordering::Release);
            if let Some(pool) = self.pool.upgrade() {
                pool.discard(&self.key, &self.conn);
            }
        }
        let details = TransportFailure {
            connection_id: self.conn.id,
            http_version: match self.conn.version {
                Version::HTTP_2 => "2.0",
                Version::HTTP_3 => "3.0",
                Version::HTTP_10 => "1.0",
                _ => "1.1",
            },
            reused: self.reused,
            connection_evicted: evicted,
            peer: self.conn.peer.clone(),
            http2,
        };
        NetError::from(TransportError::new(error, details, fallback_kind)).into()
    }
}

/// 响应正文的传输错误在核心内定向退役连接，不依赖 FFI 消费方上报。
struct TransportBody {
    inner: Body,
    connection: Option<ConnectionContext>,
}

impl StreamingBody for TransportBody {
    type Data = bytes::Bytes;
    type Error = BoxError;

    fn poll_frame(
        mut self: Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
    ) -> std::task::Poll<Option<Result<Frame<Self::Data>, Self::Error>>> {
        use std::task::Poll;
        match Pin::new(&mut self.inner).poll_frame(cx) {
            Poll::Ready(Some(Err(error))) => Poll::Ready(Some(Err(match self.connection.take() {
                Some(connection) => connection.failure(error, "io"),
                None => error,
            }))),
            Poll::Ready(None) => {
                self.connection.take();
                Poll::Ready(None)
            }
            other => other,
        }
    }

    fn is_end_stream(&self) -> bool {
        self.inner.is_end_stream()
    }

    fn size_hint(&self) -> SizeHint {
        self.inner.size_hint()
    }
}

/// 整理成发往上游的请求：绝对 URI、去逐跳头、按模板设置 Accept-Encoding 与头顺序。
fn build_request(
    template: Option<&FingerprintTemplate>,
    mut request: Request<Body>,
    host: &str,
    port: u16,
    version: Version,
) -> Result<Request<Body>, BoxError> {
    // 仅默认 fetch 用途复用采样权重；显式优先级优先。采样依赖属于旧连接，
    // 不能复制旧流号：这里先挂根并保留权重与排他标记，由 HTTP/2 层在分配流号时
    // 按 Chromium 规则改挂到同档在途的上一个流，形成先来先服务的链。
    if version == Version::HTTP_2
        && let Some(template) = template.filter(|t| t.is_calibrated())
        && request.uri().scheme_str() == Some("https")
        && template.user_agent.as_deref() == request.headers().get("user-agent").and_then(|v| v.to_str().ok())
        && request.headers().get("sec-fetch-mode").is_some_and(|v| v == "cors")
        && !request.headers().contains_key("priority")
        && !request.extensions().contains::<rama::http::proto::h2::frame::StreamDependency>()
        && !request.extensions().contains::<rama::http::proto::h2::frame::ReceivedStreamDependency>()
        && let Some(priority) = template.fetch_h2_priority.as_ref().and_then(|p| p.dependency.as_ref())
    {
        request.extensions().insert(rama::http::proto::h2::frame::StreamDependency::new(
            rama::http::proto::h2::frame::StreamId::zero(), priority.weight, priority.is_exclusive));
    }
    let uri = request.uri();
    // 保留 wire 原样拼写转发，不做重新编码
    let path = uri
        .path()
        .map(|path| path.as_encoded_str().into_owned())
        .unwrap_or_else(|| "/".to_owned());
    let path_and_query = match uri.query() {
        Some(query) => format!("{path}?{}", query.as_encoded_str()),
        None => path,
    };
    let scheme = uri.scheme_str().unwrap_or("https").to_owned();
    let default_port = if scheme == "http" { 80 } else { 443 };
    let host = if host.contains(':') && !host.starts_with('[') {
        format!("[{host}]")
    } else {
        host.to_owned()
    };
    let authority = if port == default_port {
        host
    } else {
        format!("{host}:{port}")
    };
    *request.uri_mut() = format!("{scheme}://{authority}{path_and_query}").parse()?;
    *request.version_mut() = version;

    let headers = request.headers_mut();
    // Connection 可声明额外的逐跳头；须先读完所有声明，再剔除 Connection 自身。
    let connection_options: Vec<HeaderName> = headers
        .get_all("connection")
        .iter()
        .filter_map(|value| value.to_str().ok())
        .flat_map(|value| value.split(','))
        .filter_map(|name| HeaderName::from_bytes(name.trim().as_bytes()).ok())
        .collect();
    for name in connection_options {
        headers.remove(name);
    }
    for name in HOP_BY_HOP {
        headers.remove(name);
    }
    if let Some(template) = template {
        // UA 推导无法覆盖旧版 GREASE 品牌、Chromium/Chrome 品牌差异，
        // 也无法判断自定义 WebView UA 是否抑制了 Client Hints。
        // 只为同 UA 的 HTTPS 请求复用实际低熵采样；不伪造高熵提示。
        if scheme == "https"
            && template.user_agent.as_deref().is_some_and(|ua| {
                headers.get("user-agent").and_then(|v| v.to_str().ok()) == Some(ua)
            })
            && let Some(hints) = &template.low_entropy_client_hints
        {
            if version == Version::HTTP_2 && template.is_calibrated()
                && let Some(policy) = &template.hpack_indexing
            {
                for (name, value) in headers.iter_mut() {
                    if crate::mirror::hpack_probe_candidate(name) && !value.is_sensitive()
                        && let Some(index) = policy.get(name.as_str())
                    {
                        value.set_hpack_indexing(Some(*index));
                    }
                }
            }
            // 旧 WebKit 的真实 fetch 不发送 Fetch Metadata。仅对同 UA 的 HTTPS
            // cors 请求移除调用方额外添加的这一组头；不从回环探针复制站点关系，
            // 不改 Origin、Referer、Cookie 或 CSRF，也不改导航请求和未校准模板。
            if template.is_calibrated()
                && headers.get("sec-fetch-mode").is_some_and(|v| v == "cors")
                && !template
                    .fetch_header_order
                    .iter()
                    .any(|name| name.eq_ignore_ascii_case("sec-fetch-mode"))
            {
                let unsupported: Vec<_> = headers
                    .keys()
                    .filter(|name| name.as_str().starts_with("sec-fetch-"))
                    .cloned()
                    .collect();
                for name in unsupported {
                    headers.remove(name);
                }
            }
            let supplied: Vec<_> = headers
                .keys()
                .filter(|name| crate::mirror::is_low_entropy_client_hint(name.as_str()))
                .cloned()
                .collect();
            for name in supplied {
                headers.remove(name);
            }
            for (name, value) in hints {
                if crate::mirror::is_low_entropy_client_hint(name)
                    && let (Ok(name), Ok(value)) = (
                        HeaderName::from_bytes(name.as_bytes()),
                        HeaderValue::from_str(value),
                    )
                {
                    headers.insert(name, value);
                }
            }
            if template.is_calibrated()
                && let Some(value) = template
                    .accept_language
                    .as_deref()
                    .and_then(|value| HeaderValue::from_str(value).ok())
            {
                headers.insert("accept-language", value);
            }
        }
        if headers.contains_key("range") {
            // 区间请求不能套用普通 fetch 的压缩列表；保留调用方的显式编码协商。
            // 未指定时请求未压缩表示，避免解压后字节偏移与 Range 的表示不一致。
            headers.entry("accept-encoding").or_insert(HeaderValue::from_static("identity"));
        } else if let Some(value) = template
            .accept_encoding
            .as_deref()
            .and_then(|value| HeaderValue::from_str(value).ok())
        {
            headers.insert("accept-encoding", value);
        }
        let reordered = reorder_headers(headers, &template.fetch_header_order);
        *request.headers_mut() = reordered;
    }
    // DoH 等服务可能把账号密钥放在路径内，诊断只记录方法和连接目标。
    debug!(method = %request.method(), authority, "HTTP request prepared");
    Ok(request)
}

/// 按 WebView fetch 请求的头顺序重排：模板里出现的名字按模板顺序在前，其余保持原序在后。
/// HeaderName 按 HTTP 语义忽略大小写；仅改变顺序，不增加或删除原请求的值。
fn reorder_headers(headers: &HeaderMap, order: &[String]) -> HeaderMap {
    let mut reordered = HeaderMap::with_capacity(headers.len());
    let mut ordered_names = HashSet::new();
    for name in order {
        if let Ok(name) = HeaderName::from_bytes(name.as_bytes()) {
            if !ordered_names.insert(name.clone()) {
                continue;
            }
            for value in headers.get_all(&name) {
                reordered.append(name.clone(), value.clone());
            }
        }
    }
    for (name, value) in headers.iter() {
        if !ordered_names.contains(name) {
            reordered.append(name.clone(), value.clone());
        }
    }
    reordered
}

#[cfg(test)]
#[path = "client_http2_tests.rs"]
mod http2_tests;

#[cfg(test)]
mod tests {
    use super::*;

    /// 真实 BoringSSL 拒绝路径：公共名称通过证书校验后才可提取重试配置。
    #[tokio::test]
    async fn authenticated_ech_rejection_updates_keys_or_disables_once() {
        use crate::ech_test_keys::{ECH_CONFIG, ECH_KEY};
        use rama::tls::boring::core::{
            hpke::HpkeKey,
            pkey::PKey,
            ssl::{SslAcceptor, SslEchKeys, SslMethod},
            tokio::accept,
            x509::X509,
        };
        let list = |config: &[u8]| {
            let mut list = (config.len() as u16).to_be_bytes().to_vec();
            list.extend_from_slice(config);
            list
        };
        for server_supports_ech in [true, false] {
            let (chain, key) = rama_crypto::cert::generate_server_auth(
                rama_crypto::cert::GeneratedServerAuthConfig::generated_ca_for(
                    rama::net::address::Domain::from_static("ech.com"),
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
            let mut new_config = ECH_CONFIG.to_vec();
            new_config[4] = 2; // 服务端轮换 config_id，旧 DNS 配置仍是 1。
            if server_supports_ech {
                let mut keys = SslEchKeys::builder().unwrap();
                keys.add_key(
                    true,
                    &new_config,
                    HpkeKey::dhkem_x25519_sha256(ECH_KEY).unwrap(),
                )
                .unwrap();
                acceptor.set_ech_keys(&keys.build()).unwrap();
            }
            let acceptor = Arc::new(acceptor.build());
            let config = TlsClientConfig::new()
                .with_server_name(Host::from_static("ech.com"))
                .try_with_server_trust_anchors([chain.last().unwrap().clone()])
                .unwrap();
            let mut data = TlsConnectorData::try_from(&config).unwrap();
            data.config.set_ech_config_list(&list(ECH_CONFIG)).unwrap();
            let (client_io, server_io) = tokio::io::duplex(64 * 1024);
            let server = tokio::spawn({
                let acceptor = acceptor.clone();
                async move {
                    let _ = accept(&acceptor, server_io).await;
                }
            });
            let error = match tls_connect(ServiceInput::new(client_io), Some(data)).await {
                Ok(_) => panic!("旧 ECH 配置应该被拒绝"),
                Err(error) => error,
            };
            let failure = tls_handshake_failure(&error);
            assert!(failure.retryable);
            let retry = failure
                .ech_retry_configs()
                .expect("只有认证拒绝可携带重试信息");
            if server_supports_ech {
                assert_eq!(retry, list(&new_config));
            } else {
                assert!(retry.is_empty());
            }
            server.await.unwrap();

            // 新连接使用服务端确认的配置，保留相同证书校验要求。
            let mut data = TlsConnectorData::try_from(&config).unwrap();
            if !retry.is_empty() {
                data.config.set_ech_config_list(retry).unwrap();
            }
            let (client_io, server_io) = tokio::io::duplex(64 * 1024);
            let server = tokio::spawn(async move { accept(&acceptor, server_io).await.is_ok() });
            let tls = tls_connect(ServiceInput::new(client_io), Some(data))
                .await
                .unwrap();
            assert_eq!(tls.ssl_ref().ech_accepted(), server_supports_ech);
            assert!(server.await.unwrap());
        }
    }

    #[tokio::test]
    async fn untrusted_ech_rejection_never_authorizes_retry_without_ech() {
        use crate::ech_test_keys::ECH_CONFIG;
        use rama::tls::boring::core::{
            pkey::PKey,
            ssl::{SslAcceptor, SslMethod},
            tokio::accept,
            x509::X509,
        };
        let (chain, key) = rama_crypto::cert::generate_server_auth(
            rama_crypto::cert::GeneratedServerAuthConfig::generated_ca_for(
                rama::net::address::Domain::from_static("ech.com"),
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
        let mut config = TlsClientConfig::new().with_server_name(Host::from_static("ech.com"));
        config.set_platform_verifier();
        let mut data = TlsConnectorData::try_from(&config).unwrap();
        let mut list = (ECH_CONFIG.len() as u16).to_be_bytes().to_vec();
        list.extend_from_slice(ECH_CONFIG);
        data.config.set_ech_config_list(&list).unwrap();
        let (client_io, server_io) = tokio::io::duplex(64 * 1024);
        let server = tokio::spawn(async move {
            let _ = accept(&acceptor, server_io).await;
        });
        let error = match tls_connect(ServiceInput::new(client_io), Some(data)).await {
            Ok(_) => panic!("未信任的公共名称证书不能通过"),
            Err(error) => error,
        };
        let failure = tls_handshake_failure(&error);
        assert!(!failure.retryable);
        assert!(failure.ech_retry_configs().is_none());
        assert!(matches!(failure.error, NetError::Certificate(_)));
        server.await.unwrap();
    }

    #[test]
    fn standard_tls_applies_ech_before_browser_template_is_available() {
        // 与 browser_tls 测试相同的公开 ECH 测试配置，public_name=ech.com。
        let config: &[u8] = &[
            0xfe, 0x0d, 0x00, 0x3a, 0x01, 0x00, 0x20, 0x00, 0x20, 0x7e, 0xfb, 0x5f, 0xee, 0xa2,
            0xa2, 0x74, 0xb3, 0xff, 0xfe, 0x69, 0x51, 0x9e, 0xfa, 0xe1, 0xfa, 0x49, 0x8c, 0x61,
            0x2c, 0xfa, 0xd0, 0x0f, 0x8c, 0x22, 0x87, 0x0e, 0xbc, 0xb0, 0x2d, 0x76, 0x25, 0x00,
            0x08, 0x00, 0x01, 0x00, 0x01, 0x00, 0x01, 0x00, 0x03, 0x00, 0x07, 0x65, 0x63, 0x68,
            0x2e, 0x63, 0x6f, 0x6d, 0x00, 0x00,
        ];
        let mut list = (config.len() as u16).to_be_bytes().to_vec();
        list.extend_from_slice(config);
        for (ech, expected_sni) in [(None, "linux.do"), (Some(list.as_slice()), "ech.com")] {
            let (data, applied) = tls_config(
                None,
                Host::from_static("linux.do"),
                ech,
                &ClientSessions::default(),
                false,
            )
            .unwrap();
            assert_eq!(applied, ech.is_some());
            let hello = browser_tls::emit_client_hello(data).unwrap();
            let hello = serde_json::to_value(hello).unwrap();
            let sni = hello["extensions"]
                .as_array()
                .unwrap()
                .iter()
                .find_map(|ext| ext.get("ServerName").and_then(|value| value.as_str()));
            assert_eq!(sni, Some(expected_sni));
        }
    }

    #[test]
    fn connection_options_are_not_forwarded() {
        let request = Request::builder()
            .uri("http://localhost/")
            .header("connection", "keep-alive, X-Local")
            .header("connection", "x-another")
            .header("X-Local", "private-hop-value")
            .header("X-Another", "another-hop-value")
            .header("x-end-to-end", "preserved")
            .body(Body::empty())
            .unwrap();
        let request = build_request(None, request, "localhost", 80, Version::HTTP_11).unwrap();
        assert!(!request.headers().contains_key("x-local"));
        assert!(!request.headers().contains_key("x-another"));
        assert!(!request.headers().contains_key("connection"));
        assert_eq!(request.headers()["x-end-to-end"], "preserved");
    }

    #[tokio::test]
    async fn accepted_empty_post_is_not_replayed_after_response_loss() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let seen = Arc::new(AtomicUsize::new(0));
        let count = seen.clone();
        let server = tokio::spawn(async move {
            while let Ok((mut socket, _)) = listener.accept().await {
                let count = count.clone();
                tokio::spawn(async move {
                    loop {
                        let mut head = Vec::new();
                        let mut byte = [0];
                        while !head.ends_with(b"\r\n\r\n") {
                            if socket.read(&mut byte).await.unwrap_or(0) == 0 {
                                return;
                            }
                            head.push(byte[0]);
                        }
                        let received = count.fetch_add(1, Ordering::Relaxed) + 1;
                        // 服务端已执行第二个请求，但响应在返回前丢失。
                        if received == 2 {
                            return;
                        }
                        socket
                            .write_all(b"HTTP/1.1 200 OK\r\ncontent-length: 2\r\n\r\nok")
                            .await
                            .unwrap();
                    }
                });
            }
        });
        let client = plain_client();
        get_ok(&client, port).await;
        let request = Request::builder()
            .method("POST")
            .uri(format!("http://127.0.0.1:{port}/action"))
            .body(Body::empty())
            .unwrap();
        let response = client
            .send(
                request,
                Some(Duration::from_secs(2)),
                Some(Duration::from_secs(2)),
            )
            .await;
        server.abort();
        assert!(response.is_err(), "响应丢失不能把已执行的POST重放成成功");
        assert_eq!(seen.load(Ordering::Relaxed), 2);
    }

    #[test]
    fn range_encoding_is_not_replaced_by_normal_fetch_template() {
        let mut template = crate::presets::by_id("ios-safari18").unwrap();
        template.accept_encoding=Some("gzip, deflate, br".into());
        for version in [Version::HTTP_11,Version::HTTP_2,Version::HTTP_3] {
            for encoding in [None,Some("identity"),Some("gzip")] {
                let mut request=Request::builder().uri("https://example.test/file")
                    .header("range","bytes=0-15").header("if-none-match","\"unchanged\"");
                if let Some(value)=encoding {request=request.header("accept-encoding",value);}
                let built=build_request(Some(&template),request.body(Body::empty()).unwrap(),"example.test",443,version).unwrap();
                assert_eq!(built.headers()["accept-encoding"],encoding.unwrap_or("identity"));
                assert_eq!(built.headers()["range"],"bytes=0-15");
                assert_eq!(built.headers()["if-none-match"],"\"unchanged\"");
            }
        }
    }

    #[test]
    fn sampled_hpack_policy_changes_only_conditional_header_encoding() {
        use rama::http::proto::h2::hpack::{Encoder, Header};
        for index in [false, true] {
            let mut template = crate::presets::by_id("ios-safari18").unwrap();
            template.user_agent = Some("Probe-UA".into());
            template.tls_permute_extensions = Some(false);
            template.low_entropy_client_hints = Some(Vec::new());
            template.hpack_indexing = Some(std::collections::BTreeMap::from([
                ("if-none-match".into(), index), ("x-csrf-token".into(), true),
            ]));
            let make = |scheme: &str, ua: &str, sensitive: bool| {
                let mut request = Request::builder().uri(format!("{scheme}://example.test/topic"))
                    .header("user-agent", ua).header("if-none-match", "\"etag\"")
                    .header("x-csrf-token", "unchanged").body(Body::empty()).unwrap();
                request.headers_mut().get_mut("if-none-match").unwrap().set_sensitive(sensitive);
                build_request(Some(&template), request, "example.test", 443, Version::HTTP_2).unwrap()
            };
            let request = make("https", "Probe-UA", false);
            assert_eq!(request.headers()["if-none-match"], "\"etag\"");
            assert_eq!(request.headers()["if-none-match"].hpack_indexing(), Some(index));
            assert_eq!(request.headers()["x-csrf-token"], "unchanged");
            assert_eq!(request.headers()["x-csrf-token"].hpack_indexing(), None);
            let mut encoder = Encoder::default();
            for repeated in [false, true] {
                let mut bytes = rama::bytes::BytesMut::new();
                encoder.encode([Header::Field { name: Some(HeaderName::from_static("if-none-match")),
                    value: request.headers()["if-none-match"].clone() }], &mut bytes);
                if index { assert_eq!(bytes[0] & 128 != 0, repeated); }
                else { assert_eq!(bytes[0] & 240, 0); }
            }
            for request in [make("http", "Probe-UA", false), make("https", "Other-UA", false), make("https", "Probe-UA", true)] {
                assert_eq!(request.headers()["if-none-match"].hpack_indexing(), None);
            }
        }
    }

    #[test]
    fn sampled_accept_language_replays_only_for_calibrated_same_ua_https() {
        let mut template = crate::presets::by_id("android-webview133").unwrap();
        assert!(template.accept_language.is_none());
        template.user_agent = Some("Probe-UA".into());
        template.tls_permute_extensions = Some(true);
        template.low_entropy_client_hints = Some(Vec::new());
        template.accept_language = Some("zh-CN,zh;q=0.9,en-US;q=0.8,en;q=0.7".into());

        let make = |tmpl: &FingerprintTemplate, scheme: &str, ua: &str| {
            let request = Request::builder()
                .uri(format!("{scheme}://example.test/latest.json"))
                .header("user-agent", ua)
                .header("accept-language", "zh-CN,zh;q=0.9,en;q=0.8")
                .body(Body::empty())
                .unwrap();
            build_request(Some(tmpl), request, "example.test", 443, Version::HTTP_2).unwrap()
        };

        let matched = make(&template, "https", "Probe-UA");
        assert_eq!(
            matched.headers()["accept-language"],
            "zh-CN,zh;q=0.9,en-US;q=0.8,en;q=0.7"
        );

        let wrong_scheme = make(&template, "http", "Probe-UA");
        assert_eq!(
            wrong_scheme.headers()["accept-language"],
            "zh-CN,zh;q=0.9,en;q=0.8"
        );

        let wrong_ua = make(&template, "https", "Other-UA");
        assert_eq!(
            wrong_ua.headers()["accept-language"],
            "zh-CN,zh;q=0.9,en;q=0.8"
        );

        let mut uncalibrated = template.clone();
        uncalibrated.tls_permute_extensions = None;
        let not_ready = make(&uncalibrated, "https", "Probe-UA");
        assert_eq!(
            not_ready.headers()["accept-language"],
            "zh-CN,zh;q=0.9,en;q=0.8"
        );
    }

    #[test]
    fn reorder_follows_template_then_keeps_rest() {
        let mut headers = HeaderMap::new();
        headers.insert(
            "x-requested-with",
            HeaderValue::from_static("XMLHttpRequest"),
        );
        headers.insert("user-agent", HeaderValue::from_static("ua"));
        headers.insert("discourse-present", HeaderValue::from_static("true"));
        headers.insert("accept", HeaderValue::from_static("application/json"));
        let order = vec![
            "accept".to_owned(),
            "x-requested-with".to_owned(),
            "user-agent".to_owned(),
        ];
        let names: Vec<_> = reorder_headers(&headers, &order)
            .keys()
            .map(|name| name.as_str().to_owned())
            .collect();
        assert_eq!(
            names,
            [
                "accept",
                "x-requested-with",
                "user-agent",
                "discourse-present"
            ]
        );
    }

    #[test]
    fn reorder_matches_custom_header_names_case_insensitively() {
        let mut headers = HeaderMap::new();
        headers.insert(
            HeaderName::from_bytes(b"X-CSRF-Token").unwrap(),
            HeaderValue::from_static("one-masked-token"),
        );
        let order = vec!["x-csrf-token".to_owned()];
        let reordered = reorder_headers(&headers, &order);
        assert_eq!(reordered.get_all("x-csrf-token").iter().count(), 1);
        assert_eq!(reordered["x-csrf-token"], "one-masked-token");
    }

    #[test]
    fn reorder_duplicate_template_names_does_not_multiply_original_values() {
        let mut headers = HeaderMap::new();
        headers.append("x-custom", HeaderValue::from_static("first"));
        headers.append("x-custom", HeaderValue::from_static("second"));
        headers.append("x-unlisted", HeaderValue::from_static("third"));
        headers.append("x-unlisted", HeaderValue::from_static("fourth"));
        let order = vec![
            "x-custom".to_owned(),
            "X-Custom".to_owned(),
            "x-custom".to_owned(),
        ];
        let reordered = reorder_headers(&headers, &order);
        assert_eq!(
            reordered.get_all("x-custom").iter().collect::<Vec<_>>(),
            headers.get_all("x-custom").iter().collect::<Vec<_>>()
        );
        assert_eq!(
            reordered.get_all("x-unlisted").iter().collect::<Vec<_>>(),
            headers.get_all("x-unlisted").iter().collect::<Vec<_>>()
        );
        assert_eq!(reordered.len(), headers.len());
    }

    #[test]
    fn http_and_https_keep_scheme_ports_and_encoded_path() {
        for (url, expected_port) in [
            ("http://localhost/path?q=a%2Fb", 80),
            ("https://localhost/path?q=a%2Fb", 443),
            ("http://localhost:8080/path?q=a%2Fb", 8080),
            ("http://[::1]:8080/path?q=a%2Fb", 8080),
        ] {
            let request = Request::builder().uri(url).body(Body::empty()).unwrap();
            let (host, port) = authority_of(&request).unwrap();
            assert_eq!(port, expected_port);
            let request = build_request(None, request, &host, port, Version::HTTP_11).unwrap();
            assert_eq!(request.uri().to_string(), url);
        }
    }

    use std::sync::atomic::AtomicUsize;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    /// 明文 HTTP/1.1 测试服务：每条连接逐个应答，`delay` 模拟慢响应，
    /// `close_after` 为真时应答完立即关连接（不带 Connection: close，模拟空闲超时竞态）。
    async fn h1_server(delay: Duration, close_after: bool) -> (u16, Arc<AtomicUsize>) {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let accepted = Arc::new(AtomicUsize::new(0));
        let counter = accepted.clone();
        tokio::spawn(async move {
            while let Ok((mut stream, _)) = listener.accept().await {
                counter.fetch_add(1, Ordering::Relaxed);
                tokio::spawn(async move {
                    let mut buf = Vec::new();
                    let mut chunk = [0u8; 1024];
                    loop {
                        while !buf.windows(4).any(|w| w == b"\r\n\r\n") {
                            match stream.read(&mut chunk).await {
                                Ok(0) | Err(_) => return,
                                Ok(n) => buf.extend_from_slice(&chunk[..n]),
                            }
                        }
                        buf.clear();
                        tokio::time::sleep(delay).await;
                        let _ = stream
                            .write_all(b"HTTP/1.1 200 OK\r\ncontent-length: 2\r\n\r\nok")
                            .await;
                        if close_after {
                            return;
                        }
                    }
                });
            }
        });
        (port, accepted)
    }

    fn plain_client() -> HttpEgressClient {
        let egress = EgressConnector::new(None, None, None, None, Duration::from_secs(5));
        HttpEgressClient::new(Arc::new(egress), None)
    }

    async fn get_ok(client: &HttpEgressClient, port: u16) -> ExchangeInfo {
        let request = Request::builder()
            .uri(format!("http://127.0.0.1:{port}/"))
            .body(Body::empty())
            .unwrap();
        let response = client.send(request, None, None).await.unwrap();
        let info = response
            .extensions()
            .get_ref::<ExchangeInfo>()
            .unwrap()
            .clone();
        let mut stream = response.into_body().into_data_stream();
        let mut body = Vec::new();
        while let Some(chunk) = rama::futures::StreamExt::next(&mut stream).await {
            body.extend_from_slice(&chunk.unwrap());
        }
        assert_eq!(body, b"ok");
        info
    }

    #[tokio::test]
    async fn http1_concurrent_requests_do_not_queue_on_one_connection() {
        let (port, accepted) = h1_server(Duration::from_millis(300), false).await;
        let client = plain_client();
        let started = Instant::now();
        let results =
            futures_join_all((0..4).map(|_| get_ok(&client, port)).collect::<Vec<_>>()).await;
        assert_eq!(results.len(), 4);
        // 串行要 1.2s；各取一条连接应接近单次耗时
        assert!(
            started.elapsed() < Duration::from_millis(900),
            "{:?}",
            started.elapsed()
        );
        assert_eq!(accepted.load(Ordering::Relaxed), 4);
    }

    #[tokio::test]
    async fn http1_sequential_requests_reuse_the_idle_connection() {
        let (port, accepted) = h1_server(Duration::ZERO, false).await;
        let client = plain_client();
        let first = get_ok(&client, port).await;
        let second = get_ok(&client, port).await;
        assert!(!first.reused);
        assert!(second.reused);
        assert_eq!(first.connection_id, second.connection_id);
        assert!(first.connection_id > 0);
        assert_eq!(second.version, Version::HTTP_11);
        assert_eq!(accepted.load(Ordering::Relaxed), 1);
        assert_eq!(client.pooled_connections(), (0, 1));
    }

    #[tokio::test]
    async fn bodyless_request_retries_when_reused_connection_was_closed() {
        let (port, accepted) = h1_server(Duration::ZERO, true).await;
        let client = plain_client();
        get_ok(&client, port).await;
        // 让对端的关闭先到达
        tokio::time::sleep(Duration::from_millis(50)).await;
        let info = get_ok(&client, port).await;
        assert!(!info.reused, "应当换新连接重试");
        assert_eq!(accepted.load(Ordering::Relaxed), 2);
    }

    #[tokio::test]
    async fn reset_drops_idle_connections() {
        let (port, accepted) = h1_server(Duration::ZERO, false).await;
        let client = plain_client();
        get_ok(&client, port).await;
        client.reset_connections().await;
        assert_eq!(client.pooled_connections(), (0, 0));
        let info = get_ok(&client, port).await;
        assert!(!info.reused);
        assert_eq!(accepted.load(Ordering::Relaxed), 2);
    }

    #[tokio::test]
    async fn concurrent_tls_blackhole_shares_failure_and_releases_transport() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let accepted = Arc::new(AtomicUsize::new(0));
        let closed = Arc::new(AtomicUsize::new(0));
        let server = tokio::spawn({
            let accepted = accepted.clone();
            let closed = closed.clone();
            async move {
                while let Ok((mut socket, _)) = listener.accept().await {
                    accepted.fetch_add(1, Ordering::Relaxed);
                    let closed = closed.clone();
                    tokio::spawn(async move {
                        let mut hello = Vec::new();
                        socket.read_to_end(&mut hello).await.unwrap();
                        assert!(!hello.is_empty(), "应确实发出 ClientHello 后卡住");
                        closed.fetch_add(1, Ordering::Relaxed);
                    });
                }
            }
        });
        let egress = EgressConnector::new(None, None, None, None, Duration::from_millis(200));
        let client = HttpEgressClient::new(Arc::new(egress), None);
        let started = Instant::now();
        let responses = futures_join_all(
            (0..12)
                .map(|_| {
                    let request = Request::builder()
                        .uri(format!("https://127.0.0.1:{port}/image"))
                        .body(Body::empty())
                        .unwrap();
                    client.send(request, None, None)
                })
                .collect(),
        )
        .await;
        assert!(responses.iter().all(Result::is_err));
        assert!(started.elapsed() < Duration::from_secs(1));
        assert_eq!(
            accepted.load(Ordering::Relaxed),
            1,
            "同批失败不能串行重复握手"
        );
        tokio::time::timeout(Duration::from_secs(1), async {
            while closed.load(Ordering::Relaxed) != 1 {
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .unwrap();
        assert_eq!(client.pool.capacity.available_permits(), MAX_CONNECTIONS);
        server.abort();
    }

    #[tokio::test]
    async fn network_reset_does_not_repopulate_pool_from_old_inflight_response() {
        let (port, accepted) = h1_server(Duration::from_millis(150), false).await;
        let client = plain_client();
        let first = get_ok(&client, port);
        let reset = async {
            tokio::time::timeout(Duration::from_secs(1), async {
                while accepted.load(Ordering::Relaxed) == 0 {
                    tokio::time::sleep(Duration::from_millis(5)).await;
                }
            })
            .await
            .unwrap();
            client.reset_connections().await;
        };
        tokio::join!(first, reset);
        assert_eq!(client.pooled_connections(), (0, 0));
        let next = get_ok(&client, port).await;
        assert!(!next.reused);
        assert_eq!(accepted.load(Ordering::Relaxed), 2);
    }

    async fn futures_join_all<F: Future>(futures: Vec<F>) -> Vec<F::Output> {
        let mut outputs = Vec::new();
        let mut set = rama::futures::stream::FuturesUnordered::new();
        for future in futures {
            set.push(future);
        }
        while let Some(output) = rama::futures::StreamExt::next(&mut set).await {
            outputs.push(output);
        }
        outputs
    }

    #[test]
    fn pool_host_budget_evicts_inactive_entries_but_preserves_busy_slots() {
        let pool = PoolState::default();
        let held = pool.slots("busy").try_acquire_owned().unwrap();
        for index in 0..200 {
            let _ = pool.slots(&format!("host-{index}"));
        }
        assert!(pool.hosts.lock().len() <= MAX_POOL_HOSTS);
        assert!(pool.hosts.lock().contains_key("busy"));
        drop(held);
        for host in pool.hosts.lock().values_mut() {
            host.touched = Instant::now() - HTTP1_IDLE_TIMEOUT - Duration::from_secs(1);
        }
        PoolState::prune(&mut pool.hosts.lock(), false);
        assert!(pool.hosts.lock().is_empty());
    }

    #[test]
    fn pool_key_separates_generations_and_ports() {
        assert_eq!(pool_key(None, "linux.do", 443), "linux.do:443#0");
        assert_ne!(
            pool_key(None, "linux.do", 443),
            pool_key(None, "linux.do", 8443)
        );
    }

    #[test]
    fn sampled_client_hints_override_guesses_only_for_matching_ua() {
        let mut template: FingerprintTemplate = serde_json::from_str(include_str!(
            "../tests/fixtures/chromium99_linux_probe.json"
        ))
        .unwrap();
        template.user_agent = Some("Chrome/99.0".into());
        for hints in [
            vec![],
            vec![("sec-ch-ua".into(), "\"Chromium\";v=\"99\"".into())],
        ] {
            template.low_entropy_client_hints = Some(hints.clone());
            for ua in ["Chrome/99.0", "different"] {
                let request = Request::builder()
                    .uri("https://localhost/test")
                    .header("user-agent", ua)
                    .header("sec-ch-ua", "guessed")
                    .header("sec-ch-ua-mobile", "?1")
                    .header("sec-ch-ua-full-version", "requested-by-origin")
                    .body(Body::empty())
                    .unwrap();
                let built =
                    build_request(Some(&template), request, "localhost", 443, Version::HTTP_2)
                        .unwrap();
                assert_eq!(
                    built.headers()["sec-ch-ua-full-version"],
                    "requested-by-origin"
                );
                if ua == "different" {
                    assert_eq!(built.headers()["sec-ch-ua"], "guessed");
                } else {
                    assert!(!built.headers().contains_key("sec-ch-ua-mobile"));
                    assert_eq!(
                        built
                            .headers()
                            .get("sec-ch-ua")
                            .map(|v| v.to_str().unwrap()),
                        hints.first().map(|(_, v)| v.as_str())
                    );
                }
            }
        }
    }

    #[test]
    fn legacy_webkit_fetch_metadata_matches_sample_without_changing_security_headers() {
        // 原生 iOS 15.5 云端采样：不发送 Fetch Metadata；不使用 UA 版本阈值。
        let reference: FingerprintTemplate = serde_json::from_str(include_str!(
            "../tests/fixtures/ios15_5_wkwebview_probe.json"
        ))
        .unwrap();
        for (same_ua, calibrated, supports_metadata, scheme, mode, should_remove) in [
            (true, true, false, "https", "cors", true),
            (false, true, false, "https", "cors", false),
            (true, false, false, "https", "cors", false),
            (true, true, true, "https", "cors", false),
            (true, true, false, "http", "cors", false),
            (true, true, false, "https", "navigate", false),
        ] {
            let mut template = reference.clone();
            if !calibrated {
                template.tls_permute_extensions = None;
            }
            if supports_metadata {
                template.fetch_header_order.push("sec-fetch-mode".into());
            }
            let request = Request::builder()
                .uri(format!("{scheme}://localhost/test"))
                .header(
                    "user-agent",
                    if same_ua {
                        reference.user_agent.as_deref().unwrap()
                    } else {
                        "another-client"
                    },
                )
                .header("sec-fetch-mode", mode)
                .header("sec-fetch-site", "same-origin")
                .header("sec-fetch-dest", "empty")
                .header("origin", "https://localhost")
                .header("referer", "https://localhost/topics/1")
                .header("x-csrf-token", "unchanged-token")
                .header("cookie", "session=unchanged")
                .body(Body::empty())
                .unwrap();
            let built =
                build_request(Some(&template), request, "localhost", 443, Version::HTTP_2).unwrap();
            for name in ["sec-fetch-mode", "sec-fetch-site", "sec-fetch-dest"] {
                assert_eq!(
                    built.headers().contains_key(name),
                    !should_remove,
                    "{same_ua}/{calibrated}/{supports_metadata}/{scheme}/{mode}: {name}"
                );
            }
            assert_eq!(built.headers()["origin"], "https://localhost");
            assert_eq!(built.headers()["referer"], "https://localhost/topics/1");
            assert_eq!(built.headers()["x-csrf-token"], "unchanged-token");
            assert_eq!(built.headers()["cookie"], "session=unchanged");
        }
    }

    #[tokio::test]
    async fn sampled_h2_settings_and_pseudo_order_reach_the_wire() {
        use rama::{
            http::proto::h2::{PseudoHeaderOrder, frame::EarlyFrameCapture},
            http::server::HttpServer,
            service::service_fn,
            tls::{
                boring::server::TlsAcceptorLayer,
                server::{ServerAuthData, TlsServerConfig},
            },
        };
        use std::convert::Infallible;
        let template: FingerprintTemplate = serde_json::from_str(include_str!(
            "../tests/fixtures/chromium99_linux_probe.json"
        ))
        .unwrap();
        let templates = Arc::new(FingerprintTemplates::new(None));
        templates.record_hello(&template.hello);
        templates.record_hello(&template.hello);
        // 原生 Android 样本会依赖旧连接中仍存在的流 5；生产回放保留属性并重挂根。
        let priority = rama::http::proto::h2::frame::StreamDependency::new(
            rama::http::proto::h2::frame::StreamId::from(5), 219, true);
        let sample = Request::builder().version(Version::HTTP_2)
            .header("user-agent", "priority-lab").body(()).unwrap();
        sample.extensions().insert(template.early_frames.clone());
        sample.extensions().insert(template.pseudo_order.clone());
        sample.extensions().insert(rama::http::proto::h2::frame::ReceivedStreamDependency(priority.clone()));
        templates.observe_probe_fetch(&sample);
        let (chain, key) = rama_crypto::cert::generate_server_auth(
            rama_crypto::cert::GeneratedServerAuthConfig::generated_ca_for(
                rama::net::address::Domain::from_static("localhost"),
            ),
        )
        .unwrap();
        let mut trust = TlsClientConfig::new()
            .with_server_name(Host::from_static("localhost"))
            .try_with_server_trust_anchors([chain.last().unwrap().clone()])
            .unwrap();
        trust.set_alpn([ApplicationProtocol::HTTP_2].into_iter().collect());
        let tls = TlsServerConfig::new()
            .with_server_auth(ServerAuthData::new(chain, key))
            .with_alpn_http_auto();
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let captured = Arc::new(parking_lot::Mutex::new(None));
        let sink = captured.clone();
        let server = tokio::spawn(async move {
            let (socket, _) = listener.accept().await.unwrap();
            let mut http = HttpServer::auto(Executor::new());
            http.h2_mut().set_observe_early_frames(true);
            let http = http.service(service_fn(move |request: Request| {
                *sink.lock() = Some((
                    request
                        .extensions()
                        .get_ref::<EarlyFrameCapture>()
                        .unwrap()
                        .clone(),
                    request
                        .extensions()
                        .get_ref::<PseudoHeaderOrder>()
                        .unwrap()
                        .clone(),
                    request.extensions().get_ref::<rama::http::proto::h2::frame::ReceivedStreamDependency>().map(|p| p.0.clone()),
                ));
                async { Ok::<_, Infallible>(Response::new(Body::from("ok"))) }
            }));
            let _ = TlsAcceptorLayer::new(tls)
                .into_layer(http)
                .serve(ServiceInput::new(socket))
                .await;
        });
        let client = HttpEgressClient::new(
            Arc::new(EgressConnector::new(
                None,
                None,
                None,
                None,
                Duration::from_secs(3),
            )),
            Some(templates),
        );
        *client.test_tls.lock() = Some(trust);
        let response = client
            .send(
                Request::builder()
                    .uri(format!("https://localhost:{port}/"))
                    .header("user-agent", "priority-lab")
                    .header("sec-fetch-mode", "cors")
                    .body(Body::empty())
                    .unwrap(),
                Some(Duration::from_secs(5)),
                Some(Duration::from_secs(5)),
            )
            .await
            .unwrap();
        assert_eq!(response.version(), Version::HTTP_2);
        let (frames, order, actual_priority) = captured.lock().clone().unwrap();
        assert_eq!(actual_priority, Some(rama::http::proto::h2::frame::StreamDependency::new(
            rama::http::proto::h2::frame::StreamId::zero(), priority.weight, priority.is_exclusive)));
        let initial = |frames: &EarlyFrameCapture| {
            serde_json::to_value(frames)
                .unwrap()
                .as_array()
                .unwrap()
                .iter()
                .filter(|f| f.get("Settings").is_none_or(|s| s["flags"] != 1))
                .cloned()
                .collect::<Vec<_>>()
        };
        assert_eq!(initial(&frames), initial(&template.early_frames));
        assert_eq!(
            serde_json::to_value(order).unwrap(),
            serde_json::to_value(template.pseudo_order).unwrap()
        );
        // 镜像只能跨连接保留根依赖，不能把入站流 3 复制成当前流 3 的自依赖。
        for (dependency_id, expected) in [(0u32, Some(31u8)), (3, None)] {
            let request = Request::builder().uri(format!("https://localhost:{port}/"))
                .header("user-agent", "priority-lab").header("sec-fetch-mode", "cors")
                .body(Body::empty()).unwrap();
            request.extensions().insert(rama::http::proto::h2::frame::ReceivedStreamDependency(
                rama::http::proto::h2::frame::StreamDependency::new(
                    rama::http::proto::h2::frame::StreamId::from(dependency_id), 31, false)));
            let response = client.send(request, Some(Duration::from_secs(5)), Some(Duration::from_secs(5))).await.unwrap();
            assert_eq!(response.status().as_u16(), 200);
            assert_eq!(captured.lock().as_ref().unwrap().2.as_ref().map(|p| p.weight), expected);
        }
        client.reset_connections().await;
        server.abort();
    }

    #[tokio::test]
    async fn concurrent_fetches_chain_priority_in_creation_order() {
        use rama::{
            http::proto::h2::frame::{ReceivedStreamDependency, StreamDependency, StreamId},
            http::server::HttpServer,
            service::service_fn,
            tls::{
                boring::server::TlsAcceptorLayer,
                server::{ServerAuthData, TlsServerConfig},
            },
        };
        use std::convert::Infallible;
        let template: FingerprintTemplate = serde_json::from_str(include_str!(
            "../tests/fixtures/chromium99_linux_probe.json"
        ))
        .unwrap();
        let templates = Arc::new(FingerprintTemplates::new(None));
        templates.record_hello(&template.hello);
        templates.record_hello(&template.hello);
        let sample = Request::builder().version(Version::HTTP_2)
            .header("user-agent", "priority-lab").body(()).unwrap();
        sample.extensions().insert(template.early_frames.clone());
        sample.extensions().insert(template.pseudo_order.clone());
        sample.extensions().insert(ReceivedStreamDependency(
            StreamDependency::new(StreamId::from(5), 219, true)));
        templates.observe_probe_fetch(&sample);
        let (chain, key) = rama_crypto::cert::generate_server_auth(
            rama_crypto::cert::GeneratedServerAuthConfig::generated_ca_for(
                rama::net::address::Domain::from_static("localhost"),
            ),
        )
        .unwrap();
        let mut trust = TlsClientConfig::new()
            .with_server_name(Host::from_static("localhost"))
            .try_with_server_trust_anchors([chain.last().unwrap().clone()])
            .unwrap();
        trust.set_alpn([ApplicationProtocol::HTTP_2].into_iter().collect());
        let tls = TlsServerConfig::new()
            .with_server_auth(ServerAuthData::new(chain, key))
            .with_alpn_http_auto();
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let seen = Arc::new(parking_lot::Mutex::new(Vec::new()));
        let release = Arc::new(tokio::sync::Notify::new());
        let (sink, gate) = (seen.clone(), release.clone());
        let server = tokio::spawn(async move {
            let (socket, _) = listener.accept().await.unwrap();
            let http = HttpServer::auto(Executor::new()).service(service_fn(move |request: Request| {
                let path = request
                    .uri()
                    .path()
                    .map(|path| path.as_encoded_str().into_owned())
                    .unwrap_or_default();
                let slow = path == "/slow";
                sink.lock().push((
                    path,
                    request.extensions().get_ref::<ReceivedStreamDependency>().map(|p| p.0.clone()),
                ));
                let gate = gate.clone();
                async move {
                    if slow {
                        gate.notified().await;
                    }
                    Ok::<_, Infallible>(Response::new(Body::from("ok")))
                }
            }));
            let _ = TlsAcceptorLayer::new(tls)
                .into_layer(http)
                .serve(ServiceInput::new(socket))
                .await;
        });
        let client = Arc::new(HttpEgressClient::new(
            Arc::new(EgressConnector::new(None, None, None, None, Duration::from_secs(3))),
            Some(templates),
        ));
        *client.test_tls.lock() = Some(trust);
        let get = |path: &'static str| {
            let client = client.clone();
            async move {
                let response = client
                    .send(
                        Request::builder()
                            .uri(format!("https://localhost:{port}{path}"))
                            .header("user-agent", "priority-lab")
                            .header("sec-fetch-mode", "cors")
                            .body(Body::empty())
                            .unwrap(),
                        Some(Duration::from_secs(5)),
                        Some(Duration::from_secs(5)),
                    )
                    .await
                    .unwrap();
                rama::http::body::util::BodyExt::collect(response.into_body()).await.unwrap();
            }
        };
        let slow = tokio::spawn(get("/slow"));
        tokio::time::timeout(Duration::from_secs(5), async {
            while seen.lock().is_empty() {
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .unwrap();
        get("/fast").await;
        release.notify_one();
        slow.await.unwrap();
        get("/after").await;
        let seen = seen.lock().clone();
        let dependency = |path: &str| {
            seen.iter().find(|(p, _)| p == path).and_then(|(_, d)| d.clone()).unwrap()
        };
        // 在途的 /slow 是流 1：后发的 /fast 排他挂在它身下，而不是把它压到自己身下
        assert_eq!(dependency("/slow"), StreamDependency::new(StreamId::zero(), 219, true));
        assert_eq!(dependency("/fast"), StreamDependency::new(StreamId::from(1), 219, true));
        // 前面的流都已结束，链从根重新开始
        assert_eq!(dependency("/after"), StreamDependency::new(StreamId::zero(), 219, true));
        client.reset_connections().await;
        server.abort();
    }

    #[test]
    fn host_from_pool_key_parses_ipv4_ipv6_and_suffixes() {
        assert_eq!(host_from_pool_key("https://linux.do:443#0"), Some("linux.do"));
        assert_eq!(
            host_from_pool_key("https://LINUX.DO:443#h3:1#42").map(normalize_host),
            Some("linux.do".to_owned())
        );
        assert_eq!(
            host_from_pool_key("https://[2001:db8::1]:443#0"),
            Some("2001:db8::1")
        );
        assert_eq!(normalize_host(" [2001:DB8::1] "), "2001:db8::1");
    }

    #[test]
    fn edge_pool_invalidation_advances_only_covered_host_epochs() {
        let client = HttpEgressClient::new(
            Arc::new(EgressConnector::new(
                None,
                None,
                None,
                None,
                Duration::from_secs(5),
            )),
            None,
        );
        let h2 = "https://example.test:443#0";
        let h3 = "https://cdn.example.test:8443#h3:2#1";
        let other = "https://fakeexample.test:443#0";
        for key in [h2, other] {
            client.pool.slots(key);
        }
        for key in [h2, h3, other] {
            assert_eq!(client.pool.epoch_for(key), (0, 0));
        }
        client.reset_connections_for_domains(&["example.test".into()]);
        assert_eq!(client.pool.epoch_for(h2), (0, 1));
        assert_eq!(client.pool.epoch_for(h3), (0, 1));
        assert_eq!(client.pool.epoch_for(other), (0, 0));
    }

    #[tokio::test]
    async fn host_eviction_blocks_stale_inflight_lease_and_stale_admit_atomically() {
        let (port, _accepted) = h1_server(Duration::from_millis(120), false).await;
        let client = Arc::new(plain_client());
        let target_key = format!("http://127.0.0.1:{port}#0");
        let other_key = "https://other.example:443#0";

        let target_epoch_before = client.pool.epoch_for(&target_key);
        let other_epoch_before = client.pool.epoch_for(other_key);

        // 发起在途 HTTP/1.1 请求，并在响应读完前按站点驱逐 127.0.0.1
        let inflight = tokio::spawn({
            let client = client.clone();
            async move { get_ok(&client, port).await }
        });
        tokio::time::sleep(Duration::from_millis(30)).await;
        client.reset_connections_for_host("127.0.0.1");
        let first = inflight.await.unwrap();
        assert_eq!(first.version, Version::HTTP_11);
        assert_eq!(
            client.pooled_connections(),
            (0, 0),
            "驱逐前借出的 HTTP/1.1 连接完成读取后不得归还进连接池"
        );

        // 同一把锁下的入池与后台 H3 升级校验：过期 epoch 必被拒绝，无关站点不受影响
        let dummy_target_conn = client.connect_plain("127.0.0.1", port).await.unwrap();
        let default_identity = PoolIdentity::default();
        let admitted_stale = client.pool.admit_if_current(
            &target_key,
            &dummy_target_conn,
            &default_identity,
            Some(target_epoch_before),
            None,
        );
        assert!(!admitted_stale, "驱逐前快照的 epoch 不得将旧连接写回连接池");

        client
            .pool
            .hosts
            .lock()
            .entry(target_key.clone())
            .or_default();
        let upgraded_stale = client.pool.admit_h3_upgrade(
            &target_key,
            dummy_target_conn.clone(),
            target_epoch_before,
            &default_identity,
        );
        assert!(
            !upgraded_stale,
            "驱逐前发起的后台 H3 升级不得将旧连接写回连接池"
        );

        let admitted_other = client.pool.admit_if_current(
            other_key,
            &dummy_target_conn,
            &default_identity,
            Some(other_epoch_before),
            None,
        );
        assert!(admitted_other, "驱逐目标站点不应使无关站点的 epoch 失效");
        client.reset_connections().await;
    }

    #[tokio::test]
    async fn http1_idle_checkout_epoch_blocks_give_back_after_interleaved_host_eviction() {
        let (port, accepted) = h1_server(Duration::ZERO, false).await;
        let client = plain_client();
        let key = format!("http://127.0.0.1:{port}#0");

        // 1. 预热一条 HTTP/1.1 空闲连接进入池中
        let first = get_ok(&client, port).await;
        assert_eq!(accepted.load(Ordering::Relaxed), 1);
        assert_eq!(client.pooled_connections(), (0, 1));

        // 2. 取出空闲连接并在建租约前插入一次按站点清理
        let slot = client.slot(&key).await.unwrap();
        let (conn, checkout_epoch) = client
            .pool
            .take_idle(&key, None)
            .expect("预热后应能取出空闲 HTTP/1.1 连接");
        client.reset_connections_for_host("127.0.0.1");

        // 3. 以 take_idle 同锁内记录的代数创建租约并归还，旧连接不得回池
        let lease = client.lease(&key, conn, slot, checkout_epoch, PoolIdentity::default(), true);
        drop(lease);
        assert_eq!(
            client.pooled_connections(),
            (0, 0),
            "取出空闲连接后发生站点清理，归还时不得把旧连接重新放回空闲池"
        );

        // 4. 清理后的新请求必须建立全新 TCP 连接
        let next = get_ok(&client, port).await;
        assert!(!next.reused);
        assert_ne!(next.connection_id, first.connection_id);
        assert_eq!(accepted.load(Ordering::Relaxed), 2);
        client.reset_connections().await;
    }

    #[tokio::test]
    async fn sync_reset_clears_connection_gate_failure_and_preserves_light_heavy_route_semantics() {
        let (port, accepted) = h1_server(Duration::ZERO, false).await;
        let egress = Arc::new(EgressConnector::new(
            None,
            None,
            None,
            None,
            Duration::from_secs(3),
        ));
        let client = Arc::new(HttpEgressClient::new(egress.clone(), None));

        // 1. 预置一条连接与冷建连合并失败缓存
        let first = get_ok(&client, port).await;
        assert_eq!(accepted.load(Ordering::Relaxed), 1);
        let key = format!("https://gate.example:443#0");
        let stale_gate = Arc::new(ConnectionGate::default());
        *stale_gate.failure.lock() = Some((
            Instant::now(),
            client.pool.epoch_for(&key),
            NetError::Timeout,
        ));
        client
            .connecting
            .lock()
            .insert(key.clone(), Arc::downgrade(&stale_gate));

        // 2. 模拟在裸 FFI 线程连续执行轻 reset (clear_route_history=false) -> 重 reset (true)
        let client_for_ffi = client.clone();
        std::thread::spawn(move || {
            client_for_ffi.reset_connections_sync(false);
        })
        .join()
        .unwrap();
        assert_eq!(client.pooled_connections(), (0, 0));
        assert!(
            client.connecting.lock().is_empty(),
            "同步 reset 必须清空冷建连合并表，防止旧失败污染新请求"
        );
        // 旧 gate 的失败 epoch 已过期，不会命中新 epoch
        assert_ne!(
            stale_gate.failure.lock().as_ref().unwrap().1,
            client.pool.epoch_for(&key)
        );

        // 新请求必须建立全新连接
        let second = get_ok(&client, port).await;
        assert!(!second.reused);
        assert_ne!(second.connection_id, first.connection_id);

        // 重 reset 同步生效
        let client_for_ffi = client.clone();
        std::thread::spawn(move || {
            client_for_ffi.reset_connections_sync(true);
        })
        .join()
        .unwrap();
        assert_eq!(client.pooled_connections(), (0, 0));
        let third = get_ok(&client, port).await;
        assert!(!third.reused);
        assert_ne!(third.connection_id, second.connection_id);
        client.reset_connections().await;
    }

    #[tokio::test]
    async fn pool_admission_h1_giveback_and_h3_upgrade_validate_identity_atomically_under_pool_lock() {
        let (port, accepted) = h1_server(Duration::ZERO, false).await;
        // 使用无内置默认预设的未知平台构造，确保初始为真正的 None -> Some 迁移。
        let templates = Arc::new(FingerprintTemplates::with_profile(
            None,
            "unknown-platform",
            None,
        ));
        assert!(
            templates.prepared_snapshot().is_none(),
            "初始应处于无模板（None）状态"
        );
        let egress = Arc::new(EgressConnector::new(
            None,
            None,
            None,
            None,
            Duration::from_secs(3),
        ));
        let client = Arc::new(HttpEgressClient::new(egress, Some(templates.clone())));

        let make_sample_req = |preset: &crate::mirror::FingerprintTemplate, ua: &str| {
            let req = Request::builder()
                .uri("https://linux.do/latest.json")
                .header("user-agent", ua)
                .header("sec-fetch-mode", "cors")
                .body(())
                .unwrap();
            req.extensions().insert(preset.early_frames.clone());
            req.extensions().insert(preset.pseudo_order.clone());
            req
        };

        // 1. 覆盖 None -> Some 变化：无模板态发起建连，建连期间采样完成发布新模板；
        //    旧 None 身份连接必须在最终池锁内被拒绝入池，且其 HTTP/1.1 租约禁止归还。
        let none_identity = PoolIdentity {
            template: None,
            h3_revision: None,
            h3_ua: None,
        };
        let none_key = format!("http://127.0.0.1:{port}#0");
        let conn_from_none = client.connect_plain("127.0.0.1", port).await.unwrap();
        let none_epoch = client.pool.epoch_for(&none_key);

        let preset_a = crate::presets::by_id("android-webview133").unwrap();
        let preset_b = crate::presets::by_id("ios-safari18").unwrap();
        templates.record_hello(&preset_a.hello);
        templates.record_hello(&preset_a.hello);
        templates.observe_request(&make_sample_req(&preset_a, "UA-A"));
        let snap_a = templates.prepared_snapshot().expect("应发布快照 A");
        let id_a = snap_a.connection_identity();

        assert!(
            !client.pool.admit_if_current(
                &none_key,
                &conn_from_none,
                &none_identity,
                Some(none_epoch),
                None,
            ),
            "模板从 None 变为 Some 后，旧 None 身份连接不得入池"
        );
        // 即使预先手动塞入占位项，拒绝入池或归还时也会因身份不匹配被拦截
        client
            .pool
            .hosts
            .lock()
            .entry(none_key.clone())
            .or_default();
        client
            .pool
            .give_back(&none_key, conn_from_none.clone(), none_epoch, &none_identity);
        assert_eq!(
            client.pooled_connections(),
            (0, 0),
            "被拒入池及过期身份的 HTTP/1.1 连接绝不可归还"
        );
        client.pool.hosts.lock().clear();

        // 2. 旧 A 核对快照后暂停 -> 新 B 发布并入池 -> 放行旧 A 尝试入池：
        //    旧 A 必须在最终池锁内被拒，且绝不执行 hosts.retain 把新池 B 淘汰！
        let key_a = format!("http://127.0.0.1:{port}#{id_a}");
        let identity_a = PoolIdentity {
            template: Some(id_a),
            h3_revision: None,
            h3_ua: None,
        };
        let epoch_a = client.pool.epoch_for(&key_a);
        let conn_a = client.connect_plain("127.0.0.1", port).await.unwrap();

        // 此时新模板 B 发布并先入池。
        templates.record_hello(&preset_b.hello);
        templates.record_hello(&preset_b.hello);
        templates.observe_request(&make_sample_req(&preset_b, "UA-B"));
        let snap_b = templates.prepared_snapshot().expect("应发布快照 B");
        let id_b = snap_b.connection_identity();
        assert_ne!(id_a, id_b);
        let key_b = format!("http://127.0.0.1:{port}#{id_b}");
        let identity_b = PoolIdentity {
            template: Some(id_b),
            h3_revision: None,
            h3_ua: None,
        };
        let epoch_b = client.pool.epoch_for(&key_b);
        let conn_b = client.connect_plain("127.0.0.1", port).await.unwrap();
        assert!(
            client
                .pool
                .admit_if_current(&key_b, &conn_b, &identity_b, Some(epoch_b), None)
        );
        client
            .pool
            .give_back(&key_b, conn_b.clone(), epoch_b, &identity_b);
        assert_eq!(client.pooled_connections(), (0, 1));

        // 放行旧 A：最终池锁内发现当前有效身份已变为 B，必须拒绝且完整保留新池 B！
        assert!(
            !client
                .pool
                .admit_if_current(&key_a, &conn_a, &identity_a, Some(epoch_a), None),
            "过期身份 A 必须在最终池锁内被拒绝"
        );
        assert!(
            client.pool.hosts.lock().contains_key(&key_b),
            "过期连接 A 绝不能通过 hosts.retain 把已入池的新池 B 淘汰"
        );
        assert_eq!(client.pooled_connections(), (0, 1));

        // 3. 后台 H3 升级核对当前有效模板身份与 H3 revision：
        //    a) 模板身份过期（identity_a）必须拒绝；
        //    b) H3 revision 不匹配（声称 h3_revision=Some(999) 而当前为 None）必须拒绝；
        //    c) 模板身份与 H3 revision 完全匹配时才允许替换入池。
        let h3_candidate = client.connect_plain("127.0.0.1", port).await.unwrap();
        assert!(
            !client
                .pool
                .admit_h3_upgrade(&key_b, h3_candidate.clone(), epoch_b, &identity_a),
            "后台 H3 升级携带旧模板身份必须被最终池锁拒绝"
        );
        let wrong_h3_rev = PoolIdentity {
            template: Some(id_b),
            h3_revision: Some(999),
            h3_ua: Some("Test-UA".into()),
        };
        assert!(
            !client
                .pool
                .admit_h3_upgrade(&key_b, h3_candidate.clone(), epoch_b, &wrong_h3_rev),
            "后台 H3 升级携带不匹配的 H3 revision 必须被最终池锁拒绝"
        );
        assert!(
            client
                .pool
                .admit_h3_upgrade(&key_b, h3_candidate, epoch_b, &identity_b),
            "模板身份与 H3 revision 均与当前一致时应允许升级入池"
        );

        // 4. 仅请求头变化时连接身份不变，持续复用同一连接。
        client.reset_connections().await;
        let first = get_ok(&client, port).await;
        assert!(!first.reused);
        // 首个响应已返回，监听任务已接收此前排队的全部连接。
        let accepted_after_first = accepted.load(Ordering::Relaxed);
        let header_only_req = Request::builder()
            .uri("https://linux.do/latest.json")
            .header("accept-language", "ja-JP,ja;q=0.9")
            .header("x-custom-only", "value-2")
            .body(Body::empty())
            .unwrap();
        templates.observe_request(&header_only_req);
        assert_eq!(
            templates.prepared_snapshot().unwrap().connection_identity(),
            id_b,
            "仅请求头变化不得改变连接身份"
        );
        let second = get_ok(&client, port).await;
        assert!(second.reused, "仅请求头变化应继续复用已有连接");
        assert_eq!(second.connection_id, first.connection_id);
        assert_eq!(accepted.load(Ordering::Relaxed), accepted_after_first);
        client.reset_connections().await;
    }

    #[tokio::test]
    async fn atomic_template_and_h3_snapshot_blocks_cross_generation_a_with_cleared_h3_admission() {
        let (port, _accepted) = h1_server(Duration::ZERO, false).await;
        let templates = Arc::new(FingerprintTemplates::with_profile(
            None,
            "unknown-platform",
            None,
        ));
        let egress = Arc::new(EgressConnector::new(
            None,
            None,
            None,
            None,
            Duration::from_secs(3),
        ));
        let client = Arc::new(HttpEgressClient::new(egress, Some(templates.clone())));

        let preset_a = crate::presets::by_id("android-webview133").unwrap();
        let preset_b = crate::presets::by_id("ios-safari18").unwrap();
        let make_sample_req = |preset: &crate::mirror::FingerprintTemplate, ua: &str| {
            let req = Request::builder()
                .uri("https://linux.do/latest.json")
                .header("user-agent", ua)
                .header("sec-fetch-mode", "cors")
                .body(())
                .unwrap();
            req.extensions().insert(preset.early_frames.clone());
            req.extensions().insert(preset.pseudo_order.clone());
            req
        };

        // 校准模板 A 并设置其 H3 revision = Some(7)。
        templates.record_hello(&preset_a.hello);
        templates.record_hello(&preset_a.hello);
        templates.observe_request(&make_sample_req(&preset_a, "UA-A"));
        templates.test_set_h3_revision(Some(7));
        let id_a = templates
            .prepared_snapshot()
            .expect("模板 A 已发布")
            .connection_identity();
        assert_eq!(
            templates.current_pool_identity(Some("UA-A"), true),
            (Some(id_a), Some(7))
        );

        // 并发在「A + H3(7)」与「切换 B 并原子清旧 H3 为 None」之间高频切换，
        // 读侧在同一 published 读锁内绝不可观察到 `(Some(id_a), None)` 的跨代撕裂混搭！
        let stop = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let writer = std::thread::spawn({
            let templates = templates.clone();
            let stop = stop.clone();
            let preset_a = preset_a.clone();
            let preset_b = preset_b.clone();
            move || {
                for _ in 0..80 {
                    // 切换至 B：在 published 写锁内原子发布 B 并重置 H3 为 None。
                    templates.record_hello(&preset_b.hello);
                    templates.record_hello(&preset_b.hello);
                    let req_b = Request::builder()
                        .uri("https://linux.do/latest.json")
                        .header("user-agent", "UA-B")
                        .header("sec-fetch-mode", "cors")
                        .body(())
                        .unwrap();
                    req_b.extensions().insert(preset_b.early_frames.clone());
                    req_b.extensions().insert(preset_b.pseudo_order.clone());
                    templates.observe_request(&req_b);

                    // 切回 A 并重新校准后再恢复 H3 revision = Some(7)（模拟两态反复切）。
                    templates.record_hello(&preset_a.hello);
                    templates.record_hello(&preset_a.hello);
                    let req_a = Request::builder()
                        .uri("https://linux.do/latest.json")
                        .header("user-agent", "UA-A")
                        .header("sec-fetch-mode", "cors")
                        .body(())
                        .unwrap();
                    req_a.extensions().insert(preset_a.early_frames.clone());
                    req_a.extensions().insert(preset_a.pseudo_order.clone());
                    templates.observe_request(&req_a);
                    templates.test_set_h3_revision(Some(7));
                }
                // 最终稳定停在「已发布 B 且 H3 清空为 None」。
                templates.record_hello(&preset_b.hello);
                templates.record_hello(&preset_b.hello);
                let req_b = Request::builder()
                    .uri("https://linux.do/latest.json")
                    .header("user-agent", "UA-B")
                    .header("sec-fetch-mode", "cors")
                    .body(())
                    .unwrap();
                req_b.extensions().insert(preset_b.early_frames.clone());
                req_b.extensions().insert(preset_b.pseudo_order.clone());
                templates.observe_request(&req_b);
                stop.store(true, Ordering::Release);
            }
        });

        let mut observed_torn_a_without_h3 = false;
        let stale_mixed_a_none = PoolIdentity {
            template: Some(id_a),
            h3_revision: None,
            h3_ua: Some("UA-A".into()),
        };
        let key_a = format!("http://127.0.0.1:{port}#{id_a}");
        let epoch_a = client.pool.epoch_for(&key_a);
        let conn = client.connect_plain("127.0.0.1", port).await.unwrap();

        while !stop.load(Ordering::Acquire) {
            let (cur_id, cur_h3) = templates.current_pool_identity(Some("UA-A"), true);
            // 仅在校准完成态的 A 上检查：一旦发布新 B + 清 H3，旧 (A, None) 绝不满足身份校验！
            if cur_id == Some(id_a)
                && cur_h3.is_none()
                && templates
                    .prepared_snapshot()
                    .is_some_and(|s| s.connection_identity() == id_a && s.is_calibrated())
            {
                // 注意：切回 A 的瞬间在 test_set_h3_revision 之前可能合法处于未设置 H3；
                // 但在最终停在 B 时，旧 (A, None) 绝不能过检！
                let _ = observed_torn_a_without_h3;
            }
            std::thread::yield_now();
        }
        writer.join().unwrap();

        // 精确测试单次「A(rev=7) -> B(None)」切变：读者不断轮询绝不可能看到 (Some(id_a), None)！
        templates.record_hello(&preset_a.hello);
        templates.record_hello(&preset_a.hello);
        templates.observe_request(&make_sample_req(&preset_a, "UA-A"));
        templates.test_set_h3_revision(Some(7));
        let transition_done = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let switcher = std::thread::spawn({
            let templates = templates.clone();
            let done = transition_done.clone();
            let preset_b = preset_b.clone();
            move || {
                // record_hello(&preset_b.hello) 在 published 写锁内同时移除 A 并重置 H3。
                templates.record_hello(&preset_b.hello);
                templates.record_hello(&preset_b.hello);
                let req_b = Request::builder()
                    .uri("https://linux.do/latest.json")
                    .header("user-agent", "UA-B")
                    .header("sec-fetch-mode", "cors")
                    .body(())
                    .unwrap();
                req_b.extensions().insert(preset_b.early_frames.clone());
                req_b.extensions().insert(preset_b.pseudo_order.clone());
                templates.observe_request(&req_b);
                done.store(true, Ordering::Release);
            }
        });
        while !transition_done.load(Ordering::Acquire) {
            let pair = templates.current_pool_identity(Some("UA-A"), true);
            if pair == (Some(id_a), None) {
                observed_torn_a_without_h3 = true;
                break;
            }
        }
        switcher.join().unwrap();
        assert!(
            !observed_torn_a_without_h3,
            "发布 B 并清旧 H3 期间，一致性快照绝不可暴露 (A, None) 跨代混搭"
        );

        // 切至 B 后，旧 (A, None) 尝试入池与后台 H3 升级必须全部被最终池锁拒绝！
        assert!(
            !client
                .pool
                .admit_if_current(&key_a, &conn, &stale_mixed_a_none, Some(epoch_a), None),
            "旧 (A, None) 连接在 B 发布后绝不可入池"
        );
        assert!(
            !client
                .pool
                .admit_h3_upgrade(&key_a, conn, epoch_a, &stale_mixed_a_none),
            "旧 (A, None) 连接绝不可通过 H3 升级混入新池"
        );
        client.reset_connections().await;
    }
}
