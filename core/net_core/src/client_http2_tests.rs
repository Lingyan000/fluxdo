//! 本地真实 TLS + HTTP/2 故障注入，覆盖流隔离、连接退役与重试边界。
use super::*;
use bytes::Bytes;
use rama::futures::StreamExt;
use rama::tls::boring::core::{
    pkey::PKey,
    ssl::{SslAcceptor, SslMethod},
    tokio::accept,
    x509::X509,
};
use rama_http_core::h2::{self, Reason};
use tokio::{sync::mpsc, task::JoinHandle};

const LIMIT: Duration = Duration::from_secs(5);

enum Command {
    Goaway(Reason),
    Graceful,
    Disconnect,
    Blackhole,
}

struct Incoming {
    request: Request<h2::RecvStream>,
    respond: h2::server::SendResponse<Bytes>,
    command: mpsc::UnboundedSender<Command>,
}

struct Server {
    client: Arc<HttpEgressClient>,
    port: u16,
    incoming: mpsc::UnboundedReceiver<Incoming>,
    task: JoinHandle<()>,
    _shutdown: tokio::sync::watch::Sender<()>,
}

impl Drop for Server {
    fn drop(&mut self) {
        self.task.abort();
    }
}

impl Server {
    async fn new() -> Self {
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
        let mut acceptor = SslAcceptor::mozilla_intermediate_v5(SslMethod::tls()).unwrap();
        acceptor
            .set_certificate(&X509::from_der(chain[0].as_ref()).unwrap())
            .unwrap();
        acceptor
            .set_private_key(&PKey::private_key_from_der(key.secret_der()).unwrap())
            .unwrap();
        acceptor.set_alpn_select_callback(|_, _| Ok(b"h2"));
        let acceptor = Arc::new(acceptor.build());
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let (tx, incoming) = mpsc::unbounded_channel();
        let (shutdown_tx, shutdown_rx) = tokio::sync::watch::channel(());
        let task = tokio::spawn(async move {
            while let Ok((socket, _)) = listener.accept().await {
                let acceptor = acceptor.clone();
                let tx = tx.clone();
                let mut shutdown = shutdown_rx.clone();
                tokio::spawn(async move {
                    let io = accept(&acceptor, socket).await?;
                    let mut conn = h2::server::handshake(ServiceInput::new(io)).await?;
                    let (command, mut commands) = mpsc::unbounded_channel();
                    loop {
                        tokio::select! {
                            request = conn.accept() => match request {
                                Some(Ok((request, respond))) => {
                                    if tx.send(Incoming { request, respond, command: command.clone() }).is_err() { break; }
                                }
                                _ => break,
                            },
                            next = commands.recv() => match next {
                                Some(Command::Goaway(reason)) => conn.abrupt_shutdown(reason),
                                Some(Command::Graceful) => conn.graceful_shutdown(),
                                Some(Command::Blackhole) => {
                                    let _held = conn;
                                    let _ = shutdown.changed().await;
                                    break;
                                }
                                Some(Command::Disconnect) | None => break,
                            }
                        }
                    }
                    Ok::<_, BoxError>(())
                });
            }
        });
        let client = Arc::new(HttpEgressClient::new(
            Arc::new(EgressConnector::new(None, None, None, None, LIMIT)),
            None,
        ));
        *client.test_tls.lock() = Some(trust);
        Self {
            client,
            port,
            incoming,
            task,
            _shutdown: shutdown_tx,
        }
    }

    fn key(&self) -> String {
        format!("https://localhost:{}#0", self.port)
    }

    fn send(&self, method: &str, body: Body) -> JoinHandle<Result<Response, BoxError>> {
        let request = Request::builder()
            .method(method)
            .uri(format!("https://localhost:{}/", self.port))
            .body(body)
            .unwrap();
        let client = self.client.clone();
        tokio::spawn(async move { client.send(request, Some(LIMIT), Some(LIMIT)).await })
    }

