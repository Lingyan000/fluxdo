//! 候选来源、Cloudflare 地址校验和 atlas 表缓存。

use std::{collections::HashSet, future::Future, net::IpAddr, time::Duration};

use hickory_proto::{
    op::{Message, ResponseCode},
    rr::{RData, RecordType},
};
use rama::futures::{StreamExt, stream::FuturesUnordered};
use rama::http::{Body, Request};
use rama::net::uri::Uri;
use serde::Deserialize;
use tokio::{sync::Semaphore, time::Instant};

use super::{Config, cfnet, race::Family};

const MAX_CANDIDATES: usize = 32;
const ATLAS_MAX_CANDIDATES: usize = 10;
const ATLAS_MAX_BODY: usize = 256 * 1024;
const GATHER_TIMEOUT: Duration = Duration::from_millis(4500);
const PUBLIC_TIMEOUT: Duration = Duration::from_secs(3);
const PUBLIC_CONCURRENCY: usize = 6;
const NEGATIVE_VOTES: usize = 3;
const PER_DOMAIN: usize = 4;
const VENDOR_LIMIT: usize = 10;
const COMMUNITY_LIMIT: usize = 4;

const VENDOR_DOMAINS: &[&str] = &[
    "www.visa.com.hk",
    "www.visa.com.sg",
    "www.visa.com.tw",
    "openai.com",
    "www.shopify.com",
    "www.digitalocean.com",
    "www.udemy.com",
    "icook.tw",
    "japan.com",
];
const COMMUNITY_DOMAINS: &[&str] = &[
    "cf.090227.xyz",
    "skk.moe",
    "cloudflare.182682.xyz",
    "cf.877774.xyz",
];

/// IP 字面量用于避免解析 DoH 服务本身，TLS 仍按系统信任链校验证书。
pub(super) const PUBLIC_DOH_ENDPOINTS: &[&str] = &[
    "https://1.12.12.12/dns-query",
    "https://120.53.53.53/dns-query",
    "https://223.5.5.5/dns-query",
    "https://223.6.6.6/dns-query",
    "https://101.226.4.6/dns-query",
    "https://1.1.1.1/dns-query",
    "https://1.0.0.1/dns-query",
    "https://8.8.8.8/dns-query",
    "https://8.8.4.4/dns-query",
    "https://9.9.9.9/dns-query",
    "https://149.112.112.112/dns-query",
    "https://208.67.222.222/dns-query",
    "https://94.140.14.14/dns-query",
    "https://185.222.222.222/dns-query",
];

#[derive(Clone, Default)]
pub(super) struct AtlasCache {
    ips: Vec<IpAddr>,
    refresh_at: Option<Instant>,
}

#[derive(Deserialize)]
struct AtlasTable {
    #[serde(default)]
    ttl: u64,
    #[serde(default)]
    routes: Vec<AtlasRoute>,
}

#[derive(Deserialize)]
struct AtlasRoute {
    #[serde(default)]
    v4: Vec<String>,
    #[serde(default)]
    v6: Vec<String>,
}

fn parse_atlas(body: &[u8]) -> Option<(Duration, Vec<IpAddr>)> {
    let table: AtlasTable = serde_json::from_slice(body).ok()?;
    let mut seen = HashSet::new();
    let mut family_counts = [0, 0];
    let ips = table
        .routes
        .into_iter()
        .flat_map(|route| route.v4.into_iter().chain(route.v6))
        .filter_map(|ip| ip.trim().parse().ok())
        .filter(|ip| cfnet::is_cloudflare(*ip) && !cfnet::is_skipped(*ip) && seen.insert(*ip))
        .filter(|ip| {
            let count = &mut family_counts[usize::from(ip.is_ipv6())];
            if *count >= ATLAS_MAX_CANDIDATES {
                return false;
            }
            *count += 1;
            true
        })
        .collect();
    // 只在内存里复用表，限制服务端 TTL 对下次刷新时间的影响。
    Some((Duration::from_secs(table.ttl.clamp(120, 86400)), ips))
}

async fn refresh_atlas(
    client: &crate::client::HttpEgressClient,
    url: &Uri,
    cache: &mut AtlasCache,
) {
    if cache.refresh_at.is_some_and(|at| at > Instant::now()) {
        return;
    }
    let Ok(request) = Request::builder()
        .uri(url.clone())
        .header("accept", "application/json")
        .body(Body::empty())
    else {
        return;
    };
    // 收集任务同时轮询多个来源，避免将 HTTP 建连的状态内联进整个收集任务。
    let Ok(response) = Box::pin(client.send(request, None, None)).await else {
        return;
    };
    if response.status().as_u16() == 429 {
        let seconds = response
            .headers()
            .get("retry-after")
            .and_then(|value| value.to_str().ok())
            .and_then(|value| value.parse::<u64>().ok())
            .unwrap_or(60)
            .clamp(60, 600);
        cache.refresh_at = Some(Instant::now() + Duration::from_secs(seconds));
        return;
    }
    if response.status().as_u16() != 200 {
        return;
    }
    let Ok(body) = read_body(response.into_body(), ATLAS_MAX_BODY).await else {
        return;
    };
    if let Some((ttl, ips)) = parse_atlas(&body) {
        *cache = AtlasCache {
            ips,
            refresh_at: Some(Instant::now() + ttl),
        };
    }
}

