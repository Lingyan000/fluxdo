use super::*;
use crate::BoxStream;
use rama::tls::boring::core::{
    pkey::PKey,
    ssl::{SslAcceptor, SslConnector, SslMethod, SslVerifyMode},
    tokio::{SslStreamBuilder, accept},
    x509::X509,
};
use tokio::{io::AsyncReadExt, time::timeout};

const LIMIT: Duration = Duration::from_secs(5);
const UPGRADE: &str = "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\n\
    Upgrade: websocket\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n";

fn request(path: &str, host: &str) -> String {
    format!(
        "GET {path} HTTP/1.1\r\nHost: {host}\r\nConnection: keep-alive, Upgrade\r\n\
         Upgrade: WebSocket\r\nSec-WebSocket-Version: 13\r\n\
         Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nOrigin: https://page.test\r\n\r\n"
    )
}

async fn read_head(socket: &mut (impl AsyncRead + Unpin)) -> String {
    let mut head = vec![];
    while !head.ends_with(b"\r\n\r\n") {
        head.push(socket.read_u8().await.unwrap());
        assert!(head.len() <= MAX_HEADERS_TOTAL_BYTES);
    }
    String::from_utf8(head).unwrap().to_ascii_lowercase()
}

async fn proxy() -> (Arc<Listener>, tokio::task::JoinHandle<()>) {
    let templates = Arc::new(FingerprintTemplates::default());
    let (cert, key) = crate::cert::generate_ca_pem().unwrap();
    let relay = MirrorRelay::new(&cert, &key, templates.clone())
        .unwrap()
        .with_test_insecure_egress();
    let connector = EgressConnector::new(None, None, None, None, LIMIT)
        .with_pins(vec!["127.0.0.1".parse().unwrap()]);
    let listener =
        Arc::new(Listener::new(Arc::new(connector), Some(Arc::new(relay)), templates).unwrap());
    let tcp = listener.bind("127.0.0.1", 0).await.unwrap();
    let task = tokio::spawn(listener.clone().serve(tcp));
    (listener, task)
}

async fn tls_pair(client: TcpStream, origin: &TcpListener, h2: bool) -> (BoxStream, BoxStream) {
    let (chain, key) = rama_crypto::cert::generate_server_auth(
        rama_crypto::cert::GeneratedServerAuthConfig::generated_ca_for(
            rama::net::address::Domain::from_static("echo.test"),
        ),
    )
    .unwrap();
    let mut server = SslAcceptor::mozilla_intermediate_v5(SslMethod::tls()).unwrap();
    server
        .set_certificate(&X509::from_der(chain[0].as_ref()).unwrap())
        .unwrap();
    server
        .set_private_key(&PKey::private_key_from_der(key.secret_der()).unwrap())
        .unwrap();
    let mut builder = SslConnector::builder(SslMethod::tls_client()).unwrap();
    builder.set_verify(SslVerifyMode::NONE);
    builder.set_grease_enabled(true);
    if h2 {
        builder.set_alpn_protos(b"\x02h2").unwrap();
        server.set_alpn_select_callback(|_, _| Ok(b"h2"));
    }
    let server = server.build();
    let ssl = builder
        .build()
        .configure()
        .unwrap()
        .into_ssl(Some("echo.test"))
        .unwrap();
    let (client, server) = tokio::join!(SslStreamBuilder::new(ssl, client).connect(), async {
        accept(&server, origin.accept().await.unwrap().0).await
    },);
    (Box::new(client.unwrap()), Box::new(server.unwrap()))
}

#[derive(Clone, Copy)]
enum Route {
    Wss,
    WsConnect,
    WsAbsolute,
}

