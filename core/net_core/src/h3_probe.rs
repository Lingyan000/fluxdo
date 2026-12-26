//! 与 TCP 探针隔离的本机 H3 采样。两个独立 origin 校准，避免连接池复用冒充两次握手。
use crate::{h3_template::Sample, mirror::FingerprintTemplates, tasks::TaskGroup};
use rama::http::proto::h3::{Code, observation::H3RequestObservation};
use rama::{
    Layer, Service, ServiceInput,
    error::BoxError,
    extensions::ExtensionsRef,
    http::{Body, Request, Response, server::HttpServer},
    net::tls::ApplicationProtocol,
    quic::{
        Endpoint,
        tls::{BoringTlsProvider, QuicServerConfigProvider, TlsOptions},
    },
    rt::Executor,
    service::service_fn,
    tls::{
        boring::server::TlsAcceptorLayer,
        server::{GeneratedServerAuthConfig, ServerAuthData, TlsServerConfig},
    },
};
use rama_http_core::h3::{
    Error as H3Error,
    connection::Config,
    observation::{FirstRequestObservation, H3Observer},
    qpack::ErrorScope,
};
use std::{
    net::{Ipv4Addr, SocketAddr},
    sync::Arc,
    time::Duration,
};
use tokio::net::{TcpListener, UdpSocket};

const PAGE: &str = r#"<!doctype html><link rel="icon" href="data:,"><title>fluxdo-probe</title><script>
(async()=>{const query='?epoch=__EPOCH__';await new Promise(r=>setTimeout(r,400));try{for(let i=0;i<20;i++){try{let r=await fetch('/fluxdo-h3/fetch'+query);
const text=await r.text();if(text==='stale')break;
if(text==='h3-policy'){for(let j=0;j<2;j++)await (await fetch('/fluxdo-h3/reuse'+query)).text();break;}}
catch(e){}await new Promise(r=>setTimeout(r,250));}}
finally{document.title='fluxdo-probe-done';}})();</script>"#;

// 诊断宿主可以直接打开入口页。页面内的每次请求都必须携带原轮次，
// 否则切网后旧页面新建的 QUIC 连接也可能被计入新一轮校准。
fn matches_epoch<B>(request: &Request<B>, epoch: u64, page: bool) -> bool {
    match request.uri().query() {
        Some(query) => query.as_encoded_str() == format!("epoch={epoch}"),
        None => page,
    }
}

fn probe_body(page: bool, current: bool, epoch: u64) -> Body {
    match (page, current) {
        (true, true) => Body::from(PAGE.replace("__EPOCH__", &epoch.to_string())),
        (true, false) => Body::from("<!doctype html><title>fluxdo-probe-done</title>"),
        (false, true) => Body::from("tcp"),
        (false, false) => Body::from("stale"),
    }
}

pub async fn start(templates: Arc<FingerprintTemplates>, group: &TaskGroup) {
    let mut ports = Vec::new();
    for _ in 0..2 {
        match bind(templates.clone(), group).await {
            Ok(port) => ports.push(port),
            Err(error) => {
                tracing::warn!(%error,"H3 probe unavailable");
                templates.h3.failure(error);
                break;
            }
        }
    }
    templates.h3.ports(ports);
}

/// 仅调试宿主提供证书和受控地址；发布构建不暴露远程采样入口。
#[cfg(debug_assertions)]
pub async fn start_with_identity(
    templates: Arc<FingerprintTemplates>,
    group: &TaskGroup,
    address: std::net::Ipv4Addr,
    identity: ServerAuthData,
) -> Result<(), BoxError> {
    let mut ports = Vec::new();
    for _ in 0..2 {
        match bind_identity(templates.clone(), group, address, identity.clone()).await {
            Ok(port) => ports.push(port),
            Err(error) => {
                group.stop();
                group.wait("diagnostic H3").await;
                return Err(error);
            }
        }
    }
    templates.h3.ports(ports);
    Ok(())
}

async fn bind(templates: Arc<FingerprintTemplates>, group: &TaskGroup) -> Result<u16, BoxError> {
    let identity = ServerAuthData::new_generated(GeneratedServerAuthConfig::generated_ca_for(
        rama::net::address::Domain::from_static("localhost"),
    ))?;
    bind_identity(templates, group, std::net::Ipv4Addr::LOCALHOST, identity).await
}

