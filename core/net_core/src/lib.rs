//! FluxDO 网络核心。
//!
//! 职责：
//! - 作为 dio 的网络栈：宿主经 FFI（[`ffi`]）把请求交给 [`client`]，按浏览器指纹出站；
//! - 为 WebView 提供本地监听（[`listener`]）：DoH / 代理模式下的 CONNECT 走镜像 MITM
//!   （[`mirror`]），CF 验证域走隧道直连；所有模式下提供指纹采样端点（[`probe`]）。
//!
//! 出站统一经 [`egress`]：选址（上游代理 / 系统代理 / DoH / 粘性 IP / Happy Eyeballs）
//! 与 TLS 握手（BoringSSL，按模板复刻 ClientHello，可注入 ECH）在这里收口。

use base64::Engine;
use base64::engine::general_purpose::{STANDARD, URL_SAFE};
use serde::{Deserialize, Serialize};
use tokio::io::{AsyncRead, AsyncWrite};

pub mod browser_tls;
pub mod h3_template;
mod h3_probe;
#[cfg(target_os = "linux")]
pub mod linux_tls;
pub mod cert;
pub mod client;
pub mod core;
pub mod dns;
pub mod ech_dns_policy;
mod edge_select;
pub mod egress;
pub mod error;
pub mod ffi;
mod host_callback;
mod ipv6_probe;
mod address_race;
pub mod listener;
pub mod log;
pub mod mirror;
mod presets;
pub mod probe;
mod request_trace;
mod session_cache;
pub mod system_proxy;
mod upload_timeout;
#[cfg(all(test, target_os = "linux"))]
mod android_revocation_tests;
#[cfg(all(test, target_os = "linux"))]
mod ocsp_tests;
pub mod upstream;

#[cfg(test)]
#[path = "../tests/fixtures/ech_keys.rs"]
mod ech_test_keys;

pub use error::NetError;

/// Upstream proxy configuration
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct UpstreamProxyConfig {
    /// Upstream proxy protocol. Supports `http`, `socks5` and `shadowsocks`.
    #[serde(default = "default_upstream_protocol")]
    pub protocol: String,
    /// Upstream proxy host
    pub host: String,
    /// Upstream proxy port
    pub port: u16,
    /// Optional username
    #[serde(default)]
    pub username: Option<String>,
    /// Optional password
    #[serde(default)]
    pub password: Option<String>,
    /// Optional cipher for Shadowsocks
    #[serde(default)]
    pub cipher: Option<String>,
}

impl UpstreamProxyConfig {
    pub fn is_valid(&self) -> bool {
        if self.host.trim().is_empty() || self.port == 0 {
            return false;
        }

        if self.is_shadowsocks() {
            let cipher = self.cipher.as_deref().map(str::trim).unwrap_or_default();
            let password = self.password.as_deref().map(str::trim).unwrap_or_default();
            if cipher.is_empty() || password.is_empty() {
                return false;
            }

            if cipher.eq_ignore_ascii_case("2022-blake3-aes-256-gcm") {
                let normalized_password = normalize_base64_padding(password);
                let decoded = STANDARD
                    .decode(normalized_password.as_bytes())
                    .or_else(|_| URL_SAFE.decode(normalized_password.as_bytes()));
                let Ok(decoded) = decoded else {
                    return false;
                };
                return decoded.len() == 32;
            }

            return true;
        }

        true
    }

    pub fn protocol(&self) -> &str {
        let protocol = self.protocol.trim();
        if protocol.is_empty() {
            "http"
        } else {
            protocol
        }
    }

    pub fn is_http(&self) -> bool {
        self.protocol().eq_ignore_ascii_case("http")
    }

    pub fn is_socks5(&self) -> bool {
        matches!(
            self.protocol().to_ascii_lowercase().as_str(),
            "socks" | "socks5" | "socks5h"
        )
    }

    pub fn is_shadowsocks(&self) -> bool {
        matches!(
            self.protocol().to_ascii_lowercase().as_str(),
            "ss" | "shadowsocks"
        )
    }