pub(super) async fn read_body(body: Body, limit: usize) -> Result<Vec<u8>, ()> {
    let mut data = body.into_data_stream();
    let mut bytes = Vec::new();
    while let Some(chunk) = data.next().await {
        let chunk = chunk.map_err(|_| ())?;
        if chunk.len() > limit - bytes.len() {
            return Err(());
        }
        bytes.extend_from_slice(&chunk);
    }
    Ok(bytes)
}

enum Answer {
    Accepted(Vec<IpAddr>),
    Negative,
    Rejected,
}

fn validate_answer(message: &Message, record_type: RecordType) -> Answer {
    let ips = message
        .answers()
        .iter()
        .filter_map(|record| match record.data() {
            Some(RData::A(ip)) => Some(IpAddr::V4(ip.0)),
            Some(RData::AAAA(ip)) => Some(IpAddr::V6(ip.0)),
            _ => None,
        })
        .collect::<Vec<_>>();
    match message.response_code() {
        ResponseCode::NoError if cfnet::all_cloudflare(&ips) => {
            let matching: Vec<_> = ips
                .into_iter()
                .filter(|ip| ip.is_ipv6() == (record_type == RecordType::AAAA))
                .collect();
            if matching.is_empty() {
                Answer::Negative
            } else {
                Answer::Accepted(matching)
            }
        }
        ResponseCode::NoError | ResponseCode::NXDomain if ips.is_empty() => Answer::Negative,
        _ => Answer::Rejected,
    }
}

