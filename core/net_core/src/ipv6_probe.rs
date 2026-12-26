//! 当前网络的 IPv6 路由状态，供 DNS、TCP 和 QUIC 共用。
use std::{
    io,
    net::{IpAddr, Ipv6Addr, SocketAddr, UdpSocket},
    time::{Duration, Instant},
};

use parking_lot::Mutex;
use tracing::{debug, info};

#[derive(Default)]
struct State {
    generation: u64,
    unreachable: bool,
    probe: Option<(Instant, bool)>,
}

#[derive(Default)]
pub(crate) struct Ipv6Route {
    state: Mutex<State>,
    #[cfg(test)]
    test_result: Mutex<Option<bool>>,
}

/// 公网路由探测只约束非回环 IPv6，IPv4 与 ::1 均可独立使用。
pub(crate) fn requires_ipv6_route(ip: IpAddr) -> bool {
    ip.is_ipv6() && !ip.is_loopback()
}

pub(crate) fn filter_unavailable_ips(ips: &mut Vec<IpAddr>) {
    if ips.iter().any(|ip| !requires_ipv6_route(*ip)) {
        ips.retain(|ip| !requires_ipv6_route(*ip));
    }
}

impl Ipv6Route {
    pub fn permits(
        &self,
        ip: IpAddr,
        has_alternative: bool,
        preference: crate::IpPreference,
    ) -> bool {
        !has_alternative
            || !requires_ipv6_route(ip)
            || preference == crate::IpPreference::PreferIpv6
            || self.available()
    }

    pub fn filter_ips(&self, ips: &mut Vec<IpAddr>, preference: crate::IpPreference) {
        if preference != crate::IpPreference::PreferIpv6
            && ips.iter().any(|ip| requires_ipv6_route(*ip))
            && !self.available()
        {
            filter_unavailable_ips(ips);
        }
    }

    pub fn generation(&self) -> u64 {
        self.state.lock().generation
    }

    pub fn reset(&self) {
        let mut state = self.state.lock();
        *state = State {
            generation: state.generation.wrapping_add(1),
            ..State::default()
        };
    }

    pub fn available(&self) -> bool {
        let mut state = self.state.lock();
        if state.unreachable {
            return false;
        }
        if let Some((at, result)) = state.probe
            && at.elapsed() < Duration::from_secs(2)
        {
            return result;
        }
        #[cfg(test)]
        let result = self.test_result.lock().unwrap_or(true);
        #[cfg(not(test))]
        let result = source_address().is_ok_and(|ip| ip.is_some());
        state.probe = Some((Instant::now(), result));
        result
    }

    #[cfg(test)]
    pub fn set_test_result(&self, result: bool) {
        *self.test_result.lock() = Some(result);
    }

    pub fn record_error(
        &self,
        ip: IpAddr,
        error: &(dyn std::error::Error + 'static),
        generation: u64,
    ) -> bool {
        if !requires_ipv6_route(ip) || !crate::error::is_route_unreachable(error) {
            return false;
        }
        let mut state = self.state.lock();
        if state.generation == generation && !state.unreachable {
            state.unreachable = true;
            info!("IPv6 route unreachable on network generation {generation}: {error}");
        } else {
            debug!("IPv6 route unavailable on generation {generation}: {error}");
        }
        true
    }
}

fn usable_source(ip: Ipv6Addr) -> bool {
    !ip.is_unspecified()
        && !ip.is_loopback()
        && !ip.is_unicast_link_local()
        && ip.segments()[..2] != [0x2001, 0]
}

/// QUIC 驱动可能将内核拒绝的 UDP 包作为丢包重传。握手前核对实际目的地址的路由，
/// 只将确定的不可达错误交给竞速器，其余情况仍由 QUIC 驱动处理。
pub(crate) fn check_quic_route(addr: SocketAddr) -> io::Result<()> {
    if requires_ipv6_route(addr.ip()) {
        let result = UdpSocket::bind("[::]:0").and_then(|socket| socket.connect(addr));
        if let Err(error) = result
            && crate::error::is_route_unreachable(&error)
        {
            return Err(error);
        }
    }
    Ok(())
}

// UDP connect 仅选择路由与源地址；不发送数据。
pub(crate) fn source_address() -> io::Result<Option<Ipv6Addr>> {
    let socket = UdpSocket::bind("[::]:0")?;
    socket.connect("[2001:4860:4860::8888]:53")?;
    Ok(match socket.local_addr()?.ip() {
        IpAddr::V6(ip) if usable_source(ip) => Some(ip),
        _ => None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn source_and_generation_boundaries() {
        for ip in ["::", "::1", "fe80::1", "febf::1", "2001:0:1234::1"] {
            assert!(!usable_source(ip.parse().unwrap()));
        }
        for ip in ["fd00::1", "2001:db8::1"] {
            assert!(usable_source(ip.parse().unwrap()));
        }
        let route = Ipv6Route::default();
        let ip = "2001:db8::1".parse().unwrap();
        let epoch = route.generation();
        route.set_test_result(false);
        assert!(!route.available());
        route.set_test_result(true);
        assert!(!route.available());
        route.reset();
        assert!(route.available());
        let error = io::Error::from(io::ErrorKind::NetworkUnreachable);
        route.record_error(ip, &error, epoch);
        assert!(route.available());
        let epoch = route.generation();
        assert!(!route.record_error("::1".parse().unwrap(), &error, epoch));
        assert!(!route.record_error(
            ip,
            &io::Error::from(io::ErrorKind::ConnectionRefused),
            epoch
        ));
        route.record_error(ip, &error, epoch);
        assert!(!route.available());
        route.reset();
        assert!(route.available());
    }
}
