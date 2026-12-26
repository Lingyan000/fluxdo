//! 探针采样端点：隐藏 WebView 访问 `https://localhost:<代理端口>/fluxdo-probe`，
//! 核心借此采集 WebView 的 TLS 握手、HTTP/2 早期帧与 fetch 请求头，写入回放模板。
//!
//! 直连模式下 WebView 不经过核心，这是获取模板的唯一途径。端点与代理共用端口：
//! 代理按连接首字节分流，TLS 握手（0x16）进入这里。回放时 SNI 由目标站点重填；
//! 回环采样提供 TLS/TCP 与 H2 的参考字段，不代表任意公网目标的完整指纹，
//! 真 ECH、QUIC/H3、会话恢复和目标相关行为必须另做对照。

pub use crate::h3_probe::bind_h3_probe_proxy;
use std::{
    convert::Infallible,
    sync::{
        Arc, OnceLock,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};

use rama::{
    Layer, Service, ServiceInput,
    http::{Body, Request, Response, StatusCode, header, server::HttpServer},
    rt::Executor,
    service::service_fn,
    tls::{
        boring::server::TlsAcceptorLayer,
        server::{GeneratedServerAuthConfig, TlsServerConfig, peek_client_hello_from_input},
    },
};
use tokio::net::TcpStream;
use tokio_util::sync::CancellationToken;
use tracing::{debug, error, info};

use crate::browser_tls;
use crate::error::{NetError, Result};
use crate::mirror::FingerprintTemplates;

/// 探针合法路径：登记 `hello_epoch`、模板观察与 HTTP 路由分派共用同一精确匹配，
/// 杜绝未知子路径（如 `/fluxdo-probe/unknown`）触发 `record_hello()` 或模板写入。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum ProbeRoute {
    Index,
    Fetch,
    Hpack,
    Done,
}

impl ProbeRoute {
    fn parse(path: Option<&str>) -> Option<Self> {
        match path {
            Some(PROBE_PATH) => Some(Self::Index),
            Some(PROBE_FETCH_PATH) => Some(Self::Fetch),
            Some(PROBE_HPACK_PATH) => Some(Self::Hpack),
            Some(PROBE_DONE_PATH) => Some(Self::Done),
            _ => None,
        }
    }
}

/// 探针页路径。
pub const PROBE_PATH: &str = "/fluxdo-probe";
const PROBE_FETCH_PATH: &str = "/fluxdo-probe/fetch";
const PROBE_HPACK_PATH: &str = "/fluxdo-probe/hpack";
const PROBE_DONE_PATH: &str = "/fluxdo-probe/done";
const PEEK_TIMEOUT: Duration = Duration::from_secs(10);
/// 独立保护 TLS 服务端握手阶段，避免半开握手永久挂起。
const PROBE_HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(10);
/// TLS 握手完成后独立保护首个探针 HTTP 请求，避免空预连接永久挂起。
const PROBE_FIRST_REQUEST_TIMEOUT: Duration = Duration::from_secs(10);
/// 单次本地探针采样会话总上限（探针是一次性短采样，非业务长连接）。
const PROBE_SESSION_TIMEOUT: Duration = Duration::from_secs(30);

/// 嵌在 `TlsAcceptorLayer` 与 `HttpServer` 之间的轻量通知包装器：
/// TLS 握手刚完成即刻置位并唤醒计时器，将预算从「握手阶段」切换为「独立首请求阶段」。
#[derive(Clone)]
struct HandshakeNotifyService<S> {
    inner: S,
    handshake_done: Arc<AtomicBool>,
    handshake_notify: Arc<tokio::sync::Notify>,
}

impl<S, Input> Service<Input> for HandshakeNotifyService<S>
where
    S: Service<Input>,
    Input: Send + 'static,
{
    type Output = S::Output;
    type Error = S::Error;

    async fn serve(&self, input: Input) -> std::result::Result<Self::Output, Self::Error> {
        if !self.handshake_done.swap(true, Ordering::AcqRel) {
            self.handshake_notify.notify_one();
        }
        self.inner.serve(input).await
    }
}

/// 默认 fetch 与编码探针分开，浏览器拒绝设置的字段只按实际收到的结果处理。
fn probe_page() -> String {
    let headers: std::collections::BTreeMap<_, _> = crate::mirror::hpack_probe_header_names().into_iter()
        .map(|name| (name.as_str().to_owned(), "\"fluxdo-probe\"")) .collect();
    format!(r#"<!doctype html><meta charset="utf-8"><title>fluxdo-probe</title><script>
fetch('/fluxdo-probe/hpack',{{headers:{}}}).then(()=>fetch('/fluxdo-probe/fetch'))
.then(()=>fetch('/fluxdo-probe/done')).finally(()=>{{document.title='fluxdo-probe-done'}})</script>"#,
        serde_json::to_string(&headers).expect("static probe header values"))
}

