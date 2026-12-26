//! 核心实例：把出站、客户端、本地监听与指纹模板装配在一起。
//!
//! 重配置先准备出站、采样和监听端口，全部就绪后才结束旧实例。
//! 同地址可交接监听套接字，仅自动模板的 UA 变化时保留已有隧道。

use std::sync::Arc;
use std::time::Duration;

use tracing::info;

use crate::NetConfig;
use crate::cert;
use crate::client::HttpEgressClient;
use crate::diagnostics::SnapshotScope;
use crate::dns::DnsResolver;
use crate::edge_select::{EdgeSelect, ProbeNetwork};
use crate::egress::EgressConnector;
use crate::error::NetError;
use crate::listener::Listener;
use crate::mirror::{FingerprintTemplates, MirrorRelay, PreparedTemplate, TemplateStatus};
use crate::system_proxy;

// 启动只返回端口或负数。一次声明同时生成错误码与安全的反向查询，不保存全局错误。
macro_rules! start_failures {
    ($($name:ident = $code:literal),+ $(,)?) => {
        #[derive(Clone, Copy, Debug, PartialEq, Eq)]
        #[repr(i32)]
        pub enum StartFailure {
            $($name = $code),+
        }

        impl StartFailure {
            pub fn from_code(code: i32) -> Option<Self> {
                match code {
                    $($code => Some(Self::$name),)+
                    _ => None,
                }
            }
        }
    };
}

start_failures! {
    InvalidConfig = -1,
    StaleHost = -2,
    UnknownPreset = -3,
    Resolver = -4,
    IncompleteCa = -5,
    InvalidCa = -6,
    Probe = -7,
    PortInUse = -8,
    PermissionDenied = -9,
    Listen = -10,
    Internal = -11,
}

impl StartFailure {
    fn listener(error: NetError) -> Self {
        match error {
            NetError::Io(e) if e.kind() == std::io::ErrorKind::AddrInUse => Self::PortInUse,
            NetError::Io(e) if e.kind() == std::io::ErrorKind::PermissionDenied => {
                Self::PermissionDenied
            }
            _ => Self::Listen,
        }
    }
}

/// 在核心仍被持有时采集运行状态，未启动时由外层 Option 表示。
pub struct RunningStatus {
    pub port: Option<u16>,
    pub established_connections: u64,
    pub pooled_connections: PooledConnections,
    pub active_webview_tunnels: usize,
    pub template_ready: bool,
    pub diagnostics: RunningDiagnostics,
    pub user_agent: Option<String>,
    pub webview_mitm: bool,
    pub allow_uncalibrated_http3: bool,
    pub doh: bool,
}

/// 单独读取日志诊断时无需遍历连接池。
pub struct RunningDiagnostics {
    pub template_diagnostics: TemplateStatus,
    pub template_source: Option<&'static str>,
    pub template_mode: &'static str,
    pub template_preset: Option<&'static str>,
    pub system_proxy: bool,
}

pub struct PooledConnections {
    pub http2: usize,
    pub http3: usize,
    pub http1_idle: usize,
}

pub struct Core {
    client: Arc<HttpEgressClient>,
    /// DoH 解析器（未启用 DoH 时为 None），切网时一并清它到 DoH 服务器的连接
    dns: Option<Arc<crate::dns::DnsResolver>>,
    listener: Arc<Listener>,
    templates: Arc<FingerprintTemplates>,
    config: NetConfig,
    ipv6_route: Arc<crate::ipv6_probe::Ipv6Route>,
    pub(crate) edge_select: Arc<EdgeSelect>,
}

impl Drop for Core {
    fn drop(&mut self) {
        // 最后一个实例引用消失时只发信号，正常重启通过 stop_listener 等待退出。
        self.signal_stop_listener();
    }
}

