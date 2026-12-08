//! 本地监听：只服务本机的 WebView 与指纹采样，固定绑回环地址。
//!
//! 按连接首字节分流：
//! - TLS 握手（0x16）→ 指纹采样端点（[`crate::probe`]），WebView 直接访问
//!   `https://localhost:<端口>/fluxdo-probe`；
//! - `CONNECT host:port` → WebView 的代理请求。DoH / 代理模式下走镜像 MITM
//!   （[`crate::mirror`]），CF 验证域走隧道直连（MITM 会被 Turnstile 识破）；
//! - `GET /__fluxdo/template` → 宿主查询模板状态。
//!
//! dio 的请求**不走**这里，它经 FFI 直接进 [`crate::client`]，不占回环 socket。

use std::{
    collections::HashMap,
    io::Cursor,
    net::SocketAddr,
    pin::Pin,
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    task::{Context, Poll},
};

use parking_lot::{Mutex, RwLock};
use tokio::{
    io::{AsyncBufReadExt, AsyncRead, AsyncWrite, AsyncWriteExt, BufReader, ReadBuf},
    net::{TcpListener, TcpStream},
};
use tokio_util::sync::CancellationToken;
use tracing::{debug, error, info, warn};

use crate::egress::EgressConnector;
use crate::error::{NetError, Result};
use crate::mirror::{FingerprintTemplates, MirrorRelay};
use crate::probe::{ProbeEndpoint, TLS_HANDSHAKE_RECORD};

/// 宿主查询模板状态的路径。
const TEMPLATE_STATUS_PATH: &str = "/__fluxdo/template";

/// 按规范化 host 登记的活跃 WebView CONNECT 会话表。
type ActiveTunnels = Arc<Mutex<HashMap<String, HashMap<u64, CancellationToken>>>>;

/// 离开作用域时自动注销活跃隧道，避免连接异常结束留下悬挂条目。
struct ActiveTunnelGuard {
    tunnels: ActiveTunnels,
    host: String,
    id: u64,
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

/// 本地监听器。
pub struct Listener {
    connector: Arc<EgressConnector>,
    /// WebView MITM 的镜像出口；None 表示本次不做 MITM（直连模式）
    mirror: Option<Arc<MirrorRelay>>,
    probe: Arc<ProbeEndpoint>,
    templates: Arc<FingerprintTemplates>,
    local_addr: Arc<RwLock<Option<SocketAddr>>>,
    /// 活跃的 WebView CONNECT 隧道/镜像连接：按 host 索引，供验证完成或切网时
    /// 主动断开旧连接，迫使 WebView 重建到当前出口节点。
    active_tunnels: ActiveTunnels,
    next_tunnel_id: AtomicU64,
    /// 关停信号。用电平触发的令牌而非广播：广播在订阅前发出就丢了，
    /// 刚启动就重启时监听会永远不退出、端口永远不释放。
    shutdown: CancellationToken,
}

impl Listener {
    pub fn new(
        connector: Arc<EgressConnector>,
        mirror: Option<Arc<MirrorRelay>>,
        templates: Arc<FingerprintTemplates>,
    ) -> Result<Self> {
        Ok(Self {
            connector,
            mirror,
            probe: Arc::new(ProbeEndpoint::new(templates.clone())?),
            templates,
            local_addr: Arc::new(RwLock::new(None)),
            active_tunnels: Arc::new(Mutex::new(HashMap::new())),
            next_tunnel_id: AtomicU64::new(1),
            shutdown: CancellationToken::new(),
        })
    }

    fn register_active_tunnel(&self, host: &str) -> (CancellationToken, ActiveTunnelGuard) {
        let normalized = normalize_tunnel_host(host);
        let id = self.next_tunnel_id.fetch_add(1, Ordering::Relaxed);
        let token = self.shutdown.child_token();
        self.active_tunnels
            .lock()
            .entry(normalized.clone())
            .or_default()
            .insert(id, token.clone());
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
        for token in tokens.into_values() {
            token.cancel();
        }
        if count > 0 {
            info!("Closed {count} active WebView tunnel(s) for {normalized}");
        }
        count
    }

