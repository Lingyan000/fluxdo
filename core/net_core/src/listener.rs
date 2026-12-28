//! 本地监听：只服务本机的 WebView 与指纹采样，固定绑回环地址。
//!
//! 按连接首字节分流：
//! - TLS 握手（0x16）→ 指纹采样端点（[`crate::probe`]），WebView 直接访问
//!   `https://localhost:<端口>/fluxdo-probe`；
//! - `CONNECT host:port` → WebView 的代理请求。DoH / 代理模式下走镜像 MITM
//!   （[`crate::mirror`]），明文 WebSocket 单独校验握手，CF 验证域走隧道直连；
//! - `GET http://…` / `GET ws://…` → 仅代理模式接受明文 WebSocket 升级；
//! - `GET /__fluxdo/template` → 宿主查询模板状态。
//!
//! dio 的请求**不走**这里，它经 FFI 直接进 [`crate::client`]，不占回环 socket。

use std::{
    collections::HashMap,
    io::Cursor,
    net::SocketAddr,
    pin::Pin,
    sync::{
        Arc, OnceLock, Weak,
        atomic::{AtomicU64, Ordering},
    },
    task::{Context, Poll},
    time::Duration,
};

use parking_lot::{Mutex, RwLock};
use tokio::{
    io::{AsyncBufRead, AsyncBufReadExt, AsyncRead, AsyncWrite, AsyncWriteExt, BufReader, ReadBuf},
    net::{TcpListener, TcpStream},
    sync::Semaphore,
    task::JoinSet,
};
use tokio_util::sync::CancellationToken;
use tracing::{debug, error, info, warn};

use crate::edge_select::SelectedEdge;
use crate::egress::EgressConnector;
use crate::error::{NetError, Result};
use crate::mirror::{FingerprintTemplates, MirrorRelay};
use crate::probe::{ProbeEndpoint, TLS_HANDSHAKE_RECORD};
use crate::tasks::TaskGroup;

mod websocket;

/// 宿主查询模板状态的路径。
const TEMPLATE_STATUS_PATH: &str = "/__fluxdo/template";
/// 从 accept 起，首字节 peek + 请求行 + 全部 HTTP/CONNECT 请求头共用的绝对截止时间。
const HANDSHAKE_HEADER_TIMEOUT: Duration = Duration::from_secs(10);
/// 写入简单控制响应（200/400/502/模板状态）的保护上限。
const CONTROL_WRITE_TIMEOUT: Duration = Duration::from_secs(5);
/// 单行请求行长度硬上限。
const MAX_REQUEST_LINE_BYTES: usize = 8 * 1024;
/// 单行请求头长度硬上限。
const MAX_HEADER_LINE_BYTES: usize = 8 * 1024;
/// 请求行 + 全部请求头总字节硬上限。
const MAX_HEADERS_TOTAL_BYTES: usize = 64 * 1024;
/// 请求头最大行数硬上限。
const MAX_HEADER_COUNT: usize = 128;
/// 本地监听并发活动连接硬上限，满额后直接拒绝新 socket 并在释放后恢复。
const MAX_ACTIVE_CONNECTIONS: usize = 256;
/// `stop` 释放监听 socket 后等待在途连接响应取消优雅退出的有界时间。
const SHUTDOWN_GRACE_TIMEOUT: Duration = Duration::from_millis(500);

/// 按规范化 host 登记的活跃 WebView CONNECT 会话表。
type ActiveTunnels = Arc<Mutex<HashMap<String, HashMap<u64, ActiveTunnel>>>>;

struct ActiveTunnel {
    cancel: CancellationToken,
    // 不同出口的优选版本各自从零开始，不能只凭版本号驱逐跨 UA 刷新的连接。
    edge: Option<(Weak<EgressConnector>, u64)>,
}

/// 离开作用域时自动注销活跃隧道，避免连接异常结束留下悬挂条目。
struct ActiveTunnelGuard {
    tunnels: ActiveTunnels,
    host: String,
    id: u64,
}

impl ActiveTunnelGuard {
    fn set_edge(
        &self,
        connector: &Arc<EgressConnector>,
        edge: SelectedEdge,
        cancel: &CancellationToken,
    ) {
        if !connector.with_current_edge(edge, || {
            if let Some(entry) = self
                .tunnels
                .lock()
                .get_mut(&self.host)
                .and_then(|entries| entries.get_mut(&self.id))
            {
                entry.edge = Some((Arc::downgrade(connector), edge.revision));
            }
        }) {
            cancel.cancel();
        }
    }
}

impl Drop for ActiveTunnelGuard {
    fn drop(&mut self) {
        let mut map = self.tunnels.lock();
        if let Some(entries) = map.get_mut(&self.host) {
            entries.remove(&self.id);
            if entries.is_empty() {
                map.remove(&self.host);
            }
        }
    }
}

/// 仅单测使用：在 `drop(listener)` 前延迟指定时长，用于验证停机/unwind 路径确实等待了监听释放。
#[cfg(test)]
pub(crate) static TEST_DELAY_BEFORE_DROP_LISTENER: Mutex<Option<Duration>> = Mutex::new(None);

/// 字段按声明顺序析构。先交出 socket，再通知等待方可接管或重新绑定。
struct ServingSocket {
    socket: Arc<TcpListener>,
    _release: SocketRelease,
}

struct SocketRelease(Arc<Listener>);

impl Drop for SocketRelease {
    fn drop(&mut self) {
        self.0.socket_released.send_replace(true);
        // 异常退出也要结束与本次监听共用令牌的后台采样任务。
        self.0.stop();
    }
}

/// 新连接按同一份配置选择出口和采样端点。已建立的 CONNECT 独立完成转发。
struct ListenerRoutes {
    connector: Arc<EgressConnector>,
    /// WebView MITM 的镜像出口；None 表示本次不做 MITM（直连模式）
    mirror: Option<Arc<MirrorRelay>>,
    probe: ProbeEndpoint,
    probes: TaskGroup,
}

impl ListenerRoutes {
    fn new(
        connector: Arc<EgressConnector>,
        mirror: Option<Arc<MirrorRelay>>,
        probe: ProbeEndpoint,
    ) -> Self {
        Self {
            connector,
            mirror,
            probe,
            probes: TaskGroup::default(),
        }
    }

    fn belongs_to(&self, templates: &Arc<FingerprintTemplates>) -> bool {
        Arc::ptr_eq(self.probe.templates(), templates)
    }

    async fn start_probes(&self) {
        crate::h3_probe::start(self.probe.templates().clone(), &self.probes).await;
    }
}

/// 本地监听器。
pub struct Listener {
    routes: RwLock<Arc<ListenerRoutes>>,
    local_addr: Arc<RwLock<Option<SocketAddr>>>,
    /// 仅在同地址重配置时提前取得强引用。普通关停不受旧核心引用寿命影响。
    serving_socket: OnceLock<Weak<TcpListener>>,
    /// 活跃的 WebView CONNECT 隧道/镜像连接：按 host 索引，供验证完成或切网时
    /// 主动断开旧连接，迫使 WebView 重建到当前出口节点。
    active_tunnels: ActiveTunnels,
    next_tunnel_id: AtomicU64,
    /// 主循环和 CONNECT 共用关停信号，采样任务跟随浏览器身份单独轮换。
    tasks: TaskGroup,
    /// 监听 socket 已 `drop(listener)` 释放的信号，供同端口重绑等待端口就绪。
    socket_released: tokio::sync::watch::Sender<bool>,
    /// 活动连接硬上限信号量。
    connection_permits: Arc<Semaphore>,
    handshake_header_timeout: Duration,
    shutdown_grace_timeout: Duration,
    #[cfg(test)]
    reaped_tasks: Arc<AtomicU64>,
    #[cfg(test)]
    active_tasks: Arc<AtomicU64>,
    #[cfg(test)]
    test_before_handle_delay: Arc<Mutex<Option<Duration>>>,
}

impl Listener {
    pub fn new(
        connector: Arc<EgressConnector>,
        mirror: Option<Arc<MirrorRelay>>,
        templates: Arc<FingerprintTemplates>,
    ) -> Result<Self> {
        let probe = ProbeEndpoint::new(templates)?;
        Ok(Self {
            routes: RwLock::new(Arc::new(ListenerRoutes::new(connector, mirror, probe))),
            local_addr: Arc::new(RwLock::new(None)),
            serving_socket: OnceLock::new(),
            active_tunnels: Arc::new(Mutex::new(HashMap::new())),
            next_tunnel_id: AtomicU64::new(1),
            tasks: TaskGroup::default(),
            socket_released: tokio::sync::watch::channel(false).0,
            connection_permits: Arc::new(Semaphore::new(MAX_ACTIVE_CONNECTIONS)),
            handshake_header_timeout: HANDSHAKE_HEADER_TIMEOUT,
            shutdown_grace_timeout: SHUTDOWN_GRACE_TIMEOUT,
            #[cfg(test)]
            reaped_tasks: Arc::new(AtomicU64::new(0)),
            #[cfg(test)]
            active_tasks: Arc::new(AtomicU64::new(0)),
            #[cfg(test)]
            test_before_handle_delay: Arc::new(Mutex::new(None)),
        })
    }