/// TLS 票据与 HTTP/3 服务缓存共享同一作用域。系统版本相同时，
/// 宿主确认的浏览器身份仍可能随独立 WebView 升级而变化。
fn transport_cache_namespace(config: &NetConfig) -> String {
    serde_json::to_string(&(
        config.enable_doh,
        &config.doh_server,
        &config.doh_server_ech,
        &config.ech_dns_policy,
        &config.server_ip,
        config.upstream_proxy.as_ref().map(|p| p.cache_key()),
        config.system_proxy.as_ref().map(|p| p.cache_key()),
        &config.fingerprint_runtime_identity,
        &config.fingerprint_platform,
        &config.fingerprint_preset,
        &config.fingerprint_user_agent,
        crate::mirror::cache_revision_str(),
    ))
    .unwrap_or_default()
}

impl Core {
    pub fn verify_webview_leaf(&self, der: &[u8], host: &str) -> bool {
        if !self.config.webview_mitm {
            return false;
        }
        let ca = match (&self.config.ca_cert_pem, &self.config.ca_key_pem) {
            (Some(cert), Some(_)) => cert.as_str(),
            (None, None) => crate::cert::embedded_ca_pem(),
            _ => return false,
        };
        crate::cert::verify_webview_leaf(ca, der, host)
    }

    pub async fn start(config: NetConfig) -> Result<Arc<Self>, StartFailure> {
        Self::build(config, None, false).await
    }

    /// 调用方持有启停锁。比较完整配置，新增字段默认也必须相同才能保留监听。
    pub(crate) async fn restart(
        &self,
        config: NetConfig,
        allow_reuse: bool,
    ) -> Result<Arc<Self>, StartFailure> {
        let keep_tunnels = if allow_reuse
            && config.fingerprint_preset.is_none()
            && config
                .fingerprint_user_agent
                .as_ref()
                .is_some_and(|ua| !ua.is_empty())
            && config.fingerprint_user_agent != self.config.fingerprint_user_agent
        {
            let mut previous = config.clone();
            previous
                .fingerprint_user_agent
                .clone_from(&self.config.fingerprint_user_agent);
            self.matches_config(&previous)
        } else {
            false
        };
        Self::build(config, Some(self), keep_tunnels).await
    }

