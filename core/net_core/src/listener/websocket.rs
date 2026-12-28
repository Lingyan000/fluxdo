//! 明文 WebSocket 可以在 CONNECT 内发起，也可以直接向代理发送绝对地址。
//! 复用监听器的头预算、出口选址和隧道登记，不允许普通明文 HTTP 借此转发。

use super::*;
use rama::{
    extensions::ExtensionsRef,
    http::{
        Version, header,
        headers::{ContentLength, HeaderMapExt, Host, SecWebSocketKey, SecWebSocketVersion},
        proto::h1::{
            ext::RequestTargetForm,
            head::{HeadParser, encode_request},
        },
    },
    net::{address::HostWithPort, uri::Uri},
};
use tokio::net::tcp::{OwnedReadHalf, OwnedWriteHalf};

pub(super) fn absolute_target(target: &str) -> Option<HostWithPort> {
    let uri = Uri::parse_http_request_target(target, false).ok()?;
    plain_address(&uri)
}

fn plain_address(uri: &Uri) -> Option<HostWithPort> {
    if !matches!(uri.scheme_str(), Some("http" | "ws")) || uri.userinfo().is_some() {
        return None;
    }
    let address = uri.host_with_opt_port()?.into_host_with_port_or(80);
    (address.port != 0).then_some(address)
}

fn handshake(head: Vec<u8>, host: &str, port: u16) -> Option<Vec<u8>> {
    let mut request = HeadParser::new()
        .with_max_headers(MAX_HEADER_COUNT)
        .parse_request(&head.into())
        .ok()?;
    let headers = request.headers();
    let target = headers.typed_get::<Host>()?.0.into_host_with_port_or(80);
    if request.version() != Version::HTTP_11
        || !crate::mirror::is_websocket_request(&request)
        || (request.uri().scheme().is_some() && plain_address(request.uri())? != target)
        || normalize_tunnel_host(&target.host.to_string()) != host
        || target.port != port
        || headers.typed_get::<SecWebSocketVersion>() != Some(SecWebSocketVersion::V13)
        || headers.typed_get::<SecWebSocketKey>().is_none()
        || headers.contains_key(header::TRANSFER_ENCODING)
        || (headers.contains_key(header::CONTENT_LENGTH)
            && headers.typed_get::<ContentLength>() != Some(ContentLength(0)))
    {
        return None;
    }
    // 目标已由 CONNECT 或绝对地址确定。只向源站发路径与查询参数，剥离代理凭证。
    request.extensions().insert(RequestTargetForm::Origin);
    request.headers_mut().remove(header::PROXY_AUTHORIZATION);
    request.headers_mut().remove(header::PROXY_CONNECTION);
    Some(encode_request(&request).ok()?.to_vec())
}

pub(super) async fn serve(
    (mut reader, mut writer): (BufReader<OwnedReadHalf>, OwnedWriteHalf),
    request_line: Option<Vec<u8>>,
    connector: Arc<EgressConnector>,
    port: u16,
    guard: &ActiveTunnelGuard,
    cancel: &CancellationToken,
    deadline: tokio::time::Instant,
) -> Result<()> {
    let mut head = match request_line {
        Some(line) => line,
        None => {
            match read_line_limited(&mut reader, MAX_REQUEST_LINE_BYTES, deadline, cancel).await? {
                ReadLineOutcome::Line(line) => line,
                ReadLineOutcome::Eof => return Ok(()),
            }
        }
    };
    read_headers_until_empty(&mut reader, deadline, cancel, head.len(), Some(&mut head)).await?;
    let Some(head) = handshake(head, &guard.host, port) else {
        return write_all_bounded(
            &mut writer,
            b"HTTP/1.1 400 Bad Request\r\nconnection: close\r\n\r\n",
            cancel,
        )
        .await;
    };
    let route = tokio::select! {
        biased;
        () = cancel.cancelled() => return Ok(()),
        result = connector.connect_raw_route(&guard.host, port) => result,
    };
    let established = match route {
        Ok(route) => route,
        Err(e) => {
            let _ = write_all_bounded(
                &mut writer,
                b"HTTP/1.1 502 Bad Gateway\r\nconnection: close\r\n\r\n",
                cancel,
            )
            .await;
            return Err(e);
        }
    };
    if let Some(edge) = established.edge {
        guard.set_edge(&connector, edge, cancel);
    }
    let client = reunite(reader, writer, head)?;
    tokio::select! {
        biased;
        () = cancel.cancelled() => Ok(()),
        result = crate::mirror::relay_plain_websocket(Box::new(client), established.value) => result,
    }
}

#[cfg(test)]
mod tests;