    async fn next(&mut self) -> Incoming {
        tokio::time::timeout(LIMIT, self.incoming.recv())
            .await
            .unwrap()
            .unwrap()
    }

    async fn ok(&mut self) -> ExchangeInfo {
        let request = self.send("GET", Body::empty());
        let mut incoming = self.next().await;
        reply_ok(&mut incoming.respond);
        let response = request.await.unwrap().unwrap();
        let info = response
            .extensions()
            .get_ref::<ExchangeInfo>()
            .unwrap()
            .clone();
        assert_eq!(read_body(response).await.unwrap(), b"ok");
        info
    }
}

fn reply_ok(respond: &mut h2::server::SendResponse<Bytes>) {
    respond
        .send_response(Response::new(()), false)
        .unwrap()
        .send_data(Bytes::from_static(b"ok"), true)
        .unwrap();
}

async fn read_body(response: Response) -> Result<Vec<u8>, BoxError> {
    let mut stream = response.into_body().into_data_stream();
    let mut bytes = Vec::new();
    while let Some(chunk) = tokio::time::timeout(LIMIT, stream.next()).await.unwrap() {
        bytes.extend_from_slice(&chunk?);
    }
    Ok(bytes)
}

fn details(error: &BoxError) -> &TransportFailure {
    error
        .downcast_ref::<NetError>()
        .unwrap()
        .transport()
        .unwrap()
}

#[tokio::test]
async fn rst_stream_preserves_shared_connection_and_unrelated_stream() {
    let mut server = Server::new().await;
    let first = server.ok().await;
    let healthy = server.send("GET", Body::empty());
    let mut healthy_request = server.next().await;
    let mut healthy_body = healthy_request
        .respond
        .send_response(Response::new(()), false)
        .unwrap();
    let healthy_response = healthy.await.unwrap().unwrap();

    for reason in [
        Reason::CANCEL,
        Reason::REFUSED_STREAM,
        Reason::INTERNAL_ERROR,
        Reason::ENHANCE_YOUR_CALM,
    ] {
        let request = server.send("GET", Body::empty());
        let mut incoming = server.next().await;
        let mut body = incoming
            .respond
            .send_response(Response::new(()), false)
            .unwrap();
        body.send_data(Bytes::from_static(b"message\r\n|\r\n"), false)
            .unwrap();
        let response = request.await.unwrap().unwrap();
        let mut stream = response.into_body().into_data_stream();
        assert_eq!(stream.next().await.unwrap().unwrap(), "message\r\n|\r\n");
        body.send_reset(reason);
        let error = tokio::time::timeout(LIMIT, stream.next())
            .await
            .unwrap()
            .unwrap()
            .unwrap_err();
        let error = NetError::response_body(error);
        assert_eq!(error.kind(), "h2_reset");
        let details = error.transport().unwrap();
        let h2 = details.http2.as_ref().unwrap();
        assert_eq!(h2.kind, Http2FailureKind::RstStream);
        assert_eq!(h2.reason_code, Some(reason.into()));
        assert_eq!(h2.initiator, Some("remote"));
        assert!(h2.stream_id.is_some());
        assert_eq!(details.connection_id, first.connection_id);
        assert!(!details.connection_evicted);
        assert!(server.incoming.try_recv().is_err(), "正文出错不得自动重放");
        assert_eq!(server.ok().await.connection_id, first.connection_id);
    }
    healthy_body
        .send_data(Bytes::from_static(b"ok"), true)
        .unwrap();
    assert_eq!(read_body(healthy_response).await.unwrap(), b"ok");
    assert_eq!(server.client.established_connections(), 1);
}

