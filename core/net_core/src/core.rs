//! 核心实例：把出站、客户端、本地监听与指纹模板装配在一起。
//!
//! 宿主每次配置变化都整体重建（[`Core::start`]），不做增量更新——配置项之间
//! 互相牵连（DoH 换了要换解析器、代理换了要清连接池），整体重建比逐项同步可靠。

use std::sync::Arc;
use std::time::Duration;

use tracing::info;

use crate::NetConfig;
use crate::cert;
use crate::client::HttpEgressClient;
use crate::dns::DnsResolver;
use crate::edge_select::{EdgeSelect, ProbeNetwork};
use crate::egress::EgressConnector;
use crate::error::Result;
use crate::listener::Listener;
use crate::mirror::{FingerprintTemplates, MirrorRelay};
use crate::system_proxy;

pub struct Core {
    client: Arc<HttpEgressClient>,
    /// DoH 解析器（未启用 DoH 时为 None），切网时一并清它到 DoH 服务器的连接
    dns: Option<Arc<crate::dns::DnsResolver>>,
    listener: Arc<Listener>,
    /// 接受连接的任务；停止时等它退出，确保端口真正释放后才能重绑
    serve_task: parking_lot::Mutex<Option<tokio::task::JoinHandle<()>>>,
    templates: Arc<FingerprintTemplates>,
    config: NetConfig,
    ipv6_route: Arc<crate::ipv6_probe::Ipv6Route>,
    pub(crate) edge_select: Arc<EdgeSelect>,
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

    pub async fn start(config: NetConfig) -> Result<Arc<Self>> {
        let templates = Arc::new(FingerprintTemplates::with_runtime_selection(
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
        )?);

        // DoH 开启时才建解析器；关闭时出站走系统 DNS
        let dns = match (config.enable_doh, config.doh_server.as_deref()) {
            (true, Some(server)) => Some(
                DnsResolver::shared_with_bootstrap(
                    server,
                    config.doh_server_ech.as_deref(),
                    config.effective_ip_preference(),
                    config.upstream_proxy.clone(),
                    config.system_proxy.clone(),
                    config.ech_dns_policy.clone(),
                    crate::dns::DohBootstrap::parse(
                        &config.doh_server_bootstrap_ips,
                        &config.doh_server_ech_bootstrap_ips,
                    ),
                )
                .await?,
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
        let namespace = serde_json::to_string(&(
            config.enable_doh,
            &config.doh_server,
            &config.doh_server_ech,
            &config.ech_dns_policy,
            &config.server_ip,
            config.upstream_proxy.as_ref().map(|p| p.cache_key()),
            config.system_proxy.as_ref().map(|p| p.cache_key()),
            &config.fingerprint_runtime_identity,
            crate::mirror::cache_revision(),
        ))
        .unwrap_or_default();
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
                _ => return Err(crate::error::NetError::Certificate(
                    "Custom CA certificate and key must be provided together".into(),
                )),
            };
            info!("WebView MITM uses browser fingerprint mirror egress");
            Some(Arc::new(MirrorRelay::new(
                cert_pem,
                key_pem,
                templates.clone(),
            )?))
        } else {
            None
        };

        let listener = Arc::new(Listener::new(connector, mirror, templates.clone())?);
        let socket = listener.bind(&config.bind_addr, config.bind_port).await?;
        let weak_client = Arc::downgrade(&client);
        let weak_listener = Arc::downgrade(&listener);
        edge_select.on_change(move |hosts, retired| {
            if let Some(client) = weak_client.upgrade() {
                client.reset_connections_for_domains(hosts);
            }
            if let (Some(revision), Some(listener)) = (retired, weak_listener.upgrade()) {
                listener.close_retired_edge_tunnels(revision);
            }
        });
        let serve_task = tokio::spawn(listener.clone().serve(socket));

        Ok(Arc::new(Self {
            client,
            dns,
            listener,
            serve_task: parking_lot::Mutex::new(Some(serve_task)),
            templates,
            config,
            ipv6_route,
            edge_select,
        }))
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

    /// 判断当前运行中的核心配置是否与请求配置等价（`bind_port` 为 0 或等于当前端口视为一致）。
    pub fn matches_config(&self, requested: &NetConfig) -> bool {
        if requested.bind_port != 0 && self.port() != Some(requested.bind_port) {
            return false;
        }
        let mut current = self.config.clone();
        current.bind_port = requested.bind_port;
        current == *requested
    }

    /// 通知监听停止（非阻塞）。
    pub fn signal_stop_listener(&self) {
        self.listener.stop();
    }

    /// 等待本地监听 socket 已 `drop(listener)` 释放，供同端口重绑安全等待。
    pub async fn wait_listener_released(&self) {
        let mut rx = self.listener.subscribe_socket_released();
        let _ = rx.wait_for(|released| *released).await;
    }

    /// 停止本地监听并等端口释放。客户端不受影响：在途请求照常走完，
    /// 重启期间新请求也仍由旧实例承接，直到新实例就位。
    pub async fn stop_listener(&self) {
        self.listener.stop();
        let task = self.serve_task.lock().take();
        if let Some(task) = task {
            let _ = task.await;
        } else {
            self.wait_listener_released().await;
        }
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

    /// 宿主用于判断「dio 现在能不能按浏览器指纹出站」以及是否需要重新采样。
    pub fn status_json(&self) -> String {
        let template = self.templates.prepared_snapshot();
        serde_json::json!({
            "running": true,
            "established_connections": self.client.established_connections(),
            "pooled_connections": {
                "http2": self.client.pooled_connections().0,
                "http3": self.client.pooled_http3_connections(),
                "http1_idle": self.client.pooled_connections().1,
            },
            "active_webview_tunnels": self.listener.active_tunnel_count(),
            "port": self.port(),
            "template_ready": template.as_ref().is_some_and(|template| template.source.id().is_none() && template.is_calibrated()),
            "template_diagnostics": serde_json::from_str::<serde_json::Value>(&self.templates.status_json()).unwrap_or_default(),
            "template_source": template.as_ref().map(|template| template.source.name()),
            "template_mode": if self.config.fingerprint_preset.is_some() { "preset" } else { "auto" },
            "template_preset": template.as_ref().and_then(|template| template.source.id()),
            "user_agent": template.as_ref().and_then(|template| template.user_agent.clone()),
            "webview_mitm": self.config.webview_mitm,
            "allow_uncalibrated_http3": self.config.allow_uncalibrated_http3,
            "doh": self.config.enable_doh,
            "system_proxy": self.config.system_proxy.is_some() || system_proxy::configured(),
        })
        .to_string()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 重启必须能绑回原端口：Windows 的 WebView2 把代理端口定死在环境里，换端口它就连不上。
    #[tokio::test]
    async fn restart_rebinds_the_same_port() {
        let first = Core::start(NetConfig::default()).await.unwrap();
        let port = first.port().expect("listener bound");

        first.stop_listener().await;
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