/// TLS 首字节：握手记录类型。
pub const TLS_HANDSHAKE_RECORD: u8 = 0x16;

/// 采样端点，所有探针连接共享一份 TLS 配置与模板仓库。
pub struct ProbeEndpoint {
    tls: TlsServerConfig,
    templates: Arc<FingerprintTemplates>,
    peek_timeout: Duration,
    handshake_timeout: Duration,
    first_request_timeout: Duration,
    session_timeout: Duration,
    #[cfg(test)]
    test_before_handshake_delay: Option<Duration>,
}

impl ProbeEndpoint {
    pub fn new(templates: Arc<FingerprintTemplates>) -> Result<Self> {
        let tls = TlsServerConfig::new()
            .try_with_generated_server_auth(GeneratedServerAuthConfig::default())
            .map_err(|e| NetError::Proxy(format!("Probe certificate: {e}")))?
            .with_alpn_http_auto();
        Ok(Self {
            tls,
            templates,
            peek_timeout: PEEK_TIMEOUT,
            handshake_timeout: PROBE_HANDSHAKE_TIMEOUT,
            first_request_timeout: PROBE_FIRST_REQUEST_TIMEOUT,
            session_timeout: PROBE_SESSION_TIMEOUT,
            #[cfg(test)]
            test_before_handshake_delay: None,
        })
    }

    /// TLS 和 H3 探针共用当前身份的模板，监听器也据此判断关停请求的归属。
    pub(crate) fn templates(&self) -> &Arc<FingerprintTemplates> {
        &self.templates
    }

    #[cfg(test)]
    pub(crate) fn with_timeouts(
        mut self,
        peek_timeout: Duration,
        handshake_timeout: Duration,
        first_request_timeout: Duration,
        session_timeout: Duration,
    ) -> Self {
        self.peek_timeout = peek_timeout;
        self.handshake_timeout = handshake_timeout;
        self.first_request_timeout = first_request_timeout;
        self.session_timeout = session_timeout;
        self
    }

    #[cfg(test)]
    pub(crate) fn with_test_before_handshake_delay(mut self, delay: Duration) -> Self {
        self.test_before_handshake_delay = Some(delay);
        self
    }

    /// 处理一条已判定为 TLS 的探针连接。
    pub async fn serve(&self, stream: TcpStream) -> Result<()> {
        self.serve_with_cancel(stream, CancellationToken::new())
            .await
    }