    #[cfg(test)]
    pub(crate) fn with_limits(
        mut self,
        max_active_connections: usize,
        handshake_header_timeout: Duration,
        shutdown_grace_timeout: Duration,
    ) -> Self {
        self.connection_permits = Arc::new(Semaphore::new(max_active_connections.max(1)));
        self.handshake_header_timeout = handshake_header_timeout;
        self.shutdown_grace_timeout = shutdown_grace_timeout;
        self
    }

    fn register_active_tunnel(&self, host: &str) -> (CancellationToken, ActiveTunnelGuard) {
        let normalized = normalize_tunnel_host(host);
        let id = self.next_tunnel_id.fetch_add(1, Ordering::Relaxed);
        let token = self.tasks.token().child_token();
        self.active_tunnels
            .lock()
            .entry(normalized.clone())
            .or_default()
            .insert(
                id,
                ActiveTunnel {
                    cancel: token.clone(),
                    edge: None,
                },
            );
        let guard = ActiveTunnelGuard {
            tunnels: self.active_tunnels.clone(),
            host: normalized,
            id,
        };
        (token, guard)
    }

    /// 主动关闭指定主机的所有活跃 WebView CONNECT 隧道/镜像连接，不影响其他主机。
    pub fn close_connections_for_host(&self, host: &str) -> usize {
        let normalized = normalize_tunnel_host(host);
        if normalized.is_empty() {
            return 0;
        }
        let tokens = self.active_tunnels.lock().remove(&normalized);
        let Some(tokens) = tokens else {
            return 0;
        };
        let count = tokens.len();
        for entry in tokens.into_values() {
            entry.cancel.cancel();
        }
        if count > 0 {
            info!("Closed {count} active WebView tunnel(s) for {normalized}");
        }
        count
    }

    pub(crate) fn close_retired_edge_tunnels(
        &self,
        connector: &Weak<EgressConnector>,
        revision: u64,
    ) {
        let mut tunnels = self.active_tunnels.lock();
        tunnels.retain(|_, entries| {
            entries.retain(|_, entry| {
                if entry
                    .edge
                    .as_ref()
                    .is_some_and(|(owner, id)| owner.ptr_eq(connector) && *id == revision)
                {
                    entry.cancel.cancel();
                    return false;
                }
                true
            });
            !entries.is_empty()
        });
    }

    /// 主动关闭全部活跃 WebView CONNECT 隧道/镜像连接（用于全量连接重置/网络切换）。
    pub fn close_all_connections(&self) -> usize {
        let entries: Vec<_> = self.active_tunnels.lock().drain().collect();
        let mut count = 0usize;
        for (_, tokens) in entries {
            count += tokens.len();
            for entry in tokens.into_values() {
                entry.cancel.cancel();
            }
        }
        if count > 0 {
            info!("Closed {count} active WebView tunnel(s) across all hosts");
        }
        count
    }

    /// 当前活跃的 WebView CONNECT 隧道/镜像连接数。
    pub fn active_tunnel_count(&self) -> usize {
        self.active_tunnels
            .lock()
            .values()
            .map(HashMap::len)
            .sum()
    }

    pub fn local_addr(&self) -> Option<SocketAddr> {
        *self.local_addr.read()
    }

    pub fn port(&self) -> Option<u16> {
        self.local_addr().map(|addr| addr.port())
    }

    /// 绑定端口。返回后 [`Self::port`] 即可用，调用方再 spawn [`Self::serve`]。
    pub async fn bind(&self, bind_addr: &str, bind_port: u16) -> Result<TcpListener> {
        let listener = TcpListener::bind((bind_addr, bind_port)).await?;
        self.prepare_socket(&listener).await?;
        Ok(listener)
    }

    async fn prepare_socket(&self, listener: &TcpListener) -> Result<()> {
        let local_addr = listener.local_addr()?;
        *self.local_addr.write() = Some(local_addr);
        let routes = self.routes.read().clone();
        routes.start_probes().await;
        info!("Local listener on {local_addr}");
        Ok(())
    }

    /// 只准备端口和探针。旧监听退出前不启动第二个 accept 循环。
    pub(crate) async fn prepare_start(
        &self,
        bind_addr: &str,
        bind_port: u16,
        previous: Option<&Self>,
    ) -> Result<Arc<TcpListener>> {
        if let Some(previous) = previous
            && previous.port() == Some(bind_port)
            && let Some(socket) = previous.serving_socket.get().and_then(Weak::upgrade)
        {
            self.prepare_socket(&socket).await?;
            return Ok(socket);
        }
        self.bind(bind_addr, bind_port).await.map(Arc::new)
    }

    /// 仅诊断宿主替换 H3 采样的证书与地址，TLS/H2 监听仍固定本机。
    #[cfg(debug_assertions)]
    pub async fn bind_with_diagnostic_h3_identity(
        &self,
        address: std::net::Ipv4Addr,
        identity: rama::tls::server::ServerAuthData,
    ) -> std::result::Result<TcpListener, rama::error::BoxError> {
        let listener = TcpListener::bind(("127.0.0.1", 0)).await?;
        *self.local_addr.write() = Some(listener.local_addr()?);
        let routes = self.routes.read().clone();
        crate::h3_probe::start_with_identity(
            routes.probe.templates().clone(),
            &routes.probes,
            address,
            identity,
        )
        .await?;
        Ok(listener)
    }

    /// 接受连接直到 [`Self::stop`]。
    ///
    /// - 用 `JoinSet` 持续 `join_next()` 回收已完成任务，避免任务表累积；
    /// - 活动连接受信号量硬上限约束，满额直接拒绝新 socket 并在旧连接释放后恢复；
    /// - 收到关停信号后先释放监听 socket（允许立即同端口重绑），再有界等待活跃任务退出，
    ///   超时后 `abort_all` 并 join 至空（全过程绝不持锁等待）。
    pub fn serve(self: Arc<Self>, listener: TcpListener) -> impl Future<Output = ()> {
        self.serve_shared(Arc::new(listener))
    }

    fn serve_shared(self: Arc<Self>, listener: Arc<TcpListener>) -> impl Future<Output = ()> {
        // 在构造 Future 时接管 socket，覆盖未轮询就被取消的路径。
        let bound = ServingSocket {
            socket: listener,
            _release: SocketRelease(self.clone()),
        };
        self.serve_bound(bound)
    }

    async fn serve_bound(self: Arc<Self>, listener: ServingSocket) {
        let mut tasks = JoinSet::new();
        loop {
            tokio::select! {
                biased;
                () = self.tasks.token().cancelled() => {
                    info!("Local listener shutting down");
                    break;
                }
                Some(joined) = tasks.join_next(), if !tasks.is_empty() => {
                    self.record_reaped(joined);
                }
                result = listener.socket.accept() => match result {
                    Ok((stream, peer)) => {
                        // 在 accept() 返回当刻即记录头预算截止时间，把 spawn 调度排队耗时一并计入预算。
                        let head_deadline =
                            tokio::time::Instant::now() + self.handshake_header_timeout;
                        while let Some(joined) = tasks.try_join_next() {
                            self.record_reaped(joined);
                        }
                        let Ok(permit) = self.connection_permits.clone().try_acquire_owned() else {
                            warn!("Local listener active connection limit reached, rejecting {peer}");
                            drop(stream);
                            continue;
                        };
                        let this = self.clone();
                        #[cfg(test)]
                        this.active_tasks.fetch_add(1, Ordering::Relaxed);
                        tasks.spawn(async move {
                            let _permit = permit;
                            #[cfg(test)]
                            struct ActiveTaskGuard(Arc<AtomicU64>);
                            #[cfg(test)]
                            impl Drop for ActiveTaskGuard {
                                fn drop(&mut self) {
                                    self.0.fetch_sub(1, Ordering::Relaxed);
                                }
                            }
                            #[cfg(test)]
                            let _active_guard = ActiveTaskGuard(this.active_tasks.clone());
                            #[cfg(test)]
                            {
                                let delay = *this.test_before_handle_delay.lock();
                                if let Some(delay) = delay {
                                    tokio::time::sleep(delay).await;
                                }
                            }
                            if let Err(e) = this.handle(stream, head_deadline).await {
                                debug!("Connection from {peer} ended: {e}");
                            }
                        });
                    }
                    Err(e) => error!("Accept error: {e}"),
                },
            }
        }

        #[cfg(test)]
        {
            let delay = *TEST_DELAY_BEFORE_DROP_LISTENER.lock();
            if let Some(delay) = delay {
                tokio::time::sleep(delay).await;
            }
        }
        // 先交出本轮的 socket 引用并通知等待方。同端口切换时，新监听已持有同一个 socket。
        drop(listener);

        // 不持任何锁，有界等待活跃连接响应 shutdown 令牌退出，超时则 abort 并 join 至空。
        let grace = tokio::time::timeout(self.shutdown_grace_timeout, async {
            while let Some(joined) = tasks.join_next().await {
                self.record_reaped(joined);
            }
        })
        .await;
        if grace.is_err() {
            tasks.abort_all();
            while let Some(joined) = tasks.join_next().await {
                self.record_reaped(joined);
            }
        }
    }

