//! Cloudflare 公开网段表与候选抽样。
//!
//! 网段来自 Cloudflare 官方公布的列表（https://www.cloudflare.com/ips-v4 、 /ips-v6），
//! 属于公开信息，可以内置。这里只做归属判断、投毒检查和随机抽样，不含任何自有节点。

use rama::tls::boring::core::rand::rand_bytes;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};

/// 把点分 IPv4 拼成 u32（编译期）
const fn v4(a: u8, b: u8, c: u8, d: u8) -> u32 {
    ((a as u32) << 24) | ((b as u32) << 16) | ((c as u32) << 8) | (d as u32)
}

/// 把 IPv6 的前 4 个 16 位段拼成 u128（编译期），后面补零
const fn v6(a: u16, b: u16, c: u16, d: u16) -> u128 {
    ((a as u128) << 112) | ((b as u128) << 96) | ((c as u128) << 80) | ((d as u128) << 64)
}

/// Cloudflare 公布的 IPv4 网段：(网络号, 前缀长)
pub const CF_V4: &[(u32, u8)] = &[
    (v4(173, 245, 48, 0), 20),
    (v4(103, 21, 244, 0), 22),
    (v4(103, 22, 200, 0), 22),
    (v4(103, 31, 4, 0), 22),
    (v4(141, 101, 64, 0), 18),
    (v4(108, 162, 192, 0), 18),
    (v4(190, 93, 240, 0), 20),
    (v4(188, 114, 96, 0), 20),
    (v4(197, 234, 240, 0), 22),
    (v4(198, 41, 128, 0), 17),
    (v4(162, 158, 0, 0), 15),
    (v4(104, 16, 0, 0), 13),
    (v4(104, 24, 0, 0), 14),
    (v4(172, 64, 0, 0), 13),
    (v4(131, 0, 72, 0), 22),
];

/// Cloudflare 公布的 IPv6 网段：(网络号, 前缀长)
pub const CF_V6: &[(u128, u8)] = &[
    (v6(0x2400, 0xcb00, 0, 0), 32),
    (v6(0x2606, 0x4700, 0, 0), 32),
    (v6(0x2803, 0xf800, 0, 0), 32),
    (v6(0x2405, 0xb500, 0, 0), 32),
    (v6(0x2405, 0x8100, 0, 0), 32),
    (v6(0x2a06, 0x98c0, 0, 0), 29),
    (v6(0x2c0f, 0xf248, 0, 0), 32),
];

/// 抽样时跳过的 IPv4 网段：104.16.0.0/15 是 Cloudflare 自家资产段，实测不服务其他 zone，
/// 握手会被拒，白白浪费一次探测额度
pub const SKIP_V4: &[(u32, u8)] = &[(v4(104, 16, 0, 0), 15)];

fn v4_mask(prefix: u8) -> u32 {
    if prefix == 0 {
        0
    } else {
        u32::MAX << (32 - prefix as u32)
    }
}

fn v6_mask(prefix: u8) -> u128 {
    if prefix == 0 {
        0
    } else {
        u128::MAX << (128 - prefix as u32)
    }
}

fn v4_in(ip: Ipv4Addr, ranges: &[(u32, u8)]) -> bool {
    let bits = u32::from(ip);
    ranges
        .iter()
        .any(|(net, prefix)| bits & v4_mask(*prefix) == *net)
}

fn v6_in(ip: Ipv6Addr, ranges: &[(u128, u8)]) -> bool {
    let bits = u128::from(ip);
    ranges
        .iter()
        .any(|(net, prefix)| bits & v6_mask(*prefix) == *net)
}

/// 地址是否落在 Cloudflare 公布的网段里
pub fn is_cloudflare(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(ip) => v4_in(ip, CF_V4),
        IpAddr::V6(ip) => v6_in(ip, CF_V6),
    }
}

/// 地址是否落在抽样跳过表里（只对 IPv4 有跳过表）
pub fn is_skipped(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(ip) => v4_in(ip, SKIP_V4),
        IpAddr::V6(_) => false,
    }
}