#[tokio::test]
async fn refused_head_retries_only_once_for_bodyless_idempotent_requests() {
    let mut server = Server::new().await;
    let request = server.send("GET", Body::empty());
    let mut first = server.next().await;
    first.respond.send_reset(Reason::REFUSED_STREAM);
    let mut second = server.next().await;
    reply_ok(&mut second.respond);
    assert_eq!(
        read_body(request.await.unwrap().unwrap()).await.unwrap(),
        b"ok"
    );
    assert_eq!(server.client.established_connections(), 1);

    let request = server.send("GET", Body::empty());
    server
        .next()
        .await
        .respond
        .send_reset(Reason::REFUSED_STREAM);
    server
        .next()
        .await
        .respond
        .send_reset(Reason::REFUSED_STREAM);
    let error = request.await.unwrap().unwrap_err();
    assert_eq!(details(&error).http2.as_ref().unwrap().reason_code, Some(7));
    assert!(server.incoming.try_recv().is_err());

    for (method, body, reason) in [
        ("POST", Body::empty(), Reason::REFUSED_STREAM),
        ("PUT", Body::from("write"), Reason::REFUSED_STREAM),
        ("GET", Body::empty(), Reason::CANCEL),
        ("GET", Body::empty(), Reason::ENHANCE_YOUR_CALM),
    ] {
        let request = server.send(method, body);
        let mut incoming = server.next().await;
        assert_eq!(incoming.request.method().as_str(), method);
        incoming.respond.send_reset(reason);
        let error = request.await.unwrap().unwrap_err();
        assert_eq!(
            details(&error).http2.as_ref().unwrap().reason_code,
            Some(reason.into())
        );
        assert!(server.incoming.try_recv().is_err());
    }
}

#[tokio::test]
async fn body_disconnect_retires_only_failed_connection_and_preserves_replacement() {
    let mut server = Server::new().await;
    let old = server.ok().await;
    let old_conn = server.client.pool.shared(&server.key()).unwrap();
    let request = server.send("GET", Body::empty());
    let mut incoming = server.next().await;
    let _body = incoming
        .respond
        .send_response(Response::new(()), false)
        .unwrap();
    let response = request.await.unwrap().unwrap();
    // 同站点已经换代，迟到的旧响应错误不能淘汰它。
    server.client.pool.discard(&server.key(), &old_conn);
    let replacement = server.ok().await;
    assert_ne!(old.connection_id, replacement.connection_id);
    // 另一个池键也保留健康连接，验证退役不是全局清池。
    let other = server.client.pool.shared(&server.key()).unwrap();
    server
        .client
        .pool
        .admit("https://other.test:443#0", &other, None);
    incoming.command.send(Command::Disconnect).unwrap();
    let error = read_body(response).await.unwrap_err();
    let error = NetError::response_body(error);
    assert_eq!(error.kind(), "h2_io");
    assert!(error.transport().unwrap().connection_evicted);
    assert_eq!(error.transport().unwrap().connection_id, old.connection_id);
    assert!(old_conn.retired.load(Ordering::Acquire));
    assert_eq!(
        server.client.pool.shared(&server.key()).unwrap().id,
        replacement.connection_id
    );
    assert_eq!(
        server
            .client
            .pool
            .shared("https://other.test:443#0")
            .unwrap()
            .id,
        replacement.connection_id
    );
    assert_eq!(server.ok().await.connection_id, replacement.connection_id);
}

#[tokio::test]
async fn goaway_failure_is_structured_and_does_not_retry_overload() {
    let mut server = Server::new().await;
    for reason in [Reason::ENHANCE_YOUR_CALM, Reason::PROTOCOL_ERROR] {
        let request = server.send("GET", Body::empty());
        let incoming = server.next().await;
        incoming.command.send(Command::Goaway(reason)).unwrap();
        let error = request.await.unwrap().unwrap_err();
        let failure = details(&error);
        assert_eq!(
            failure.http2.as_ref().unwrap().kind,
            Http2FailureKind::Goaway
        );
        assert_eq!(
            failure.http2.as_ref().unwrap().reason_code,
            Some(reason.into())
        );
        assert!(failure.connection_evicted);
        assert!(failure.http2.as_ref().unwrap().last_stream_id.is_some());
        assert!(server.client.pool.shared(&server.key()).is_none());
        assert!(server.incoming.try_recv().is_err());
    }
    server.ok().await;
}