    /// 带取消令牌的探针服务：分别为 ClientHello 窥探、TLS 握手与首个探针请求设置独立预算，
    /// 并在核心停止时立即响应取消退出。
    pub async fn serve_with_cancel(
        &self,
        stream: TcpStream,
        cancel: CancellationToken,
    ) -> Result<()> {
        let peek_started = std::time::Instant::now();
        let (input, hello) = tokio::select! {
            biased;
            () = cancel.cancelled() => return Ok(()),
            res = peek_client_hello_from_input(ServiceInput::new(stream), Some(self.peek_timeout)) => res?,
        };
        // 只有真正访问探针的成功 TLS 连接才进入模板；证书重试、预连接和中止的
        // 握手不能清空已校准状态。Linux WPE 没有 GREASE，也不能按品牌过滤。
        if hello.is_none() {
            debug!("Probe: connection without ClientHello");
            if peek_started.elapsed() >= self.peek_timeout {
                return Err(NetError::Timeout);
            }
        }

        let templates = self.templates.clone();
        let finished = Arc::new(tokio::sync::Notify::new());
        let done = finished.clone();
        let handshake_done = Arc::new(AtomicBool::new(false));
        let handshake_notify = Arc::new(tokio::sync::Notify::new());
        let first_request_seen = Arc::new(AtomicBool::new(false));
        let first_request_notify = Arc::new(tokio::sync::Notify::new());
        let mark_first_seen = first_request_seen.clone();
        let notify_first_seen = first_request_notify.clone();
        // 每条已建立 TLS 的探针连接独占一把 OnceLock：无论同一 HTTP/2 连接上并发到达多少首请求，
        // 仅在首次收到合法探针请求（覆盖 /、/fetch、/hpack、/done 全部路径）时精确登记 1 次 hello_epoch；
        // 未发任何 HTTP 请求的空预连接绝不调用 record_hello。
        let connection_epoch: Arc<OnceLock<u64>> = Arc::new(OnceLock::new());
        let mut http = HttpServer::auto(Executor::new());
        http.h2_mut().set_observe_early_frames(true);
        let http = http.service(service_fn(move |request: Request| {
            if !mark_first_seen.swap(true, Ordering::AcqRel) {
                notify_first_seen.notify_one();
            }
            let templates = templates.clone();
            let done = done.clone();
            let hello = hello.clone();
            let connection_epoch = connection_epoch.clone();
            async move {
                let path = request.uri().path().map(|p| p.to_string());
                let route = ProbeRoute::parse(path.as_deref());
                let Some(route) = route else {
                    return Ok::<_, Infallible>(
                        Response::builder()
                            .status(StatusCode::NOT_FOUND)
                            .body(Body::empty())
                            .unwrap(),
                    );
                };
                let expected_epoch = hello.as_ref().map(|hello| {
                    *connection_epoch.get_or_init(|| {
                        let epoch = templates.record_hello(hello);
                        info!(
                            "Probe accepted WebView sample (chromium: {})",
                            browser_tls::is_chromium(hello)
                        );
                        epoch
                    })
                });
                let is_done = route == ProbeRoute::Done;
                let is_fetch = route == ProbeRoute::Fetch;
                let response = handle_route(&templates, request, route, expected_epoch);
                // 首次完整采样在返回探针完成响应前显式等待落盘确认：
                // 若写盘失败绝不吞错，记录错误、不发完成通知并返回 500 状态码。
                if (is_done || is_fetch)
                    && templates
                        .prepared_captured_snapshot()
                        .is_some_and(|t| t.is_calibrated())
                {
                    if let Err(err) = templates.flush_persist().await {
                        error!("Probe persist fingerprint template failed: {err}");
                        return Ok::<_, Infallible>(
                            Response::builder()
                                .status(StatusCode::INTERNAL_SERVER_ERROR)
                                .body(Body::empty())
                                .unwrap(),
                        );
                    }
                }
                if is_done {
                    done.notify_one();
                }
                Ok::<_, Infallible>(response)
            }
        }));
        let notified_http = HandshakeNotifyService {
            inner: http,
            handshake_done: handshake_done.clone(),
            handshake_notify: handshake_notify.clone(),
        };
        let service = TlsAcceptorLayer::new(self.tls.clone()).into_layer(notified_http);
        let handshake_timeout = self.handshake_timeout;
        let first_request_timeout = self.first_request_timeout;
        let session_timeout = self.session_timeout;
        #[cfg(test)]
        let test_delay = self.test_before_handshake_delay;

        // 两阶段独立预算守护：
        // 1. 先按 handshake_timeout 保护 TLS 握手完成；
        // 2. TLS 握手完成后，再独立起算 first_request_timeout 保护首个探针 HTTP 请求；
        // 3. 收到首个请求后彻底撤除首包计时器。
        let stage_guard = async move {
            if !handshake_done.load(Ordering::Acquire) {
                let notified = handshake_notify.notified();
                tokio::pin!(notified);
                if !handshake_done.load(Ordering::Acquire) {
                    tokio::select! {
                        _ = &mut notified => {}
                        _ = tokio::time::sleep(handshake_timeout) => return,
                    }
                }
            }
            if !first_request_seen.load(Ordering::Acquire) {
                let notified = first_request_notify.notified();
                tokio::pin!(notified);
                if !first_request_seen.load(Ordering::Acquire) {
                    tokio::select! {
                        _ = &mut notified => {}
                        _ = tokio::time::sleep(first_request_timeout) => return,
                    }
                }
            }
            std::future::pending::<()>().await;
        };

        let serve_future = async move {
            #[cfg(test)]
            if let Some(delay) = test_delay {
                tokio::time::sleep(delay).await;
            }
            service
                .serve(input)
                .await
                .map_err(|e| NetError::Proxy(format!("Probe connection: {e}")))
        };

        tokio::select! {
            biased;
            () = cancel.cancelled() => Ok(()),
            result = serve_future => result,
            _ = stage_guard => Err(NetError::Timeout),
            _ = tokio::time::sleep(session_timeout) => Err(NetError::Timeout),
            _ = async {
                finished.notified().await;
                // 让完成响应发出后关闭此回环连接，下一轮必须重新握手，
                // 避免 WebView 全局连接池让“两次采样”实际复用同一 TLS。
                tokio::time::sleep(Duration::from_millis(100)).await;
            } => Ok(()),
        }
    }
}

#[cfg(test)]
fn handle(templates: &FingerprintTemplates, request: Request, epoch: u64) -> Response {
    handle_with_epoch(templates, request, Some(epoch))
}

#[cfg(test)]
fn handle_with_epoch(
    templates: &FingerprintTemplates,
    request: Request,
    expected_epoch: Option<u64>,
) -> Response {
    let path = request.uri().path().map(|p| p.to_string());
    match ProbeRoute::parse(path.as_deref()) {
        Some(route) => handle_route(templates, request, route, expected_epoch),
        None => Response::builder()
            .status(StatusCode::NOT_FOUND)
            .body(Body::empty())
            .unwrap(),
    }
}