async fn open(listener: &Listener, route: Route) -> (BoxStream, BoxStream) {
    let origin = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let host = format!("echo.test:{}", origin.local_addr().unwrap().port());
    let mut client = TcpStream::connect(listener.local_addr().unwrap())
        .await
        .unwrap();
    let path = "/socket?a=1%2F2";
    let (client, mut server): (BoxStream, BoxStream) = match route {
        Route::WsAbsolute => {
            let get = request(&format!("http://{host}{path}"), &host)
                .replace("Host:", "Proxy-Authorization: Basic Zm9vOmJhcg==\r\nHost:");
            client.write_all(get.as_bytes()).await.unwrap();
            (Box::new(client), Box::new(origin.accept().await.unwrap().0))
        }
        Route::WsConnect | Route::Wss => {
            let mut connect = format!("CONNECT {host} HTTP/1.1\r\nHost: {host}\r\n\r\n");
            let get = request(path, &host);
            // CONNECT 与内层 GET 同包，不能丢掉 BufReader 的预读内容。
            if matches!(route, Route::WsConnect) {
                connect.push_str(&get);
            }
            client.write_all(connect.as_bytes()).await.unwrap();
            assert!(read_head(&mut client).await.starts_with("http/1.1 200"));
            if matches!(route, Route::Wss) {
                let (mut client, server) = tls_pair(client, &origin, false).await;
                client.write_all(get.as_bytes()).await.unwrap();
                (client, server)
            } else {
                (Box::new(client), Box::new(origin.accept().await.unwrap().0))
            }
        }
    };
    let head = read_head(&mut server).await;
    assert!(
        head.starts_with("get /socket?a=1%2f2 http/1.1\r\n"),
        "{head}"
    );
    assert!(
        head.contains("upgrade: websocket") && head.contains("origin: https://page.test"),
        "{head}"
    );
    assert!(!head.contains("proxy-authorization"));
    (client, server)
}