/// 投毒检查：答案非空且全部落在 Cloudflare 网段。国内部分解析器会给 Cloudflare 域名
/// 塞 Twitter/Facebook 段的假地址，这里一刀切。
pub fn all_cloudflare(ips: &[IpAddr]) -> bool {
    !ips.is_empty() && ips.iter().all(|ip| is_cloudflare(*ip))
}

/// 取一个 [0, bound) 的随机数（bound > 0）
fn random_below(bound: u64) -> Option<u64> {
    let mut buf = [0u8; 8];
    rand_bytes(&mut buf).ok()?;
    Some(u64::from_le_bytes(buf) % bound)
}

/// 按网段大小加权随机抽 `n` 个 IPv4：每个 /24 最多一个，主机位取 [1, 254]，
/// 跳过 `SKIP_V4`。抽不满（n 过大或随机数源故障）就返回已有的。
pub fn sample_v4_one_per_24(n: usize) -> Vec<IpAddr> {
    // 每个网段含多少个 /24
    let weights: Vec<u64> = CF_V4
        .iter()
        .map(|(_, prefix)| 1u64 << (24u32.saturating_sub(*prefix as u32)))
        .collect();
    let total: u64 = weights.iter().sum();
    let mut seen_24: Vec<u32> = Vec::with_capacity(n);
    let mut out = Vec::with_capacity(n);
    // 拒绝采样有上限，避免 n 过大时死循环
    let mut attempts = 0usize;
    while out.len() < n && attempts < n * 16 {
        attempts += 1;
        let Some(mut pick) = random_below(total) else {
            break;
        };
        let mut index = 0usize;
        for (i, weight) in weights.iter().enumerate() {
            if pick < *weight {
                index = i;
                break;
            }
            pick -= *weight;
        }
        let (net, _) = CF_V4[index];
        let subnet = net + ((pick as u32) << 8);
        if seen_24.contains(&subnet) {
            continue;
        }
        let Some(host) = random_below(254) else { break };
        let host = 1 + host as u32;
        let ip = Ipv4Addr::from(subnet | host);
        if v4_in(ip, SKIP_V4) {
            continue;
        }
        seen_24.push(subnet);
        out.push(IpAddr::V4(ip));
    }
    out
}