    async fn build(
        config: NetConfig,
        previous: Option<&Self>,
        keep_tunnels: bool,
    ) -> Result<Arc<Self>, StartFailure> {
        let templates = FingerprintTemplates::prepare_runtime_selection(
            config
                .fingerprint_cache_path
                .as_ref()
                .map(std::path::PathBuf::from),
            config
                .fingerprint_platform
                .as_deref()
                .unwrap_or(std::env::consts::OS),
            config.fingerprint_user_agent.as_deref(),
            config.fingerprint_preset.as_deref(),
            config.fingerprint_runtime_identity.as_deref(),
        )
        .map_err(|_| StartFailure::UnknownPreset)?;
        let templates = Arc::new(templates);

        // DoH 开启时才建解析器；关闭时出站走系统 DNS
        let dns = match (config.enable_doh, config.doh_server.as_deref()) {
            (true, Some(server)) => Some(
                DnsResolver::shared_with_policy(
                    server,
                    config.doh_server_ech.as_deref(),
                    config.effective_ip_preference(),
                    config.upstream_proxy.clone(),
                    config.system_proxy.clone(),
                    config.ech_dns_policy.clone(),
                )
                .await
                .map_err(|_| StartFailure::Resolver)?,
            ),
            _ => None,
        };

        let ipv6_route = dns.as_ref().map(|r| r.ipv6.clone()).unwrap_or_default();
        let edge_select = EdgeSelect::new(ProbeNetwork::new(
            &config,
            dns.clone(),
            ipv6_route.clone(),
            templates.clone(),
        ));
        let connector = Arc::new(
            EgressConnector::new(
                dns,
                config.upstream_proxy.clone(),
                config.system_proxy.clone(),
                config.server_ip.as_deref(),
                Duration::from_secs(config.timeout_secs),
            )
            .with_ip_policy(config.effective_ip_preference(), ipv6_route.clone())
            .with_edge_select(edge_select.clone()),
        );
        let namespace = transport_cache_namespace(&config);
        let mut sessions = crate::browser_tls::ClientSessions::default();
        if let (Some(path), Some(key)) = (
            &config.tls_session_cache_path,
            &config.tls_session_cache_key,
        ) {
            match crate::session_cache::TicketStore::open(path.into(), key) {
                Ok(store) => {
                    sessions = sessions.with_persistence(store, namespace.clone());
                }
                Err(_) => tracing::warn!("TLS ticket storage unavailable; using memory sessions"),
            }
        }
        let client = Arc::new(
            HttpEgressClient::new(connector.clone(), Some(templates.clone()))
                .with_sessions(sessions)
                .with_http3_cache(config.http3_cache_path.as_deref(), &namespace)
                .with_allow_uncalibrated_http3(config.allow_uncalibrated_http3),
        );
        let dns = connector.dns().cloned();

        // WebView 经本地监听做 MITM 时才需要镜像出口；直连模式只保留采样端点
        let mirror = if config.webview_mitm {
            let (cert_pem, key_pem) = match (&config.ca_cert_pem, &config.ca_key_pem) {
                (Some(cert), Some(key)) => (cert.as_str(), key.as_str()),
                (None, None) => (cert::embedded_ca_pem(), cert::embedded_ca_key_pem()),
                _ => return Err(StartFailure::IncompleteCa),
            };
            info!("WebView MITM uses browser fingerprint mirror egress");
            Some(Arc::new(
                MirrorRelay::new(cert_pem, key_pem, templates.clone())
                    .map_err(|_| StartFailure::InvalidCa)?,
            ))
        } else {
            None
        };

        let owner = Arc::downgrade(&connector);
        let (listener, refresh) = if let Some(old) = previous.filter(|_| keep_tunnels) {
            (old.listener.clone(), Some((connector, mirror)))
        } else {
            let listener = Arc::new(
                Listener::new(connector, mirror, templates.clone())
                    .map_err(|_| StartFailure::Probe)?,
            );
            (listener, None)
        };
        let weak_client = Arc::downgrade(&client);
        let weak_listener = Arc::downgrade(&listener);
        edge_select.on_change(move |hosts, retired| {
            if let Some(client) = weak_client.upgrade() {
                client.reset_connections_for_domains(hosts);
            }
            if let (Some(revision), Some(listener)) = (retired, weak_listener.upgrade()) {
                listener.close_retired_edge_tunnels(&owner, revision);
            }
        });
        let core = Arc::new(Self {
            client,
            dns,
            listener,
            templates,
            config,
            ipv6_route,
            edge_select,
        });
        let socket = if let Some((connector, mirror)) = refresh {
            // 先建立新所有者，确保切换后等待旧探针退出时即使被取消也能通过 Drop 关停。
            core.listener
                .replace_routes(connector, mirror, core.templates.clone())
                .await
                .map_err(|_| StartFailure::Probe)?;
            None
        } else {
            let same_address = previous
                .filter(|old| old.config.bind_addr == core.config.bind_addr)
                .map(|old| old.listener.as_ref());
            Some(
                core.listener
                    .prepare_start(&core.config.bind_addr, core.config.bind_port, same_address)
                    .await
                    .map_err(StartFailure::listener)?,
            )
        };
        // 端口冲突等可恢复错误全部发生在此之前。切换后仅有一个接收循环。
        if let Some(old) = previous {
            old.stop_listener().await;
        }
        if let Some(socket) = socket {
            core.templates.activate_persistence();
            core.listener.start_serving(socket);
        }
        Ok(core)
    }

    pub(crate) fn ipv6_available(&self) -> bool {
        self.ipv6_route.available()
    }

    pub fn client(&self) -> Arc<HttpEgressClient> {
        self.client.clone()
    }