fn handle_route(
    templates: &FingerprintTemplates,
    request: Request,
    route: ProbeRoute,
    expected_epoch: Option<u64>,
) -> Response {
    // 严格要求命中合法探针路由且携带连接握手代际 epoch；无代际一律拒绝写入模板状态。
    if let Some(epoch) = expected_epoch {
        match route {
            ProbeRoute::Fetch => templates.observe_probe_fetch_for_epoch(&request, epoch),
            ProbeRoute::Hpack => templates.observe_probe_hpack_for_epoch(&request, epoch),
            ProbeRoute::Index | ProbeRoute::Done => {
                templates.observe_request_for_epoch(&request, epoch)
            }
        }
    }
    match route {
        ProbeRoute::Index => Response::builder()
            .header(header::CONTENT_TYPE, "text/html; charset=utf-8")
            .header(header::CACHE_CONTROL, "no-store")
            .body(Body::from(probe_page()))
            .unwrap(),
        ProbeRoute::Fetch | ProbeRoute::Hpack | ProbeRoute::Done => {
            if route == ProbeRoute::Done {
                info!(
                    "Probe finished: template ready = {}",
                    templates
                        .prepared_captured_snapshot()
                        .is_some_and(|t| t.is_calibrated())
                );
            }
            Response::builder()
                .status(StatusCode::NO_CONTENT)
                .body(Body::empty())
                .unwrap()
        }
    }
}

#[cfg(test)]
mod scenario_tests {
    use super::*;
    use rama::extensions::ExtensionsMut;

    #[tokio::test]
    async fn rejected_and_unused_tls_connections_do_not_become_samples() {
        use rama::net::address::Host;
        use rama::tls::boring::core::tokio::SslStreamBuilder;
        for allow_test_certificate in [false, true] {
            let templates = Arc::new(FingerprintTemplates::new(None));
            let probe = ProbeEndpoint::new(templates.clone()).unwrap();
            let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let address = listener.local_addr().unwrap();
            let server = tokio::spawn(async move {
                let (socket, _) = listener.accept().await.unwrap();
                let _ = probe.serve(socket).await;
            });
            let reference = crate::presets::by_id("android-webview133").unwrap();
            let ssl = if allow_test_certificate {
                // 仅此回环回归模拟接受自签探针证书的空预连接（保留相同浏览器 ClientHello）；
                // 生产证书校验保持不变。
                use rama::tls::boring::client::{BoringClientConfigExt as _, TlsConnectorData};
                use rama::tls::boring::core::ssl::UnknownValues;
                use rama::tls::client::{ServerVerifyMode, TlsClientConfig};
                let mut config = TlsClientConfig::new_from_client_hello(&reference.hello)
                    .with_unknown_values(UnknownValues::Drop)
                    .with_server_verify(ServerVerifyMode::Disable);
                config.set_server_name(Host::from_static("localhost"));
                TlsConnectorData::try_from(&config).unwrap().into_ssl().unwrap()
            } else {
                browser_tls::build(&reference.hello, Host::from_static("localhost"), None, None)
                    .unwrap()
                    .connector_data
                    .into_ssl()
                    .unwrap()
            };
            let socket = tokio::net::TcpStream::connect(address).await.unwrap();
            let result = SslStreamBuilder::new(ssl, socket).connect().await;
            assert_eq!(result.is_ok(), allow_test_certificate);
            drop(result);
            tokio::time::timeout(Duration::from_secs(3), server).await.unwrap().unwrap();
            let status: serde_json::Value = serde_json::from_str(&templates.status_json()).unwrap();
            assert_eq!(status["tls_observations"], 0);
            assert!(templates.captured_snapshot().is_none());
        }
    }

    #[test]
    fn probe_fetch_without_fetch_metadata_still_completes_sampling() {
        // 模拟不发送 Fetch Metadata / Client Hints 的内核，不能伪装成真机证据。
        let reference = crate::presets::by_id("ios-safari18").unwrap();
        let templates = FingerprintTemplates::new(None);
        let epoch = templates.record_hello(&reference.hello);
        templates.record_hello(&reference.hello);
        for path in [PROBE_PATH, PROBE_FETCH_PATH] {
            let mut request = Request::builder()
                .uri(path)
                .header("user-agent", "Fixture-WebKit/1")
                .header("accept-encoding", "gzip, br")
                .body(Body::empty())
                .unwrap();
            request
                .extensions_mut()
                .insert(reference.early_frames.clone());
            request
                .extensions_mut()
                .insert(reference.pseudo_order.clone());
            handle(&templates, request, epoch);
            let status: serde_json::Value = serde_json::from_str(&templates.status_json()).unwrap();
            assert_eq!(status["ready"], path == PROBE_FETCH_PATH);
        }
        assert_eq!(
            templates
                .captured_snapshot()
                .unwrap()
                .low_entropy_client_hints,
            Some(Vec::new())
        );
    }