/// 随机抽 `n` 个服务共享池站点的 IPv6（互不相同）。只在 CF 给代理站点用的段里抽：
/// - `2606:4700:3030::/48`～`3037::/48`，接口标识形如对应的 IPv4 共享池地址
///   （`::6815:xxxx` = 104.21.x.x、`::ac43:xxxx` = 172.67.x.x）；
/// - `2606:4700::/64` 里的 `::6812:0`～`::681f:ffff`（104.18～104.31，跳过自家资产段）。
///
/// 在整个公布网段里随机抽的地址多半没有路由（2026-11 实测 TCP 超时），这些共享池地址有机会服务开启代理的站点
pub fn sample_v6(n: usize) -> Vec<IpAddr> {
    const PREFIX: u128 = v6(0x2606, 0x4700, 0, 0);
    let mut out = Vec::with_capacity(n);
    let mut attempts = 0usize;
    while out.len() < n && attempts < n * 16 {
        attempts += 1;
        let mut bytes = [0u8; 4];
        if rand_bytes(&mut bytes).is_err() {
            break;
        }
        let low = u16::from_be_bytes([bytes[2], bytes[3]]).max(1) as u128;
        let addr = if bytes[0] % 3 == 0 {
            let high = 0x6812 + (bytes[1] % 14) as u128;
            PREFIX | (high << 16) | low
        } else {
            let net = 0x3030 + (bytes[1] % 8) as u128;
            let high: u128 = if bytes[0] & 1 == 0 { 0x6815 } else { 0xac43 };
            PREFIX | (net << 80) | (high << 16) | low
        };
        let ip = IpAddr::V6(Ipv6Addr::from(addr));
        if !out.contains(&ip) {
            out.push(ip);
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ip(text: &str) -> IpAddr {
        text.parse().unwrap()
    }

    #[test]
    fn cloudflare_v4_boundaries() {
        assert!(is_cloudflare(ip("104.16.0.0")));
        assert!(is_cloudflare(ip("104.23.255.255")));
        assert!(is_cloudflare(ip("104.24.0.0")));
        assert!(is_cloudflare(ip("104.27.255.255")));
        assert!(!is_cloudflare(ip("104.28.0.0")));
        assert!(is_cloudflare(ip("172.64.0.1")));
        assert!(is_cloudflare(ip("172.71.255.255")));
        assert!(!is_cloudflare(ip("172.72.0.0")));
        assert!(is_cloudflare(ip("162.159.0.1")));
        assert!(is_cloudflare(ip("198.41.128.1")));
        assert!(!is_cloudflare(ip("198.41.127.255")));
        assert!(!is_cloudflare(ip("8.8.8.8")));
        assert!(!is_cloudflare(ip("1.1.1.1")));
    }

    #[test]
    fn cloudflare_v6_boundaries() {
        assert!(is_cloudflare(ip("2606:4700::1")));
        assert!(is_cloudflare(ip("2606:4700:ffff:ffff:ffff:ffff:ffff:ffff")));
        assert!(!is_cloudflare(ip("2606:4701::1")));
        assert!(is_cloudflare(ip("2a06:98c0::1")));
        assert!(is_cloudflare(ip("2a06:98c7:ffff::1")));
        assert!(!is_cloudflare(ip("2a06:98c8::1")));
        assert!(!is_cloudflare(ip("2001:4860:4860::8888")));
    }

    #[test]
    fn skip_table_covers_only_104_16_slash_15() {
        assert!(is_skipped(ip("104.16.1.1")));
        assert!(is_skipped(ip("104.17.255.254")));
        assert!(!is_skipped(ip("104.18.0.1")));
        assert!(!is_skipped(ip("104.21.58.192")));
        assert!(!is_skipped(ip("2606:4700::1")));
    }

    #[test]
    fn poison_check_requires_non_empty_all_cloudflare() {
        assert!(!all_cloudflare(&[]));
        assert!(all_cloudflare(&[ip("104.21.58.192"), ip("2606:4700::1")]));
        assert!(!all_cloudflare(&[ip("104.21.58.192"), ip("31.13.94.36")]));
    }

    #[test]
    fn v4_samples_are_distinct_cloudflare_and_not_skipped() {
        let ips = sample_v4_one_per_24(12);
        assert_eq!(ips.len(), 12);
        let mut subnets: Vec<u32> = ips
            .iter()
            .map(|ip| match ip {
                IpAddr::V4(v4) => u32::from(*v4) & 0xffff_ff00,
                _ => panic!("expected v4"),
            })
            .collect();
        subnets.sort_unstable();
        subnets.dedup();
        assert_eq!(subnets.len(), 12);
        for ip in &ips {
            assert!(is_cloudflare(*ip), "{} not in CF", ip);
            assert!(!is_skipped(*ip), "{} in skip table", ip);
            let IpAddr::V4(v4) = ip else { unreachable!() };
            let host = v4.octets()[3];
            assert!((1..=254).contains(&host));
        }
    }

    #[test]
    fn v6_samples_are_distinct_serving_cloudflare_addresses() {
        let ips = sample_v6(8);
        assert_eq!(ips.len(), 8);
        let mut sorted = ips.clone();
        sorted.sort_unstable();
        sorted.dedup();
        assert_eq!(sorted.len(), 8);
        for ip in &ips {
            assert!(is_cloudflare(*ip), "{} not in CF", ip);
            let IpAddr::V6(v6) = ip else {
                panic!("expected v6")
            };
            let s = v6.segments();
            assert_eq!(&s[..2], &[0x2606, 0x4700]);
            assert_eq!(&s[3..6], &[0, 0, 0]);
            match s[2] {
                0 => assert!((0x6812..=0x681f).contains(&s[6]), "{}", ip),
                0x3030..=0x3037 => assert!(s[6] == 0x6815 || s[6] == 0xac43, "{}", ip),
                other => panic!("unexpected /48 {:x} in {}", other, ip),
            }
            assert_ne!(s[7], 0);
        }
    }
}