    fn record_reaped(&self, joined: std::result::Result<(), tokio::task::JoinError>) {
        if let Err(error) = joined
            && error.is_panic()
        {
            warn!("Local listener connection task panicked: {error}");
        }
        #[cfg(test)]
        self.reaped_tasks.fetch_add(1, Ordering::Relaxed);
    }

    pub(crate) fn start_serving(self: &Arc<Self>, socket: Arc<TcpListener>) {
        self.serving_socket.get_or_init(|| Arc::downgrade(&socket));
        self.tasks.spawn_draining(self.clone().serve_shared(socket));
    }

    /// 只在网络配置完全相同、自动模板的 UA 变化时使用。先准备新探针，再一次切换。
    pub(crate) async fn replace_routes(
        &self,
        connector: Arc<EgressConnector>,
        mirror: Option<Arc<MirrorRelay>>,
        templates: Arc<FingerprintTemplates>,
    ) -> Result<()> {
        let probe = ProbeEndpoint::new(templates)?;
        let next = Arc::new(ListenerRoutes::new(connector, mirror, probe));
        next.start_probes().await;
        let old = {
            let mut current = self.routes.write();
            if self.is_stopping() {
                return Err(NetError::Cancelled);
            }
            next.probe.templates().activate_persistence();
            std::mem::replace(&mut *current, next)
        };
        old.probes.stop();
        old.probes.wait("retired browser probes").await;
        Ok(())
    }

    pub(crate) fn owns_routes(&self, templates: &Arc<FingerprintTemplates>) -> bool {
        self.routes.read().belongs_to(templates)
    }

    pub fn stop(&self) {
        self.stop_if_current(None);
    }

    pub(crate) fn stop_if_current(&self, owner: Option<&Arc<FingerprintTemplates>>) {
        let routes = self.routes.read();
        if owner.is_none_or(|templates| routes.belongs_to(templates)) {
            self.tasks.stop();
            routes.probes.stop();
        }
    }

    pub(crate) async fn wait_stopped(&self, owner: &Arc<FingerprintTemplates>) {
        let routes = self.routes.read().clone();
        if routes.belongs_to(owner) {
            tokio::join!(
                self.tasks.wait("listener"),
                routes.probes.wait("browser probes"),
            );
        }
    }

    pub(crate) fn is_stopping(&self) -> bool {
        self.tasks.token().is_cancelled()
    }

    pub fn subscribe_socket_released(&self) -> tokio::sync::watch::Receiver<bool> {
        self.socket_released.subscribe()
    }

    async fn handle(&self, stream: TcpStream, head_deadline: tokio::time::Instant) -> Result<()> {
        // 若任务首轮调度本身已超过从 accept 起算的头预算，立即超时退出，不重新起算预算。
        if tokio::time::Instant::now() >= head_deadline {
            return Err(NetError::Timeout);
        }

        // 首字节是 TLS 握手：采样探针直接以 https 访问本端口
        let mut first = [0u8; 1];
        let peeked = tokio::select! {
            biased;
            () = self.tasks.token().cancelled() => return Ok(()),
            res = tokio::time::timeout_at(head_deadline, stream.peek(&mut first)) => {
                match res {
                    Ok(Ok(n)) => n,
                    Ok(Err(e)) => return Err(e.into()),
                    Err(_) => return Err(NetError::Timeout),
                }
            }
        };
        if peeked == 0 {
            return Ok(());
        }
        if tokio::time::Instant::now() >= head_deadline {
            return Err(NetError::Timeout);
        }
        if first[0] == TLS_HANDSHAKE_RECORD {
            let routes = self.routes.read().clone();
            return routes
                .probe
                .serve_with_cancel(stream, routes.probes.token().clone())
                .await;
        }

        let (read_half, mut writer) = stream.into_split();
        let mut reader = BufReader::new(read_half);
        let request_line_bytes = match read_line_limited(
            &mut reader,
            MAX_REQUEST_LINE_BYTES,
            head_deadline,
            self.tasks.token(),
        )
        .await?
        {
            ReadLineOutcome::Line(bytes) => bytes,
            ReadLineOutcome::Eof => return Ok(()),
        };
        let total_header_bytes = request_line_bytes.len();
        if total_header_bytes > MAX_HEADERS_TOTAL_BYTES {
            return Err(NetError::Parse("HTTP request line exceeds total budget".to_owned()));
        }
        let request_line = std::str::from_utf8(&request_line_bytes)
            .map_err(|_| NetError::Parse("Invalid UTF-8 in request line".to_owned()))?;
        let mut parts = request_line.split_whitespace();
        let (Some(method), Some(target)) = (parts.next(), parts.next()) else {
            return Err(NetError::Parse("Invalid request line".to_owned()));
        };
        let (method, target) = (method.to_owned(), target.to_owned());

        if method == "GET"
            && let Some(address) = websocket::absolute_target(&target)
        {
            let connector = {
                let routes = self.routes.read();
                routes.mirror.as_ref().map(|_| routes.connector.clone())
            };
            if let Some(connector) = connector {
                let (cancel, guard) = self.register_active_tunnel(&address.host.to_string());
                return websocket::serve(
                    (reader, writer),
                    Some(request_line_bytes),
                    connector,
                    address.port,
                    &guard,
                    &cancel,
                    head_deadline,
                )
                .await;
            }
        }

        match method.as_str() {
            "CONNECT" => {
                self.handle_connect(reader, writer, &target, head_deadline, total_header_bytes)
                    .await
            }
            "GET" if target.starts_with(TEMPLATE_STATUS_PATH) => {
                read_headers_until_empty(
                    &mut reader,
                    head_deadline,
                    self.tasks.token(),
                    total_header_bytes,
                    None,
                )
                .await?;
                let templates = self.routes.read().probe.templates().clone();
                let body = templates.status_json();
                let response = format!(
                    "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\n\
                     content-length: {}\r\nconnection: close\r\n\r\n{body}",
                    body.len()
                );
                write_all_bounded(&mut writer, response.as_bytes(), self.tasks.token()).await?;
                Ok(())
            }
            _ => {
                let _ = write_all_bounded(
                    &mut writer,
                    b"HTTP/1.1 400 Bad Request\r\nconnection: close\r\n\r\n",
                    self.tasks.token(),
                )
                .await;
                Ok(())
            }
        }
    }