    #[tokio::test]
    async fn probe_times_out_silent_post_handshake_and_respects_cancel_token() {
        use rama::tls::boring::core::{
            ssl::{SslConnector, SslMethod, SslVerifyMode},
            tokio::SslStreamBuilder,
        };
        use tokio::io::{AsyncReadExt, AsyncWriteExt};

        // 1. 完成 TLS 握手后永不发送首个探针请求：在独立 first_request_timeout 内超时退出。
        let templates = Arc::new(FingerprintTemplates::new(None));
        let probe = ProbeEndpoint::new(templates.clone())
            .unwrap()
            .with_timeouts(
                Duration::from_millis(300),
                Duration::from_millis(300),
                Duration::from_millis(120),
                Duration::from_secs(5),
            );
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server = tokio::spawn(async move {
            let (socket, _) = listener.accept().await.unwrap();
            probe.serve(socket).await
        });

        let mut connector_builder = SslConnector::builder(SslMethod::tls_client()).unwrap();
        connector_builder.set_verify(SslVerifyMode::NONE);
        let connector = connector_builder.build();
        let ssl = connector
            .configure()
            .unwrap()
            .into_ssl(Some("localhost"))
            .unwrap();
        let socket = tokio::net::TcpStream::connect(addr).await.unwrap();
        let _tls_held = SslStreamBuilder::new(ssl, socket)
            .connect()
            .await
            .unwrap();
        let result = tokio::time::timeout(Duration::from_secs(1), server)
            .await
            .expect("沉默的探针连接必须超时退出")
            .unwrap();
        assert!(matches!(result, Err(NetError::Timeout)));

        // 2. ClientHello 半包沉默：在 peek_timeout 内超时退出。
        let probe = ProbeEndpoint::new(templates.clone())
            .unwrap()
            .with_timeouts(
                Duration::from_millis(100),
                Duration::from_secs(5),
                Duration::from_secs(5),
                Duration::from_secs(5),
            );
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server = tokio::spawn(async move {
            let (socket, _) = listener.accept().await.unwrap();
            probe.serve(socket).await
        });
        let mut client = tokio::net::TcpStream::connect(addr).await.unwrap();
        client.write_all(&[TLS_HANDSHAKE_RECORD]).await.unwrap();
        let peek_res = tokio::time::timeout(Duration::from_secs(1), server)
            .await
            .expect("ClientHello 半包必须超时退出")
            .unwrap();
        assert!(peek_res.is_err());

        // 3. 慢握手（接近握手预算）完成后，独立首请求预算重新起算仍可成功返回 200 OK！
        let probe = ProbeEndpoint::new(templates.clone())
            .unwrap()
            .with_timeouts(
                Duration::from_secs(2),
                Duration::from_millis(240),
                Duration::from_millis(240),
                Duration::from_secs(5),
            )
            .with_test_before_handshake_delay(Duration::from_millis(160));
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server = tokio::spawn(async move {
            let (socket, _) = listener.accept().await.unwrap();
            probe.serve(socket).await
        });
        let ssl = connector
            .configure()
            .unwrap()
            .into_ssl(Some("localhost"))
            .unwrap();
        let socket = tokio::net::TcpStream::connect(addr).await.unwrap();
        let mut tls_stream = SslStreamBuilder::new(ssl, socket)
            .connect()
            .await
            .expect("接近握手预算（160ms < 240ms）的慢握手必须成功");
        // 握手完成后再静默 150ms：总耗时 310ms 已超单一 240ms 预算，但未超独立首请求预算 240ms。
        tokio::time::sleep(Duration::from_millis(150)).await;
        tls_stream
            .write_all(b"GET /fluxdo-probe HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
            .await
            .unwrap();
        let mut resp = Vec::new();
        tokio::time::timeout(Duration::from_secs(2), tls_stream.read_to_end(&mut resp))
            .await
            .expect("慢握手完成后在独立首请求预算内应成功返回探针页")
            .unwrap();
        let text = String::from_utf8_lossy(&resp);
        assert!(
            text.starts_with("HTTP/1.1 200") && text.contains("fluxdo-probe"),
            "unexpected probe response: {text}"
        );
        drop(tls_stream);
        let _ = tokio::time::timeout(Duration::from_secs(1), server).await;

        // 4. 半开连接发送 0x16 后被外部取消令牌中断：立即退出不等待超时。
        let probe = ProbeEndpoint::new(templates)
            .unwrap()
            .with_timeouts(
                Duration::from_secs(5),
                Duration::from_secs(5),
                Duration::from_secs(5),
                Duration::from_secs(5),
            );
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let cancel = CancellationToken::new();
        let server = tokio::spawn({
            let cancel = cancel.clone();
            async move {
                let (socket, _) = listener.accept().await.unwrap();
                probe.serve_with_cancel(socket, cancel).await
            }
        });
        let mut client = tokio::net::TcpStream::connect(addr).await.unwrap();
        client.write_all(&[TLS_HANDSHAKE_RECORD]).await.unwrap();
        tokio::time::sleep(Duration::from_millis(20)).await;
        cancel.cancel();
        tokio::time::timeout(Duration::from_millis(500), server)
            .await
            .expect("取消令牌必须立即中断探针连接")
            .unwrap()
            .unwrap();
    }

    #[tokio::test]
    async fn probe_h2_concurrent_first_requests_record_hello_once_and_hpack_new_conn_carries_epoch() {
        use rama::net::address::{Host, HostWithPort};
        use rama::net::client::ConnectRequest;
        use rama::net::http::TargetHttpVersion;
        use rama::net::tls::ApplicationProtocol;
        use rama::tls::boring::client::{BoringClientConfigExt as _, TlsConnectorData};
        use rama::tls::boring::core::{ssl::UnknownValues, tokio::SslStreamBuilder};
        use rama::tls::client::{ServerVerifyMode, TlsClientConfig};
        use rama_http_backend::client::http_connect;

        let reference = crate::presets::by_id("android-webview133").unwrap();
        let templates = Arc::new(FingerprintTemplates::new(None));
        let probe = Arc::new(ProbeEndpoint::new(templates.clone()).unwrap());
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();

        let server = tokio::spawn({
            let probe = probe.clone();
            async move {
                // 依次受理 2 条独立 TLS+H2 探针连接。
                let mut tasks = Vec::new();
                for _ in 0..2 {
                    let (socket, _) = listener.accept().await.unwrap();
                    let probe = probe.clone();
                    tasks.push(tokio::spawn(async move {
                        let _ = probe.serve(socket).await;
                    }));
                }
                tasks
            }
        });

        let connect_h2 = || async {
            let mut config = TlsClientConfig::new_from_client_hello(&reference.hello)
                .with_unknown_values(UnknownValues::Drop)
                .with_server_verify(ServerVerifyMode::Disable);
            config.set_server_name(Host::from_static("localhost"));
            config.set_alpn([ApplicationProtocol::HTTP_2].into_iter().collect());
            let ssl = TlsConnectorData::try_from(&config).unwrap().into_ssl().unwrap();
            let tcp = tokio::net::TcpStream::connect(addr).await.unwrap();
            let tls = ServiceInput::new(SslStreamBuilder::new(ssl, tcp).connect().await.unwrap());
            tls.extensions
                .insert(TargetHttpVersion(rama::http::Version::HTTP_2));
            let input = ConnectRequest::new(HostWithPort::new(
                Host::from_static("localhost"),
                addr.port(),
            ));
            http_connect(tls, input, Executor::new()).await.unwrap().conn
        };

        // 1. 同一条 H2 连接上并发发起 2 个首请求（/fluxdo-probe 与 /fluxdo-probe/fetch）：
        //    受连接级 OnceLock 保护，精确只记 1 次 record_hello（tls_observations == 1）！
        let conn1 = connect_h2().await;
        let req_page = Request::builder()
            .version(rama::http::Version::HTTP_2)
            .uri("https://localhost/fluxdo-probe")
            .header("user-agent", "Probe-H2-UA/1")
            .body(Body::empty())
            .unwrap();
        let req_fetch = Request::builder()
            .version(rama::http::Version::HTTP_2)
            .uri("https://localhost/fluxdo-probe/fetch")
            .header("user-agent", "Probe-H2-UA/1")
            .body(Body::empty())
            .unwrap();
        let (r1, r2) = tokio::join!(conn1.serve(req_page), conn1.serve(req_fetch));
        assert_eq!(r1.unwrap().status(), StatusCode::OK);
        assert_eq!(r2.unwrap().status(), StatusCode::NO_CONTENT);
        let status_after_conn1: serde_json::Value =
            serde_json::from_str(&templates.status_json()).unwrap();
        assert_eq!(
            status_after_conn1["tls_observations"], 1,
            "同一条 H2 连接上的并发首请求绝不能重复调用 record_hello"
        );
        drop(conn1);

        // 2. 新建第 2 条独立 TLS+H2 连接，首请求直接落在 /fluxdo-probe/hpack：
        //    必须登记第 2 次 hello_epoch 并携带有效 epoch 完成 HPACK 观测！
        let conn2 = connect_h2().await;
        let req_hpack = Request::builder()
            .version(rama::http::Version::HTTP_2)
            .uri("https://localhost/fluxdo-probe/hpack")
            .header("user-agent", "Probe-H2-UA/1")
            .header("authorization", "\"fluxdo-probe\"")
            .header("cookie", "\"fluxdo-probe\"")
            .body(Body::empty())
            .unwrap();
        let r3 = conn2.serve(req_hpack).await.unwrap();
        assert_eq!(r3.status(), StatusCode::NO_CONTENT);
        let status_after_conn2: serde_json::Value =
            serde_json::from_str(&templates.status_json()).unwrap();
        assert_eq!(
            status_after_conn2["tls_observations"], 2,
            "/hpack 落在新 TLS 连接成为首请求时也必须精确登记 1 次 hello_epoch"
        );
        assert!(
            status_after_conn2["hpack_indexing"].is_object(),
            "/hpack 带有效连接 epoch 必须成功写入 hpack_indexing"
        );

        // 3. 验证无 epoch（None）调用 handle_with_epoch 绝不执行无代际写入。
        let no_epoch_templates = FingerprintTemplates::new(None);
        no_epoch_templates.record_hello(&reference.hello);
        no_epoch_templates.record_hello(&reference.hello);
        let mut req_no_epoch = Request::builder()
            .uri(PROBE_FETCH_PATH)
            .header("user-agent", "Should-Not-Write")
            .body(Body::empty())
            .unwrap();
        req_no_epoch
            .extensions_mut()
            .insert(reference.early_frames.clone());
        req_no_epoch
            .extensions_mut()
            .insert(reference.pseudo_order.clone());
        handle_with_epoch(&no_epoch_templates, req_no_epoch, None);
        assert!(
            no_epoch_templates.captured_snapshot().is_none(),
            "缺少连接 epoch 的请求绝不可走无代际观察写入模板"
        );

        drop(conn2);
        for task in server.await.unwrap() {
            task.abort();
        }
    }

    #[tokio::test]
    async fn probe_persist_failure_returns_500_without_sending_completion_signal() {
        use rama::tls::boring::core::{
            ssl::{SslConnector, SslMethod, SslVerifyMode},
            tokio::SslStreamBuilder,
        };
        use tokio::io::{AsyncReadExt, AsyncWriteExt};

        let dir = std::env::temp_dir().join(format!(
            "fluxdo-probe-persist-fail-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let cache_path = dir.join("probe_fail.json");

        let templates = Arc::new(FingerprintTemplates::new(Some(cache_path.clone())));
        // 注入写盘失败：probe 在 /fetch 与 /done 等待 flush_persist() 时必然失败。
        templates.test_set_before_rename(Some(Arc::new(|_, _| {
            Err(std::io::Error::new(
                std::io::ErrorKind::PermissionDenied,
                "injected probe persist failure",
            ))
        })));

        let probe = Arc::new(
            ProbeEndpoint::new(templates.clone())
                .unwrap()
                .with_timeouts(
                    Duration::from_secs(2),
                    Duration::from_secs(2),
                    Duration::from_secs(2),
                    Duration::from_secs(5),
                ),
        );
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();

        let connect_tls = || async {
            let mut builder = SslConnector::builder(SslMethod::tls_client()).unwrap();
            builder.set_verify(SslVerifyMode::NONE);
            let ssl = builder
                .build()
                .configure()
                .unwrap()
                .into_ssl(Some("localhost"))
                .unwrap();
            let tcp = tokio::net::TcpStream::connect(addr).await.unwrap();
            SslStreamBuilder::new(ssl, tcp).connect().await.unwrap()
        };

        let cancel = CancellationToken::new();
        let accept_loop = tokio::spawn({
            let probe = probe.clone();
            let cancel = cancel.clone();
            async move {
                let mut handles = Vec::new();
                for _ in 0..2 {
                    let (sock, _) = listener.accept().await.unwrap();
                    let probe = probe.clone();
                    let cancel = cancel.clone();
                    handles.push(tokio::spawn(async move {
                        probe.serve_with_cancel(sock, cancel).await
                    }));
                }
                handles
            }
        });

        // 连接 1：发起 /fluxdo-probe 记录第 1 次 hello（还需第 2 次握手才校准完成）。
        {
            let mut c1 = connect_tls().await;
            c1.write_all(
                b"GET /fluxdo-probe HTTP/1.1\r\nHost: localhost\r\nUser-Agent: Probe-Persist-UA\r\nConnection: close\r\n\r\n",
            )
            .await
            .unwrap();
            let mut buf = Vec::new();
            let _ = c1.read_to_end(&mut buf).await;
            assert!(String::from_utf8_lossy(&buf).starts_with("HTTP/1.1 200"));
        }

        // 连接 2：先手工填入 H2 特征以配合 HTTP/1.1 请求触发完整校准，随后访问 /done 校验写盘失败返回 500 且不发完成通知。
        let reference = crate::presets::by_id("android-webview133").unwrap();
        let mut h2_seed = Request::builder()
            .header("user-agent", "Probe-Persist-UA")
            .header("sec-fetch-mode", "cors")
            .body(())
            .unwrap();
        h2_seed
            .extensions_mut()
            .insert(reference.early_frames.clone());
        h2_seed
            .extensions_mut()
            .insert(reference.pseudo_order.clone());
        templates.observe_request(&h2_seed);

        let mut c2 = connect_tls().await;
        // 发送 /fluxdo-probe/done（触发第 2 次 hello 校准完成并进入 flush_persist() -> 失败）：
        // 必须返回 500 Internal Server Error，且绝不触发 done.notify_one() 导致 100ms 后断连！
        c2.write_all(
            b"GET /fluxdo-probe/done HTTP/1.1\r\nHost: localhost\r\nUser-Agent: Probe-Persist-UA\r\nConnection: keep-alive\r\n\r\n",
        )
        .await
        .unwrap();
        let mut resp1 = [0u8; 512];
        let n1 = tokio::time::timeout(Duration::from_secs(2), c2.read(&mut resp1))
            .await
            .unwrap()
            .unwrap();
        let text1 = String::from_utf8_lossy(&resp1[..n1]);
        assert!(
            text1.starts_with("HTTP/1.1 500"),
            "写盘失败时 /done 必须返回 500 绝不可吞错返 204，实得: {text1}"
        );
        assert!(!cache_path.exists(), "写盘失败后缓存文件不应存在");

        // 等待 220ms（大于完成通知后 100ms 关连接的窗口），验证连接依然存活可继续收发请求——
        // 证明未发出校准完成成功通知！
        tokio::time::sleep(Duration::from_millis(220)).await;
        c2.write_all(
            b"GET /fluxdo-probe HTTP/1.1\r\nHost: localhost\r\nUser-Agent: Probe-Persist-UA\r\nConnection: close\r\n\r\n",
        )
        .await
        .unwrap();
        let mut resp2 = Vec::new();
        let n2 = tokio::time::timeout(Duration::from_secs(2), c2.read_to_end(&mut resp2))
            .await
            .unwrap()
            .unwrap();
        assert!(
            n2 > 0 && String::from_utf8_lossy(&resp2).starts_with("HTTP/1.1 200"),
            "写盘失败后不得发送 done 完成通知提前关闭连接"
        );

        cancel.cancel();
        for h in accept_loop.await.unwrap() {
            let _ = h.await;
        }
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn probe_unknown_subpath_returns_404_without_recording_hello_or_sample() {
        use rama::net::address::{Host, HostWithPort};
        use rama::net::client::ConnectRequest;
        use rama::net::http::TargetHttpVersion;
        use rama::net::tls::ApplicationProtocol;
        use rama::tls::boring::client::{BoringClientConfigExt as _, TlsConnectorData};
        use rama::tls::boring::core::{ssl::UnknownValues, tokio::SslStreamBuilder};
        use rama::tls::client::{ServerVerifyMode, TlsClientConfig};
        use rama_http_backend::client::http_connect;

        let reference = crate::presets::by_id("android-webview133").unwrap();
        let templates = Arc::new(FingerprintTemplates::new(None));
        let probe = Arc::new(ProbeEndpoint::new(templates.clone()).unwrap());
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server = tokio::spawn({
            let probe = probe.clone();
            async move {
                let (socket, _) = listener.accept().await.unwrap();
                let _ = probe.serve(socket).await;
            }
        });

        let mut config = TlsClientConfig::new_from_client_hello(&reference.hello)
            .with_unknown_values(UnknownValues::Drop)
            .with_server_verify(ServerVerifyMode::Disable);
        config.set_server_name(Host::from_static("localhost"));
        config.set_alpn([ApplicationProtocol::HTTP_2].into_iter().collect());
        let ssl = TlsConnectorData::try_from(&config).unwrap().into_ssl().unwrap();
        let tcp = tokio::net::TcpStream::connect(addr).await.unwrap();
        let tls = ServiceInput::new(SslStreamBuilder::new(ssl, tcp).connect().await.unwrap());
        tls.extensions
            .insert(TargetHttpVersion(rama::http::Version::HTTP_2));
        let input = ConnectRequest::new(HostWithPort::new(
            Host::from_static("localhost"),
            addr.port(),
        ));
        let conn = http_connect(tls, input, Executor::new()).await.unwrap().conn;

        for unknown_uri in [
            "https://localhost/fluxdo-probe/unknown",
            "https://localhost/fluxdo-probe/extra/path",
            "https://localhost/other",
        ] {
            let req = Request::builder()
                .version(rama::http::Version::HTTP_2)
                .uri(unknown_uri)
                .header("user-agent", "Unknown-Subpath-UA/1")
                .header("sec-fetch-mode", "cors")
                .body(Body::empty())
                .unwrap();
            let resp = conn.serve(req).await.unwrap();
            assert_eq!(
                resp.status(),
                StatusCode::NOT_FOUND,
                "未知路径 {unknown_uri} 必须返回 404"
            );
        }

        let status: serde_json::Value =
            serde_json::from_str(&templates.status_json()).unwrap();
        assert_eq!(
            status["tls_observations"], 0,
            "未知子路径绝不可触发 record_hello()"
        );
        assert!(
            templates.captured_snapshot().is_none(),
            "未知子路径绝不可写入模板采样状态"
        );

        drop(conn);
        let _ = tokio::time::timeout(Duration::from_secs(2), server).await;
    }
}