async fn public_query<F, Fut>(record_type: RecordType, query: F) -> Vec<IpAddr>
where
    F: Fn(&'static str) -> Fut,
    Fut: Future<Output = Option<Message>>,
{
    let mut queries = FuturesUnordered::new();
    for &endpoint in PUBLIC_DOH_ENDPOINTS {
        queries.push(query(endpoint));
    }
    let mut negatives = 0;
    let deadline = Instant::now() + PUBLIC_TIMEOUT;
    while let Ok(Some(message)) = tokio::time::timeout_at(deadline, queries.next()).await {
        match message
            .as_ref()
            .map(|msg| validate_answer(msg, record_type))
        {
            Some(Answer::Accepted(ips)) => return ips,
            Some(Answer::Negative) => {
                negatives += 1;
                if negatives >= NEGATIVE_VOTES {
                    break;
                }
            }
            _ => {}
        }
    }
    Vec::new()
}

async fn resolve_domains(
    domains: &[&'static str],
    dns: &crate::dns::DnsResolver,
    family: Family,
    limit: usize,
    permits: &Semaphore,
    ips: &mut Vec<IpAddr>,
) {
    let mut results = FuturesUnordered::new();
    for &name in domains {
        results.push(resolve_domain(dns, permits, family, name));
    }
    while let Some(result) = results.next().await {
        for ip in result.into_iter().filter(|ip| !cfnet::is_skipped(*ip)) {
            if !ips.contains(&ip) {
                ips.push(ip);
            }
        }
        if ips.len() >= limit {
            ips.truncate(limit);
            break;
        }
    }
}

async fn resolve_domain(
    dns: &crate::dns::DnsResolver,
    permits: &Semaphore,
    family: Family,
    name: &'static str,
) -> Vec<IpAddr> {
    let _permit = permits.acquire().await.expect("信号量与收集任务同寿命");
    let query = |record_type| {
        public_query(record_type, move |endpoint: &'static str| {
            dns.edge_candidate_query(endpoint, name, record_type)
        })
    };
    let aaaa = async {
        if family.ipv6 {
            query(RecordType::AAAA).await
        } else {
            Vec::new()
        }
    };
    let (v4, v6) = tokio::join!(query(RecordType::A), aaaa);
    let order = if family.prefer_v6() {
        crate::IpPreference::PreferIpv6
    } else {
        crate::IpPreference::PreferIpv4
    };
    let mut ordered = crate::egress::order_families([v4, v6].concat(), None, order);
    ordered.truncate(PER_DOMAIN);
    ordered
}

pub(super) async fn gather(
    config: &Config,
    sticky: Option<IpAddr>,
    family: Family,
    client: &crate::client::HttpEgressClient,
    dns: &crate::dns::DnsResolver,
    atlas: &mut AtlasCache,
) -> Vec<IpAddr> {
    let mut vendor = Vec::new();
    let mut community = Vec::new();
    let permits = Semaphore::new(PUBLIC_CONCURRENCY);
    let atlas_task = async {
        if let Some(url) = &config.atlas_routes_url {
            refresh_atlas(client, url, atlas).await;
        }
    };
    let community_task = async {
        if config.community_domains {
            resolve_domains(
                COMMUNITY_DOMAINS,
                dns,
                family,
                COMMUNITY_LIMIT,
                &permits,
                &mut community,
            )
            .await;
        }
    };
    // 按源增量写入候选，收集超时后仍保留已经到达的结果。
    let _ = tokio::time::timeout(GATHER_TIMEOUT, async {
        tokio::join!(
            atlas_task,
            resolve_domains(
                VENDOR_DOMAINS,
                dns,
                family,
                VENDOR_LIMIT,
                &permits,
                &mut vendor
            ),
            community_task,
        );
    })
    .await;

    let v4 = cfnet::sample_v4_one_per_24(12);
    let v6 = if family.ipv6 {
        cfnet::sample_v6(if family.prefer_v6() { 8 } else { 4 })
    } else {
        Vec::new()
    };
    let random = if family.prefer_v6() {
        [v6, v4]
    } else {
        [v4, v6]
    };
    assemble(
        sticky,
        &atlas.ips,
        vendor,
        community,
        random.into_iter().flatten(),
        family,
    )
}

fn assemble(
    sticky: Option<IpAddr>,
    atlas: &[IpAddr],
    vendor: Vec<IpAddr>,
    community: Vec<IpAddr>,
    random: impl IntoIterator<Item = IpAddr>,
    family: Family,
) -> Vec<IpAddr> {
    let mut seen = HashSet::new();
    let atlas = atlas
        .iter()
        .copied()
        .filter(|ip| family.ipv6 || ip.is_ipv4())
        .take(ATLAS_MAX_CANDIDATES);
    let mut candidates = sticky
        .into_iter()
        .chain(atlas)
        .chain(vendor)
        .chain(community)
        .chain(random)
        .filter(|ip| (family.ipv6 || ip.is_ipv4()) && seen.insert(*ip))
        .take(MAX_CANDIDATES)
        .collect::<Vec<_>>();
    if family.prefer_v6() {
        // 地址族交错只调整起跑顺序，之前的赢家仍然最先复测。
        let first = candidates.first().copied().filter(|ip| Some(*ip) == sticky);
        candidates =
            crate::egress::order_families(candidates, None, crate::IpPreference::PreferIpv6);
        if let Some(first) = first {
            candidates.retain(|ip| *ip != first);
            candidates.insert(0, first);
        }
    }
    candidates
}

#[cfg(test)]
mod tests {
    use super::*;
    use hickory_proto::rr::{Name, Record};

    fn ip(text: &str) -> IpAddr {
        text.parse().unwrap()
    }

    fn answer(addresses: &[&str]) -> Message {
        let mut message = Message::new();
        for addr in addresses {
            let data = match ip(addr) {
                IpAddr::V4(ip) => RData::A(ip.into()),
                IpAddr::V6(ip) => RData::AAAA(ip.into()),
            };
            message.add_answer(Record::from_rdata(Name::root(), 60, data));
        }
        message
    }

    #[tokio::test]
    async fn resolver_race_discards_mixed_polluted_answers_and_accepts_clean_answers() {
        let clean = "8.8.8.8";
        let result = public_query(RecordType::A, |endpoint| async move {
            if endpoint.contains(clean) {
                tokio::task::yield_now().await;
                Some(answer(&["104.18.2.3"]))
            } else {
                Some(answer(&["104.18.2.3", "192.0.2.1"]))
            }
        })
        .await;
        assert_eq!(result, vec![ip("104.18.2.3")]);
    }

    #[tokio::test]
    async fn three_negative_votes_end_the_race() {
        let result = public_query(RecordType::AAAA, |endpoint| async move {
            if PUBLIC_DOH_ENDPOINTS[..3].contains(&endpoint) {
                Some(answer(&[]))
            } else {
                std::future::pending().await
            }
        })
        .await;
        assert!(result.is_empty());
    }

    #[test]
    fn atlas_table_keeps_valid_unique_addresses_and_ignores_ech() {
        let body = br#"{"ttl":321,"routes":[
            {"name":"example.com","v4":[" 104.18.1.1 ","104.16.1.1","192.0.2.1","invalid"],
             "v6":["2606:4700::1"],"ech":"ignored"},
            {"v4":["104.18.1.1","104.18.1.2"]}]}"#;
        assert_eq!(
            parse_atlas(body),
            Some((
                Duration::from_secs(321),
                vec![ip("104.18.1.1"), ip("2606:4700::1"), ip("104.18.1.2")]
            ))
        );
        assert!(parse_atlas(b"invalid").is_none());
    }

    #[test]
    fn candidates_respect_source_priority_dedup_limit_and_ipv6_route() {
        let v4 = |n| IpAddr::from([104, 18, 0, n]);
        let v6 = ip("2606:4700::1");
        let candidates = assemble(
            Some(v4(1)),
            &[v4(2), v6],
            vec![v4(2), v4(3)],
            vec![v4(4)],
            (5..=40).map(v4),
            Family {
                preference: crate::IpPreference::Auto,
                ipv6: false,
            },
        );
        assert_eq!(candidates, (1..=32).map(v4).collect::<Vec<_>>());
    }
}