const PROBE_BIND_ATTEMPTS: u32 = 8;

/// Windows 上两种协议连续分配的端口可能分别落在对方的排除区间。
/// 两种自动分配顺序都失败后，把动态私有端口区间分段，每段只尝试一个随机端口。
fn probe_tcp_port(attempt: u32) -> Result<Option<u16>, BoxError> {
    if !cfg!(windows) || attempt == 0 {
        return Ok(None); // 先让 UDP 分配端口
    }
    if attempt == 1 {
        return Ok(Some(0)); // 改由 TCP 分配端口
    }
    const DYNAMIC_START: u32 = 49_152;
    const COUNT: u32 = (u16::MAX as u32 + 1) - DYNAMIC_START;
    const PARTS: u32 = PROBE_BIND_ATTEMPTS - 2;
    let start = DYNAMIC_START + COUNT * (attempt - 2) / PARTS;
    let end = DYNAMIC_START + COUNT * (attempt - 1) / PARTS;
    let mut bytes = [0; 4];
    rama::tls::boring::core::rand::rand_bytes(&mut bytes)?;
    let offset = u32::from_ne_bytes(bytes) % (end - start);
    Ok(Some((start + offset) as u16))
}

// QUIC 端点和独立采集器的 UDP 转发套接字使用相同的端口配对策略。
trait ProbeUdp {
    fn bound_port(&self) -> std::io::Result<u16>;
    fn discard(self);
}

impl ProbeUdp for Endpoint {
    fn bound_port(&self) -> std::io::Result<u16> {
        Ok(self.local_addr()?.port())
    }

    fn discard(self) {
        self.close(0u32, b"TCP bind failed");
    }
}

impl ProbeUdp for UdpSocket {
    fn bound_port(&self) -> std::io::Result<u16> {
        Ok(self.local_addr()?.port())
    }

    fn discard(self) {
        drop(self);
    }
}

/// 供独立 H3 采集器转发数据报，并在同一端口通过 TCP 公告 Alt-Svc。
pub async fn bind_h3_probe_proxy(address: Ipv4Addr) -> Result<(UdpSocket, TcpListener), BoxError> {
    let (udp, tcp, _) = bind_probe_ports(address, TcpListener::bind, UdpSocket::bind).await?;
    Ok((udp, tcp))
}

async fn bind_probe_ports<U: ProbeUdp, E: std::error::Error + Send + Sync + 'static>(
    address: Ipv4Addr,
    mut bind_tcp: impl AsyncFnMut((Ipv4Addr, u16)) -> std::io::Result<TcpListener>,
    mut bind_udp: impl AsyncFnMut(SocketAddr) -> Result<U, E>,
) -> Result<(U, TcpListener, u16), BoxError> {
    let mut attempt = 0;
    loop {
        let tcp_port = probe_tcp_port(attempt)?;
        // 一轮内始终持有先绑定的套接字，配对失败后释放再尝试下一个端口。
        let result: Result<_, BoxError> = async {
            if let Some(port) = tcp_port {
                let tcp = bind_tcp((address, port)).await?;
                let port = tcp.local_addr()?.port();
                let endpoint = bind_udp((address, port).into()).await?;
                return Ok((endpoint, tcp, port));
            }
            let endpoint = bind_udp((address, 0).into()).await?;
            let port = endpoint.bound_port()?;
            let tcp = match bind_tcp((address, port)).await {
                Ok(tcp) => tcp,
                Err(error) => {
                    endpoint.discard();
                    return Err(error.into());
                }
            };
            Ok((endpoint, tcp, port))
        }
        .await;
        attempt += 1;
        match result {
            Err(error) if attempt < PROBE_BIND_ATTEMPTS && probe_port_conflict(error.as_ref()) => {}
            result => return result,
        }
    }
}