    async fn handle_connect(
        &self,
        mut reader: BufReader<tokio::net::tcp::OwnedReadHalf>,
        mut writer: tokio::net::tcp::OwnedWriteHalf,
        target: &str,
        head_deadline: tokio::time::Instant,
        initial_header_bytes: usize,
    ) -> Result<()> {
        let (host, port) = parse_host_port(target);
        if host.trim().is_empty() {
            let _ = write_all_bounded(
                &mut writer,
                b"HTTP/1.1 400 Bad Request\r\nconnection: close\r\n\r\n",
                self.tasks.token(),
            )
            .await;
            return Err(NetError::Parse("Empty CONNECT target host".to_owned()));
        }

        // 解析到有效 host 后立即登记按 host 子令牌（自动关联监听的关停信号），
        // 使其覆盖剩余请求头读取与后续拨号，半截头期间按 host 重置可立刻终止且零上游拨号。
        let (tunnel_cancel, guard) = self.register_active_tunnel(&host);

        // 请求头读完丢弃：同一绝对截止时间内即时限量读取，仅正常空行才完成解析，提前 EOF 直接关闭。
        read_headers_until_empty(
            &mut reader,
            head_deadline,
            &tunnel_cancel,
            initial_header_bytes,
            None,
        )
        .await?;
        if tokio::time::Instant::now() >= head_deadline {
            return Err(NetError::Timeout);
        }

        // CF 验证域必须端到端直连：MITM 会被 Turnstile 识破而拒绝人机验证
        let tunnel = is_cf_challenge_host(&host);
        let (connector, mirror) = {
            let routes = self.routes.read();
            (
                routes.connector.clone(),
                routes.mirror.clone().filter(|_| !tunnel),
            )
        };

        if tunnel || mirror.is_none() {
            info!("CONNECT (tunnel) {host}:{port}");
            let upstream = tokio::select! {
                biased;
                () = tunnel_cancel.cancelled() => {
                    info!("CONNECT (tunnel) cancelled before upstream ready: {host}:{port}");
                    return Ok(());
                }
                result = connector.connect_raw_route(&host, port) => result,
            };
            let established = match upstream {
                Ok(upstream) => upstream,
                Err(e) => {
                    warn!("Tunnel connect failed {host}:{port}: {e}");
                    let _ = write_all_bounded(
                        &mut writer,
                        b"HTTP/1.1 502 Bad Gateway\r\nconnection: close\r\n\r\n",
                        &tunnel_cancel,
                    )
                    .await;
                    return Err(e);
                }
            };
            if let Some(edge) = established.edge {
                guard.set_edge(&connector, edge, &tunnel_cancel);
            }
            let mut upstream = established.value;
            write_all_bounded(
                &mut writer,
                b"HTTP/1.1 200 Connection Established\r\n\r\n",
                &tunnel_cancel,
            )
            .await?;
            // 保留 BufReader 中已预读但尚未消费的隧道首段字节，一字节不丢。
            let mut client = reunite(reader, writer, Vec::new())?;
            // 进入双向复制阶段后彻底撤掉首包计时器，绝不误杀长轮询、SSE 或静默 WebSocket。
            tokio::select! {
                biased;
                () = tunnel_cancel.cancelled() => {
                    info!("CONNECT (tunnel) closed by reset/shutdown: {host}:{port}");
                    let _ = client.shutdown().await;
                    let _ = upstream.shutdown().await;
                }
                _ = tokio::io::copy_bidirectional(&mut client, &mut upstream) => {}
            }
            return Ok(());
        }

        let mirror = mirror.expect("mirror present when not tunnelling");
        info!("CONNECT (mirror) {host}:{port}");
        // 先回 200，再根据 WebView 发来的 TLS 握手或明文 WebSocket 升级选择转发方式。
        write_all_bounded(
            &mut writer,
            b"HTTP/1.1 200 Connection Established\r\n\r\n",
            &tunnel_cancel,
        )
        .await?;
        // WebKit 等也会为明文 ws:// 建立 CONNECT。此时隧道内先发 GET，
        // TLS 和明文都可能使用非默认端口，按首字节分流且不消费预读数据。
        let started = tokio::time::Instant::now();
        let deadline = started + self.handshake_header_timeout;
        let first = tokio::select! {
            biased;
            () = tunnel_cancel.cancelled() => return Ok(()),
            result = tokio::time::timeout_at(deadline, reader.fill_buf()) =>
                result.map_err(|_| NetError::Timeout)??.first().copied(),
        };
        match first {
            None => return Ok(()),
            Some(b'G') => {
                return websocket::serve(
                    (reader, writer),
                    None,
                    connector,
                    port,
                    &guard,
                    &tunnel_cancel,
                    deadline,
                )
                .await;
            }
            _ => {}
        }
        let client = reunite(reader, writer, Vec::new())?;
        let guard = Arc::new(guard);
        let on_edge = {
            let guard = guard.clone();
            let connector = connector.clone();
            let cancel = tunnel_cancel.clone();
            move |edge| guard.set_edge(&connector, edge, &cancel)
        };
        // 进入镜像转发阶段后撤掉首包计时器，只监听取消令牌。
        tokio::select! {
            biased;
            () = tunnel_cancel.cancelled() => {
                info!("CONNECT (mirror) closed by reset/shutdown: {host}:{port}");
                Ok(())
            }
            res = mirror.serve_tracked(client, connector, host.clone(), port, started, on_edge) => res,
        }
    }
}

enum ReadLineOutcome {
    Line(Vec<u8>),
    Eof,
}

/// 在绝对截止时间与取消令牌保护下读取一行（以 `\n` 结尾），读取时即时限量，
/// 绝不等待换行符进行无界分配，且只消费到换行符为止以保留 `BufReader` 内的后续预读字节。
async fn read_line_limited<R: AsyncBufRead + Unpin>(
    reader: &mut R,
    max_len: usize,
    deadline: tokio::time::Instant,
    cancel: &CancellationToken,
) -> Result<ReadLineOutcome> {
    let mut line = Vec::new();
    loop {
        // 显式核对绝对截止时间：即使底层缓冲已有就绪字节，跨过 deadline 后绝不放行迟到头。
        if tokio::time::Instant::now() >= deadline {
            return Err(NetError::Timeout);
        }
        let available = tokio::select! {
            biased;
            () = cancel.cancelled() => return Err(NetError::Cancelled),
            res = tokio::time::timeout_at(deadline, reader.fill_buf()) => {
                match res {
                    Ok(Ok(buf)) => buf,
                    Ok(Err(e)) => return Err(e.into()),
                    Err(_) => return Err(NetError::Timeout),
                }
            }
        };
        // Tokio timeout_at 在任务跨过 deadline 才被重新调度且内部 future 已就绪时会优先返回 Ready，
        // 此处立即复核绝对时间，彻底拦截中途挂起跨过 deadline 的迟到完整头。
        if tokio::time::Instant::now() >= deadline {
            return Err(NetError::Timeout);
        }
        if available.is_empty() {
            return if line.is_empty() {
                Ok(ReadLineOutcome::Eof)
            } else {
                Err(NetError::Parse(
                    "Unexpected EOF before line terminator".to_owned(),
                ))
            };
        }
        if let Some(pos) = available.iter().position(|&b| b == b'\n') {
            let take = pos + 1;
            if line.len() + take > max_len {
                return Err(NetError::Parse("HTTP header line too long".to_owned()));
            }
            line.extend_from_slice(&available[..take]);
            reader.consume(take);
            if tokio::time::Instant::now() >= deadline {
                return Err(NetError::Timeout);
            }
            return Ok(ReadLineOutcome::Line(line));
        }
        if line.len() + available.len() > max_len {
            return Err(NetError::Parse("HTTP header line too long".to_owned()));
        }
        line.extend_from_slice(available);
        let consumed = available.len();
        reader.consume(consumed);
    }
}

/// 读完 HTTP/CONNECT 请求头直到正常空行（`\r\n` 或 `\n`）；提前 EOF、超行数、超单行或超总字节直接拒绝。
async fn read_headers_until_empty<R: AsyncBufRead + Unpin>(
    reader: &mut R,
    deadline: tokio::time::Instant,
    cancel: &CancellationToken,
    mut total_bytes: usize,
    mut capture: Option<&mut Vec<u8>>,
) -> Result<()> {
    let mut header_count = 0usize;
    loop {
        if tokio::time::Instant::now() >= deadline {
            return Err(NetError::Timeout);
        }
        let remaining_total = MAX_HEADERS_TOTAL_BYTES.saturating_sub(total_bytes);
        if remaining_total == 0 {
            return Err(NetError::Parse("HTTP headers exceed total size limit".to_owned()));
        }
        let line_limit = MAX_HEADER_LINE_BYTES.min(remaining_total);
        let line = match read_line_limited(reader, line_limit, deadline, cancel).await? {
            ReadLineOutcome::Line(line) => line,
            ReadLineOutcome::Eof => {
                return Err(NetError::Parse(
                    "Unexpected EOF before end of HTTP headers".to_owned(),
                ));
            }
        };
        total_bytes += line.len();
        if let Some(buffer) = &mut capture {
            buffer.extend_from_slice(&line);
        }
        if line == b"\r\n" || line == b"\n" {
            if tokio::time::Instant::now() >= deadline {
                return Err(NetError::Timeout);
            }
            return Ok(());
        }
        header_count += 1;
        if header_count > MAX_HEADER_COUNT {
            return Err(NetError::Parse("Too many HTTP header lines".to_owned()));
        }
    }
}

async fn write_all_bounded<W: AsyncWrite + Unpin>(
    writer: &mut W,
    bytes: &[u8],
    cancel: &CancellationToken,
) -> Result<()> {
    tokio::select! {
        biased;
        () = cancel.cancelled() => Err(NetError::Cancelled),
        res = tokio::time::timeout(CONTROL_WRITE_TIMEOUT, writer.write_all(bytes)) => {
            match res {
                Ok(Ok(())) => Ok(()),
                Ok(Err(e)) => Err(e.into()),
                Err(_) => Err(NetError::Timeout),
            }
        }
    }
}

/// 拼回单个流，先回放指定的请求头，再回放 BufReader 已经预读、尚未消费的字节。
fn reunite(
    reader: BufReader<tokio::net::tcp::OwnedReadHalf>,
    writer: tokio::net::tcp::OwnedWriteHalf,
    mut prefix: Vec<u8>,
) -> Result<PrefixedStream<TcpStream>> {
    prefix.extend_from_slice(reader.buffer());
    let stream = reader
        .into_inner()
        .reunite(writer)
        .map_err(|_| NetError::Proxy("Failed to reunite TCP stream halves".to_owned()))?;
    Ok(PrefixedStream::new(stream, prefix))
}

fn normalize_tunnel_host(host: &str) -> String {
    host.trim().trim_end_matches('.').to_ascii_lowercase()
}

/// 解析 CONNECT 的 `host:port`，缺省端口 443。
fn parse_host_port(target: &str) -> (String, u16) {
    if let Some(rest) = target.strip_prefix('[')
        && let Some((host, tail)) = rest.split_once(']')
    {
        let port = tail
            .strip_prefix(':')
            .and_then(|port| port.parse().ok())
            .unwrap_or(443);
        return (host.to_owned(), port);
    }
    match target.rsplit_once(':') {
        Some((host, port)) => (host.to_owned(), port.parse().unwrap_or(443)),
        None => (target.to_owned(), 443),
    }
}