#[tokio::test]
async fn websocket_first_frame_echo_and_reset() {
    timeout(LIMIT, async {
        let (listener, task) = proxy().await;
        for route in [Route::Wss, Route::WsConnect, Route::WsAbsolute] {
            let (mut client, mut server) = open(&listener, route).await;
            // 升级响应与首帧同包，随后再从客户端发送带掩码帧。
            server
                .write_all(&[UPGRADE.as_bytes(), b"\x81\x02hi"].concat())
                .await
                .unwrap();
            assert!(read_head(&mut client).await.starts_with("http/1.1 101"));
            let mut greeting = [0; 4];
            client.read_exact(&mut greeting).await.unwrap();
            assert_eq!(&greeting, b"\x81\x02hi");
            let frame = b"\x81\x82\x01\x02\x03\x04ik";
            client.write_all(frame).await.unwrap();
            let mut received = [0; 8];
            server.read_exact(&mut received).await.unwrap();
            assert_eq!(&received, frame);
            assert_eq!(listener.active_tunnel_count(), 1);
            assert_eq!(listener.close_connections_for_host("Echo.Test."), 1);
            assert!(matches!(client.read(&mut greeting).await, Ok(0) | Err(_)));
            assert!(matches!(server.read(&mut greeting).await, Ok(0) | Err(_)));
        }
        listener.stop();
        task.await.unwrap();
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn invalid_plain_handshakes_never_dial() {
    timeout(LIMIT, async {
        let (listener, task) = proxy().await;
        let origin = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let host = format!("echo.test:{}", origin.local_addr().unwrap().port());
        let get = request(&format!("ws://{host}/socket"), &host);
        for bad in [
            format!("GET http://{host}/ HTTP/1.1\r\nHost: {host}\r\n\r\n"),
            get.replace("keep-alive, Upgrade", "keep-alive"),
            get.replace("Upgrade: WebSocket", "Upgrade: h2c, WebSocket"),
            get.replace("Host: echo.test", "Host: other.test"),
            get.replace("dGhlIHNhbXBsZSBub25jZQ==", "bad"),
            get.replace("Origin:", "Content-Length: 5\r\nOrigin:"),
            get.replace("Origin:", "Transfer-Encoding: chunked\r\nOrigin:"),
            format!(
                "CONNECT {host} HTTP/1.1\r\n\r\n{}",
                get.replace("ws://", "https://")
            ),
        ] {
            let mut client = TcpStream::connect(listener.local_addr().unwrap())
                .await
                .unwrap();
            client.write_all(bad.as_bytes()).await.unwrap();
            if bad.starts_with("CONNECT") {
                assert!(read_head(&mut client).await.starts_with("http/1.1 200"));
            }
            assert!(
                read_head(&mut client).await.starts_with("http/1.1 400"),
                "{bad}"
            );
        }
        assert!(
            timeout(Duration::from_millis(50), origin.accept())
                .await
                .is_err()
        );
        listener.stop();
        task.await.unwrap();
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn refused_plain_upgrade_preserves_body_and_closes_connection() {
    timeout(LIMIT, async {
        let (listener, task) = proxy().await;
        let (mut client, mut server) = open(&listener, Route::WsAbsolute).await;
        client
            .write_all(b"GET /second HTTP/1.1\r\nHost: echo.test\r\n\r\n")
            .await
            .unwrap();
        server
            .write_all(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 3\r\n\r\nbad")
            .await
            .unwrap();
        let head = read_head(&mut client).await;
        assert!(
            head.starts_with("http/1.1 403") && head.contains("connection: close"),
            "{head}"
        );
        let mut body = [0; 3];
        client.read_exact(&mut body).await.unwrap();
        assert_eq!(&body, b"bad");
        // 上游只能看到握手。客户端多写的请求未被消费，内核关连接时也可能回 RST。
        assert_eq!(server.read(&mut body).await.unwrap(), 0);
        match client.read(&mut body).await {
            Ok(0) => {}
            Err(e) if e.kind() == std::io::ErrorKind::ConnectionReset => {}
            other => panic!("拒绝升级后连接应关闭，实得 {other:?}"),
        }
        listener.stop();
        task.await.unwrap();
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn upgraded_connections_follow_client_and_listener_lifetime() {
    timeout(LIMIT, async {
        let (listener, task) = proxy().await;
        let (mut client, mut server) = open(&listener, Route::Wss).await;
        server.write_all(UPGRADE.as_bytes()).await.unwrap();
        assert!(read_head(&mut client).await.starts_with("http/1.1 101"));
        drop(client);
        let mut buf = [0; 1];
        assert!(matches!(server.read(&mut buf).await, Ok(0) | Err(_)));
        while listener.active_tunnel_count() != 0 {
            tokio::task::yield_now().await;
        }

        let (mut client, mut server) = open(&listener, Route::WsConnect).await;
        server.write_all(UPGRADE.as_bytes()).await.unwrap();
        assert!(read_head(&mut client).await.starts_with("http/1.1 101"));
        listener.stop();
        task.await.unwrap();
        assert_eq!(listener.active_tunnel_count(), 0);
        assert_eq!(client.read(&mut buf).await.unwrap(), 0);
        assert_eq!(server.read(&mut buf).await.unwrap(), 0);
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn wss_over_http2_extended_connect() {
    use bytes::Bytes;
    use rama::{
        ServiceInput,
        http::{Request, Response, proto::ext::Protocol},
    };
    use rama_http_core::h2;

    timeout(LIMIT, async {
        let (listener, task) = proxy().await;
        let origin = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let host = format!("echo.test:{}", origin.local_addr().unwrap().port());
        let mut client = TcpStream::connect(listener.local_addr().unwrap())
            .await
            .unwrap();
        let connect = format!("CONNECT {host} HTTP/1.1\r\nHost: {host}\r\n\r\n");
        client.write_all(connect.as_bytes()).await.unwrap();
        assert!(read_head(&mut client).await.starts_with("http/1.1 200"));
        let (client, server) = tls_pair(client, &origin, true).await;
        let mut jobs = JoinSet::new();
        jobs.spawn(async move {
            let mut conn = h2::server::Builder::new()
                .with_enable_connect_protocol()
                .handshake::<_, Bytes>(ServiceInput::new(server))
                .await
                .unwrap();
            let (req, mut respond) = conn.accept().await.unwrap().unwrap();
            assert_eq!(req.method(), "CONNECT");
            assert!(
                req.extensions()
                    .get_ref::<Protocol>()
                    .unwrap()
                    .is_websocket()
            );
            let mut send = respond.send_response(Response::new(()), false).unwrap();
            send.send_data(Bytes::from_static(b"\x81\x02hi"), false)
                .unwrap();
            while conn.accept().await.is_some() {}
        });
        let (mut sender, conn) = h2::client::handshake(ServiceInput::new(client))
            .await
            .unwrap();
        jobs.spawn(async move {
            let _ = conn.await;
        });
        while !sender.is_extended_connect_protocol_enabled() {
            tokio::task::yield_now().await;
        }
        let req = Request::builder()
            .method("CONNECT")
            .version(Version::HTTP_2)
            .uri(format!("https://{host}/socket"))
            .header(header::SEC_WEBSOCKET_VERSION, "13")
            .body(())
            .unwrap();
        req.extensions().insert(Protocol::WEBSOCKET);
        let (response, _upload) = sender.send_request(req, false).unwrap();
        let mut response = response.await.unwrap();
        assert_eq!(response.status(), 200);
        assert_eq!(
            response.body_mut().data().await.unwrap().unwrap().as_ref(),
            b"\x81\x02hi"
        );
        listener.stop();
        task.await.unwrap();
        jobs.shutdown().await;
    })
    .await
    .unwrap();
}