#[tokio::test]
async fn normal_goaway_retries_get_once_and_never_replays_post() {
    let mut server = Server::new().await;
    let request = server.send("GET", Body::empty());
    let first = server.next().await;
    first
        .command
        .send(Command::Goaway(Reason::NO_ERROR))
        .unwrap();
    let mut retry = server.next().await;
    reply_ok(&mut retry.respond);
    assert_eq!(
        read_body(request.await.unwrap().unwrap()).await.unwrap(),
        b"ok"
    );
    assert_eq!(server.client.established_connections(), 2);

    let request = server.send("GET", Body::empty());
    let mut pending = Vec::new();
    for _ in 0..2 {
        let incoming = server.next().await;
        incoming
            .command
            .send(Command::Goaway(Reason::NO_ERROR))
            .unwrap();
        // 保持响应句柄存活，避免先触发 Drop 的 RST_STREAM CANCEL。
        pending.push(incoming);
    }
    let error = request.await.unwrap().unwrap_err();
    assert_eq!(
        details(&error).http2.as_ref().unwrap().kind,
        Http2FailureKind::Goaway
    );
    assert!(server.incoming.try_recv().is_err());

    let request = server.send("POST", Body::empty());
    let incoming = server.next().await;
    incoming
        .command
        .send(Command::Goaway(Reason::NO_ERROR))
        .unwrap();
    let error = request.await.unwrap().unwrap_err();
    assert_eq!(details(&error).http2.as_ref().unwrap().reason_code, Some(0));
    assert!(server.incoming.try_recv().is_err());
}

#[tokio::test]
async fn goaway_mid_body_retires_connection_without_replaying_partial_response() {
    let mut server = Server::new().await;
    let request = server.send("GET", Body::empty());
    let mut incoming = server.next().await;
    let mut body = incoming
        .respond
        .send_response(Response::new(()), false)
        .unwrap();
    body.send_data(Bytes::from_static(b"partial"), false)
        .unwrap();
    let response = request.await.unwrap().unwrap();
    let id = response
        .extensions()
        .get_ref::<ExchangeInfo>()
        .unwrap()
        .connection_id;
    let mut stream = response.into_body().into_data_stream();
    assert_eq!(stream.next().await.unwrap().unwrap(), "partial");
    incoming
        .command
        .send(Command::Goaway(Reason::INTERNAL_ERROR))
        .unwrap();
    let error = tokio::time::timeout(LIMIT, stream.next())
        .await
        .unwrap()
        .unwrap()
        .unwrap_err();
    let error = NetError::response_body(error);
    assert_eq!(error.kind(), "h2_goaway");
    assert!(error.transport().unwrap().connection_evicted);
    assert_eq!(
        error
            .transport()
            .unwrap()
            .http2
            .as_ref()
            .unwrap()
            .reason_code,
        Some(2)
    );
    assert!(server.incoming.try_recv().is_err());
    assert!(server.client.pool.shared(&server.key()).is_none());
    assert_ne!(server.ok().await.connection_id, id);
}

#[tokio::test]
async fn graceful_goaway_keeps_active_body_and_next_request_uses_new_connection() {
    let mut server = Server::new().await;
    let request = server.send("GET", Body::empty());
    let mut incoming = server.next().await;
    let mut body = incoming
        .respond
        .send_response(Response::new(()), false)
        .unwrap();
    let response = request.await.unwrap().unwrap();
    let old_id = response
        .extensions()
        .get_ref::<ExchangeInfo>()
        .unwrap()
        .connection_id;
    let old_conn = server.client.pool.shared(&server.key()).unwrap();
    incoming.command.send(Command::Graceful).unwrap();
    tokio::time::timeout(LIMIT, async {
        while is_alive(&old_conn) {
            tokio::task::yield_now().await;
        }
    })
    .await
    .unwrap();
    let next = server.ok().await;
    assert_ne!(old_id, next.connection_id);
    body.send_data(Bytes::from_static(b"ok"), true).unwrap();
    assert_eq!(read_body(response).await.unwrap(), b"ok");
}