/// 是否为 Cloudflare 验证（Turnstile）基础设施域名。
///
/// challenges.cloudflare.com 是 CF Turnstile 全球统一的固定域名（api.js 与
/// challenge-platform 都在此域，挑战过程还会访问其子域），属协议级常量而非可变业务白名单。
/// 对它做 MITM 会被 CF 挑战平台识破（TLS 指纹 / 证书不符）而拒绝人机验证。
fn is_cf_challenge_host(host: &str) -> bool {
    let host = host.trim_end_matches('.').to_ascii_lowercase();
    host == "challenges.cloudflare.com" || host.ends_with(".challenges.cloudflare.com")
}

/// 读取时先吐出已缓冲的前缀字节，再转到底层流。
struct PrefixedStream<S> {
    prefix: Cursor<Vec<u8>>,
    inner: S,
}

impl<S> PrefixedStream<S> {
    fn new(inner: S, prefix: Vec<u8>) -> Self {
        Self {
            prefix: Cursor::new(prefix),
            inner,
        }
    }
}

impl<S: AsyncRead + Unpin> AsyncRead for PrefixedStream<S> {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<std::io::Result<()>> {
        let position = self.prefix.position() as usize;
        let prefix = self.prefix.get_ref();
        if position < prefix.len() {
            let remaining = &prefix[position..];
            let to_copy = remaining.len().min(buf.remaining());
            buf.put_slice(&remaining[..to_copy]);
            self.prefix.set_position((position + to_copy) as u64);
            return Poll::Ready(Ok(()));
        }
        Pin::new(&mut self.inner).poll_read(cx, buf)
    }
}