    /// 每次插件请求使用独立客户端，不复用论坛会话、连接池或 Alt-Svc。
    pub fn pinned_client(
        &self,
        ips: Vec<std::net::IpAddr>,
        proxy_resolves_host: bool,
    ) -> Arc<HttpEgressClient> {
        let connector = EgressConnector::new(
            None,
            self.config.upstream_proxy.clone(),
            self.config.system_proxy.clone(),
            None,
            Duration::from_secs(self.config.timeout_secs),
        )
        .with_ip_policy(
            self.config.effective_ip_preference(),
            self.ipv6_route.clone(),
        )
        .with_pins(ips)
        .with_proxy_resolution(proxy_resolves_host);
        Arc::new(HttpEgressClient::new(Arc::new(connector), None))
    }

    pub fn port(&self) -> Option<u16> {
        self.listener.port()
    }

    pub(crate) fn is_serving(&self) -> bool {
        !self.listener.is_stopping() && self.listener.owns_routes(&self.templates)
    }

    /// 判断当前运行中的核心配置是否与请求配置等价（`bind_port` 为 0 或等于当前端口视为一致）。
    pub fn matches_config(&self, requested: &NetConfig) -> bool {
        // 关停后若重建中断，旧槽可能仍在，不能把已失效的代理端口交给宿主。
        if !self.is_serving() {
            return false;
        }
        if requested.bind_port != 0 && self.port() != Some(requested.bind_port) {
            return false;
        }
        let mut current = self.config.clone();
        current.bind_port = requested.bind_port;
        current == *requested
    }

    /// 退役实例不再接受连接、测速或预建 H3 连接。已交给客户端的业务请求独立收尾。
    pub fn signal_stop_listener(&self) {
        // 旧核心可能因状态查询或在途请求而延迟析构，不能关掉新身份的监听。
        self.listener.stop_if_current(Some(&self.templates));
        self.edge_select.stop();
        self.client.stop_background();
    }

    /// 等待本地监听 socket 已 `drop(listener)` 释放，供同端口重绑安全等待。
    pub async fn wait_listener_released(&self) {
        if !self.listener.owns_routes(&self.templates) {
            return;
        }
        let mut rx = self.listener.subscribe_socket_released();
        let _ = rx.wait_for(|released| *released).await;
    }

    /// 端口释放是重绑的前提。其他后台任务并发收尾，重复关停也能等待同一批任务。
    pub async fn stop_listener(&self) {
        self.signal_stop_listener();
        self.wait_listener_released().await;
        tokio::join!(
            self.listener.wait_stopped(&self.templates),
            self.edge_select.wait_stopped(),
            self.client.wait_background(),
        );
    }

    /// 同步完成连接池、H3 槽、活跃隧道、全部存活/LRU DoH 解析器传输状态与 PAC 缓存的逻辑失效；
    /// 已摘下的旧连接与旧 QUIC endpoint 在后台异步关闭，不阻塞控制 FFI 线程。
    pub fn reset_connections_sync(&self, clear_route_history: bool) {
        self.client.reset_connections_sync(clear_route_history);
        self.listener.close_all_connections();
        DnsResolver::reset_shared_connections_sync(clear_route_history, self.dns.as_ref());
        system_proxy::clear_pac_cache();
        if clear_route_history {
            self.edge_select.reset_network();
        }
    }

    pub async fn reset_connections(&self) {
        self.reset_connections_with_options(false).await;
    }

    pub async fn reset_connections_with_options(&self, clear_route_history: bool) {
        self.client
            .reset_connections_with_options(clear_route_history)
            .await;
        self.listener.close_all_connections();
        DnsResolver::reset_shared_connections_with_options(clear_route_history, self.dns.as_ref())
            .await;
        system_proxy::clear_pac_cache();
        if clear_route_history {
            self.edge_select.reset_network();
        }
    }

    /// 仅驱逐指定站点的池化连接，并主动关闭该站点活跃的 WebView CONNECT 隧道，
    /// 不关闭 QUIC 端点、不中断 Core 侧在途请求。
    pub fn reset_connections_for_host(&self, host: &str) {
        self.client.reset_connections_for_host(host);
        self.listener.close_connections_for_host(host);
    }

