//! 网络核心的错误类型。
//!
//! [`NetError::kind`] 给出稳定的分类名，经 FFI 回传给宿主，由 Dart 侧映射成
//! 对应的 DioException 类型（超时、连接失败、取消等），不靠解析错误文本。

use std::{error::Error as StdError, sync::Arc};

use rama::error::BoxError;
use rama_http_core::h2;
use serde::Serialize;
use thiserror::Error;

/// 保留 IO 包装层和 h2 内部 IO；有界遍历同样适用于异常的循环 source 链。
pub(crate) fn causes<'a>(
    error: &'a (dyn StdError + 'static),
) -> impl Iterator<Item = &'a (dyn StdError + 'static)> {
    rama::error::error_chain_with(error, |error| {
        error
            .downcast_ref::<std::io::Error>()
            .and_then(std::io::Error::get_ref)
            .map(|error| error as &(dyn StdError + 'static))
            .or_else(|| error.downcast_ref::<h2::Error>()?.get_io().map(|e| e as _))
            .or_else(|| error.source())
    })
}

pub(crate) fn is_route_unreachable(error: &(dyn StdError + 'static)) -> bool {
    use std::io::ErrorKind::{AddrNotAvailable, HostUnreachable, NetworkUnreachable};
    causes(error).any(|cause| {
        cause.downcast_ref::<std::io::Error>().is_some_and(|error| {
            matches!(
                error.kind(),
                NetworkUnreachable | HostUnreachable | AddrNotAvailable
            ) || matches!(error.raw_os_error(), Some(10049 | 10051 | 10065))
        })
    })
}

/// 建连被本机挡下：路由不可达之外，还包括连接被拒、不许联网、网络已关闭。
/// App 退到后台被系统断网、飞行模式刚切换时就是这几类。
///
/// 连接被拒也可能是对端回的 RST，单看一个地址分不清，
/// 调用方要用同一趟里的其他地址作对照后才能认定是设备自己出不去。
pub(crate) fn is_local_refusal(error: &(dyn StdError + 'static)) -> bool {
    use std::io::ErrorKind::{ConnectionRefused, NetworkDown, PermissionDenied};
    is_route_unreachable(error)
        || causes(error).any(|cause| {
            cause.downcast_ref::<std::io::Error>().is_some_and(|error| {
                matches!(
                    error.kind(),
                    ConnectionRefused | PermissionDenied | NetworkDown
                ) || matches!(error.raw_os_error(), Some(10013 | 10050 | 10061))
            })
        })
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Http2FailureKind {
    RstStream,
    Goaway,
    Io,
    Protocol,
    Local,
}

#[derive(Debug, Clone, Serialize)]
pub struct Http2Failure {
    pub kind: Http2FailureKind,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub stream_id: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub last_stream_id: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reason_code: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reason: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub initiator: Option<&'static str>,
}

pub(crate) fn is_h2_keep_alive_timeout(error: &(dyn StdError + 'static)) -> bool {
    causes(error).any(|cause| {
        cause
            .downcast_ref::<rama_http_core::Error>()
            .is_some_and(rama_http_core::Error::is_keep_alive_timeout)
    })
}

impl Http2Failure {
    pub fn from_error(error: &(dyn StdError + 'static)) -> Option<Self> {
        let Some(error) = causes(error).find_map(|cause| cause.downcast_ref::<h2::Error>()) else {
            return is_h2_keep_alive_timeout(error).then(|| Self {
                kind: Http2FailureKind::Io,
                stream_id: None,
                last_stream_id: None,
                reason_code: None,
                reason: Some("KEEP_ALIVE_TIMEOUT".to_owned()),
                initiator: Some("local"),
            });
        };
        Some(Self {
            stream_id: error.stream_id(),
            last_stream_id: None,
            kind: if error.is_reset() {
                Http2FailureKind::RstStream
            } else if error.is_go_away() {
                Http2FailureKind::Goaway
            } else if error.is_io() {
                Http2FailureKind::Io
            } else if error.reason().is_some() {
                Http2FailureKind::Protocol
            } else {
                Http2FailureKind::Local
            },
            reason_code: error.reason().map(u32::from),
            reason: error.reason().map(|reason| format!("{reason:?}")),
            initiator: if error.is_remote() {
                Some("remote")
            } else if error.is_library() {
                Some("library")
            } else if error.is_reset() || error.is_go_away() {
                Some("user")
            } else {
                None
            },
        })
    }

    pub(crate) fn for_connection(
        error: &(dyn StdError + 'static),
        goaway: Option<&h2::PeerGoAway>,
    ) -> Option<Self> {
        let mut failure = Self::from_error(error);
        if let Some(h2) = failure.as_mut() {
            if h2.kind == Http2FailureKind::Goaway && h2.initiator == Some("remote") {
                h2.last_stream_id = goaway.map(|frame| frame.last_stream_id);
            }
            if h2.kind != Http2FailureKind::Io {
                return failure;
            }
        }
        let Some(frame) = goaway else { return failure };
        // 只用快照补充连接关闭的错误，不能覆盖本地上传失败或明确的流重置。
        if causes(error).any(|cause| {
            cause
                .downcast_ref::<rama_http_core::Error>()
                .is_some_and(|error| error.is_user())
        }) {
            return failure;
        }
        let closed = failure
            .as_ref()
            .is_some_and(|h2| h2.kind == Http2FailureKind::Io)
            || causes(error).any(|cause| {
                cause
                    .downcast_ref::<rama_http_core::Error>()
                    .is_some_and(|error| {
                        error.is_closed() || error.is_canceled() || error.is_incomplete_message()
                    })
                    || cause.downcast_ref::<std::io::Error>().is_some_and(|error| {
                        rama::net::conn::is_connection_error(error)
                            && error.kind() != std::io::ErrorKind::Interrupted
                    })
            });
        if !closed {
            return failure;
        }
        Some(Self {
            kind: Http2FailureKind::Goaway,
            stream_id: None,
            last_stream_id: Some(frame.last_stream_id),
            reason_code: Some(frame.reason.into()),
            reason: Some(format!("{:?}", frame.reason)),
            initiator: Some("remote"),
        })
    }

    /// 只用于响应头之前、无请求体的幂等请求，调用方还必须限制为一次重试。
    pub fn permits_head_retry(&self) -> bool {
        self.initiator == Some("remote")
            && ((self.kind == Http2FailureKind::RstStream
                && self.reason_code == Some(h2::Reason::REFUSED_STREAM.into()))
                || (self.kind == Http2FailureKind::Goaway
                    && self.reason_code == Some(h2::Reason::NO_ERROR.into())))
    }
}

/// 连接级故障才停止复用；RST_STREAM 和本地上传错误不能连带淘汰其他流。
pub(crate) fn breaks_connection(error: &(dyn StdError + 'static)) -> bool {
    if causes(error).any(|e| {
        e.downcast_ref::<rama_http_core::Error>()
            .is_some_and(|e| e.is_user())
    }) {
        return false;
    }
    if let Some(h2) = Http2Failure::from_error(error) {
        return matches!(h2.kind, Http2FailureKind::Goaway | Http2FailureKind::Io);
    }
    causes(error).any(|e| {
        e.downcast_ref::<std::io::Error>().is_some_and(|e| {
            rama::net::conn::is_connection_error(e) && e.kind() != std::io::ErrorKind::Interrupted
        })
    })
}

fn is_zero_u64(value: &u64) -> bool {
    *value == 0
}

/// 实际出站连接的目标端点（供连接监控与故障诊断展示，不含代理凭据）。
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct PeerEndpoint {
    /// 目标服务器 `IP:Port`（直连或固定 IP 经代理时有值；普通代理按域名转发时由代理侧解析，为 `None`）。
    #[serde(skip_serializing_if = "Option::is_none")]
    pub remote_addr: Option<String>,
    /// 是否经应用内代理或系统代理出站。
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub via_proxy: bool,
    /// 经代理出站时所连代理端点（`host:port` 或解析后的 `IP:Port`，不含凭据）。
    #[serde(skip_serializing_if = "Option::is_none")]
    pub proxy_addr: Option<String>,
}

impl PeerEndpoint {
    pub fn direct(addr: std::net::SocketAddr) -> Self {
        Self {
            remote_addr: Some(addr.to_string()),
            via_proxy: false,
            proxy_addr: None,
        }
    }

    pub fn proxy(proxy_addr: String, remote_addr: Option<std::net::SocketAddr>) -> Self {
        Self {
            remote_addr: remote_addr.map(|addr| addr.to_string()),
            via_proxy: true,
            proxy_addr: Some(proxy_addr),
        }
    }

    pub fn is_empty(&self) -> bool {
        self.remote_addr.is_none() && !self.via_proxy && self.proxy_addr.is_none()
    }

    pub fn address_family(&self) -> &'static str {
        if let Some(addr) = self.remote_addr.as_deref().filter(|s| !s.is_empty()) {
            if let Ok(socket) = addr.parse::<std::net::SocketAddr>() {
                return if socket.is_ipv6() { "ipv6" } else { "ipv4" };
            }
            if addr.starts_with('[') || addr.find(':') != addr.rfind(':') {
                return "ipv6";
            }
            return "ipv4";
        }
        if self.via_proxy { "proxy" } else { "unknown" }
    }
}

#[derive(Debug, Clone, Serialize)]
pub struct TransportFailure {
    #[serde(skip_serializing_if = "is_zero_u64")]
    pub connection_id: u64,
    #[serde(skip_serializing_if = "str::is_empty")]
    pub http_version: &'static str,
    pub reused: bool,
    /// 对应连接已被禁止复用；即使池中已经换成新连接，此处仍为 true。
    pub connection_evicted: bool,
    #[serde(flatten)]
    pub peer: PeerEndpoint,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub http2: Option<Http2Failure>,
}

#[derive(Debug, Clone, Error)]
#[error("{source}")]
pub struct TransportError {
    #[source]
    source: Arc<dyn StdError + Send + Sync>,
    pub details: TransportFailure,
    fallback_kind: &'static str,
}

impl TransportError {
    pub(crate) fn new(
        source: BoxError,
        details: TransportFailure,
        fallback_kind: &'static str,
    ) -> Self {
        Self {
            source: Arc::from(source),
            details,
            fallback_kind,
        }
    }
}

#[derive(Error, Debug)]
pub enum NetError {
    #[error(transparent)]
    Transport(#[from] TransportError),

    #[error("IO error: {0}")]
    Io(#[from] std::io::Error),

    #[error("DNS error: {0}")]
    Dns(String),

    #[error("Invalid URL: {0}")]
    InvalidUrl(String),

    #[error("Connection timeout")]
    Timeout,

    /// 等响应（头或下一个数据块）超时；与建连超时分开，宿主映射成不同的异常类型
    #[error("Receive timeout")]
    ReceiveTimeout,

    #[error("Send timeout")]
    SendTimeout,

    #[error("Cancelled")]
    Cancelled,

    #[error("Proxy error: {0}")]
    Proxy(String),

    #[error("Parse error: {0}")]
    Parse(String),

    #[error("Certificate error: {0}")]
    Certificate(String),
}

impl NetError {
    /// 响应体错误保留原始原因，避免 HTTP/2 的流重置或底层 IO 被外层描述覆盖。
    pub fn response_body(error: rama::error::BoxError) -> Self {
        match error.downcast::<Self>() {
            Ok(error) => *error,
            Err(error) => {
                // 解压器可能把传输错误包装进 io::Error，仍要保留连接和协议分类。
                let transport =
                    causes(error.as_ref()).find_map(|cause| match cause.downcast_ref::<Self>() {
                        Some(Self::Transport(error)) => Some(error.clone()),
                        _ => None,
                    });
                transport
                    .map(Self::Transport)
                    .unwrap_or_else(|| Self::Io(std::io::Error::other(error)))
            }
        }
    }

    pub fn response_head(error: BoxError) -> Self {
        Self::response_body(error)
    }

    pub fn transport(&self) -> Option<&TransportFailure> {
        match self {
            Self::Transport(error) => Some(&error.details),
            _ => None,
        }
    }

    /// 错误边界输出完整原因链；限制遍历深度，避免异常 source 链无限循环。
    pub fn diagnostic_message(&self) -> String {
        let mut message = self.to_string();
        for cause in causes(self).skip(1) {
            let detail = cause.to_string();
            if !detail.is_empty() && !message.ends_with(&detail) {
                message.push_str(": ");
                message.push_str(&detail);
            }
        }
        message
    }

    /// 稳定的错误分类名，供宿主映射异常类型（新增分类时 Dart 侧按未知处理）。
    pub fn kind(&self) -> &'static str {
        match self {
            Self::Transport(error) => match error.details.http2.as_ref().map(|h2| h2.kind) {
                Some(Http2FailureKind::RstStream) => "h2_reset",
                Some(Http2FailureKind::Goaway) => "h2_goaway",
                Some(Http2FailureKind::Io) => "h2_io",
                Some(Http2FailureKind::Protocol) => "h2_protocol",
                Some(Http2FailureKind::Local) => "h2_local",
                None => error.fallback_kind,
            },
            Self::Io(_) => "io",
            Self::Dns(_) => "dns",
            Self::InvalidUrl(_) => "invalid_url",
            Self::Timeout => "timeout",
            Self::ReceiveTimeout => "receive_timeout",
            Self::SendTimeout => "send_timeout",
            Self::Cancelled => "cancelled",
            Self::Proxy(_) => "proxy",
            Self::Parse(_) => "parse",
            Self::Certificate(_) => "certificate",
        }
    }
}

impl NetError {
    /// 复制一份同分类的错误（`io::Error` 不可克隆，按种类与文本重建）。
    pub fn replicate(&self) -> Self {
        match self {
            Self::Transport(error) => Self::Transport(error.clone()),
            Self::Io(e) => Self::Io(std::io::Error::new(e.kind(), e.to_string())),
            Self::Dns(m) => Self::Dns(m.clone()),
            Self::InvalidUrl(m) => Self::InvalidUrl(m.clone()),
            Self::Timeout => Self::Timeout,
            Self::ReceiveTimeout => Self::ReceiveTimeout,
            Self::SendTimeout => Self::SendTimeout,
            Self::Cancelled => Self::Cancelled,
            Self::Proxy(m) => Self::Proxy(m.clone()),
            Self::Parse(m) => Self::Parse(m.clone()),
            Self::Certificate(m) => Self::Certificate(m.clone()),
        }
    }

    /// 给错误文本加上下文，分类不变。
    pub fn with_context(self, context: &str) -> Self {
        match self {
            Self::Transport(mut error) => {
                use rama::error::ErrorExt;
                error.source = Arc::from(error.source.context(context.to_owned()));
                Self::Transport(error)
            }
            Self::Io(e) => Self::Io(std::io::Error::new(e.kind(), format!("{context}: {e}"))),
            Self::Dns(m) => Self::Dns(format!("{context}: {m}")),
            Self::InvalidUrl(m) => Self::InvalidUrl(format!("{context}: {m}")),
            Self::Proxy(m) => Self::Proxy(format!("{context}: {m}")),
            Self::Parse(m) => Self::Parse(format!("{context}: {m}")),
            Self::Certificate(m) => Self::Certificate(format!("{context}: {m}")),
            other
            @ (Self::Timeout | Self::ReceiveTimeout | Self::SendTimeout | Self::Cancelled) => other,
        }
    }

    /// 为建连或握手阶段的失败附带最近尝试的远端端点，保持原有错误分类不变。
    pub fn with_peer(self, peer: PeerEndpoint) -> Self {
        if peer.is_empty() || matches!(self, Self::Cancelled) {
            return self;
        }
        match self {
            Self::Transport(mut error) => {
                if error.details.peer.is_empty() {
                    error.details.peer = peer;
                }
                Self::Transport(error)
            }
            other => {
                let kind = other.kind();
                Self::Transport(TransportError::new(
                    Box::new(other),
                    TransportFailure {
                        connection_id: 0,
                        http_version: "",
                        reused: false,
                        connection_evicted: false,
                        peer,
                        http2: None,
                    },
                    kind,
                ))
            }
        }
    }
}

pub type Result<T> = std::result::Result<T, NetError>;

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(Debug, Error)]
    #[error("error reading a body from connection")]
    struct BodyReadError(#[source] rama_http_core::h2::Error);

    #[test]
    fn response_body_diagnostic_keeps_protocol_cause() {
        let source = BodyReadError(rama_http_core::h2::Reason::CANCEL.into());
        let error = NetError::response_body(Box::new(source));
        assert_eq!(error.kind(), "io");
        let message = error.diagnostic_message();
        assert!(message.contains("error reading a body from connection"));
        assert!(message.contains(
            &rama_http_core::h2::Error::from(rama_http_core::h2::Reason::CANCEL).to_string()
        ));
        assert_eq!(
            message
                .matches("error reading a body from connection")
                .count(),
            1
        );
    }

    #[test]
    fn protocol_reason_alone_never_implies_remote_reset_or_safe_retry() {
        let goaway = h2::PeerGoAway {
            last_stream_id: 3,
            reason: h2::Reason::NO_ERROR,
        };
        for reason in [
            h2::Reason::REFUSED_STREAM,
            h2::Reason::CANCEL,
            h2::Reason::from(12345),
        ] {
            let error = h2::Error::from(reason);
            let failure = Http2Failure::for_connection(&error, Some(&goaway)).unwrap();
            assert_eq!(failure.kind, Http2FailureKind::Protocol);
            assert_eq!(failure.reason_code, Some(reason.into()));
            assert_eq!(failure.initiator, None);
            assert_eq!(failure.stream_id, None);
            assert!(!failure.permits_head_retry());
            assert!(!breaks_connection(&error));
        }
    }

    #[test]
    fn goaway_snapshot_only_enriches_connection_closure() {
        let goaway = h2::PeerGoAway {
            last_stream_id: 7,
            reason: h2::Reason::ENHANCE_YOUR_CALM,
        };
        for kind in [
            std::io::ErrorKind::BrokenPipe,
            std::io::ErrorKind::ConnectionReset,
            std::io::ErrorKind::UnexpectedEof,
        ] {
            let error = std::io::Error::from(kind);
            assert!(Http2Failure::for_connection(&error, None).is_none());
            let failure = Http2Failure::for_connection(&error, Some(&goaway)).unwrap();
            assert_eq!(failure.kind, Http2FailureKind::Goaway);
            assert_eq!(failure.last_stream_id, Some(7));
            assert_eq!(
                failure.reason_code,
                Some(h2::Reason::ENHANCE_YOUR_CALM.into())
            );
            assert!(!failure.permits_head_retry());
            assert!(breaks_connection(&error));
        }
        for kind in [
            std::io::ErrorKind::InvalidData,
            std::io::ErrorKind::TimedOut,
            std::io::ErrorKind::Interrupted,
        ] {
            let error = std::io::Error::from(kind);
            assert!(Http2Failure::for_connection(&error, Some(&goaway)).is_none());
            assert!(!breaks_connection(&error));
        }
        let error = h2::Error::from(h2::UserError::MalformedHeaders);
        let failure = Http2Failure::for_connection(&error, Some(&goaway)).unwrap();
        assert_eq!(failure.kind, Http2FailureKind::Local);
        assert!(!failure.permits_head_retry());
        assert!(!breaks_connection(&error));
    }

    #[test]
    fn transport_details_survive_context_io_wrappers_and_replication() {
        use rama::error::ErrorExt;
        let source = BodyReadError(h2::Reason::PROTOCOL_ERROR.into());
        let details = TransportFailure {
            connection_id: 41,
            http_version: "2.0",
            reused: true,
            connection_evicted: false,
            peer: PeerEndpoint::direct("192.0.2.10:443".parse().unwrap()),
            http2: Http2Failure::from_error(&source),
        };
        let expected = serde_json::to_value(&details).unwrap();
        assert_eq!(expected["remote_addr"], "192.0.2.10:443");
        assert!(expected.get("via_proxy").is_none());

        let pre_connect = NetError::Timeout
            .with_peer(PeerEndpoint::proxy("127.0.0.1:7890".into(), None));
        assert_eq!(pre_connect.kind(), "timeout");
        let pre_json = serde_json::to_value(pre_connect.transport().unwrap()).unwrap();
        assert!(pre_json.get("connection_id").is_none());
        assert!(pre_json.get("http_version").is_none());
        assert_eq!(pre_json["via_proxy"], true);
        assert_eq!(pre_json["proxy_addr"], "127.0.0.1:7890");
        let error = NetError::from(TransportError::new(Box::new(source), details, "io"));
        let copy = error.replicate().with_context("测试请求上下文");
        assert!(copy.diagnostic_message().contains("测试请求上下文"));
        for error in [error, copy] {
            let wrapped = std::io::Error::other(error).context("解压读取包装");
            let body = NetError::response_body(wrapped);
            assert_eq!(body.kind(), "h2_protocol");
            assert_eq!(serde_json::to_value(body.transport()).unwrap(), expected);
            let head = NetError::response_head(body.context("响应头包装"));
            assert_eq!(head.kind(), "h2_protocol");
            assert_eq!(serde_json::to_value(head.transport()).unwrap(), expected);
            assert!(
                head.diagnostic_message()
                    .contains("error reading a body from connection")
            );
        }
    }

    #[test]
    fn diagnostic_keeps_simple_error_messages_and_bounds_cycles() {
        assert_eq!(
            NetError::ReceiveTimeout.diagnostic_message(),
            "Receive timeout"
        );
        #[derive(Debug)]
        struct Cycle;
        impl std::fmt::Display for Cycle {
            fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                f.write_str("cycle")
            }
        }
        impl std::error::Error for Cycle {
            fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
                Some(self)
            }
        }
        let error = NetError::response_body(Box::new(Cycle));
        assert_eq!(error.diagnostic_message(), "IO error: cycle");
    }

    #[test]
    fn peer_endpoint_reports_address_family() {
        assert_eq!(
            PeerEndpoint::direct("198.18.0.31:443".parse().unwrap()).address_family(),
            "ipv4"
        );
        assert_eq!(
            PeerEndpoint::direct("[2001:2::31]:443".parse().unwrap()).address_family(),
            "ipv6"
        );
        assert_eq!(
            PeerEndpoint::proxy("127.0.0.1:7890".into(), None).address_family(),
            "proxy"
        );
        assert_eq!(
            PeerEndpoint::proxy(
                "127.0.0.1:7890".into(),
                Some("[2606:4700::1]:443".parse().unwrap())
            )
            .address_family(),
            "ipv6"
        );
        assert_eq!(PeerEndpoint::default().address_family(), "unknown");
    }
}
