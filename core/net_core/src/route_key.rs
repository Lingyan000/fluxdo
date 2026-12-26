//! 在系统通知和前台恢复时读取实际选路。只比较同一进程内的结果，不保存或上报地址。

use std::{
    hash::{BuildHasher, RandomState},
    io,
    net::{IpAddr, Ipv4Addr, Ipv6Addr, UdpSocket},
    sync::LazyLock,
};

/// UDP connect 只让内核选择源地址，不发数据包，不依赖 DNS 和当前核心的连接池。
/// 双栈均无路由或采样失败时返回未知，不能据此断言设备已断网。
pub fn network_route_key() -> Option<i64> {
    route_key(ipv4_source(), crate::ipv6_probe::source_address())
}

fn ipv4_source() -> io::Result<Option<Ipv4Addr>> {
    let socket = UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 0))?;
    socket.connect("8.8.8.8:53")?;
    Ok(match socket.local_addr()?.ip() {
        IpAddr::V4(ip) if !ip.is_unspecified() && !ip.is_loopback() && !ip.is_link_local() => {
            Some(ip)
        }
        _ => None,
    })
}

// 确认单栈可用时仍能比较。其他错误（如临时耗尽套接字）不能视为丢失某条路由。
fn sampled<T>(value: io::Result<Option<T>>) -> io::Result<Option<T>> {
    match value {
        Err(error)
            if crate::error::is_route_unreachable(&error)
                || error.kind() == io::ErrorKind::Unsupported =>
        {
            Ok(None)
        }
        other => other,
    }
}

fn route_key(
    ipv4: io::Result<Option<Ipv4Addr>>,
    ipv6: io::Result<Option<Ipv6Addr>>,
) -> Option<i64> {
    static HASHER: LazyLock<RandomState> = LazyLock::new(RandomState::new);
    let v4 = sampled(ipv4).ok()?;
    // 仅比较 IPv6 的前 64 位，隐私地址后缀轮换不应触发整网重置。
    let v6 = sampled(ipv6).ok()?.map(|ip| ip.to_bits() >> 64);
    (v4.is_some() || v6.is_some()).then(|| HASHER.hash_one((v4, v6)) as i64)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn compares_both_routes_without_tracking_temporary_ipv6_suffixes() {
        let key = |v4: &str, v6: &str| {
            route_key(Ok(Some(v4.parse().unwrap())), Ok(Some(v6.parse().unwrap()))).unwrap()
        };
        let base = key("192.0.2.3", "2001:db8:1:2::1");
        assert_eq!(base, key("192.0.2.3", "2001:db8:1:2:abcd::2"));
        assert_ne!(base, key("192.0.2.4", "2001:db8:1:2::1"));
        assert_ne!(base, key("192.0.2.3", "2001:db8:1:3::1"));
    }

    #[test]
    fn single_stack_is_usable_but_missing_or_failed_samples_are_unknown() {
        let v4 = Some(Ipv4Addr::new(192, 0, 2, 3));
        let v6 = Some("2001:db8::1".parse().unwrap());
        let missing = io::ErrorKind::NetworkUnreachable;
        let only_v4 = route_key(Ok(v4), Err(missing.into())).unwrap();
        assert_eq!(Some(only_v4), route_key(Ok(v4), Ok(None)));
        assert_ne!(only_v4, route_key(Err(missing.into()), Ok(v6)).unwrap());
        assert_ne!(only_v4, route_key(Ok(v4), Ok(v6)).unwrap());
        assert_eq!(route_key(Ok(None), Err(missing.into())), None);
        assert_eq!(
            route_key(Ok(v4), Err(io::ErrorKind::PermissionDenied.into())),
            None
        );
        assert_eq!(
            route_key(Err(io::ErrorKind::OutOfMemory.into()), Ok(v6)),
            None
        );
    }
}