    pub fn cache_key(&self) -> String {
        let username = self.username.as_deref().map(str::trim).unwrap_or_default();
        let password = self.password.as_deref().map(str::trim).unwrap_or_default();
        let cipher = self.cipher.as_deref().map(str::trim).unwrap_or_default();
        format!(
            "{}|{}|{}|{}|{}|{}",
            self.protocol().to_ascii_lowercase(),
            self.host.trim().to_ascii_lowercase(),
            self.port,
            username,
            password,
            cipher,
        )
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum IpPreference {
    #[default]
    Auto,
    PreferIpv4,
    PreferIpv6,
}

impl From<bool> for IpPreference {
    fn from(prefer_ipv6: bool) -> Self {
        if prefer_ipv6 {
            Self::PreferIpv6
        } else {
            Self::Auto
        }
    }
}

/// 核心配置。宿主每次配置变化都下发完整一份。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct NetConfig {
    /// 本地监听地址（WebView CONNECT 与指纹采样端点），固定回环
    #[serde(default = "default_bind_addr")]
    pub bind_addr: String,
    /// 本地监听端口，0 为自动选择
    #[serde(default)]
    pub bind_port: u16,
    /// 是否启用 DoH 解析（关闭时用系统 DNS）
    #[serde(default)]
    pub enable_doh: bool,
    /// DoH 服务器地址（A / AAAA 查询）
    #[serde(default)]
    pub doh_server: Option<String>,
    /// ECH 配置（HTTPS 记录）专用的 DoH 服务器，缺省与 [`Self::doh_server`] 相同
    #[serde(default)]
    pub doh_server_ech: Option<String>,
    /// [`Self::doh_server`] 域名的备用 IP。配了就直接连这些地址，不经系统 DNS 解析
    /// 该域名；全部连不上才回到系统 DNS。不是 IP 的条目被忽略
    #[serde(default)]
    pub doh_server_bootstrap_ips: Vec<String>,
    /// [`Self::doh_server_ech`] 域名的备用 IP，规则同上
    #[serde(default)]
    pub doh_server_ech_bootstrap_ips: Vec<String>,
    /// 公共 ECH 入口开关与自定义域名
    #[serde(default)]
    pub ech_dns_policy: ech_dns_policy::EchDnsPolicy,
    /// 是否优先 IPv6
    #[serde(default)]
    pub prefer_ipv6: bool,
    #[serde(default)]
    pub ip_preference: Option<IpPreference>,
    /// 连接与解析超时（秒）
    #[serde(default = "default_timeout_secs")]
    pub timeout_secs: u64,
    /// 用户配置的上游代理（应用内代理设置）
    #[serde(default)]
    pub upstream_proxy: Option<UpstreamProxyConfig>,
    /// 宿主读到的系统代理（Android 经 Java 系统属性、Windows 经注册表）。
    /// 苹果与 Linux 由核心自行读取，见 [`system_proxy`]。
    #[serde(default)]
    pub system_proxy: Option<UpstreamProxyConfig>,
    /// 用户指定的服务端 IP，跳过 DNS 解析
    #[serde(default)]
    pub server_ip: Option<String>,
    /// WebView 是否经本地监听做 MITM（DoH / 代理模式）；关闭时只保留采样端点
    #[serde(default)]
    pub webview_mitm: bool,
    /// 指纹模板缓存文件路径（应用数据目录内），冷启动即可按模板出站
    #[serde(default)]
    pub fingerprint_cache_path: Option<String>,
    /// 经过 HTTPS 认证且声明 persist=1 的同源 Alt-Svc 缓存。
    #[serde(default)]
    pub http3_cache_path: Option<String>,
    /// 无 H3/QUIC 模板时仍允许核心按默认 QUIC 参数尝试 HTTP/3（默认关闭）。
    #[serde(default)]
    pub allow_uncalibrated_http3: bool,
    /// 宿主当前 WebView UA，用于缓存失效与就近预置选择。
    #[serde(default)]
    pub fingerprint_user_agent: Option<String>,
    /// 宿主实际系统版本身份；独立于可能冻结的 WebView UA，用于缓存失效。
    #[serde(default)]
    pub fingerprint_runtime_identity: Option<String>,
    #[serde(default)]
    pub fingerprint_platform: Option<String>,
    /// 指定预置 ID；缺省为实时采样/缓存优先的自动模式。
    #[serde(default)]
    pub fingerprint_preset: Option<String>,
    #[serde(default)]
    pub tls_session_cache_path: Option<String>,
    #[serde(default)]
    pub tls_session_cache_key: Option<String>,
    /// 运行时 CA 证书 PEM（per-device CA）
    #[serde(default)]
    pub ca_cert_pem: Option<String>,
    /// 运行时 CA 私钥 PEM（per-device CA）
    #[serde(default)]
    pub ca_key_pem: Option<String>,
}

impl NetConfig {
    pub fn effective_ip_preference(&self) -> IpPreference {
        self.ip_preference
            .unwrap_or_else(|| self.prefer_ipv6.into())
    }
}

impl Default for NetConfig {
    fn default() -> Self {
        Self {
            bind_addr: default_bind_addr(),
            bind_port: 0,
            enable_doh: false,
            doh_server: None,
            doh_server_ech: None,
            doh_server_bootstrap_ips: Vec::new(),
            doh_server_ech_bootstrap_ips: Vec::new(),
            ech_dns_policy: Default::default(),
            prefer_ipv6: false,
            ip_preference: None,
            timeout_secs: default_timeout_secs(),
            upstream_proxy: None,
            system_proxy: None,
            server_ip: None,
            webview_mitm: false,
            fingerprint_cache_path: None,
            http3_cache_path: None,
            allow_uncalibrated_http3: false,
            fingerprint_user_agent: None,
            fingerprint_runtime_identity: None,
            fingerprint_platform: None,
            fingerprint_preset: None,
            tls_session_cache_path: None,
            tls_session_cache_key: None,
            ca_cert_pem: None,
            ca_key_pem: None,
        }
    }
}

fn default_upstream_protocol() -> String {
    "http".to_string()
}

fn default_bind_addr() -> String {
    "127.0.0.1".to_string()
}

fn default_timeout_secs() -> u64 {
    30
}

fn normalize_base64_padding(input: &str) -> String {
    let trimmed = input.trim();
    let remainder = trimmed.len() % 4;
    if remainder == 0 {
        return trimmed.to_string();
    }

    let mut normalized = String::with_capacity(trimmed.len() + (4 - remainder));
    normalized.push_str(trimmed);
    for _ in 0..(4 - remainder) {
        normalized.push('=');
    }
    normalized
}

pub trait AsyncReadWrite: AsyncRead + AsyncWrite + Unpin + Send {}
impl<T: AsyncRead + AsyncWrite + Unpin + Send> AsyncReadWrite for T {}

pub type BoxStream = Box<dyn AsyncReadWrite>;

#[cfg(test)]
mod ip_config_tests {
    use super::*;

    #[test]
    fn explicit_policy_overrides_legacy_flag() {
        for (json, expected) in [
            ("{}", IpPreference::Auto),
            (r#"{"prefer_ipv6":false}"#, IpPreference::Auto),
            (r#"{"prefer_ipv6":true}"#, IpPreference::PreferIpv6),
            (
                r#"{"prefer_ipv6":true,"ip_preference":"auto"}"#,
                IpPreference::Auto,
            ),
            (
                r#"{"prefer_ipv6":true,"ip_preference":"prefer_ipv4"}"#,
                IpPreference::PreferIpv4,
            ),
            (
                r#"{"ip_preference":"prefer_ipv6"}"#,
                IpPreference::PreferIpv6,
            ),
        ] {
            assert_eq!(
                serde_json::from_str::<NetConfig>(json)
                    .unwrap()
                    .effective_ip_preference(),
                expected
            );
        }
    }
}