#[tokio::test]
async fn gzip_wrapped_reset_keeps_protocol_details_and_healthy_connection() {
    let mut server = Server::new().await;
    let initial = server.ok().await;
    let request = server.send("GET", Body::empty());
    let mut incoming = server.next().await;
    let mut body = incoming
        .respond
        .send_response(
            Response::builder()
                .header("content-encoding", "gzip")
                .body(())
                .unwrap(),
            false,
        )
        .unwrap();
    // 解压器已经开始读取合法 gzip 头，后续传输错误仍须保留协议原因。
    body.send_data(
        Bytes::from_static(b"\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\x03"),
        false,
    )
    .unwrap();
    let response = request.await.unwrap().unwrap();
    let read = tokio::spawn(read_body(response));
    body.send_reset(Reason::CANCEL);
    let error = NetError::response_body(read.await.unwrap().unwrap_err());
    assert_eq!(error.kind(), "h2_reset");
    assert_eq!(
        error
            .transport()
            .unwrap()
            .http2
            .as_ref()
            .unwrap()
            .reason_code,
        Some(8)
    );
    assert!(!error.transport().unwrap().connection_evicted);
    assert_eq!(server.ok().await.connection_id, initial.connection_id);
}

#[tokio::test]
async fn upload_source_failure_does_not_retire_healthy_connection() {
    let mut server = Server::new().await;
    let initial = server.ok().await;
    let (tx, rx) = mpsc::channel::<Result<Bytes, std::io::Error>>(1);
    let request = server.send(
        "POST",
        Body::from_stream(tokio_stream::wrappers::ReceiverStream::new(rx)),
    );
    let _incoming = server.next().await;
    tx.send(Err(std::io::Error::new(
        std::io::ErrorKind::ConnectionReset,
        "本地上传源失败",
    )))
    .await
    .unwrap();
    let error = request.await.unwrap().unwrap_err();
    assert!(!details(&error).connection_evicted);
    assert!(server.incoming.try_recv().is_err());
    assert_eq!(server.ok().await.connection_id, initial.connection_id);
}

#[tokio::test]
async fn body_drop_cancellation_timeout_and_invalid_gzip_do_not_poison_http2_connection() {
    let mut server = Server::new().await;
    let initial = server.ok().await;
    let request = server.send("GET", Body::empty());
    let mut incoming = server.next().await;
    let _body = incoming
        .respond
        .send_response(Response::new(()), false)
        .unwrap();
    drop(request.await.unwrap().unwrap());
    assert_eq!(server.ok().await.connection_id, initial.connection_id);

    let client = server.client.clone();
    let port = server.port;
    let request = tokio::spawn(async move {
        client
            .send(
                Request::builder()
                    .uri(format!("https://localhost:{port}/"))
                    .body(Body::empty())
                    .unwrap(),
                Some(LIMIT),
                Some(Duration::from_millis(100)),
            )
            .await
    });
    let _pending = server.next().await;
    let error = request.await.unwrap().unwrap_err();
    assert!(matches!(
        error.downcast_ref::<NetError>(),
        Some(NetError::ReceiveTimeout)
    ));
    assert_eq!(server.ok().await.connection_id, initial.connection_id);

    let request = server.send("GET", Body::empty());
    let incoming = server.next().await;
    request.abort();
    let _ = request.await;
    drop(incoming);
    assert_eq!(server.ok().await.connection_id, initial.connection_id);

    let request = server.send("GET", Body::empty());
    let mut incoming = server.next().await;
    incoming
        .respond
        .send_response(
            Response::builder()
                .header("content-encoding", "gzip")
                .body(())
                .unwrap(),
            false,
        )
        .unwrap()
        .send_data(Bytes::from_static(b"invalid gzip"), true)
        .unwrap();
    let error = read_body(request.await.unwrap().unwrap())
        .await
        .unwrap_err();
    assert!(NetError::response_body(error).transport().is_none());
    assert_eq!(server.ok().await.connection_id, initial.connection_id);
}