impl<S: AsyncWrite + Unpin> AsyncWrite for PrefixedStream<S> {
    fn poll_write(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<std::io::Result<usize>> {
        Pin::new(&mut self.inner).poll_write(cx, buf)
    }

    fn poll_flush(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        Pin::new(&mut self.inner).poll_flush(cx)
    }

    fn poll_shutdown(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        Pin::new(&mut self.inner).poll_shutdown(cx)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cf_challenge_host_covers_subdomains_only() {
        for host in [
            "challenges.cloudflare.com",
            "Challenges.Cloudflare.com.",
            "brunhild.challenges.cloudflare.com",
        ] {
            assert!(is_cf_challenge_host(host), "{host}");
        }
        for host in [
            "cloudflare.com",
            "evilchallenges.cloudflare.com",
            "challenges.cloudflare.com.evil",
        ] {
            assert!(!is_cf_challenge_host(host), "{host}");
        }
    }

    #[test]
    fn parses_connect_targets() {
        assert_eq!(
            parse_host_port("linux.do:443"),
            ("linux.do".to_owned(), 443)
        );
        assert_eq!(parse_host_port("linux.do"), ("linux.do".to_owned(), 443));
        assert_eq!(parse_host_port("[::1]:8443"), ("::1".to_owned(), 8443));
        assert_eq!(parse_host_port("[::1]"), ("::1".to_owned(), 443));
    }

    #[tokio::test]
    async fn retiring_edge_after_second_failure_preserves_webview_dns_fallback() {
        let host = "cdn.example.com";
        let selector = crate::edge_select::test_selector(true);
        selector.install_test_winner(&["example.com"], "104.18.0.1".parse().unwrap());
        let edge = selector.target(host, 443).unwrap();
        let connector = Arc::new(
            EgressConnector::new(None, None, None, None, Duration::from_secs(5))
                .with_edge_select(selector.clone()),
        );
        let listener = Arc::new(
            Listener::new(
                connector.clone(),
                None,
                Arc::new(FingerprintTemplates::new(None)),
            )
            .unwrap(),
        );
        let weak = Arc::downgrade(&listener);
        let owner = Arc::downgrade(&connector);
        selector.on_change(move |_, retired| {
            if let (Some(revision), Some(listener)) = (retired, weak.upgrade()) {
                listener.close_retired_edge_tunnels(&owner, revision);
            }
        });

        let (old, old_guard) = listener.register_active_tunnel(host);
        old_guard.set_edge(&connector, edge, &old);
        // 刷新后的出口可能恰好退役相同版本，不能误关原出口的连接。
        let other = Arc::new(EgressConnector::new(
            None,
            None,
            None,
            None,
            Duration::from_secs(5),
        ));
        listener.close_retired_edge_tunnels(&Arc::downgrade(&other), edge.revision);
        assert!(!old.is_cancelled());
        let (dns, _dns_guard) = listener.register_active_tunnel(host);
        selector.record(edge, false);
        assert!(!old.is_cancelled());

        // 第二条请求在尝试优选地址时已经登记，第二次失败恰好发生在 DNS 回退前。
        let (falling_back, _fallback_guard) = listener.register_active_tunnel(host);
        let (late, late_guard) = listener.register_active_tunnel(host);
        selector.record(edge, false);
        assert!(selector.target(host, 443).is_none());
        assert!(old.is_cancelled());
        assert!(!dns.is_cancelled());
        assert!(!falling_back.is_cancelled());
        late_guard.set_edge(&connector, edge, &late);
        assert!(late.is_cancelled());

        listener.close_connections_for_host(host);
        assert!(dns.is_cancelled());
        assert!(falling_back.is_cancelled());
    }

    #[tokio::test]
    async fn close_connections_for_host_only_drops_target_webview_tunnels() {
        use std::time::Duration;
        use tokio::io::{AsyncReadExt, AsyncWriteExt};

        // 起两个本机回显上游，分别模拟目标站点（linux.do）与其他站点（other.example）。
        async fn start_echo_server() -> SocketAddr {
            let server = TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
            let addr = server.local_addr().unwrap();
            tokio::spawn(async move {
                while let Ok((mut sock, _)) = server.accept().await {
                    tokio::spawn(async move {
                        let mut buf = [0u8; 64];
                        while let Ok(n) = sock.read(&mut buf).await {
                            if n == 0 {
                                break;
                            }
                            if sock.write_all(&buf[..n]).await.is_err() {
                                break;
                            }
                        }
                    });
                }
            });
            addr
        }

        let target_upstream = start_echo_server().await;
        let other_upstream = start_echo_server().await;

        let mut connector = EgressConnector::new(None, None, None, None, Duration::from_secs(5));
        connector = connector.with_pins(vec![target_upstream.ip()]);
        let templates = Arc::new(FingerprintTemplates::new(None));
        let listener = Arc::new(Listener::new(Arc::new(connector), None, templates).unwrap());
        let tcp = listener.bind("127.0.0.1", 0).await.unwrap();
        let proxy_addr = listener.local_addr().unwrap();
        let serve = tokio::spawn(listener.clone().serve(tcp));

        async fn open_connect(proxy: SocketAddr, target: &str) -> TcpStream {
            let mut stream = TcpStream::connect(proxy).await.unwrap();
            let req = format!("CONNECT {target} HTTP/1.1\r\nHost: {target}\r\n\r\n");
            stream.write_all(req.as_bytes()).await.unwrap();
            let mut resp = [0u8; 64];
            let n = stream.read(&mut resp).await.unwrap();
            let head = String::from_utf8_lossy(&resp[..n]);
            assert!(head.starts_with("HTTP/1.1 200"), "unexpected response: {head}");
            stream
        }

        let mut target_stream =
            open_connect(proxy_addr, &format!("linux.do:{}", target_upstream.port())).await;
        let mut other_stream =
            open_connect(proxy_addr, &format!("other.example:{}", other_upstream.port())).await;

        // 两条隧道都正常双向收发
        target_stream.write_all(b"ping1").await.unwrap();
        let mut buf = [0u8; 5];
        target_stream.read_exact(&mut buf).await.unwrap();
        assert_eq!(&buf, b"ping1");

        other_stream.write_all(b"keep1").await.unwrap();
        other_stream.read_exact(&mut buf).await.unwrap();
        assert_eq!(&buf, b"keep1");

        // 按站点关闭 linux.do（大小写/末尾点归一化）
        let closed = listener.close_connections_for_host("Linux.DO.");
        assert_eq!(closed, 1);

        // 目标站点隧道应立即收到 EOF / 断开
        let mut eof_buf = [0u8; 8];
        let read_res = tokio::time::timeout(Duration::from_secs(2), target_stream.read(&mut eof_buf))
            .await
            .expect("target tunnel should close promptly");
        assert!(matches!(read_res, Ok(0) | Err(_)));

        // 其他站点隧道保持存活，继续正常收发
        other_stream.write_all(b"keep2").await.unwrap();
        other_stream.read_exact(&mut buf).await.unwrap();
        assert_eq!(&buf, b"keep2");

        // 全量关闭应断开剩余隧道
        assert_eq!(listener.close_all_connections(), 1);
        let other_res = tokio::time::timeout(Duration::from_secs(2), other_stream.read(&mut eof_buf))
            .await
            .expect("other tunnel should close on close_all_connections");
        assert!(matches!(other_res, Ok(0) | Err(_)));

        listener.stop();
        let _ = serve.await;
    }

    #[tokio::test]
    async fn same_port_handoff_accepts_connections_queued_between_loops() {
        use tokio::io::AsyncReadExt;

        let make_listener = || {
            let connector = EgressConnector::new(None, None, None, None, Duration::from_secs(5));
            let templates = Arc::new(FingerprintTemplates::new(None));
            let listener = Listener::new(Arc::new(connector), None, templates.clone()).unwrap();
            (Arc::new(listener), templates)
        };
        let (old, old_templates) = make_listener();
        let socket = old.prepare_start("127.0.0.1", 0, None).await.unwrap();
        let address = socket.local_addr().unwrap();
        old.start_serving(socket);
        let (new, new_templates) = make_listener();
        let socket = new
            .prepare_start("127.0.0.1", address.port(), Some(&old))
            .await
            .unwrap();
        old.stop();
        old.wait_stopped(&old_templates).await;

        // 旧循环已退出，新循环还没启动。此时端口仍在监听，连接先由系统排队。
        let mut client = TcpStream::connect(address).await.unwrap();
        client
            .write_all(b"GET /__fluxdo/template HTTP/1.1\r\nHost: localhost\r\n\r\n")
            .await
            .unwrap();
        new.start_serving(socket);
        let mut response = Vec::new();
        tokio::time::timeout(Duration::from_secs(3), client.read_to_end(&mut response))
            .await
            .unwrap()
            .unwrap();
        assert!(response.starts_with(b"HTTP/1.1 200"));
        new.stop();
        new.wait_stopped(&new_templates).await;
        let _rebound = TcpListener::bind(address).await.unwrap();
    }

    #[tokio::test]
    async fn dropped_serve_future_releases_socket_and_notifies_even_before_first_poll() {
        use rama::futures::FutureExt;

        for poll_once in [false, true] {
            let connector = EgressConnector::new(None, None, None, None, Duration::from_secs(5));
            let templates = Arc::new(FingerprintTemplates::new(None));
            let listener = Arc::new(Listener::new(Arc::new(connector), None, templates).unwrap());
            let socket = TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
            let address = socket.local_addr().unwrap();
            let released = listener.subscribe_socket_released();
            let serve = listener.clone().serve(socket);
            if poll_once {
                assert!(serve.now_or_never().is_none());
            } else {
                drop(serve);
            }
            assert!(*released.borrow(), "监听任务退出时必须通知等待重绑的宿主");
            assert!(listener.is_stopping());
            let _rebound = TcpListener::bind(address).await.unwrap();
        }
    }

    #[tokio::test]
    async fn listener_handles_half_open_truncated_slow_oversized_pipelined_long_lived_reap_limits_and_rebind() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};

        // 起一个回显上游记录收到的连接数与字节。
        let upstream_listener = TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
        let upstream_addr = upstream_listener.local_addr().unwrap();
        let upstream_accepts = Arc::new(AtomicU64::new(0));
        let upstream_accepts_clone = upstream_accepts.clone();
        let upstream_task = tokio::spawn(async move {
            while let Ok((mut sock, _)) = upstream_listener.accept().await {
                upstream_accepts_clone.fetch_add(1, Ordering::Relaxed);
                tokio::spawn(async move {
                    let mut buf = [0u8; 256];
                    while let Ok(n) = sock.read(&mut buf).await {
                        if n == 0 {
                            break;
                        }
                        if sock.write_all(&buf[..n]).await.is_err() {
                            break;
                        }
                    }
                });
            }
        });

        let connector = EgressConnector::new(None, None, None, None, Duration::from_secs(5))
            .with_pins(vec![upstream_addr.ip()]);
        let templates = Arc::new(FingerprintTemplates::new(None));
        // 短首包预算 150ms、活动连接硬上限 2、停机宽限 150ms，精准验证全部 L-P2-7 不变量。
        let listener = Arc::new(
            Listener::new(Arc::new(connector), None, templates)
                .unwrap()
                .with_limits(2, Duration::from_millis(150), Duration::from_millis(150)),
        );
        let tcp = listener.bind("127.0.0.1", 0).await.unwrap();
        let proxy_addr = listener.local_addr().unwrap();
        let serve = tokio::spawn(listener.clone().serve(tcp));

        // 1. 半开连接（不发任何字节）：在首包预算到期后自动关闭。
        let mut half_open = TcpStream::connect(proxy_addr).await.unwrap();
        let mut tmp = [0u8; 8];
        let res = tokio::time::timeout(Duration::from_secs(1), half_open.read(&mut tmp))
            .await
            .expect("半开连接应在首包预算内关闭");
        assert!(matches!(res, Ok(0) | Err(_)));
        drop(half_open);

        // 2. 半截头提前 EOF（缺少空行直接半关写端）：直接拒绝，绝不向回显上游发起建连！
        let accepts_before = upstream_accepts.load(Ordering::Relaxed);
        let mut truncated = TcpStream::connect(proxy_addr).await.unwrap();
        truncated
            .write_all(
                format!(
                    "CONNECT linux.do:{} HTTP/1.1\r\nHost: linux.do\r\n",
                    upstream_addr.port()
                )
                .as_bytes(),
            )
            .await
            .unwrap();
        truncated.shutdown().await.unwrap();
        let res = tokio::time::timeout(Duration::from_secs(1), truncated.read(&mut tmp))
            .await
            .expect("半截头应立即关闭");
        assert!(matches!(res, Ok(0) | Err(_)));
        assert_eq!(
            upstream_accepts.load(Ordering::Relaxed),
            accepts_before,
            "半截 CONNECT 头不得发起上游连接"
        );
        drop(truncated);

        // 3. 慢速分段发送超过统一绝对截止时间：不能靠分段重置计时器绕过超时。
        let mut slow = TcpStream::connect(proxy_addr).await.unwrap();
        slow.write_all(b"CONNECT ").await.unwrap();
        tokio::time::sleep(Duration::from_millis(200)).await;
        let _ = slow.write_all(b"linux.do:443 HTTP/1.1\r\n\r\n").await;
        let res = tokio::time::timeout(Duration::from_secs(1), slow.read(&mut tmp))
            .await
            .expect("慢速分段头必须超时关闭");
        assert!(matches!(res, Ok(0) | Err(_)));
        drop(slow);

        // 4. 超长单行即时拒绝（未发 \n 也立刻截断，不无界分配）。
        let mut oversized = TcpStream::connect(proxy_addr).await.unwrap();
        let big = vec![b'A'; MAX_REQUEST_LINE_BYTES + 2048];
        let _ = oversized.write_all(&big).await;
        let res = tokio::time::timeout(Duration::from_secs(1), oversized.read(&mut tmp))
            .await
            .expect("超长无换行请求行应立即关闭");
        assert!(matches!(res, Ok(0) | Err(_)));
        drop(oversized);

        // 5. 同包 CONNECT + 隧道首段数据一次性发出：BufReader 预读首段字节一字节不丢！
        let mut pipelined = TcpStream::connect(proxy_addr).await.unwrap();
        let req_and_payload = format!(
            "CONNECT linux.do:{} HTTP/1.1\r\nHost: linux.do\r\n\r\nFIRST-TUNNEL-BYTES",
            upstream_addr.port()
        );
        pipelined
            .write_all(req_and_payload.as_bytes())
            .await
            .unwrap();
        let mut resp = Vec::new();
        let mut buf = [0u8; 64];
        while !resp.windows(4).any(|w| w == b"\r\n\r\n") {
            let n = tokio::time::timeout(Duration::from_secs(1), pipelined.read(&mut buf))
                .await
                .unwrap()
                .unwrap();
            assert!(n > 0);
            resp.extend_from_slice(&buf[..n]);
        }
        let header_end = resp.windows(4).position(|w| w == b"\r\n\r\n").unwrap() + 4;
        assert!(String::from_utf8_lossy(&resp[..header_end]).starts_with("HTTP/1.1 200"));
        let mut echoed = resp[header_end..].to_vec();
        while echoed.len() < b"FIRST-TUNNEL-BYTES".len() {
            let n = tokio::time::timeout(Duration::from_secs(1), pipelined.read(&mut buf))
                .await
                .unwrap()
                .unwrap();
            assert!(n > 0);
            echoed.extend_from_slice(&buf[..n]);
        }
        assert_eq!(
            echoed.as_slice(),
            b"FIRST-TUNNEL-BYTES",
            "同包 CONNECT 后的隧道首段字节不得丢失"
        );

        // 6. 超过首包预算的长连接绝不被误杀（静默超过 2.5 倍首包预算后仍可收发）。
        tokio::time::sleep(Duration::from_millis(350)).await;
        pipelined.write_all(b"still-alive").await.unwrap();
        let mut alive_buf = [0u8; 11];
        tokio::time::timeout(Duration::from_secs(1), pipelined.read_exact(&mut alive_buf))
            .await
            .expect("进入双向复制后的长连接绝不得被首包计时器误杀")
            .unwrap();
        assert_eq!(&alive_buf, b"still-alive");

        // 7. 活动连接硬上限（max=2）：占满 2 条连接后，第 3 条立刻被拒绝；释放一条后恢复！
        let mut second = TcpStream::connect(proxy_addr).await.unwrap();
        second
            .write_all(
                format!(
                    "CONNECT other.example:{} HTTP/1.1\r\nHost: other.example\r\n\r\n",
                    upstream_addr.port()
                )
                .as_bytes(),
            )
            .await
            .unwrap();
        let mut second_resp = [0u8; 64];
        let n = tokio::time::timeout(Duration::from_secs(1), second.read(&mut second_resp))
            .await
            .unwrap()
            .unwrap();
        assert!(String::from_utf8_lossy(&second_resp[..n]).starts_with("HTTP/1.1 200"));

        // 此时已有 2 条活跃连接（pipelined + second），第 3 条满额被直接拒绝关闭。
        let mut third = TcpStream::connect(proxy_addr).await.unwrap();
        let rejected = tokio::time::timeout(Duration::from_millis(500), third.read(&mut tmp))
            .await
            .expect("满额时第 3 条连接应被立即拒绝关闭");
        assert!(matches!(rejected, Ok(0) | Err(_)));
        drop(third);

        // 释放 second 后，新连接立即恢复可用。
        drop(second);
        tokio::time::timeout(Duration::from_secs(1), async {
            while listener.connection_permits.available_permits() == 0 {
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .unwrap();

        let mut recovered = TcpStream::connect(proxy_addr).await.unwrap();
        recovered
            .write_all(b"GET /__fluxdo/template HTTP/1.1\r\nHost: localhost\r\n\r\n")
            .await
            .unwrap();
        let mut status_resp = Vec::new();
        tokio::time::timeout(Duration::from_secs(1), recovered.read_to_end(&mut status_resp))
            .await
            .unwrap()
            .unwrap();
        assert!(String::from_utf8_lossy(&status_resp).starts_with("HTTP/1.1 200"));

        // 8. 持续 JoinSet reap 验证：此前已结束的连接任务被持续回收。
        tokio::time::timeout(Duration::from_secs(1), async {
            while listener.reaped_tasks.load(Ordering::Relaxed) < 5 {
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .expect("JoinSet 应持续回收已结束的连接任务");

        // 9. stop 先释放监听 socket、有界等待并 join 至空，且可立即同端口重绑！
        listener.stop();
        tokio::time::timeout(Duration::from_secs(2), serve)
            .await
            .expect("stop 应在有界时间内退出并回收所有连接任务")
            .unwrap();
        assert_eq!(
            listener.active_tasks.load(Ordering::Relaxed),
            0,
            "stop 退出后不得遗留活跃连接任务"
        );
        let rebound = TcpListener::bind(proxy_addr)
            .await
            .expect("stop 后必须可立即重绑同一端口");
        drop(rebound);
        drop(pipelined);
        upstream_task.abort();
    }

    #[tokio::test]
    async fn listener_accept_deadline_half_header_host_cancel_mirror_long_stream_and_grace_rebind() {
        use std::sync::atomic::AtomicUsize;
        use tokio::io::AsyncReadExt;

        // 1. 任务首轮调度延迟超过从 accept 起算的头预算时，立即超时关闭绝不重新起算预算。
        let templates = Arc::new(FingerprintTemplates::new(None));
        let connector = Arc::new(EgressConnector::new(
            None,
            None,
            None,
            None,
            Duration::from_secs(2),
        ));
        let delayed_listener = Arc::new(
            Listener::new(connector.clone(), None, templates.clone())
                .unwrap()
                .with_limits(4, Duration::from_millis(80), Duration::from_millis(200)),
        );
        *delayed_listener.test_before_handle_delay.lock() = Some(Duration::from_millis(160));
        let tcp = delayed_listener.bind("127.0.0.1", 0).await.unwrap();
        let addr = delayed_listener.local_addr().unwrap();
        let serve_delayed = tokio::spawn(delayed_listener.clone().serve(tcp));

        let mut client = TcpStream::connect(addr).await.unwrap();
        client
            .write_all(b"GET /__fluxdo/template HTTP/1.1\r\nHost: localhost\r\n\r\n")
            .await
            .unwrap();
        let mut resp = Vec::new();
        let read_result = tokio::time::timeout(Duration::from_secs(1), client.read_to_end(&mut resp))
            .await
            .expect("调度延迟超过 accept 头预算应立即超时关闭");
        assert!(
            resp.is_empty()
                && (read_result.is_ok()
                    || matches!(
                        read_result,
                        Err(ref err)
                            if matches!(
                                err.kind(),
                                std::io::ErrorKind::ConnectionReset
                                    | std::io::ErrorKind::ConnectionAborted
                                    | std::io::ErrorKind::BrokenPipe
                            )
                    )),
            "超过 accept 起的头预算应直接关闭且绝不返回响应，实得: {read_result:?}, resp={resp:?}"
        );
        delayed_listener.stop();
        let _ = tokio::time::timeout(Duration::from_secs(1), serve_delayed).await;

        // 2. 半截头期间按 host 取消：解析出 host 后立即登记子令牌，取消时立刻断连且零上游拨号。
        let upstream_hits = Arc::new(AtomicUsize::new(0));
        let upstream = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let upstream_addr = upstream.local_addr().unwrap();
        let upstream_task = tokio::spawn({
            let hits = upstream_hits.clone();
            async move {
                while let Ok((_s, _)) = upstream.accept().await {
                    hits.fetch_add(1, Ordering::SeqCst);
                }
            }
        });
        let listener = Arc::new(
            Listener::new(connector.clone(), None, templates.clone())
                .unwrap()
                .with_limits(8, Duration::from_secs(5), Duration::from_millis(400)),
        );
        let tcp = listener.bind("127.0.0.1", 0).await.unwrap();
        let proxy_addr = listener.local_addr().unwrap();
        let serve = tokio::spawn(listener.clone().serve(tcp));

        let mut partial = TcpStream::connect(proxy_addr).await.unwrap();
        partial
            .write_all(
                format!(
                    "CONNECT 127.0.0.1:{} HTTP/1.1\r\nX-Partial: 1\r\n",
                    upstream_addr.port()
                )
                .as_bytes(),
            )
            .await
            .unwrap();
        tokio::time::timeout(Duration::from_secs(1), async {
            while listener.active_tunnel_count() == 0 {
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .expect("解析 CONNECT host 后必须在读剩余头阶段即已登记按 host 子令牌");

        assert_eq!(listener.close_connections_for_host("127.0.0.1"), 1);
        let mut buf = [0u8; 32];
        let closed = tokio::time::timeout(Duration::from_millis(500), partial.read(&mut buf))
            .await
            .expect("按 host 取消必须立刻关闭半截头连接");
        assert!(matches!(closed, Ok(0) | Err(_)));
        assert_eq!(
            upstream_hits.load(Ordering::SeqCst),
            0,
            "半截头期间被按 host 取消的连接绝不能发起任何上游拨号"
        );

        // 3. 停机宽限内旧任务未退出时已可立即同端口重绑：
        //    挂起一条在 test_before_handle_delay 内不响应 cancel 的旧任务，调用 stop() 后立刻重绑同端口。
        *listener.test_before_handle_delay.lock() = Some(Duration::from_millis(350));
        let _slow_client = TcpStream::connect(proxy_addr).await.unwrap();
        tokio::time::timeout(Duration::from_secs(1), async {
            while listener.active_tasks.load(Ordering::Relaxed) == 0 {
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .unwrap();

        listener.stop();
        // 仅等待极短时间让 serve 跳出 accept 循环并 drop(listener)，此时旧任务仍未退出（仍在宽限期内）！
        tokio::time::sleep(Duration::from_millis(30)).await;
        assert!(
            listener.active_tasks.load(Ordering::Relaxed) >= 1,
            "旧任务仍在停机宽限期内运行"
        );
        let rebound_during_grace = TcpListener::bind(proxy_addr)
            .await
            .expect("stop 释放监听 socket 后宽限期内旧任务未退出时也必须立即可同端口重绑");
        drop(rebound_during_grace);

        // 等宽限结束，旧任务被回收至 0。
        tokio::time::timeout(Duration::from_secs(2), serve)
            .await
            .unwrap()
            .unwrap();
        assert_eq!(listener.active_tasks.load(Ordering::Relaxed), 0);
        upstream_task.abort();

        // 4. 镜像流（MirrorRelay）超头预算后正常收发，绝不误杀长连接！
        use rama::http::{Body, Request, Response, server::HttpServer};
        use rama::rt::Executor;
        use rama::service::service_fn;
        use rama::tls::boring::core::{
            ssl::{SslConnector, SslMethod, SslVerifyMode},
            tokio::SslStreamBuilder,
        };
        use rama::tls::boring::server::TlsAcceptorLayer;
        use rama::tls::server::{GeneratedServerAuthConfig, TlsServerConfig};
        use rama::{Layer, Service, ServiceInput};

        let upstream_tls_cfg = TlsServerConfig::new()
            .try_with_generated_server_auth(GeneratedServerAuthConfig::default())
            .unwrap()
            .with_alpn_http_auto();
        let upstream_tls_listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let upstream_tls_port = upstream_tls_listener.local_addr().unwrap().port();
        let upstream_tls_task = tokio::spawn(async move {
            let http = HttpServer::auto(Executor::new()).service(service_fn(
                |_req: Request| async move {
                    Ok::<_, std::convert::Infallible>(
                        Response::builder()
                            .status(200)
                            .header("content-length", "9")
                            .body(Body::from("mirror-ok"))
                            .unwrap(),
                    )
                },
            ));
            let svc = TlsAcceptorLayer::new(upstream_tls_cfg).into_layer(http);
            while let Ok((sock, _)) = upstream_tls_listener.accept().await {
                let svc = svc.clone();
                tokio::spawn(async move {
                    let _ = svc.serve(ServiceInput::new(sock)).await;
                });
            }
        });

        let (ca_cert, ca_key) = crate::cert::generate_ca_pem().unwrap();
        let mirror = Arc::new(
            MirrorRelay::new(&ca_cert, &ca_key, templates.clone())
                .unwrap()
                .with_test_insecure_egress(),
        );
        let mirror_listener = Arc::new(
            Listener::new(connector.clone(), Some(mirror), templates)
                .unwrap()
                .with_limits(8, Duration::from_millis(120), Duration::from_millis(300)),
        );
        let tcp = mirror_listener.bind("127.0.0.1", 0).await.unwrap();
        let mirror_proxy_addr = mirror_listener.local_addr().unwrap();
        let mirror_serve = tokio::spawn(mirror_listener.clone().serve(tcp));

        let mut mirror_client = TcpStream::connect(mirror_proxy_addr).await.unwrap();
        mirror_client
            .write_all(
                format!(
                    "CONNECT 127.0.0.1:{upstream_tls_port} HTTP/1.1\r\nHost: 127.0.0.1:{upstream_tls_port}\r\n\r\n"
                )
                .as_bytes(),
            )
            .await
            .unwrap();
        let mut connect_resp = [0u8; 64];
        let n = mirror_client.read(&mut connect_resp).await.unwrap();
        assert!(String::from_utf8_lossy(&connect_resp[..n]).starts_with("HTTP/1.1 200"));

        let mut ssl_builder = SslConnector::builder(SslMethod::tls_client()).unwrap();
        ssl_builder.set_verify(SslVerifyMode::NONE);
        let ssl = ssl_builder
            .build()
            .configure()
            .unwrap()
            .into_ssl(Some("localhost"))
            .unwrap();
        let mut tls_stream = SslStreamBuilder::new(ssl, mirror_client)
            .connect()
            .await
            .unwrap();

        // 故意静默 240ms（超过 120ms 头预算的 2 倍），验证进入镜像流后首包计时器已彻底撤除。
        tokio::time::sleep(Duration::from_millis(240)).await;
        for turn in 0..2 {
            if turn == 1 {
                // 两次请求之间轮换采样和镜像出口，已握手的 TLS 连接必须继续转发。
                let next = Arc::new(FingerprintTemplates::new(None));
                let relay = MirrorRelay::new(&ca_cert, &ca_key, next.clone()).unwrap();
                mirror_listener
                    .replace_routes(connector.clone(), Some(Arc::new(relay)), next)
                    .await
                    .unwrap();
                assert_eq!(mirror_listener.active_tunnel_count(), 1);
            }
            tls_stream
                .write_all(b"GET /ping HTTP/1.1\r\nHost: localhost\r\nConnection: keep-alive\r\n\r\n")
                .await
                .unwrap();
            let mut reply = [0u8; 256];
            let n = tokio::time::timeout(Duration::from_secs(2), tls_stream.read(&mut reply))
                .await
                .expect("镜像流超头预算后仍必须正常收发")
                .unwrap();
            let text = String::from_utf8_lossy(&reply[..n]);
            assert!(text.contains("200 OK") && text.contains("mirror-ok"), "got: {text}");
        }

        mirror_listener.stop();
        let _ = tokio::time::timeout(Duration::from_secs(2), mirror_serve).await;
        upstream_tls_task.abort();
    }

    #[tokio::test]
    async fn listener_rejects_headers_crossing_deadline_mid_read_even_when_remaining_bytes_ready() {
        use std::sync::atomic::AtomicUsize;

        // 1. 精确复现 Tokio timeout_at 竞态：第 1 行头在 deadline 内读出；第 2 次 fill_buf
        //    挂起跨过 deadline 后恢复调度，且底层缓冲已有完整剩余头字节立即返回 Ready。
        //    读头循环必须显式复核 Instant::now() >= deadline 并立即拒绝，绝不放行迟到完整头！
        struct MidReadOverdueReader {
            chunks: Vec<&'static [u8]>,
            index: usize,
            offset: usize,
            stall_before_second: Duration,
            stalled: bool,
        }

        impl AsyncRead for MidReadOverdueReader {
            fn poll_read(
                self: Pin<&mut Self>,
                _cx: &mut Context<'_>,
                _buf: &mut ReadBuf<'_>,
            ) -> Poll<std::io::Result<()>> {
                Poll::Ready(Ok(()))
            }
        }

        impl AsyncBufRead for MidReadOverdueReader {
            fn poll_fill_buf(
                mut self: Pin<&mut Self>,
                _cx: &mut Context<'_>,
            ) -> Poll<std::io::Result<&[u8]>> {
                if self.index == 1 && !self.stalled {
                    // 模拟任务被抢占/阻塞，恢复调度时已跨过绝对 deadline，同时对端剩余头字节已就绪。
                    self.stalled = true;
                    std::thread::sleep(self.stall_before_second);
                }
                let idx = self.index;
                let off = self.offset;
                if idx >= self.chunks.len() {
                    return Poll::Ready(Ok(&[]));
                }
                Poll::Ready(Ok(&self.chunks[idx][off..]))
            }

            fn consume(mut self: Pin<&mut Self>, amt: usize) {
                if self.index >= self.chunks.len() {
                    return;
                }
                self.offset += amt;
                if self.offset >= self.chunks[self.index].len() {
                    self.index += 1;
                    self.offset = 0;
                }
            }
        }

        let mut reader = MidReadOverdueReader {
            chunks: vec![b"X-First: ok\r\n", b"X-Late: complete\r\n\r\n"],
            index: 0,
            offset: 0,
            stall_before_second: Duration::from_millis(70),
            stalled: false,
        };
        let deadline = tokio::time::Instant::now() + Duration::from_millis(40);
        let cancel = CancellationToken::new();
        let outcome = read_headers_until_empty(&mut reader, deadline, &cancel, 0, None).await;
        assert!(
            matches!(outcome, Err(NetError::Timeout)),
            "读头中途挂起跨过 deadline 后即便剩余完整头已就绪也必须返回 Timeout，实得: {outcome:?}"
        );

        // 2. 端到端验证真实 Listener：先发半截头，跨过 deadline 再补齐完整剩余头，
        //    必须立即拒绝且零上游拨号。
        let upstream_hits = Arc::new(AtomicUsize::new(0));
        let upstream = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let upstream_addr = upstream.local_addr().unwrap();
        let upstream_task = tokio::spawn({
            let hits = upstream_hits.clone();
            async move {
                while let Ok((_s, _)) = upstream.accept().await {
                    hits.fetch_add(1, Ordering::SeqCst);
                }
            }
        });
        let templates = Arc::new(FingerprintTemplates::new(None));
        let connector = Arc::new(EgressConnector::new(
            None,
            None,
            None,
            None,
            Duration::from_secs(2),
        ));
        let listener = Arc::new(
            Listener::new(connector, None, templates)
                .unwrap()
                .with_limits(8, Duration::from_millis(100), Duration::from_millis(200)),
        );
        let tcp = listener.bind("127.0.0.1", 0).await.unwrap();
        let proxy_addr = listener.local_addr().unwrap();
        let serve = tokio::spawn(listener.clone().serve(tcp));

        let mut client = TcpStream::connect(proxy_addr).await.unwrap();
        client
            .write_all(
                format!(
                    "CONNECT 127.0.0.1:{} HTTP/1.1\r\nX-First: 1\r\n",
                    upstream_addr.port()
                )
                .as_bytes(),
            )
            .await
            .unwrap();
        tokio::time::sleep(Duration::from_millis(160)).await;
        let _ = client.write_all(b"X-Late: 2\r\n\r\n").await;
        let mut resp = Vec::new();
        let _ = tokio::time::timeout(
            Duration::from_millis(500),
            tokio::io::AsyncReadExt::read_to_end(&mut client, &mut resp),
        )
        .await;
        assert!(
            resp.is_empty(),
            "跨过 deadline 后补齐剩余头绝不可进入后续 CONNECT 握手，实得: {resp:?}"
        );
        assert_eq!(
            upstream_hits.load(Ordering::SeqCst),
            0,
            "跨过 deadline 的迟到请求头绝不能发起上游拨号"
        );

        listener.stop();
        let _ = tokio::time::timeout(Duration::from_secs(2), serve).await;
        upstream_task.abort();
    }
}