    /// 诊断宿主读取当前实例的校准结果；正式构建不暴露原始采样。
    #[cfg(debug_assertions)]
    pub fn diagnostic_h3_profile(&self) -> serde_json::Value {
        let Some(reference) = self.templates.prepared_captured_snapshot() else {
            return serde_json::Value::Null;
        };
        let Some((_, profile)) = self.templates.h3.snapshot(reference.user_agent.as_deref()) else {
            return serde_json::Value::Null;
        };
        serde_json::json!({
            "hello": profile.sample.hello, "flight": profile.sample.flight,
            "parameters": profile.sample.parameters, "boundary": profile.sample.boundary,
            "warm_boundary": profile.sample.warm_boundary, "wire_fields": profile.sample.wire_fields,
            "insert_on_reuse": profile.sample.insert_on_reuse, "quic": profile.quic,
            "permute_tls": profile.permute_tls, "header_order": profile.sample.header_order,
            "pseudo_order": profile.sample.pseudo_order,
        })
    }

    pub(crate) fn template_mode(&self) -> &'static str {
        if self.config.fingerprint_preset.is_some() {
            "preset"
        } else {
            "auto"
        }
    }

    pub(crate) fn has_system_proxy(&self) -> bool {
        self.config.system_proxy.is_some() || system_proxy::configured()
    }

    fn diagnostics_for(
        &self,
        template: Option<&PreparedTemplate>,
        scope: SnapshotScope,
    ) -> RunningDiagnostics {
        RunningDiagnostics {
            template_diagnostics: self.templates.status_snapshot(scope),
            template_source: template.map(|t| t.source.name()),
            template_mode: self.template_mode(),
            template_preset: template.and_then(|t| t.source.id()),
            system_proxy: self.has_system_proxy(),
        }
    }

    pub fn diagnostics_snapshot(&self) -> RunningDiagnostics {
        self.diagnostics_for(
            self.templates.prepared_snapshot().as_deref(),
            SnapshotScope::Diagnostics,
        )
    }

    /// 宿主用于判断「dio 现在能不能按浏览器指纹出站」以及是否需要重新采样。
    pub fn status_snapshot(&self) -> RunningStatus {
        let template = self.templates.prepared_snapshot();
        let (http2, http1_idle) = self.client.pooled_connections();
        RunningStatus {
            port: self.port(),
            established_connections: self.client.established_connections(),
            pooled_connections: PooledConnections {
                http2,
                http3: self.client.pooled_http3_connections(),
                http1_idle,
            },
            active_webview_tunnels: self.listener.active_tunnel_count(),
            template_ready: template
                .as_ref()
                .is_some_and(|t| t.source.id().is_none() && t.is_calibrated()),
            diagnostics: self.diagnostics_for(template.as_deref(), SnapshotScope::Status),
            user_agent: template.as_ref().and_then(|t| t.user_agent.clone()),
            webview_mitm: self.config.webview_mitm,
            allow_uncalibrated_http3: self.config.allow_uncalibrated_http3,
            doh: self.config.enable_doh,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn transport_cache_tracks_browser_identity_independently_of_listener_port() {
        let mut config = NetConfig {
            fingerprint_user_agent: Some("UA-A".into()),
            fingerprint_runtime_identity: Some("runtime-A".into()),
            ..NetConfig::default()
        };
        let initial = transport_cache_namespace(&config);
        assert!(!initial.is_empty());
        config.bind_port = 19876;
        assert_eq!(initial, transport_cache_namespace(&config));
        config.fingerprint_user_agent = Some("UA-B".into());
        assert_ne!(initial, transport_cache_namespace(&config));
        config.fingerprint_user_agent = Some("UA-A".into());
        config.fingerprint_runtime_identity = Some("runtime-B".into());
        assert_ne!(initial, transport_cache_namespace(&config));
    }

    #[tokio::test]
    async fn only_network_reset_invalidates_pending_h3_calibration() {
        let core = Core::start(NetConfig {
            enable_doh: false,
            bind_port: 0,
            ..NetConfig::default()
        })
        .await
        .unwrap();
        let h3 = &core.templates.h3;
        let epoch = h3.epoch();
        let port = h3.status()["probe_ports"][0].as_u64().unwrap() as u16;
        assert!(h3.activity(epoch, port, "tcp_requests"));
        h3.connection_failure(epoch, port, "采样中断");
        let pending = h3.status();
        core.reset_connections_for_host("example.com");
        core.reset_connections_sync(false);
        core.reset_connections().await;
        assert_eq!(h3.status(), pending);

        core.reset_connections_sync(true);
        assert!(!h3.activity(epoch, port, "quic_connections"));
        h3.connection_failure(epoch, port, "旧连接迟到的错误");
        let reset = h3.status();
        assert_eq!(reset["epoch"], epoch + 1);
        assert_eq!(reset["activity"], serde_json::json!({}));
        assert!(reset["error"].is_null());
        assert_eq!(reset["probe_ports"], pending["probe_ports"]);
        assert_eq!(reset["probe_spki"], pending["probe_spki"]);

        assert!(h3.activity(epoch + 1, port, "quic_connections"));
        core.reset_connections_with_options(true).await;
        assert_eq!(h3.epoch(), epoch + 2);
        assert_eq!(h3.status()["activity"], serde_json::json!({}));
        core.stop_listener().await;
    }

    #[tokio::test]
    async fn rejected_restart_preserves_listener_probes_and_template_writer() {
        use rama::extensions::ExtensionsMut;

        let busy = tokio::net::TcpListener::bind(("127.0.0.1", 0))
            .await
            .unwrap();
        let port = busy.local_addr().unwrap().port();
        let path = std::env::temp_dir().join(format!(
            "fluxdo-rejected-restart-{}-{port}.json",
            std::process::id()
        ));
        let config = NetConfig {
            fingerprint_cache_path: Some(path.to_str().unwrap().to_owned()),
            ..NetConfig::default()
        };
        let old = Core::start(config.clone()).await.unwrap();
        let address = old.listener.local_addr().unwrap();
        let probes = old.templates.h3.status();
        let mut changed = config.clone();
        changed.bind_port = port;
        changed.fingerprint_user_agent = Some("UA-B".into());
        assert!(matches!(
            old.restart(changed.clone(), true).await,
            Err(StartFailure::PortInUse)
        ));
        assert!(old.matches_config(&config));
        assert_eq!(old.templates.h3.status(), probes);
        let _stream = tokio::net::TcpStream::connect(address).await.unwrap();

        // 新配置已经读过同一文件，但失败不能使原实例后续的真实采样失去写入权。
        let reference = crate::presets::by_id("android-webview133").unwrap();
        old.templates.record_hello(&reference.hello);
        let epoch = old.templates.record_hello(&reference.hello);
        let mut request = rama::http::Request::builder()
            .header("user-agent", "UA-A")
            .body(())
            .unwrap();
        request.extensions_mut().insert(reference.early_frames);
        request.extensions_mut().insert(reference.pseudo_order);
        old.templates.observe_probe_fetch_for_epoch(&request, epoch);
        old.templates.flush_persist().await.unwrap();
        let saved: crate::mirror::FingerprintTemplate =
            serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
        assert_eq!(saved.user_agent.as_deref(), Some("UA-A"));

        drop(busy);
        let next = old.restart(changed, true).await.unwrap();
        assert!(!old.is_serving());
        assert_eq!(next.port(), Some(port));
        next.stop_listener().await;
        std::fs::remove_file(path).unwrap();
    }

    #[tokio::test]
    async fn automatic_ua_refresh_replaces_probes_and_client_but_keeps_the_listener() {
        let first = Core::start(NetConfig::default()).await.unwrap();
        let address = first.listener.local_addr().unwrap();
        let old_h3 = first.templates.h3.status();
        let ports = old_h3["probe_ports"].as_array().unwrap();
        assert_eq!(ports.len(), 2);
        let mut config = NetConfig {
            bind_port: address.port(),
            fingerprint_user_agent: Some("UA-B".into()),
            ..NetConfig::default()
        };
        let next = first.restart(config.clone(), true).await.unwrap();
        assert!(Arc::ptr_eq(&first.listener, &next.listener));
        assert!(!Arc::ptr_eq(&first.client, &next.client));
        assert!(!first.matches_config(&first.config));
        assert!(next.matches_config(&config));
        for port in ports {
            let _released =
                tokio::net::TcpListener::bind(("127.0.0.1", port.as_u64().unwrap() as u16))
                    .await
                    .expect("旧采样端口仍在监听");
        }
        drop(first);
        assert!(!next.listener.is_stopping());
        let _stream = tokio::net::TcpStream::connect(address).await.unwrap();

        // 即使 UA 同时变化，其他配置变化及显式重启也必须释放原监听。
        config.fingerprint_user_agent = Some("UA-C".into());
        config.server_ip = Some("127.0.0.1".into());
        let changed = next.restart(config.clone(), true).await.unwrap();
        assert!(next.listener.is_stopping());
        assert_eq!(changed.listener.local_addr(), Some(address));
        config.fingerprint_user_agent = Some("UA-D".into());
        let forced = changed.restart(config, false).await.unwrap();
        assert!(changed.listener.is_stopping());
        assert_eq!(forced.listener.local_addr(), Some(address));
        forced.stop_listener().await;
    }

    #[tokio::test]
    async fn concurrent_shutdown_releases_main_and_probe_listeners_before_return() {
        let core = Core::start(NetConfig {
            enable_doh: false,
            bind_port: 0,
            ..NetConfig::default()
        })
        .await
        .unwrap();
        let address = core.listener.local_addr().unwrap();
        let status: serde_json::Value =
            serde_json::from_str(&core.templates.status_json()).unwrap();
        let ports = status["h3"]["probe_ports"].as_array().unwrap();
        assert_eq!(ports.len(), 2);
        let mut streams = Vec::new();
        for port in ports {
            streams.push(
                tokio::net::TcpStream::connect(("127.0.0.1", port.as_u64().unwrap() as u16))
                    .await
                    .unwrap(),
            );
        }
        tokio::task::yield_now().await;
        tokio::time::timeout(Duration::from_secs(3), async {
            tokio::join!(core.stop_listener(), core.stop_listener());
        })
        .await
        .unwrap();
        let _main = tokio::net::TcpListener::bind(address).await.unwrap();
        for port in ports {
            let _probe =
                tokio::net::TcpListener::bind(("127.0.0.1", port.as_u64().unwrap() as u16))
                    .await
                    .unwrap();
        }
        drop(streams);
    }

    #[tokio::test]
    async fn dropping_last_core_stops_the_listener_and_releases_the_port() {
        let core = Core::start(NetConfig {
            enable_doh: false,
            bind_port: 0,
            ..NetConfig::default()
        })
        .await
        .unwrap();
        let address = core.listener.local_addr().unwrap();
        let mut released = core.listener.subscribe_socket_released();
        drop(core);
        tokio::time::timeout(Duration::from_secs(3), released.wait_for(|ready| *ready))
            .await
            .expect("最后一个核心引用释放后，监听任务仍占用端口")
            .unwrap();
        let _rebound = tokio::net::TcpListener::bind(address).await.unwrap();
    }

    /// 重启必须能绑回原端口：Windows 的 WebView2 把代理端口定死在环境里，换端口它就连不上。
    #[tokio::test]
    async fn restart_rebinds_the_same_port() {
        let first = Core::start(NetConfig::default()).await.unwrap();
        let port = first.port().expect("listener bound");

        first.stop_listener().await;
        assert!(
            !first.matches_config(&NetConfig::default()),
            "停掉的监听不可复用"
        );
        let second = Core::start(NetConfig {
            bind_port: port,
            ..NetConfig::default()
        })
        .await
        .expect("port released by the previous instance");
        assert_eq!(second.port(), Some(port));
        second.stop_listener().await;
    }
}