#[tokio::test]
async fn blackholed_reused_http2_connection_recovers_get_via_keepalive_ping() {
    let mut server = Server::new().await;
    *server.client.test_h2_keep_alive.lock() =
        Some((Duration::from_millis(80), Duration::from_millis(120)));

    let first_req = server.send("GET", Body::empty());
    let mut first_incoming = server.next().await;
    reply_ok(&mut first_incoming.respond);
    let first_resp = first_req.await.unwrap().unwrap();
    let first_id = first_resp
        .extensions()
        .get_ref::<ExchangeInfo>()
        .unwrap()
        .connection_id;
    assert_eq!(read_body(first_resp).await.unwrap(), b"ok");
    let old_conn = server.client.pool.shared(&server.key()).unwrap();

    // 静默黑洞该复用连接（保持 TCP 打开，不回任何帧含 PING ACK）。
    first_incoming.command.send(Command::Blackhole).unwrap();
    tokio::time::sleep(Duration::from_millis(100)).await;

    let started = Instant::now();
    let recovered = server.send("GET", Body::empty());
    let mut retry_incoming = server.next().await;
    reply_ok(&mut retry_incoming.respond);
    let resp = recovered.await.unwrap().unwrap();
    let info = resp.extensions().get_ref::<ExchangeInfo>().unwrap().clone();
    assert_eq!(read_body(resp).await.unwrap(), b"ok");
    assert_ne!(info.connection_id, first_id);
    assert!(started.elapsed() < Duration::from_secs(2));
    assert!(old_conn.retired.load(Ordering::Acquire));
    assert_eq!(server.client.established_connections(), 2);
}

#[tokio::test]
async fn blackholed_http2_post_evicts_connection_without_replaying() {
    let mut server = Server::new().await;
    *server.client.test_h2_keep_alive.lock() =
        Some((Duration::from_millis(80), Duration::from_millis(120)));

    let first_req = server.send("GET", Body::empty());
    let mut first_incoming = server.next().await;
    reply_ok(&mut first_incoming.respond);
    let first_resp = first_req.await.unwrap().unwrap();
    let first_id = first_resp
        .extensions()
        .get_ref::<ExchangeInfo>()
        .unwrap()
        .connection_id;
    assert_eq!(read_body(first_resp).await.unwrap(), b"ok");

    first_incoming.command.send(Command::Blackhole).unwrap();
    tokio::time::sleep(Duration::from_millis(100)).await;

    let started = Instant::now();
    let post = server.send("POST", Body::empty());
    let error = post.await.unwrap().unwrap_err();
    assert!(started.elapsed() < Duration::from_secs(2));
    let net_error = error.downcast_ref::<NetError>().unwrap();
    assert_eq!(net_error.kind(), "h2_io");
    let failure = net_error.transport().unwrap();
    assert!(failure.connection_evicted);
    assert_eq!(failure.connection_id, first_id);
    let h2 = failure.http2.as_ref().unwrap();
    assert_eq!(h2.kind, Http2FailureKind::Io);
    assert_eq!(h2.reason.as_deref(), Some("KEEP_ALIVE_TIMEOUT"));
    assert_eq!(h2.initiator, Some("local"));
    assert!(server.incoming.try_recv().is_err(), "POST 不得重放");
    assert!(server.client.pool.shared(&server.key()).is_none());

    let next = server.ok().await;
    assert_ne!(next.connection_id, first_id);
}