fn probe_port_conflict(error: &(dyn std::error::Error + 'static)) -> bool {
    crate::error::causes(error).any(|cause| {
        cause.downcast_ref::<std::io::Error>().is_some_and(|io| {
            io.kind() == std::io::ErrorKind::AddrInUse
                || (cfg!(windows) && io.kind() == std::io::ErrorKind::PermissionDenied)
        })
    })
}

// 浏览器会预建额外连接。首个请求到达前正常关闭不代表采样失败。
// 未知代码也可能被映射成 H3_NO_ERROR，因此仅识别原始的正常关闭码。
fn idle_probe_closed(error: H3Error) -> bool {
    error.scope() == ErrorScope::Connection && error.raw_code() == Code::H3_NO_ERROR
}

// 生产与诊断共用采样状态机；诊断仅替换监听地址和服务器身份。
async fn bind_identity(
    templates: Arc<FingerprintTemplates>,
    group: &TaskGroup,
    address: std::net::Ipv4Addr,
    identity: ServerAuthData,
) -> Result<u16, BoxError> {
    let tls = TlsServerConfig::new()
        .with_server_auth(identity.clone())
        .with_alpn_http_auto();
    use base64::Engine;
    use rama::tls::boring::core::{sha::sha256, x509::X509};
    let leaf = X509::from_der(identity.cert_chain[0].as_ref())?;
    #[cfg(debug_assertions)]
    let probe_ca=String::from_utf8(X509::from_der(identity.cert_chain.last().ok_or("missing probe CA")?.as_ref())?.to_pem()?)?;
    let spki = base64::engine::general_purpose::STANDARD
        .encode(sha256(&leaf.public_key()?.public_key_to_der()?));
    let quic_tls = TlsServerConfig::new()
        .with_server_auth(identity)
        .with_alpn([ApplicationProtocol::HTTP_3].into_iter().collect());
    let config = BoringTlsProvider
        .server_config(
            &quic_tls,
            TlsOptions::default().with_server_session_tickets(false),
        )?
        .with_capture(rama_quic_proto::capture::CaptureLimits::default());
    let (endpoint, tcp, port) = bind_probe_ports(address, TcpListener::bind, |addr| {
        Endpoint::bind_server(Executor::new(), config.clone(), addr)
    })
    .await?;
    templates.h3.probe_certificate(port, spki);
    #[cfg(debug_assertions)]
    templates.h3.probe_ca(port, probe_ca);
    // localhost 可能优先解析到 ::1；两个地址使用同一证书和同一 origin。
    let endpoint6 = if address.is_loopback() { Endpoint::bind_server(
        Executor::new(),
        config,
        std::net::SocketAddr::new(std::net::Ipv6Addr::LOCALHOST.into(), port),
    )
    .await
    .ok() } else { None };
    let tcp6 = if address.is_loopback() { TcpListener::bind(("::1", port)).await.ok() } else { None };
    let token = group.token().clone();
    let activity = templates.clone();
    group.spawn_draining(async move {
        let mut tasks = tokio::task::JoinSet::new();
        loop {
            tokio::select! {
                biased;
                _=token.cancelled()=>break,
                _=tasks.join_next(),if !tasks.is_empty()=>{},
                result=async {
                    if let Some(tcp6)=&tcp6 {tokio::select! {v=tcp.accept()=>v,v=tcp6.accept()=>v}}
                    else {tcp.accept().await}
                }=>{
                    let Ok((stream,_))=result else {break};
                    if tasks.len()>=8 {continue;}
                    let close=Arc::new(tokio::sync::Notify::new());let signal=close.clone();
                    let activity=activity.clone();
                    let epoch=activity.h3.epoch();
                    let service=HttpServer::auto(Executor::new()).service(service_fn(move |request:Request| {
                        signal.notify_one();
                        let page=request.uri().path().is_some_and(|p| p.to_string()=="/fluxdo-h3");
                        let current=matches_epoch(&request,epoch,page) && activity.h3.activity(epoch,port,"tcp_requests");
                        async move {Ok::<_,std::convert::Infallible>(Response::builder()
                            .header("alt-svc",format!("h3=\":{port}\"; ma=30"))
                            .header("cache-control","no-store").header("content-type","text/html")
                            .body(probe_body(page,current,epoch)).unwrap())}
                    }));
                    let service=TlsAcceptorLayer::new(tls.clone()).into_layer(service);
                    tasks.spawn(async move {tokio::select! {
                        _=service.serve(ServiceInput::new(stream))=>{},
                        _=async {close.notified().await;tokio::time::sleep(Duration::from_millis(200)).await;}=>{},
                        _=tokio::time::sleep(Duration::from_secs(15))=>{},
                    }});
                }
            }
        }
        drop((tcp, tcp6));
        tasks.shutdown().await;
    });
    let shutdown = group.token().clone();
    group.spawn_draining(async move {
        let mut tasks = tokio::task::JoinSet::new();
        loop {
            tokio::select! {
                biased;
                _=shutdown.cancelled()=>break,
                _=tasks.join_next(),if !tasks.is_empty()=>{},
                incoming=async {
                    if let Some(endpoint6)=&endpoint6 {tokio::select! {v=endpoint.accept()=>v,v=endpoint6.accept()=>v}}
                    else {endpoint.accept().await}
                }=>{
                    let Some(incoming)=incoming else {break};
                    if tasks.len()>=8 {continue;}
                    let templates=templates.clone();
                    let epoch=templates.h3.epoch();
                    tasks.spawn(async move {
                        let result=tokio::time::timeout(Duration::from_secs(15),async {
                            let connection=incoming.await?;let close=connection.clone();
                            if !templates.h3.activity(epoch,port,"quic_connections") {return Ok(());}
                            let quic=connection.extensions().get_ref::<rama_quic_proto::capture::QuicObservation>()
                                .cloned().ok_or("missing native QUIC observation")?;
                            let (mut requests,driver)=rama_http_core::h3::server::handshake(connection,
                                Config {observation:Some(Default::default()),..Config::default().with_browser_qpack_decoder_limits()})?;
                            let mut driver_tasks=tokio::task::JoinSet::new(); driver_tasks.spawn(driver.run());
                            let result:Result<(),BoxError>=async {
                                let first = match requests.accept().await {
                                    Err(error) if idle_probe_closed(error) => return Ok(()),
                                    result => result?,
                                };
                                let (request, response) = first.resolve().await?;
                                let page=request.uri().path().is_some_and(|p|p.to_string()=="/fluxdo-h3");
                                let current=matches_epoch(&request,epoch,page) && templates.h3.epoch()==epoch;
                                if page || !current {
                                    // 缓存 Alt-Svc 后导航也可能走 H3；页面与首次 fetch 分开建连。
                                    response.send_response(Response::builder().header("content-type","text/html")
                                        .header("cache-control","no-store").body(probe_body(page,current,epoch))?).await?;
                                    tokio::time::sleep(Duration::from_millis(150)).await;
                                    close.close(0u32,b"fresh fetch probe");return Ok(());
                                }
                                let valid=request.uri().path().is_some_and(|p|p.to_string()=="/fluxdo-h3/fetch");
                                if !valid {return Err("unexpected H3 probe first request".into());}
                                let observer=request.extensions().get_ref::<H3Observer>().ok_or("missing H3 observer")?;
                                let FirstRequestObservation::Ready(boundary)=observer.first_request(tokio::time::Instant::now()+Duration::from_secs(2)).await
                                    else {return Err("H3 first-request boundary unavailable".into());};
                                let mut sample=Sample::capture_observation(&quic,&request,boundary)?;
                                let status=templates.captured_snapshot().ok_or("TCP fingerprint not calibrated")?;
                                if !status.is_calibrated() || status.user_agent.as_deref()!=Some(sample.user_agent.as_str()) {
                                    return Err("H3 probe UA does not match calibrated TCP sample".into());
                                }
                                response.send_response(Response::builder().header("access-control-allow-origin","*").body(Body::from("h3"))?).await?;
                                // 有些实现第三次请求仍使用启动期的 post-Base；采到稳定阶段再发布。
                                // 上限限制校准流量，始终不稳定时保留 TCP/H2，不猜测后续策略。
                                for index in 0..6 {
                                    let (request,response)=requests.accept().await?.resolve().await?;
                                    if !matches_epoch(&request,epoch,false) || templates.h3.epoch()!=epoch {return Ok(());}
                                    if !request.uri().path().is_some_and(|p|p.to_string()=="/fluxdo-h3/fetch") {return Err("unexpected warm H3 path".into());}
                                    sample.observe_warm(&request)?;
                                    let observer=request.extensions().get_ref::<H3Observer>().ok_or("missing warm H3 observer")?;
                                    sample.warm_boundary=Some(crate::h3_template::sampled_request_boundary(
                                        observer, (index+1)*4, sample.priority_update.is_some()).await?);
                                    let stable=sample.warm_fields_stable();
                                    response.send_response(Response::builder().header("access-control-allow-origin","*").body(Body::from(if stable {"h3-policy"} else {"h3"}))?).await?;
                                    if stable {break;}
                                }
                                if !sample.warm_fields_stable() {return Err("H3 warm field strategy did not stabilize within budget".into());}
                                let mut reuse_fields=Vec::new();
                                for index in 0..2 {
                                    let (request,response)=requests.accept().await?.resolve().await?;
                                    if !matches_epoch(&request,epoch,false) || templates.h3.epoch()!=epoch {return Ok(());}
                                    if !request.uri().path().is_some_and(|p|p.to_string()=="/fluxdo-h3/reuse") {return Err("unexpected value reuse probe path".into());}
                                    let observed=request.extensions().get_ref::<H3RequestObservation>().ok_or("missing value reuse observation")?;
                                    let order=request.extensions().get_ref::<rama::http::proto::h3::PseudoHeaderOrder>().ok_or("missing value reuse pseudo order")?;
                                    let path=order.iter().position(|p|p==rama::http::proto::h3::PseudoHeader::Path).ok_or("missing value reuse path field")?;
                                    if !observed.fields_complete {return Err("incomplete value reuse fields".into());}
                                    reuse_fields.push(*observed.fields.get(path).ok_or("missing value reuse path encoding")?);
                                    if index==1 {sample.observe_value_reuse(&reuse_fields)?;templates.h3.record(epoch,port,sample.clone())?;}
                                    response.send_response(Response::builder().header("access-control-allow-origin","*").body(Body::from(if index==1 {"h3-ready"} else {"h3"}))?).await?;
                                }
                                // 响应发出后关闭此独立探针连接；不影响业务连接池。
                                tokio::time::sleep(Duration::from_millis(200)).await;
                                Ok(())
                            }.await;
                            driver_tasks.shutdown().await;result
                        }).await;
                        match result {
                            Ok(Ok(())) => {}
                            Ok(Err(e)) => templates.h3.connection_failure(epoch, port, e),
                            Err(e) => templates.h3.connection_failure(epoch, port, e),
                        }
                    });
                }
            }
        }
        endpoint.close(0u32, b"probe stopped");
        if let Some(endpoint6) = endpoint6 {
            endpoint6.close(0u32, b"probe stopped");
        }
        tasks.shutdown().await;
    });
    Ok(port)
}

#[cfg(all(test, debug_assertions))]
mod tests {
    use super::*;
    use rama::udp::DatagramError;
    use std::io;

    #[test]
    fn only_navigation_can_start_without_a_calibration_epoch() {
        let request = |path: &str| Request::builder().uri(path).body(()).unwrap();
        assert!(matches_epoch(&request("/fluxdo-h3"), 7, true));
        assert!(!matches_epoch(&request("/fluxdo-h3?epoch=6"), 7, true));
        for path in ["/fluxdo-h3/fetch", "/fluxdo-h3/reuse"] {
            assert!(!matches_epoch(&request(path), 7, false));
            let current = request(&format!("{path}?epoch=7"));
            assert!(matches_epoch(&current, 7, false));
            for query in ["epoch=6", "epoch=7&epoch=8", "epoch=", "other=7"] {
                let stale = request(&format!("{path}?{query}"));
                assert!(!matches_epoch(&stale, 7, false));
            }
        }
    }

    #[test]
    fn only_explicit_clean_close_before_first_request_is_idle() {
        let idle = H3Error::connection(Code::H3_NO_ERROR, "idle");
        let stream = H3Error::stream(Code::H3_NO_ERROR, "stream");
        let failed = H3Error::connection(Code::H3_INTERNAL_ERROR, "error");
        assert!(idle_probe_closed(idle));
        assert!(!idle_probe_closed(stream));
        assert!(!idle_probe_closed(failed));
        let unknown = H3Error::connection(Code::new(0xdead), "unknown");
        assert_eq!(unknown.code(), Code::H3_NO_ERROR);
        assert!(!idle_probe_closed(unknown));
    }

    #[tokio::test]
    async fn collector_proxy_holds_both_protocols_on_one_port() {
        let (udp, tcp) = bind_h3_probe_proxy(Ipv4Addr::LOCALHOST).await.unwrap();
        let addr = udp.local_addr().unwrap();
        assert_eq!(addr, tcp.local_addr().unwrap());
        assert!(UdpSocket::bind(addr).await.is_err());
        assert!(TcpListener::bind(addr).await.is_err());
        drop((udp, tcp));
        UdpSocket::bind(addr).await.unwrap();
        TcpListener::bind(addr).await.unwrap();
    }

    fn udp_binder() -> impl AsyncFn(SocketAddr) -> Result<Endpoint, DatagramError> {
        let tls = TlsServerConfig::new()
            .with_server_auth(
                ServerAuthData::new_generated(GeneratedServerAuthConfig::default()).unwrap(),
            )
            .with_alpn([ApplicationProtocol::HTTP_3].into_iter().collect());
        let config = BoringTlsProvider
            .server_config(&tls, TlsOptions::default())
            .unwrap();
        move |addr| Endpoint::bind_server(Executor::new(), config.clone(), addr)
    }

    #[tokio::test]
    async fn udp_port_already_owned_by_tcp_is_retried() {
        let mut attempts = 0;
        let (endpoint, tcp, port) = bind_probe_ports(
            Ipv4Addr::LOCALHOST,
            async |addr| {
                attempts += 1;
                let _occupied = if attempts == 1 {
                    Some(TcpListener::bind(addr).await?)
                } else {
                    None
                };
                TcpListener::bind(addr).await
            },
            udp_binder(),
        )
        .await
        .unwrap();
        assert!(attempts >= 2);
        assert_eq!(port, tcp.local_addr().unwrap().port());
        endpoint.close(0u32, b"done");
    }

    #[tokio::test]
    #[cfg(windows)]
    async fn excluded_tcp_port_switches_to_a_tcp_assigned_port() {
        let mut choices = Vec::new();
        let (endpoint, tcp, port) = bind_probe_ports(
            Ipv4Addr::LOCALHOST,
            async |addr| {
                choices.push(addr.1);
                if choices.len() == 1 {
                    return Err(io::Error::from_raw_os_error(10013));
                }
                TcpListener::bind(addr).await
            },
            udp_binder(),
        )
        .await
        .unwrap();
        assert_ne!(choices[0], 0);
        assert_eq!(choices[1], 0);
        assert_eq!(port, tcp.local_addr().unwrap().port());
        assert_eq!(port, endpoint.local_addr().unwrap().port());
        endpoint.close(0u32, b"done");
    }

    #[cfg(windows)]
    #[tokio::test]
    async fn both_auto_ports_excluded_move_to_scattered_candidates() {
        let mut tcp_ports = Vec::new();
        let mut udp_ports = Vec::new();
        let bind_udp = udp_binder();
        // 两次分配均成功，但各自的端口都被另一种协议排除。
        let error = bind_probe_ports(
            Ipv4Addr::LOCALHOST,
            async |addr| {
                tcp_ports.push(addr.1);
                if addr.1 == 0 {
                    return TcpListener::bind(addr).await;
                }
                Err(io::Error::from_raw_os_error(10013))
            },
            async |addr| {
                udp_ports.push(addr.port());
                if addr.port() == 0 {
                    return bind_udp(addr).await;
                }
                Err(DatagramError::Io(io::Error::from_raw_os_error(10013)))
            },
        )
        .await
        .unwrap_err();
        assert_eq!(
            error.downcast_ref::<io::Error>().unwrap().raw_os_error(),
            Some(10013)
        );
        assert_eq!(udp_ports.len(), 2);
        assert_eq!(udp_ports[0], 0);
        assert_ne!(udp_ports[1], 0);
        assert_eq!(tcp_ports.len(), PROBE_BIND_ATTEMPTS as usize);
        assert_ne!(tcp_ports[0], 0);
        assert_eq!(tcp_ports[1], 0);
        let candidates = &tcp_ports[2..];
        assert!(candidates.iter().all(|port| *port >= 49_152));
        assert!(candidates.windows(2).all(|pair| pair[0] < pair[1]));
        // UDP 绑定失败时本轮占用的 TCP 端口已经归还。
        TcpListener::bind((Ipv4Addr::LOCALHOST, udp_ports[1]))
            .await
            .unwrap();
    }

    #[cfg(windows)]
    #[tokio::test]
    async fn conflicts_while_asking_for_auto_ports_can_recover() {
        let mut tcp_ports = Vec::new();
        let bind_udp = udp_binder();
        let (endpoint, tcp, port) = bind_probe_ports(
            Ipv4Addr::LOCALHOST,
            async |addr| {
                tcp_ports.push(addr.1);
                if addr.1 == 0 {
                    return Err(io::Error::from_raw_os_error(10013));
                }
                TcpListener::bind(addr).await
            },
            async |addr| {
                if addr.port() == 0 {
                    return Err(DatagramError::Io(io::Error::from_raw_os_error(10013)));
                }
                bind_udp(addr).await
            },
        )
        .await
        .unwrap();
        assert_eq!(tcp_ports[0], 0);
        assert_eq!(tcp_ports.last(), Some(&port));
        assert_eq!(port, tcp.local_addr().unwrap().port());
        assert_eq!(port, endpoint.local_addr().unwrap().port());
        endpoint.close(0u32, b"done");
    }

    #[tokio::test]
    async fn unrelated_udp_error_is_returned_on_the_first_attempt() {
        let mut attempts = 0;
        let error = bind_probe_ports(Ipv4Addr::LOCALHOST, TcpListener::bind, async |_| {
            attempts += 1;
            Err::<Endpoint, _>(DatagramError::Io(io::ErrorKind::AddrNotAvailable.into()))
        })
        .await
        .unwrap_err();
        assert_eq!(attempts, 1);
        assert!(matches!(
            error.downcast_ref::<DatagramError>(),
            Some(DatagramError::Io(e)) if e.kind() == io::ErrorKind::AddrNotAvailable
        ));
    }

    #[tokio::test]
    async fn diagnostic_identity_uses_two_origins_and_releases_tcp_udp() {
        let templates = Arc::new(FingerprintTemplates::new(None));
        let group = TaskGroup::default();
        let identity = ServerAuthData::new_generated(GeneratedServerAuthConfig::generated_ca_for(
            rama::net::address::Domain::from_static("localhost"),
        ))
        .unwrap();
        start_with_identity(
            templates.clone(),
            &group,
            std::net::Ipv4Addr::LOCALHOST,
            identity,
        )
        .await
        .unwrap();
        let state: serde_json::Value = serde_json::from_str(&templates.status_json()).unwrap();
        let ports: Vec<u16> = state["h3"]["probe_ports"]
            .as_array()
            .unwrap()
            .iter()
            .map(|v| v.as_u64().unwrap() as u16)
            .collect();
        assert_eq!(ports.len(), 2);
        assert_ne!(ports[0], ports[1]);
        for port in &ports {
            assert!(
                tokio::net::TcpStream::connect(("127.0.0.1", *port))
                    .await
                    .is_ok()
            );
            assert!(
                tokio::net::UdpSocket::bind(("127.0.0.1", *port))
                    .await
                    .is_err()
            );
        }
        group.stop();
        group.wait("H3 probe test").await;
        assert_eq!(group.len(), 0);
        tokio::time::timeout(Duration::from_secs(2), async {
            for port in ports {
                loop {
                    if let Ok(tcp) = TcpListener::bind(("127.0.0.1", port)).await {
                        if let Ok(udp) = tokio::net::UdpSocket::bind(("127.0.0.1", port)).await {
                            drop((tcp, udp));
                            break;
                        }
                    }
                    tokio::time::sleep(Duration::from_millis(10)).await;
                }
            }
        })
        .await
        .expect("probe sockets must be released after cancellation");
    }
}
