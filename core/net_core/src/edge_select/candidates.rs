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
// 容忍数天服务中断，同时给来源不可用后的旧拓扑设定上限。见 docs/edge-select.md §Atlas 接口。
const ATLAS_MAX_AGE: Duration = Duration::from_secs(7 * 24 * 60 * 60);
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
    table: Option<(Instant, Vec<IpAddr>)>,
    refresh_at: Option<Instant>,
}

impl AtlasCache {
    pub(super) fn ips_at(&self, now: Instant) -> &[IpAddr] {
        self.table
            .as_ref()
            .filter(|(fetched, _)| now.duration_since(*fetched) < ATLAS_MAX_AGE)
            .map_or(&[], |(_, ips)| ips)
    }

    pub(super) fn store(&mut self, now: Instant, ttl: Duration, ips: Vec<IpAddr>) {
        self.table = Some((now, ips));
        self.refresh_at = Some(now + ttl);
    }

    fn back_off(&mut self, now: Instant, delay: Duration) {
        self.refresh_at = Some(now + delay);
    }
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
        cache.back_off(Instant::now(), Duration::from_secs(seconds));
        return;
    }
    if response.status().as_u16() != 200 {
        return;
    }
    let Ok(body) = read_body(response.into_body(), ATLAS_MAX_BODY).await else {
        return;
    };
    if let Some((ttl, ips)) = parse_atlas(&body) {
        cache.store(Instant::now(), ttl, ips);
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
        atlas.ips_at(Instant::now()),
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
    let mut candidates = sticky
        .into_iter()
        .filter(|ip| (family.ipv6 || ip.is_ipv4()) && seen.insert(*ip))
        .collect::<Vec<_>>();
    let ordered = |mut ips: Vec<IpAddr>| {
        ips.retain(|ip| family.ipv6 || ip.is_ipv4());
        if family.prefer_v6() {
            ips = crate::egress::order_families(ips, None, crate::IpPreference::PreferIpv6);
        }
        ips
    };
    let mut atlas = ordered(atlas.to_vec());
    atlas.truncate(ATLAS_MAX_CANDIDATES);
    let mut sources = [
        atlas,
        ordered(vendor),
        ordered(community),
        ordered(random.into_iter().collect()),
    ]
    .map(Vec::into_iter);
    // 每轮每源补一个唯一地址，空来源或重复地址把位置留给仍有候选的来源。
    while candidates.len() < MAX_CANDIDATES {
        let before = candidates.len();
        for source in &mut sources {
            if let Some(ip) = source.find(|ip| seen.insert(*ip)) {
                candidates.push(ip);
                if candidates.len() == MAX_CANDIDATES {
                    break;
                }
            }
        }
        if candidates.len() == before {
            break;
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
    fn atlas_table_defaults_and_limits_match_the_wire_format() {
        assert_eq!(parse_atlas(b"{}"), Some((Duration::from_secs(120), vec![])));
        let v4: Vec<_> = (1..=12).map(|n| format!("104.18.1.{n}")).collect();
        let v6: Vec<_> = (1..=12).map(|n| format!("2606:4700::{n}")).collect();
        let body = serde_json::json!({"ttl": u64::MAX, "routes": [{"v4": v6, "v6": v4}]});
        let (ttl, ips) = parse_atlas(body.to_string().as_bytes()).unwrap();
        assert_eq!(ttl, Duration::from_secs(86400));
        assert_eq!(ips.iter().filter(|ip| ip.is_ipv4()).count(), 10);
        assert_eq!(ips.iter().filter(|ip| ip.is_ipv6()).count(), 10);
        assert!(parse_atlas(br#"{"routes":[{"v4":null}]}"#).is_none());
    }

    /// 拉表走普通出站客户端，不为它单独隔离日志。自建服务可能把访问凭证放在地址的
    /// 路径或查询参数里，这里用本地真实 TLS 服务走完成功、429、非 200 和连不上四种情况，
    /// 确认按生产过滤规则能离开核心的日志里没有这两部分。主机名和其他连接目标一样会
    /// 出现在建连日志里，顺带用来确认日志确实截到了。
    #[tokio::test]
    async fn atlas_fetch_keeps_url_path_and_query_out_of_logs() {
        use rama::net::{address::Host, tls::ApplicationProtocol};
        use rama::tls::boring::core::{
            pkey::PKey,
            ssl::{SslAcceptor, SslMethod},
            tokio::accept,
            x509::X509,
        };
        use rama::tls::client::TlsClientConfig;
        use std::sync::{Arc, Mutex};
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tracing_subscriber::prelude::*;

        const SECRET_PATH: &str = "PRIVATE-PATH-EXAMPLE";
        const SECRET_QUERY: &str = "private-query-key";

        #[derive(Clone, Default)]
        struct Logs(Arc<Mutex<Vec<u8>>>);
        impl std::io::Write for Logs {
            fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
                self.0.lock().unwrap().extend_from_slice(bytes);
                Ok(bytes.len())
            }

            fn flush(&mut self) -> std::io::Result<()> {
                Ok(())
            }
        }
        // 测试运行时是单线程的，客户端派生的建连任务也在本线程，都会落进这个订阅者。
        let logs = Logs::default();
        let _capture = tracing::subscriber::set_default(
            tracing_subscriber::registry()
                .with(crate::log::logging_filter())
                .with(
                    tracing_subscriber::fmt::layer()
                        .with_ansi(false)
                        .with_writer({
                            let logs = logs.clone();
                            move || logs.clone()
                        }),
                ),
        );

        let (chain, key) = rama_crypto::cert::generate_server_auth(
            rama_crypto::cert::GeneratedServerAuthConfig::generated_ca_for(
                rama::net::address::Domain::from_static("localhost"),
            ),
        )
        .unwrap();
        let mut trust = TlsClientConfig::new()
            .with_server_name(Host::from_static("localhost"))
            .try_with_server_trust_anchors([chain.last().unwrap().clone()])
            .unwrap();
        trust.set_alpn([ApplicationProtocol::HTTP_11].into_iter().collect());
        let mut acceptor = SslAcceptor::mozilla_intermediate_v5(SslMethod::tls()).unwrap();
        acceptor
            .set_certificate(&X509::from_der(chain[0].as_ref()).unwrap())
            .unwrap();
        acceptor
            .set_private_key(&PKey::private_key_from_der(key.secret_der()).unwrap())
            .unwrap();
        acceptor.set_alpn_select_callback(|_, _| Ok(b"http/1.1"));
        let acceptor = Arc::new(acceptor.build());
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let (seen, mut requests) = tokio::sync::mpsc::unbounded_channel();
        let server = tokio::spawn(async move {
            while let Ok((socket, _)) = listener.accept().await {
                let acceptor = acceptor.clone();
                let seen = seen.clone();
                tokio::spawn(async move {
                    let Ok(mut io) = accept(&acceptor, socket).await else {
                        return;
                    };
                    let mut buf = Vec::new();
                    let mut chunk = [0u8; 1024];
                    loop {
                        while !buf.windows(4).any(|w| w == b"\r\n\r\n") {
                            match io.read(&mut chunk).await {
                                Ok(n) if n > 0 => buf.extend_from_slice(&chunk[..n]),
                                _ => return,
                            }
                        }
                        let end = buf.windows(4).position(|w| w == b"\r\n\r\n").unwrap() + 4;
                        let head = String::from_utf8_lossy(&buf[..end]).into_owned();
                        buf.drain(..end);
                        let target = head.split_whitespace().nth(1).unwrap_or_default();
                        let response = if target.contains("/ok/") {
                            let body = r#"{"routes":[{"v4":["104.18.1.2"]}]}"#;
                            format!(
                                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n{body}",
                                body.len()
                            )
                        } else if target.contains("/busy/") {
                            "HTTP/1.1 429 Too Many Requests\r\nRetry-After: 120\r\nContent-Length: 0\r\n\r\n".into()
                        } else {
                            "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".into()
                        };
                        let _ = seen.send(target.to_owned());
                        if io.write_all(response.as_bytes()).await.is_err() {
                            return;
                        }
                        let _ = io.flush().await;
                    }
                });
            }
        });
        let closed_port = {
            let closed = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            closed.local_addr().unwrap().port()
        };

        let client = crate::client::HttpEgressClient::new(
            Arc::new(crate::egress::EgressConnector::new(
                None,
                None,
                None,
                None,
                Duration::from_secs(5),
            )),
            None,
        );
        *client.test_tls.lock() = Some(trust);
        let url = |port: u16, kind: &str| -> Uri {
            format!("https://localhost:{port}/{SECRET_PATH}/{kind}/v1/routes?key={SECRET_QUERY}")
                .parse()
                .unwrap()
        };

        let mut ok = AtlasCache::default();
        refresh_atlas(&client, &url(port, "ok"), &mut ok).await;
        assert_eq!(ok.ips_at(Instant::now()), &[ip("104.18.1.2")]);

        let mut busy = AtlasCache::default();
        refresh_atlas(&client, &url(port, "busy"), &mut busy).await;
        assert!(busy.refresh_at.is_some() && busy.ips_at(Instant::now()).is_empty());

        for (port, kind) in [(port, "missing"), (closed_port, "ok")] {
            let mut failed = AtlasCache::default();
            refresh_atlas(&client, &url(port, kind), &mut failed).await;
            assert!(failed.refresh_at.is_none() && failed.ips_at(Instant::now()).is_empty());
        }

        server.abort();
        for kind in ["ok", "busy", "missing"] {
            // 请求确实带着完整的路径和查询参数发了出去。
            assert_eq!(
                requests.recv().await.unwrap(),
                format!("/{SECRET_PATH}/{kind}/v1/routes?key={SECRET_QUERY}")
            );
        }
        let logs = String::from_utf8_lossy(&logs.0.lock().unwrap()).into_owned();
        assert!(logs.contains("localhost"), "没有截到建连日志：{logs}");
        for secret in [SECRET_PATH, SECRET_QUERY] {
            assert!(!logs.contains(secret), "{logs}");
        }
    }

    #[test]
    fn atlas_stale_limit_uses_last_success_despite_retry_after() {
        let mut cache = AtlasCache::default();
        let fetched = Instant::now();
        let node = ip("104.18.1.1");
        let ttl = Duration::from_secs(120);
        cache.store(fetched, ttl, vec![node]);
        assert_eq!(cache.refresh_at, Some(fetched + ttl));

        let expired = fetched + ATLAS_MAX_AGE;
        let still_usable = expired - Duration::from_secs(1);
        cache.back_off(still_usable, Duration::from_secs(600));
        assert!(cache.refresh_at.unwrap() > expired);
        assert_eq!(cache.ips_at(still_usable), &[node]);
        assert!(cache.ips_at(expired).is_empty());

        cache.store(expired, ttl, vec![node]);
        assert_eq!(cache.ips_at(expired), &[node]);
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

    #[tokio::test]
    async fn slow_or_unreachable_atlas_cannot_block_fast_candidates_from_other_sources() {
        use super::super::race::{self, ProbeFailure};

        let atlas: Vec<_> = (1..=10)
            .flat_map(|n| [ip(&format!("2606:4700::{n}")), ip(&format!("104.18.0.{n}"))])
            .collect();
        let sticky = ip("104.18.1.1");
        let vendor = ip("104.18.1.2");
        let community = ip("104.18.1.3");
        let sampled = ip("104.18.1.4");
        let family = Family {
            preference: crate::IpPreference::Auto,
            ipv6: true,
        };
        let candidates = assemble(
            Some(sticky),
            &atlas,
            vec![vendor],
            vec![community],
            [sampled],
            family,
        );
        assert_eq!(
            &candidates[..5],
            &[sticky, atlas[0], vendor, community, sampled]
        );
        for slow in [false, true] {
            let result = tokio::time::timeout(
                Duration::from_secs(3),
                race::run(candidates.clone(), family, |ip, _| {
                    let from_atlas = atlas.contains(&ip);
                    async move {
                        if ip == community {
                            let rtt = Duration::from_millis(20);
                            tokio::time::sleep(rtt).await;
                            Ok(rtt)
                        } else if from_atlas {
                            if slow {
                                std::future::pending().await
                            } else {
                                Err(ProbeFailure::Offline)
                            }
                        } else {
                            Err(ProbeFailure::Rejected)
                        }
                    }
                }),
            )
            .await
            .expect("其他来源应在四秒预算耗尽前胜出");
            assert_eq!(result.winner, Some((community, Duration::from_millis(20))));
        }
    }
}