#[tokio::test]
async fn blackholed_http2_mid_body_evicts_without_replaying() {
    let mut server = Server::new().await;
    *server.client.test_h2_keep_alive.lock() =
        Some((Duration::from_millis(80), Duration::from_millis(120)));

    let req = server.send("GET", Body::empty());
    let mut incoming = server.next().await;
    let mut body = incoming
        .respond
        .send_response(Response::new(()), false)
        .unwrap();
    body.send_data(Bytes::from_static(b"partial"), false)
        .unwrap();
    let response = req.await.unwrap().unwrap();
    let old_id = response
        .extensions()
        .get_ref::<ExchangeInfo>()
        .unwrap()
        .connection_id;
    let mut stream = response.into_body().into_data_stream();
    assert_eq!(stream.next().await.unwrap().unwrap(), "partial");

    incoming.command.send(Command::Blackhole).unwrap();
    let started = Instant::now();
    let error = tokio::time::timeout(LIMIT, stream.next())
        .await
        .unwrap()
        .unwrap()
        .unwrap_err();
    assert!(started.elapsed() < Duration::from_secs(2));
    let net_error = NetError::response_body(error);
    assert_eq!(net_error.kind(), "h2_io");
    let failure = net_error.transport().unwrap();
    assert!(failure.connection_evicted);
    assert_eq!(failure.connection_id, old_id);
    assert_eq!(
        failure.http2.as_ref().unwrap().reason.as_deref(),
        Some("KEEP_ALIVE_TIMEOUT")
    );
    assert!(server.incoming.try_recv().is_err());
    assert!(server.client.pool.shared(&server.key()).is_none());
    assert_ne!(server.ok().await.connection_id, old_id);
}

#[tokio::test]
async fn slow_healthy_http2_server_survives_keepalive_ping_and_keeps_connection() {
    let mut server = Server::new().await;
    *server.client.test_h2_keep_alive.lock() =
        Some((Duration::from_millis(80), Duration::from_millis(120)));

    let first = server.ok().await;
    let request = server.send("GET", Body::empty());
    let mut incoming = server.next().await;
    // 服务端处理慢于 keep_alive_interval + keep_alive_timeout，但底层 H2 正常回 PING ACK。
    tokio::time::sleep(Duration::from_millis(350)).await;
    reply_ok(&mut incoming.respond);
    let response = request.await.unwrap().unwrap();
    let info = response
        .extensions()
        .get_ref::<ExchangeInfo>()
        .unwrap()
        .clone();
    assert_eq!(read_body(response).await.unwrap(), b"ok");
    assert_eq!(info.connection_id, first.connection_id);
    assert_eq!(server.client.established_connections(), 1);
}