    /// 主动关闭全部活跃 WebView CONNECT 隧道/镜像连接（用于全量连接重置/网络切换）。
    pub fn close_all_connections(&self) -> usize {
        let entries: Vec<_> = self.active_tunnels.lock().drain().collect();
        let mut count = 0usize;
        for (_, tokens) in entries {
            count += tokens.len();
            for token in tokens.into_values() {
                token.cancel();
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
        let local_addr = listener.local_addr()?;
        *self.local_addr.write() = Some(local_addr);
        crate::h3_probe::start(self.templates.clone(), self.shutdown.clone()).await;
        info!("Local listener on {local_addr}");
        Ok(listener)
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
        crate::h3_probe::start_with_identity(self.templates.clone(), self.shutdown.clone(), address, identity).await?;
        Ok(listener)
    }

    /// 接受连接直到 [`Self::stop`]。
    pub async fn serve(self: Arc<Self>, listener: TcpListener) {
        loop {
            tokio::select! {
                biased;
                () = self.shutdown.cancelled() => {
                    info!("Local listener shutting down");
                    break;
                }
                result = listener.accept() => match result {
                    Ok((stream, peer)) => {
                        let this = self.clone();
                        tokio::spawn(async move {
                            if let Err(e) = this.handle(stream).await {
                                debug!("Connection from {peer} ended: {e}");
                            }
                        });
                    }
                    Err(e) => error!("Accept error: {e}"),
                },
            }
        }
    }

    pub fn stop(&self) {
        self.shutdown.cancel();
    }

    async fn handle(&self, stream: TcpStream) -> Result<()> {
        // 首字节是 TLS 握手：采样探针直接以 https 访问本端口
        let mut first = [0u8; 1];
        if matches!(stream.peek(&mut first).await, Ok(1)) && first[0] == TLS_HANDSHAKE_RECORD {
            return self.probe.serve(stream).await;
        }

        let (read_half, mut writer) = stream.into_split();
        let mut reader = BufReader::new(read_half);
        let mut request_line = String::new();
        reader.read_line(&mut request_line).await?;
        let mut parts = request_line.split_whitespace();
        let (Some(method), Some(target)) = (parts.next(), parts.next()) else {
            return Err(NetError::Parse("Invalid request line".to_owned()));
        };
        let (method, target) = (method.to_owned(), target.to_owned());

        match method.as_str() {
            "CONNECT" => self.handle_connect(reader, writer, &target).await,
            "GET" if target.starts_with(TEMPLATE_STATUS_PATH) => {
                let body = self.templates.status_json();
                let response = format!(
                    "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\n\
                     content-length: {}\r\nconnection: close\r\n\r\n{body}",
                    body.len()
                );
                writer.write_all(response.as_bytes()).await?;
                Ok(())
            }
            _ => {
                writer
                    .write_all(b"HTTP/1.1 400 Bad Request\r\nconnection: close\r\n\r\n")
                    .await?;
                Ok(())
            }
        }
    }

    async fn handle_connect(
        &self,
        mut reader: BufReader<tokio::net::tcp::OwnedReadHalf>,
        mut writer: tokio::net::tcp::OwnedWriteHalf,
        target: &str,
    ) -> Result<()> {
        let (host, port) = parse_host_port(target);
        // 请求头读完丢弃：CONNECT 的头对转发没有意义
        loop {
            let mut line = String::new();
            if reader.read_line(&mut line).await? == 0 || line.trim().is_empty() {
                break;
            }
        }

        // CF 验证域必须端到端直连：MITM 会被 Turnstile 识破而拒绝人机验证
        let tunnel = is_cf_challenge_host(&host);
        let mirror = self.mirror.clone().filter(|_| !tunnel);

        if tunnel || mirror.is_none() {
            info!("CONNECT (tunnel) {host}:{port}");
            let upstream = match self.connector.connect_raw(&host, port).await {
                Ok(upstream) => upstream,
                Err(e) => {
                    warn!("Tunnel connect failed {host}:{port}: {e}");
                    writer
                        .write_all(b"HTTP/1.1 502 Bad Gateway\r\nconnection: close\r\n\r\n")
                        .await?;
                    return Err(e);
                }
            };
            writer
                .write_all(b"HTTP/1.1 200 Connection Established\r\n\r\n")
                .await?;
            let mut client = reunite(reader, writer)?;
            let mut upstream = upstream;
            let (tunnel_cancel, _guard) = self.register_active_tunnel(&host);
            // 双向转发并传递半关闭；收到按主机/全量重置信号时立即断开双端，
            // 迫使 WebView 放弃旧出口节点上的长连接。
            tokio::select! {
                biased;
                () = tunnel_cancel.cancelled() => {
                    info!("CONNECT (tunnel) closed by host reset: {host}:{port}");
                    let _ = client.shutdown().await;
                    let _ = upstream.shutdown().await;
                }
                _ = tokio::io::copy_bidirectional(&mut client, &mut upstream) => {}
            }
            return Ok(());
        }

        let mirror = mirror.expect("mirror present when not tunnelling");
        info!("CONNECT (mirror) {host}:{port}");
        // 先回 200：镜像要先看到 WebView 的 ClientHello 才能决定怎么连上游
        writer
            .write_all(b"HTTP/1.1 200 Connection Established\r\n\r\n")
            .await?;
        let client = reunite(reader, writer)?;
        let (tunnel_cancel, _guard) = self.register_active_tunnel(&host);
        tokio::select! {
            biased;
            () = tunnel_cancel.cancelled() => {
                info!("CONNECT (mirror) closed by host reset: {host}:{port}");
                Ok(())
            }
            res = mirror.serve(client, self.connector.clone(), host.clone(), port) => res,
        }
    }
}

/// 把拆开的读写两半拼回单个流，并带上 BufReader 已经读进缓冲、尚未消费的字节。
fn reunite(
    reader: BufReader<tokio::net::tcp::OwnedReadHalf>,
    writer: tokio::net::tcp::OwnedWriteHalf,
) -> Result<PrefixedStream<TcpStream>> {
    let buffered = reader.buffer().to_vec();
    let stream = reader
        .into_inner()
        .reunite(writer)
        .map_err(|_| NetError::Proxy("Failed to reunite TCP stream halves".to_owned()))?;
    Ok(PrefixedStream::new(stream, buffered))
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
}
