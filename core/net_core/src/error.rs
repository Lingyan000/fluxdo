//! 网络核心的错误类型。
//!
//! [`NetError::kind`] 给出稳定的分类名，经 FFI 回传给宿主，由 Dart 侧映射成
//! 对应的 DioException 类型（超时、连接失败、取消等），不靠解析错误文本。

use std::error::Error as StdError;

use rama_http_core::h2;
use thiserror::Error;

/// 保留 IO 包装层和 h2 内部 IO；有界遍历同样适用于异常的循环 source 链。
fn causes<'a>(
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

#[derive(Error, Debug)]
pub enum NetError {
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
            Err(error) => Self::Io(std::io::Error::other(error)),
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
}