#[tokio::test]
async fn asymmetric_uplink_delay_does_not_abort_active_http2_body_download() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    let mut server = Server::new().await;
    let keep_alive_interval = Duration::from_millis(200);
    let keep_alive_timeout = Duration::from_millis(100);
    let uplink_delay = Duration::from_millis(150);
    *server.client.test_h2_keep_alive.lock() = Some((keep_alive_interval, keep_alive_timeout));

    // 本地 TCP 中继：收到首块后仅延迟客户端→服务端上行帧（含 PING），下行数据照常转发。
    let delay_uplink = Arc::new(AtomicBool::new(false));
    let relay = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let relay_port = relay.local_addr().unwrap().port();
    let target_port = server.port;
    let relay_flag = delay_uplink.clone();
    let relay_task = tokio::spawn(async move {
        if let Ok((client_io, _)) = relay.accept().await
            && let Ok(server_io) = tokio::net::TcpStream::connect(("127.0.0.1", target_port)).await
        {
            let (mut cr, mut cw) = client_io.into_split();
            let (mut sr, mut sw) = server_io.into_split();
            let up = tokio::spawn(async move {
                let mut buf = [0u8; 4096];
                while let Ok(n) = cr.read(&mut buf).await {
                    if n == 0 {
                        break;
                    }
                    if relay_flag.load(Ordering::Acquire) {
                        tokio::time::sleep(uplink_delay).await;
                    }
                    if sw.write_all(&buf[..n]).await.is_err() {
                        break;
                    }
                }
            });
            let down = tokio::spawn(async move {
                let _ = tokio::io::copy(&mut sr, &mut cw).await;
            });
            let _ = tokio::join!(up, down);
        }
    });

    let client = server.client.clone();
    let request = tokio::spawn(async move {
        client
            .send(
                Request::builder()
                    .uri(format!("https://localhost:{relay_port}/"))
                    .body(Body::empty())
                    .unwrap(),
                Some(LIMIT),
                Some(LIMIT),
            )
            .await
    });
    let mut incoming = server.next().await;
    let mut body = incoming
        .respond
        .send_response(Response::new(()), false)
        .unwrap();
    body.send_data(Bytes::from_static(b"head"), false).unwrap();

    let response = request.await.unwrap().unwrap();
    let mut stream = response.into_body().into_data_stream();
    assert_eq!(stream.next().await.unwrap().unwrap(), "head");

    // 启用非对称上行延迟，并先静默超过 keep_alive_interval 触发客户端发出 PING，
    // 随后持续下发 12 块数据（跨过原 PING 发出后的 keep_alive_timeout）。
    delay_uplink.store(true, Ordering::Release);
    let sender = tokio::spawn(async move {
        tokio::time::sleep(Duration::from_millis(220)).await;
        for i in 0..12u8 {
            body.send_data(Bytes::from(vec![i]), i == 11).unwrap();
            if i < 11 {
                tokio::time::sleep(Duration::from_millis(12)).await;
            }
        }
    });

    let mut received = Vec::new();
    while let Some(chunk) = tokio::time::timeout(LIMIT, stream.next()).await.unwrap() {
        received.extend_from_slice(&chunk.unwrap());
    }
    sender.await.unwrap();
    assert_eq!(received, (0..12u8).collect::<Vec<_>>());
    relay_task.abort();
}

#[tokio::test]
async fn retired_reused_http2_connection_retries_get_on_head_timeout_only() {
    let mut server = Server::new().await;
    let first = server.ok().await;
    let old_conn = server.client.pool.shared(&server.key()).unwrap();

    // 复用旧连接发无体 GET；服务端暂缓回响应头，期间按主机退役旧连接。
    let client = server.client.clone();
    let port = server.port;
    let get_req = tokio::spawn(async move {
        client
            .send(
                Request::builder()
                    .method("GET")
                    .uri(format!("https://localhost:{port}/"))
                    .body(Body::empty())
                    .unwrap(),
                Some(LIMIT),
                Some(Duration::from_millis(120)),
            )
            .await
    });
    let _stalled = server.next().await;
    assert_eq!(server.client.reset_connections_for_host("localhost"), (1, 0));
    assert!(old_conn.retired.load(Ordering::Acquire));

    let mut retry_incoming = server.next().await;
    reply_ok(&mut retry_incoming.respond);
    let resp = get_req.await.unwrap().unwrap();
    let info = resp.extensions().get_ref::<ExchangeInfo>().unwrap().clone();
    assert_eq!(read_body(resp).await.unwrap(), b"ok");
    assert_ne!(info.connection_id, first.connection_id);
    assert_eq!(server.client.established_connections(), 2);

    // 非幂等 POST 即使复用连接已退役也不得重放。
    let post_conn = server.client.pool.shared(&server.key()).unwrap();
    let client = server.client.clone();
    let post_req = tokio::spawn(async move {
        client
            .send(
                Request::builder()
                    .method("POST")
                    .uri(format!("https://localhost:{port}/"))
                    .body(Body::empty())
                    .unwrap(),
                Some(LIMIT),
                Some(Duration::from_millis(120)),
            )
            .await
    });
    let _stalled_post = server.next().await;
    assert_eq!(server.client.reset_connections_for_host("localhost"), (1, 0));
    assert!(post_conn.retired.load(Ordering::Acquire));

    let error = post_req.await.unwrap().unwrap_err();
    assert!(matches!(
        error.downcast_ref::<NetError>(),
        Some(NetError::ReceiveTimeout)
    ));
    assert!(server.incoming.try_recv().is_err(), "POST 不得重放");
}
