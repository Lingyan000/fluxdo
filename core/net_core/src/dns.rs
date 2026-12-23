//! DNS resolver with DOH and HTTPS record support for ECH config retrieval

use crate::client::HttpEgressClient;
use crate::ech_dns_policy::EchDnsPolicy;
use crate::egress::EgressConnector;
use crate::error::{NetError, Result};
use crate::{IpPreference, UpstreamProxyConfig, ipv6_probe::Ipv6Route};
use base64::Engine;
use base64::engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD};
use bytes::Bytes;
use hickory_proto::rr::rdata::HTTPS;
use parking_lot::Mutex as FlightMutex;
use parking_lot::RwLock;
use rama::futures::StreamExt as _;
use rama::http::{Body, Request, header};
use rama::net::uri::Uri;
use std::future::Future;
use std::pin::Pin;
use std::sync::atomic::{AtomicU64, Ordering};
use std::{
    collections::{HashMap, HashSet, VecDeque},
    net::IpAddr,
    sync::{Arc, OnceLock, Weak},
    time::Duration,
};
#[cfg(test)]
use tokio::sync::Mutex;
use tokio::sync::Mutex as AsyncMutex;
use tracing::{debug, info, warn};

type Flights = Arc<FlightMutex<HashMap<String, Arc<tokio::sync::watch::Sender<bool>>>>>;

/// 结果通知可在订阅前发生；查询 leader 被取消时也要清理并唤醒等待者。
struct FlightGuard {
    table: Flights,
    key: String,
    signal: Arc<tokio::sync::watch::Sender<bool>>,
}
impl Drop for FlightGuard {
    fn drop(&mut self) {
        let mut table = self.table.lock();
        if table
            .get(&self.key)
            .is_some_and(|v| Arc::ptr_eq(v, &self.signal))
        {
            table.remove(&self.key);
        }
        self.signal.send_replace(true);
    }
}

fn has_ipv4_answer(result: &Result<Option<hickory_proto::op::Message>>) -> bool {
    result
        .as_ref()
        .ok()
        .and_then(Option::as_ref)
        .is_some_and(|message| {
            message
                .answers()
                .iter()
                .any(|record| matches!(record.data(), Some(hickory_proto::rr::RData::A(_))))
        })
}

/// 一次 DoH GET 的响应。
/// DoH 服务器自身域名的备用 IP。
///
/// DoH 域名本身只能靠系统 DNS 解析；系统 DNS 被污染时它会被指到错误地址，DoH 整个
/// 不可用。配了备用 IP 就直接连这些地址（SNI 与证书校验的主机名仍是 DoH 域名），
/// 全部连不上才回到系统 DNS。
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct DohBootstrap {
    /// A / AAAA 查询用的 DoH 服务器
    pub server: Vec<IpAddr>,
    /// ECH 配置查询用的 DoH 服务器
    pub ech: Vec<IpAddr>,
}

impl DohBootstrap {
    /// 解析宿主下发的字符串列表：不是 IP 的条目忽略，重复的只留一个。
    pub fn parse(server: &[String], ech: &[String]) -> Self {
        fn ips(kind: &str, values: &[String]) -> Vec<IpAddr> {
            let mut out = Vec::with_capacity(values.len());
            let mut ignored = 0usize;
            for value in values {
                match value.trim().parse::<IpAddr>() {
                    Ok(ip) if !out.contains(&ip) => out.push(ip),
                    Ok(_) => {}
                    Err(_) => ignored += 1,
                }
            }
            if ignored > 0 {
                // 只记数量：条目内容来自用户输入，不进日志。
                warn!("Ignoring {ignored} invalid {kind} DoH bootstrap address(es)");
            }
            out
        }
        Self {
            server: ips("server", server),
            ech: ips("ECH", ech),
        }
    }

    pub fn is_empty(&self) -> bool {
        self.server.is_empty() && self.ech.is_empty()
    }

    /// 进共享解析器的键：换了备用 IP 就不能复用旧解析器的连接器。
    fn cache_key(&self) -> String {
        let join = |ips: &[IpAddr]| {
            ips.iter()
                .map(IpAddr::to_string)
                .collect::<Vec<_>>()
                .join(",")
        };
        format!("{}/{}", join(&self.server), join(&self.ech))
    }

    /// 按 DoH 域名归并成连接器用的表。两台服务器同域名时合并两组地址。
    fn hosts(&self, server: &Uri, ech: &Uri) -> HashMap<String, Vec<IpAddr>> {
        let mut hosts: HashMap<String, Vec<IpAddr>> = HashMap::new();
        for (uri, ips) in [(server, &self.server), (ech, &self.ech)] {
            let Some(host) = uri.host() else { continue };
            if ips.is_empty() {
                continue;
            }
            // 与客户端传给连接器的主机名同一种写法（`authority.host().to_string()`）。
            let entry = hosts.entry(host.to_string().to_ascii_lowercase()).or_default();
            for ip in ips {
                if !entry.contains(ip) {
                    entry.push(*ip);
                }
            }
        }
        hosts
    }
}

pub(crate) struct DohResponse {
    pub status: u16,
    pub content_type: Option<String>,
    pub body: Bytes,
}

/// DoH 查询的 HTTP 传输。
///
/// 抽成接口有两个用处：生产实现经 [`HttpEgressClient`] 出站（跟随代理、复用连接），
/// 单测注入内存实现即可验证查询名与缓存行为，不必为此起一套 TLS 服务。
pub(crate) trait DohTransport: Send + Sync {
    fn get<'a>(
        &'a self,
        url: String,
    ) -> Pin<Box<dyn Future<Output = Result<DohResponse>> + Send + 'a>>;

    /// 丢弃到 DoH 服务器的池化连接；`clear_route_history` 为真时一并失效到 DoH 服务器的旧路由记录。
    fn reset_connections_with_options<'a>(
        &'a self,
        _clear_route_history: bool,
    ) -> Pin<Box<dyn Future<Output = ()> + Send + 'a>> {
        Box::pin(async {})
    }

    /// 同步逻辑失效到 DoH 服务器的池化连接与路由记录；旧连接在后台异步释放。
    fn reset_connections_sync(&self, _clear_route_history: bool) {}
}

impl DohTransport for HttpEgressClient {
    fn reset_connections_with_options<'a>(
        &'a self,
        clear_route_history: bool,
    ) -> Pin<Box<dyn Future<Output = ()> + Send + 'a>> {
        Box::pin(HttpEgressClient::reset_connections_with_options(
            self,
            clear_route_history,
        ))
    }

    fn reset_connections_sync(&self, clear_route_history: bool) {
        HttpEgressClient::reset_connections_sync(self, clear_route_history);
    }

    fn get<'a>(
        &'a self,
        url: String,
    ) -> Pin<Box<dyn Future<Output = Result<DohResponse>> + Send + 'a>> {
        Box::pin(async move {
            let request = Request::builder()
                .method("GET")
                .uri(url.as_str())
                .header(header::ACCEPT, "application/dns-message")
                .body(Body::empty())
                .map_err(|e| NetError::Dns(format!("Failed to build DoH request: {e}")))?;
            // 整体时限由调用方的 resolve_timeout 控制
            let response = self
                .send(request, None, None)
                .await
                .map_err(|e| NetError::Dns(format!("DoH GET failed: {e}")))?;
            let status = response.status().as_u16();
            let content_type = response
                .headers()
                .get(header::CONTENT_TYPE)
                .and_then(|value| value.to_str().ok())
                .map(str::to_owned);
            let mut stream = response.into_body().into_data_stream();
            let mut body = Vec::new();
            while let Some(chunk) = stream.next().await {
                let chunk =
                    chunk.map_err(|e| NetError::Dns(format!("DoH GET read failed: {e}")))?;
                if chunk.len() > u16::MAX as usize - body.len() {
                    return Err(NetError::Dns(
                        "DoH response exceeds DNS message limit".into(),
                    ));
                }
                body.extend_from_slice(&chunk);
            }
            let body = Bytes::from(body);
            Ok(DohResponse {
                status,
                content_type,
                body,
            })
        })
    }
}

/// 缓存条目上限
const MAX_CACHE_SIZE: usize = 1000;
/// 共享解析器空闲复用强引用 LRU 上限（覆盖 4~8 的有界预算）
const MAX_SHARED_RESOLVERS: usize = 6;
/// ECH 负缓存硬上限
const MAX_ECH_NEGATIVE_CACHE_SIZE: usize = MAX_CACHE_SIZE;
/// 路由偏好表（host -> preferred IP）硬上限
const MAX_ROUTE_HOSTS: usize = 256;
/// IP RTT 测量表硬上限
const MAX_ROUTE_IPS: usize = 512;
/// TTL 下限（秒）
const MIN_TTL_SECS: u64 = 60;
/// TTL 上限（秒）
const MAX_TTL_SECS: u64 = 1800;
/// 默认 TTL（秒），无法获取时使用
const DEFAULT_TTL_SECS: u64 = 300;
/// 每隔多少次查询清理一次过期缓存
const CLEANUP_INTERVAL: u64 = 100;
/// 成功连通后的 host -> ip 粘性缓存时长
const STICKY_IP_TTL_SECS: u64 = 600;
/// ECH 负结果（确定无 ECH）缓存时长，取短值以便域名启用 ECH 后尽快生效
const ECH_NEGATIVE_TTL_SECS: u64 = 60;

type QueryGate = AsyncMutex<Option<Result<hickory_proto::op::Message>>>;

#[derive(Default)]
struct DohQueries {
    /// key 是完整 DoH URL，包含服务商、查询名和记录类型；不跨解析服务共享。
    cache: HashMap<String, CachedDohMessage>,
    flights: HashMap<String, Weak<QueryGate>>,
    generation: u64,
}

struct CachedDohMessage {
    message: hickory_proto::op::Message,
    stored: std::time::Instant,
    expires: std::time::Instant,
}

impl CachedDohMessage {
    fn remaining(&self) -> hickory_proto::op::Message {
        let age = self.stored.elapsed().as_secs().min(u32::MAX as u64) as u32;
        let mut message = self.message.clone();
        for record in message.answers_mut() {
            record.set_ttl(record.ttl().saturating_sub(age));
        }
        for record in message.name_servers_mut() {
            record.set_ttl(record.ttl().saturating_sub(age));
        }
        for record in message.additionals_mut() {
            record.set_ttl(record.ttl().saturating_sub(age));
        }
        message
    }
}

#[cfg(test)]
mod ech_query_tests {
    use super::*;
    #[test]
    fn invalid_doh_configuration_does_not_echo_private_paths() {
        for input in [
            "http://resolver.example/private-key",
            "resolver.example/private-key",
            "https://[resolver.example]/private-key",
        ] {
            let error = DnsResolver::parse_doh_url(input).unwrap_err().to_string();
            assert!(!error.contains("private-key"), "{error}");
            assert!(!error.contains("resolver.example"), "{error}");
        }
        let valid = "https://resolver.example/private-key?token=secret";
        assert_eq!(DnsResolver::parse_doh_url(valid).unwrap().to_string(), valid);
    }

    use crate::ech_dns_policy::CLOUDFLARE_ECH_QUERY_NAME;
    use hickory_proto::{
        op::{Message, MessageType},
        rr::{
            Name, RData, Record, RecordType,
            rdata::{
                A, AAAA,
                svcb::{EchConfig, SVCB, SvcParamKey, SvcParamValue},
            },
        },
    };

    /// 内存 DoH 上游：记录收到的查询，按记录类型回固定答案。
    /// 公共 ECH 入口（cloudflare-ech.com）与真实域名回不同的 A 记录，便于分辨走了哪条。
    #[derive(Default)]
    struct FakeDoh {
        queries: Arc<Mutex<Vec<(String, RecordType)>>>,
        delay: Duration,
        empty_a: bool,
    }

    impl DohTransport for FakeDoh {
        fn get<'a>(
            &'a self,
            url: String,
        ) -> Pin<Box<dyn Future<Output = Result<DohResponse>> + Send + 'a>> {
            Box::pin(async move {
                let encoded = url.split("?dns=").nth(1).expect("query in url");
                let query = Message::from_vec(&URL_SAFE_NO_PAD.decode(encoded).unwrap()).unwrap();
                let question = query.queries()[0].clone();
                let name = question.name().to_ascii();
                let record_type = question.query_type();
                self.queries.lock().await.push((name.clone(), record_type));
                if !self.delay.is_zero() {
                    tokio::time::sleep(self.delay).await;
                }

                let is_public = name == "cloudflare-ech.com.";
                let data = match record_type {
                    RecordType::A => RData::A(A(if is_public {
                        [192, 0, 2, 10]
                    } else {
                        [192, 0, 2, 11]
                    }
                    .into())),
                    RecordType::AAAA => RData::AAAA(AAAA("2001:db8::10".parse().unwrap())),
                    RecordType::HTTPS => RData::HTTPS(HTTPS(SVCB::new(
                        1,
                        Name::root(),
                        vec![(
                            SvcParamKey::EchConfig,
                            SvcParamValue::EchConfig(EchConfig(vec![0, 3, 1, 2, 3])),
                        )],
                    ))),
                    _ => unreachable!(),
                };
                let mut response = Message::new();
                response
                    .set_id(query.id())
                    .set_message_type(MessageType::Response)
                    .add_query(question.clone());
                if record_type != RecordType::A || !self.empty_a {
                    response.add_answer(Record::from_rdata(question.name().clone(), 120, data));
                }
                Ok(DohResponse {
                    status: 200,
                    content_type: Some("application/dns-message".to_owned()),
                    body: Bytes::from(response.to_vec().unwrap()),
                })
            })
        }
    }

    #[test]
    fn only_forum_domains_use_public_ech_entry() {
        for host in [
            "linux.do",
            "www.linux.do",
            "a.b.linux.do",
            "LINUX.DO.",
            "ldstatic.com",
            "cdn.ldstatic.com",
            "CDN.LDSTATIC.COM.",
        ] {
            assert_eq!(
                EchDnsPolicy::default().query_name(host),
                CLOUDFLARE_ECH_QUERY_NAME,
                "{host}"
            );
        }
        for host in [
            "",
            "notlinux.do",
            "linux.do.example.com",
            "evil-ldstatic.com",
            "challenges.cloudflare.com",
            "cloudflare-ech.com",
            "example.com.",
            "127.0.0.1",
            "::1",
            "中文.example",
        ] {
            assert_eq!(EchDnsPolicy::default().query_name(host), host, "{host}");
        }
    }

    #[tokio::test]
    async fn shared_resolvers_isolate_caches_between_policies() {
        let enabled = EchDnsPolicy::default();
        let disabled = EchDnsPolicy {
            enabled: false,
            ..Default::default()
        };
        let a = DnsResolver::shared_with_policy(
            "https://127.0.0.1/dns-query",
            None,
            false,
            None,
            None,
            enabled.clone(),
        )
        .await
        .unwrap();
        a.record_host_success("linux.do", "192.0.2.10".parse().unwrap());
        let b = DnsResolver::shared_with_policy(
            "https://127.0.0.1/dns-query",
            None,
            false,
            None,
            None,
            disabled,
        )
        .await
        .unwrap();
        assert!(!Arc::ptr_eq(&a, &b));
        assert!(b.route_state.read().preferred_host_ips.is_empty());
        let c = DnsResolver::shared_with_policy(
            "https://127.0.0.1/dns-query",
            None,
            false,
            None,
            None,
            enabled,
        )
        .await
        .unwrap();
        assert!(Arc::ptr_eq(&a, &c));
    }

    struct DelayedDoh {
        slow: RecordType,
        inner: FakeDoh,
    }
    impl DohTransport for DelayedDoh {
        fn get<'a>(
            &'a self,
            url: String,
        ) -> Pin<Box<dyn Future<Output = Result<DohResponse>> + Send + 'a>> {
            Box::pin(async move {
                let encoded = url.split("?dns=").nth(1).unwrap();
                let query = Message::from_vec(&URL_SAFE_NO_PAD.decode(encoded).unwrap()).unwrap();
                if query.queries()[0].query_type() == self.slow {
                    tokio::time::sleep(Duration::from_millis(180)).await;
                }
                self.inner.get(url).await
            })
        }
    }
    fn delayed_resolver(slow: RecordType) -> Arc<DnsResolver> {
        let mut r = DnsResolver::empty(false);
        r.doh_uri_ip = Some("https://doh.test/dns-query".parse().unwrap());
        r.transport = Some(Arc::new(DelayedDoh {
            slow,
            inner: FakeDoh::default(),
        }));
        Arc::new(r)
    }
    #[tokio::test]
    async fn late_family_is_included_in_cached_answer() {
        for slow in [RecordType::A, RecordType::AAAA] {
            let r = delayed_resolver(slow);
            let addresses =
                tokio::time::timeout(Duration::from_secs(1), r.lookup_ip("example.com"))
                    .await
                    .expect("两族应在单次查询期限内完成")
                    .unwrap();
            assert!(addresses.iter().any(IpAddr::is_ipv4));
            assert!(addresses.iter().any(IpAddr::is_ipv6));
            assert_eq!(addresses, r.lookup_ip("example.com").await.unwrap());
            assert!(r.ip_inflight.lock().is_empty());
        }
    }
    #[tokio::test]
    async fn unavailable_ipv6_queries_a_first_and_recovers_after_reset() {
        for (preference, proxied, empty_a, expect_aaaa) in [
            (IpPreference::Auto, false, false, false),
            (IpPreference::PreferIpv4, false, false, false),
            (IpPreference::Auto, false, true, true),
            (IpPreference::PreferIpv6, false, false, true),
            (IpPreference::Auto, true, false, true),
        ] {
            let mut resolver = DnsResolver::empty(preference);
            resolver.proxied = proxied;
            resolver.ipv6.set_test_result(false);
            let upstream = Arc::new(FakeDoh {
                empty_a,
                ..Default::default()
            });
            resolver.doh_uri_ip = Some("https://doh.test/query".parse().unwrap());
            resolver.transport = Some(upstream.clone());
            let ips = resolver.lookup_ip("example.com").await.unwrap();
            assert_eq!(ips.iter().any(IpAddr::is_ipv4), !empty_a);
            assert_eq!(ips.iter().any(IpAddr::is_ipv6), expect_aaaa);
            assert_eq!(
                upstream.queries.lock().await.len(),
                if expect_aaaa { 2 } else { 1 }
            );
            resolver.ipv6.set_test_result(true);
            resolver.clear_route_state();
            let ips = resolver.lookup_ip("example.com").await.unwrap();
            assert!(ips.iter().any(IpAddr::is_ipv6));
        }
    }

    #[tokio::test]
    async fn prefer_ipv6_returns_verified_ipv4_from_lookup_host() {
        let mut resolver = DnsResolver::empty(IpPreference::PreferIpv6);
        resolver.doh_uri_ip = Some("https://doh.test/query".parse().unwrap());
        resolver.transport = Some(Arc::new(FakeDoh::default()));
        let cold = resolver.lookup_host("linux.do", false).await.unwrap();
        assert!(cold.addrs[0].is_ipv6());
        let v4 = cold.addrs[1];
        assert!(v4.is_ipv4());
        resolver.record_host_success("linux.do", v4);
        let warm = resolver.lookup_host("linux.do", false).await.unwrap();
        assert_eq!(warm.preferred_ip, Some(v4));
        assert_eq!(warm.addrs[0], v4);
        assert!(warm.addrs[1].is_ipv6());
    }

    #[test]
    fn cached_loopback_survives_unavailable_ipv6_route() {
        let resolver = DnsResolver::empty(IpPreference::Auto);
        resolver.ipv6.set_test_result(false);
        let [v4, local, global] = ["127.0.0.1", "::1", "2001:db8::1"].map(|s| s.parse().unwrap());
        let generation = resolver.queries.lock().generation;
        for (answer, expected) in [
            (vec![v4, global, local], vec![v4, local]),
            (vec![global, local], vec![local]),
            (vec![global], vec![global]),
        ] {
            resolver.put_ip_cache("host", answer, Duration::from_secs(60), generation, false);
            assert_eq!(resolver.cached_ips("host"), Some(expected));
        }
    }

    #[tokio::test]
    async fn waiter_refreshes_a_only_answer_when_route_recovers_during_query() {
        let resolver = delayed_resolver(RecordType::AAAA);
        let host = "example.com";
        let signal = Arc::new(tokio::sync::watch::channel(false).0);
        resolver
            .ip_inflight
            .lock()
            .insert(host.to_owned(), signal.clone());
        let leader = FlightGuard {
            table: resolver.ip_inflight.clone(),
            key: host.to_owned(),
            signal,
        };
        let mut waiter = Box::pin(resolver.lookup_ip(host));
        assert!(matches!(
            rama::futures::poll!(&mut waiter),
            std::task::Poll::Pending
        ));
        let generation = resolver.queries.lock().generation;
        resolver.put_ip_cache(
            host,
            vec!["192.0.2.10".parse().unwrap()],
            Duration::from_secs(60),
            generation,
            true,
        );
        drop(leader);
        let ips = waiter.await.unwrap();
        assert!(ips.iter().any(IpAddr::is_ipv6));
        assert!(ips.iter().any(IpAddr::is_ipv4));
    }

    #[test]
    fn resolver_cache_separates_all_ip_preferences() {
        let keys = [
            IpPreference::Auto,
            IpPreference::PreferIpv4,
            IpPreference::PreferIpv6,
        ]
        .map(|p| {
            DnsResolver::shared_cache_key(
                "https://doh.test/query",
                None,
                p,
                None,
                None,
                &Default::default(),
            )
        });
        assert_eq!(
            keys.into_iter()
                .collect::<std::collections::HashSet<_>>()
                .len(),
            3
        );
    }

    #[tokio::test]
    async fn cancelling_leader_releases_waiters_and_flight_slot() {
        let r = delayed_resolver(RecordType::AAAA);
        let task_r = r.clone();
        let leader = tokio::spawn(async move { task_r.lookup_ip("example.com").await });
        while r.ip_inflight.lock().is_empty() {
            tokio::task::yield_now().await;
        }
        let signal = r.ip_inflight.lock().get("example.com").unwrap().clone();
        leader.abort();
        let _ = leader.await;
        assert!(r.ip_inflight.lock().is_empty());
        // leader 已结束后才订阅，也不能丢失完成通知。
        tokio::time::timeout(Duration::from_millis(100), async {
            let _ = signal.subscribe().wait_for(|done| *done).await;
        })
        .await
        .unwrap();
    }

    // 模拟 DoH 上游，验证实际发出的三个查询及缓存，不依赖公网 DNS。
    #[tokio::test]
    async fn cdn_hosts_reuse_identical_doh_questions() {
        let transport = Arc::new(FakeDoh {
            delay: Duration::from_millis(10),
            ..Default::default()
        });
        let queries = transport.queries.clone();
        let endpoint: Uri = "https://doh.test/dns-query".parse().unwrap();
        let mut resolver = DnsResolver::empty(false);
        resolver.doh_uri_ip = Some(endpoint.clone());
        resolver.doh_uri_ech = Some(endpoint);
        resolver.transport = Some(transport);
        let hosts = [
            "linux.do",
            "cdn.ldstatic.com",
            "cdn2.ldstatic.com",
            "cdn3.ldstatic.com",
            "upload.linux.do",
            "avatar.linux.do",
        ];
        let results = rama::futures::future::join_all(
            hosts.iter().map(|host| resolver.lookup_host(host, false)),
        )
        .await;
        for (host, result) in hosts.iter().zip(results) {
            let result = result.unwrap();
            assert!(result.addrs.contains(&"192.0.2.10".parse().unwrap()));
            assert!(result.ech_config.is_some());
            assert!(resolver.ip_cache.read().contains_key(*host));
            assert!(resolver.ech_cache.read().contains_key(*host));
        }
        assert_eq!(
            queries.lock().await.len(),
            3,
            "同一入口的 A/AAAA/HTTPS 不应按图片域名重复查询"
        );
        resolver
            .lookup_host("cdn4.ldstatic.com", false)
            .await
            .unwrap();
        assert_eq!(
            queries.lock().await.len(),
            3,
            "相同 DNS 答案应按 TTL 跨域名复用"
        );
        resolver.lookup_host("linux.do", true).await.unwrap();
        assert_eq!(queries.lock().await.len(), 6, "强制刷新必须发出新查询");
    }

    struct FailingDoh(std::sync::atomic::AtomicUsize);
    impl DohTransport for FailingDoh {
        fn get<'a>(
            &'a self,
            _: String,
        ) -> Pin<Box<dyn Future<Output = Result<DohResponse>> + Send + 'a>> {
            Box::pin(async move {
                self.0.fetch_add(1, Ordering::Relaxed);
                tokio::time::sleep(Duration::from_millis(20)).await;
                Err(NetError::Dns("upstream unavailable".into()))
            })
        }
    }

    #[tokio::test]
    async fn identical_inflight_failures_are_shared_but_not_cached() {
        let transport = Arc::new(FailingDoh(std::sync::atomic::AtomicUsize::new(0)));
        let mut r = DnsResolver::empty(false);
        r.doh_uri_ech = Some("https://doh.test/dns-query".parse().unwrap());
        r.transport = Some(transport.clone());
        let results = rama::futures::future::join_all(
            ["linux.do", "cdn.ldstatic.com", "cdn3.ldstatic.com"]
                .into_iter()
                .map(|host| r.lookup_ech_config(host)),
        )
        .await;
        assert!(results.iter().all(Result::is_err));
        assert_eq!(transport.0.load(Ordering::Relaxed), 1);
        assert!(r.ech_negative_cache.read().is_empty());
        assert!(r.lookup_ech_config("linux.do").await.is_err());
        assert_eq!(transport.0.load(Ordering::Relaxed), 2);
    }

    #[tokio::test]
    async fn shared_answers_age_and_expire_and_keep_endpoints_separate() {
        let transport = Arc::new(FakeDoh::default());
        let queries = transport.queries.clone();
        let endpoint: Uri = "https://doh.test/dns-query".parse().unwrap();
        let other: Uri = "https://other.test/dns-query".parse().unwrap();
        let mut r = DnsResolver::empty(false);
        r.transport = Some(transport);
        r.doh_get_message_with(Some(&endpoint), "linux.do", RecordType::A)
            .await
            .unwrap();
        for value in r.queries.lock().cache.values_mut() {
            value.stored -= Duration::from_secs(10);
        }
        let cached = r
            .doh_get_message_with(Some(&endpoint), "cdn.ldstatic.com", RecordType::A)
            .await
            .unwrap()
            .unwrap();
        assert!(cached.answers()[0].ttl() <= 110);
        assert_eq!(queries.lock().await.len(), 1);
        r.doh_get_message_with(Some(&other), "linux.do", RecordType::A)
            .await
            .unwrap();
        assert_eq!(queries.lock().await.len(), 2);
        for value in r.queries.lock().cache.values_mut() {
            value.expires = std::time::Instant::now() - Duration::from_secs(1);
        }
        r.doh_get_message_with(Some(&endpoint), "linux.do", RecordType::A)
            .await
            .unwrap();
        assert_eq!(queries.lock().await.len(), 3);
    }

    struct InvalidDoh {
        inner: FakeDoh,
        mismatched: bool,
    }

    #[derive(Default)]
    struct FirstQueryStalls {
        calls: std::sync::atomic::AtomicUsize,
        started: tokio::sync::Notify,
        inner: FakeDoh,
    }
    impl DohTransport for FirstQueryStalls {
        fn get<'a>(
            &'a self,
            url: String,
        ) -> Pin<Box<dyn Future<Output = Result<DohResponse>> + Send + 'a>> {
            Box::pin(async move {
                if self.calls.fetch_add(1, Ordering::Relaxed) == 0 {
                    self.started.notify_one();
                    tokio::time::sleep(Duration::from_secs(30)).await;
                }
                self.inner.get(url).await
            })
        }
    }

    #[tokio::test]
    async fn cancelled_shared_query_owner_does_not_strand_other_hosts() {
        let transport = Arc::new(FirstQueryStalls::default());
        let mut r = DnsResolver::empty(false);
        r.doh_uri_ech = Some("https://doh.test/dns-query".parse().unwrap());
        r.transport = Some(transport.clone());
        let r = Arc::new(r);
        let first = {
            let r = r.clone();
            tokio::spawn(async move { r.lookup_ech_config("linux.do").await })
        };
        transport.started.notified().await;
        let second = {
            let r = r.clone();
            tokio::spawn(async move { r.lookup_ech_config("cdn.ldstatic.com").await })
        };
        tokio::time::timeout(Duration::from_secs(1), async {
            loop {
                if r.queries
                    .lock()
                    .flights
                    .values()
                    .any(|gate| gate.strong_count() >= 2)
                {
                    break;
                }
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
        first.abort();
        let _ = first.await;
        assert!(
            tokio::time::timeout(Duration::from_secs(1), second)
                .await
                .unwrap()
                .unwrap()
                .unwrap()
                .is_some()
        );
        assert_eq!(transport.calls.load(Ordering::Relaxed), 2);
        assert!(r.ech_inflight.lock().is_empty());
    }
    /// 把清理前的 DNS 回答挂起，模拟换网/手动刷新与旧查询完成交错。
    struct RefreshRaceDoh {
        old: std::sync::atomic::AtomicBool,
        old_negative_ech: bool,
        started: tokio::sync::Semaphore,
        release: tokio::sync::Semaphore,
        inner: FakeDoh,
    }
    impl RefreshRaceDoh {
        fn new(old_negative_ech: bool) -> Self {
            Self {
                old: std::sync::atomic::AtomicBool::new(true),
                old_negative_ech,
                started: tokio::sync::Semaphore::new(0),
                release: tokio::sync::Semaphore::new(0),
                inner: FakeDoh::default(),
            }
        }
    }
    impl DohTransport for RefreshRaceDoh {
        fn get<'a>(
            &'a self,
            url: String,
        ) -> Pin<Box<dyn Future<Output = Result<DohResponse>> + Send + 'a>> {
            Box::pin(async move {
                let old = self.old.load(Ordering::Relaxed);
                let mut response = self.inner.get(url).await?;
                let mut message = Message::from_vec(&response.body).unwrap();
                if old && self.old_negative_ech {
                    message
                        .answers_mut()
                        .retain(|r| r.record_type() != RecordType::HTTPS);
                } else if !old {
                    for record in message.answers_mut() {
                        match record.data() {
                            Some(RData::A(_)) => {
                                record.set_data(Some(RData::A(A("192.0.2.20".parse().unwrap()))));
                            }
                            Some(RData::HTTPS(_)) => {
                                record.set_data(Some(RData::HTTPS(HTTPS(SVCB::new(
                                    1,
                                    Name::root(),
                                    vec![(
                                        SvcParamKey::EchConfig,
                                        SvcParamValue::EchConfig(EchConfig(vec![4, 5, 6])),
                                    )],
                                )))));
                            }
                            _ => {}
                        }
                    }
                }
                response.body = Bytes::from(message.to_vec().unwrap());
                if old {
                    self.started.add_permits(1);
                    self.release.acquire().await.unwrap().forget();
                }
                Ok(response)
            })
        }
    }

    #[tokio::test]
    async fn dns_refresh_does_not_wait_for_or_restore_old_answers() {
        for all_hosts in [false, true] {
            for old_negative in [false, true] {
                let transport = Arc::new(RefreshRaceDoh::new(old_negative));
                let mut resolver = DnsResolver::empty(false);
                let endpoint: Uri = "https://doh.test/dns-query".parse().unwrap();
                resolver.doh_uri_ip = Some(endpoint.clone());
                resolver.doh_uri_ech = Some(endpoint);
                resolver.transport = Some(transport.clone());
                let resolver = Arc::new(resolver);
                let old = {
                    let resolver = resolver.clone();
                    tokio::spawn(
                        async move { resolver.lookup_host("cdn.ldstatic.com", false).await },
                    )
                };
                tokio::time::timeout(Duration::from_secs(1), transport.started.acquire_many(3))
                    .await
                    .unwrap()
                    .unwrap()
                    .forget();
                if all_hosts {
                    resolver.clear_all_caches();
                } else {
                    resolver.clear_host_cache("cdn.ldstatic.com");
                }
                transport.old.store(false, Ordering::Relaxed);
                let fresh = tokio::time::timeout(
                    Duration::from_millis(500),
                    resolver.lookup_host("cdn.ldstatic.com", false),
                )
                .await;
                // 先释放旧任务，再断言，避免失败测试遗留阻塞任务。
                transport.release.add_permits(3);
                old.await.unwrap().unwrap();
                let fresh = fresh.expect("清理后的请求不能等待旧查询").unwrap();
                assert!(fresh.addrs.contains(&"192.0.2.20".parse().unwrap()));
                assert_eq!(fresh.ech_config, Some(vec![0, 3, 4, 5, 6]));
                let cached = resolver
                    .lookup_host("cdn.ldstatic.com", false)
                    .await
                    .unwrap();
                assert!(cached.addrs.contains(&"192.0.2.20".parse().unwrap()));
                assert!(!cached.addrs.contains(&"192.0.2.10".parse().unwrap()));
                assert_eq!(cached.ech_config, Some(vec![0, 3, 4, 5, 6]));
                assert!(resolver.ech_negative_cache.read().is_empty());
                assert_eq!(transport.inner.queries.lock().await.len(), 6);
            }
        }
    }

    impl DohTransport for InvalidDoh {
        fn get<'a>(
            &'a self,
            url: String,
        ) -> Pin<Box<dyn Future<Output = Result<DohResponse>> + Send + 'a>> {
            Box::pin(async move {
                let mut response = self.inner.get(url).await?;
                let mut message = Message::from_vec(&response.body).unwrap();
                if self.mismatched {
                    message.set_id(message.id().wrapping_add(1));
                } else {
                    message.set_response_code(hickory_proto::op::ResponseCode::ServFail);
                }
                response.body = Bytes::from(message.to_vec().unwrap());
                Ok(response)
            })
        }
    }

    #[tokio::test]
    async fn invalid_dns_response_is_not_reused_or_negative_cached() {
        for mismatched in [true, false] {
            let mut r = DnsResolver::empty(false);
            r.doh_uri_ech = Some("https://doh.test/dns-query".parse().unwrap());
            r.transport = Some(Arc::new(InvalidDoh {
                inner: FakeDoh::default(),
                mismatched,
            }));
            assert!(r.lookup_ech_config("linux.do").await.is_err());
            assert!(r.queries.lock().cache.is_empty());
            assert!(r.ech_negative_cache.read().is_empty());
        }
    }

    #[tokio::test]
    async fn forum_queries_share_public_entry_and_keep_original_host_cache() {
        let transport = Arc::new(FakeDoh::default());
        let queries = transport.queries.clone();
        let endpoint: Uri = "https://doh.test/dns-query".parse().unwrap();
        let mut resolver = DnsResolver::empty(false);
        resolver.doh_uri_ip = Some(endpoint.clone());
        resolver.doh_uri_ech = Some(endpoint);
        resolver.transport = Some(transport);

        let result = resolver.lookup_host("linux.do", false).await.unwrap();
        assert!(result.addrs.contains(&"192.0.2.10".parse().unwrap()));
        assert_eq!(result.ech_config.unwrap(), vec![0, 3, 1, 2, 3]);
        assert!(result.ttl <= Duration::from_secs(120));
        assert!(result.ttl > Duration::from_secs(110));
        assert!(result.preferred_ip.is_none());
        let mut types = queries.lock().await.clone();
        assert_eq!(types.len(), 3);
        assert!(types.iter().all(|(name, _)| name == "cloudflare-ech.com."));
        types.sort_by_key(|(_, kind)| u16::from(*kind));
        assert_eq!(
            types.iter().map(|(_, kind)| *kind).collect::<Vec<_>>(),
            vec![RecordType::A, RecordType::AAAA, RecordType::HTTPS]
        );
        assert!(resolver.ip_cache.read().contains_key("linux.do"));
        assert!(resolver.ech_cache.read().contains_key("linux.do"));

        resolver.record_host_success("linux.do", "192.0.2.10".parse().unwrap());
        assert!(
            resolver
                .lookup_host("linux.do", false)
                .await
                .unwrap()
                .preferred_ip
                .is_some()
        );
        assert_eq!(queries.lock().await.len(), 3);
        resolver.lookup_host("linux.do", true).await.unwrap();
        assert_eq!(queries.lock().await.len(), 6);

        let unrelated = resolver.lookup_host("example.com", false).await.unwrap();
        assert!(unrelated.addrs.contains(&"192.0.2.11".parse().unwrap()));
        assert!(
            queries.lock().await[6..]
                .iter()
                .all(|(name, _)| name == "example.com.")
        );
        resolver.ech_dns_policy = EchDnsPolicy {
            enabled: true,
            custom_domains: vec!["custom.example".into()],
        };
        resolver
            .lookup_host("cdn.custom.example", true)
            .await
            .unwrap();
        assert!(
            queries.lock().await[9..12]
                .iter()
                .all(|(name, _)| name == "cloudflare-ech.com.")
        );
        resolver.ech_dns_policy.enabled = false;
        let normal = resolver.lookup_host("linux.do", true).await.unwrap();
        assert!(normal.addrs.contains(&"192.0.2.11".parse().unwrap()));
        assert!(
            queries.lock().await[12..15]
                .iter()
                .all(|(name, _)| name == "linux.do.")
        );
    }

    #[tokio::test]
    async fn doh_network_switch_clears_route_preferences_while_keeping_valid_dns_answers() {
        let mut resolver = DnsResolver::empty(true);
        let transport = Arc::new(FakeDoh::default());
        resolver.doh_uri_ip = Some("https://doh.test/dns-query".parse().unwrap());
        resolver.transport = Some(transport.clone());

        let v4: IpAddr = "192.0.2.10".parse().unwrap();
        let v6: IpAddr = "2001:db8::10".parse().unwrap();
        let resolved = resolver.lookup_ip("linux.do").await.unwrap();
        assert!(resolved.contains(&v4) && resolved.contains(&v6));
        let query_count_after_first = transport.queries.lock().await.len();

        let old_gen = resolver.route_generation();
        resolver.record_route_success_for_generation(
            "linux.do",
            v4,
            Duration::from_millis(15),
            old_gen,
        );
        resolver.record_ip_rtt(v6, Duration::from_millis(240));
        assert_eq!(resolver.preferred_host_ip("linux.do"), Some(v4));
        assert_eq!(resolver.order_addrs_by_rtt(vec![v6, v4]), vec![v4, v6]);

        // 同一网络恢复：保留首选 IP、RTT 以及有效 DNS 答案
        resolver.reset_connections().await;
        assert_eq!(resolver.preferred_host_ip("linux.do"), Some(v4));
        assert_eq!(resolver.order_addrs_by_rtt(vec![v6, v4]), vec![v4, v6]);
        let cached = resolver.lookup_ip("linux.do").await.unwrap();
        assert!(cached.contains(&v4) && cached.contains(&v6));
        assert_eq!(transport.queries.lock().await.len(), query_count_after_first);

        // 切网重置：失效首选 IP 与 RTT 并推进代次，但保留仍在 TTL 内的有效 DNS 答案
        resolver.reset_connections_with_options(true).await;
        assert_eq!(resolver.preferred_host_ip("linux.do"), None);
        assert_eq!(resolver.order_addrs_by_rtt(vec![v6, v4]), vec![v6, v4]);
        let cached_after_switch = resolver.lookup_ip("linux.do").await.unwrap();
        assert!(cached_after_switch.contains(&v4) && cached_after_switch.contains(&v6));
        assert_eq!(transport.queries.lock().await.len(), query_count_after_first);

        // 切网前旧代次的在途握手回写被拦截；新代次握手可正常写入
        resolver.record_route_success_for_generation(
            "linux.do",
            v4,
            Duration::from_millis(10),
            old_gen,
        );
        assert_eq!(resolver.preferred_host_ip("linux.do"), None);
        let new_gen = resolver.route_generation();
        resolver.record_route_success_for_generation(
            "linux.do",
            v6,
            Duration::from_millis(30),
            new_gen,
        );
        assert_eq!(resolver.preferred_host_ip("linux.do"), Some(v6));
    }

    #[tokio::test]
    async fn doh_transport_first_dial_reselects_after_network_switch() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        let resolved = match tokio::net::lookup_host(("localhost", 80)).await {
            Ok(addrs) => addrs.map(|a| a.ip()).collect::<Vec<_>>(),
            Err(_) => return,
        };
        let mut unique = Vec::new();
        for ip in resolved {
            if !unique.contains(&ip) {
                unique.push(ip);
            }
        }
        let v4: IpAddr = "127.0.0.1".parse().unwrap();
        let v6: IpAddr = "::1".parse().unwrap();
        if unique.len() < 2 || !unique.contains(&v4) || !unique.contains(&v6) {
            return;
        }
        let initial_ip = unique[0];
        let alternate_ip = if initial_ip == v6 { v4 } else { v6 };

        // 找到同时可用于 IPv4 与 IPv6 的端口，随后先关闭 initial_ip 模拟旧网络首选族拒绝连接
        let mut pair = None;
        for _ in 0..8 {
            let Ok(l4) = TcpListener::bind((v4, 0)).await else {
                continue;
            };
            let port = l4.local_addr().unwrap().port();
            if let Ok(l6) = TcpListener::bind((v6, port)).await {
                pair = Some((port, l4, l6));
                break;
            }
        }
        let Some((port, l4, l6)) = pair else {
            return;
        };
        let (initial_listener, alternate_listener) = if initial_ip == v6 {
            (l6, l4)
        } else {
            (l4, l6)
        };
        drop(initial_listener);

        async fn serve_dns_http(mut stream: tokio::net::TcpStream) {
            let mut buf = vec![0u8; 4096];
            let n = stream.read(&mut buf).await.unwrap_or(0);
            let req = String::from_utf8_lossy(&buf[..n]);
            let dns_param = req
                .split_whitespace()
                .nth(1)
                .and_then(|path| path.split("?dns=").nth(1))
                .unwrap_or_default();
            let query = Message::from_vec(&URL_SAFE_NO_PAD.decode(dns_param).unwrap()).unwrap();
            let question = query.queries()[0].clone();
            let mut reply = Message::new();
            reply
                .set_id(query.id())
                .set_message_type(hickory_proto::op::MessageType::Response)
                .add_query(question.clone());
            let rdata = match question.query_type() {
                RecordType::A => RData::A(A([192, 0, 2, 77].into())),
                RecordType::AAAA => RData::AAAA(AAAA("2001:db8::77".parse().unwrap())),
                _ => RData::A(A([192, 0, 2, 77].into())),
            };
            reply.add_answer(Record::from_rdata(question.name().clone(), 60, rdata));
            let body = reply.to_vec().unwrap();
            let head = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                body.len()
            );
            let _ = stream.write_all(head.as_bytes()).await;
            let _ = stream.write_all(&body).await;
            let _ = stream.flush().await;
        }

        let mut resolver = DnsResolver::new(
            &format!("https://localhost:{port}/dns-query"),
            None,
            false,
            None,
            None,
        )
        .await
        .unwrap();
        // 使用真实 DnsResolver::new 创建的 HttpEgressClient 与独立 EgressConnector，
        // 仅将请求协议切到 http 以在本机回环直接观测 TCP 首选地址。
        resolver.doh_uri_ip = Some(format!("http://localhost:{port}/dns-query").parse().unwrap());

        // 1. initial_ip 端口关闭，DoH 传输层对 initial_ip 记失败并回落到 alternate_ip
        let accept_first = tokio::spawn(async move {
            let (stream, _) = alternate_listener.accept().await.unwrap();
            serve_dns_http(stream).await;
            alternate_listener
        });
        let _ = resolver
            .doh_get_message_with(resolver.doh_uri_ip.as_ref(), "one.test", RecordType::A)
            .await
            .unwrap();
        let alternate_listener = accept_first.await.unwrap();

        // 2. 重新监听 initial_ip，两个地址现在都可达
        let Ok(initial_listener) = TcpListener::bind((initial_ip, port)).await else {
            return;
        };

        async fn accept_and_serve_one(
            initial: &TcpListener,
            alternate: &TcpListener,
            initial_ip: IpAddr,
            alternate_ip: IpAddr,
        ) -> IpAddr {
            tokio::select! {
                res = initial.accept() => {
                    let (stream, _) = res.unwrap();
                    serve_dns_http(stream).await;
                    initial_ip
                }
                res = alternate.accept() => {
                    let (stream, _) = res.unwrap();
                    serve_dns_http(stream).await;
                    alternate_ip
                }
            }
        }

        // 3. 同一网络清池：DoH 传输层保留旧网络学到的降权，首次拨号仍先走 alternate_ip
        resolver.reset_connections().await;
        let (res, dialed_same_net) = tokio::join!(
            resolver.doh_get_message_with(
                resolver.doh_uri_ip.as_ref(),
                "two.test",
                RecordType::A
            ),
            accept_and_serve_one(&initial_listener, &alternate_listener, initial_ip, alternate_ip),
        );
        res.unwrap();
        assert_eq!(
            dialed_same_net, alternate_ip,
            "同一网络清池后 DoH 传输层应继续沿用已验证地址"
        );

        // 4. 切网重置：DoH 传输层路由记忆同步失效，下一次查询首次 TCP 拨号恢复走 initial_ip
        resolver.reset_connections_with_options(true).await;
        let (res, dialed_after_switch) = tokio::join!(
            resolver.doh_get_message_with(
                resolver.doh_uri_ip.as_ref(),
                "three.test",
                RecordType::A
            ),
            accept_and_serve_one(&initial_listener, &alternate_listener, initial_ip, alternate_ip),
        );
        res.unwrap();
        assert_eq!(
            dialed_after_switch, initial_ip,
            "切网后 DoH 传输层的首次 TCP 拨号应重新按当前网络 DNS 顺序选址"
        );
    }

    #[tokio::test]
    async fn shared_resolver_lru_evicts_excess_while_weak_index_covers_live_resolvers() {
        let registry = FlightMutex::new(SharedResolverRegistry::new(2));
        let policy = EchDnsPolicy::default();

        // 注册 3 个不同配置键，LRU 上限为 2；保留 r1 强引用模拟活动 Core 仍在用。
        let r1 = DnsResolver::shared_with_policy_in(
            &registry,
            "https://127.0.0.1/dns-1",
            None,
            false,
            None,
            None,
            policy.clone(),
        )
        .await
        .unwrap();
        r1.record_host_success("live-evicted.test", "192.0.2.1".parse().unwrap());

        let r2 = DnsResolver::shared_with_policy_in(
            &registry,
            "https://127.0.0.1/dns-2",
            None,
            false,
            None,
            None,
            policy.clone(),
        )
        .await
        .unwrap();
        let r3 = DnsResolver::shared_with_policy_in(
            &registry,
            "https://127.0.0.1/dns-3",
            None,
            false,
            None,
            None,
            policy.clone(),
        )
        .await
        .unwrap();
        r2.record_host_success("in-lru.test", "192.0.2.2".parse().unwrap());
        drop(r3);

        // LRU 强引用表严格受上限 2 约束，r1 已被 LRU 淘汰，但仍在 Weak 索引中存活。
        assert_eq!(registry.lock().lru.len(), 2);

        // 诊断统计与清理必须覆盖被 LRU 淘汰但仍被活动 Core 持有的 r1！
        let stats_before = DnsResolver::shared_cache_stats_in(&registry);
        assert_eq!(stats_before.resolver_count, 3);
        assert_eq!(stats_before.preferred_ip_count, 2);

        // 同键再次查找 r1 时经 Weak 索引升级复用同一个实例，不重新构造。
        let r1_reused = DnsResolver::shared_with_policy_in(
            &registry,
            "https://127.0.0.1/dns-1",
            None,
            false,
            None,
            None,
            policy.clone(),
        )
        .await
        .unwrap();
        assert!(Arc::ptr_eq(&r1, &r1_reused));
        drop(r1_reused);

        // 再插入两个新键把 r1 再次挤出 LRU，随后触发全量清缓存，r1 必须仍被清理！
        let _r4 = DnsResolver::shared_with_policy_in(
            &registry,
            "https://127.0.0.1/dns-4",
            None,
            false,
            None,
            None,
            policy.clone(),
        )
        .await
        .unwrap();
        let _r5 = DnsResolver::shared_with_policy_in(
            &registry,
            "https://127.0.0.1/dns-5",
            None,
            false,
            None,
            None,
            policy.clone(),
        )
        .await
        .unwrap();
        assert_eq!(registry.lock().lru.len(), 2);

        DnsResolver::clear_shared_caches_in(&registry);
        assert!(
            r1.preferred_host_ip("live-evicted.test").is_none(),
            "被 LRU 淘汰但仍存活的 resolver 必须被 clear_shared_caches 清理"
        );
        assert_eq!(
            DnsResolver::shared_cache_stats_in(&registry).preferred_ip_count,
            0
        );

        // 新注册实例自动继承当前清理代数，且外部释放 r1 后死 Weak 自动被清扫。
        let clear_gen = registry.lock().clear_generation;
        drop(r1);
        let r6 = DnsResolver::shared_with_policy_in(
            &registry,
            "https://127.0.0.1/dns-6",
            None,
            false,
            None,
            None,
            policy,
        )
        .await
        .unwrap();
        assert_eq!(r6.queries.lock().generation, clear_gen);
        // 仅 r2, r3, _r4, _r5, r6 存活（加上 r6 淘汰后 LRU 最多保留 2 个强引用，但局部变量持有它们）
        drop((r2, _r4, _r5, r6));
        let stats_after_drop = DnsResolver::shared_cache_stats_in(&registry);
        assert!(stats_after_drop.resolver_count <= 2);
        assert!(registry.lock().live.len() <= 2);
    }

    #[test]
    fn three_subcaches_evict_unexpired_entries_at_hard_limits_without_bumping_route_generation() {
        let resolver = DnsResolver::empty(false);
        let query_gen = resolver.queries.lock().generation;
        let initial_route_gen = resolver.route_generation();

        // 1. ech_negative_cache 超过硬上限（全部未过期）必须硬淘汰最早到期条目
        for i in 0..(MAX_ECH_NEGATIVE_CACHE_SIZE + 50) {
            resolver.put_ech_negative(&format!("neg-{i}.example"), query_gen);
        }
        assert!(
            resolver.ech_negative_cache.read().len() <= MAX_ECH_NEGATIVE_CACHE_SIZE,
            "ech_negative_cache 未过期条目超限时必须硬淘汰"
        );

        // 2. route_state.preferred_host_ips 超过硬上限（全部未过期）硬淘汰，且不推进切网代数
        let base_ip = std::net::Ipv4Addr::new(192, 0, 2, 1);
        for i in 0..(MAX_ROUTE_HOSTS + 40) {
            resolver.record_host_success(&format!("host-{i}.example"), IpAddr::V4(base_ip));
        }
        assert!(
            resolver.route_state.read().preferred_host_ips.len() <= MAX_ROUTE_HOSTS,
            "preferred_host_ips 未过期条目超限时必须硬淘汰"
        );
        assert_eq!(
            resolver.route_generation(),
            initial_route_gen,
            "普通容量淘汰不得推进路由切网代数"
        );

        // 3. route_state.ip_rtt 超过硬上限（全部未过期）硬淘汰，且不推进切网代数
        for i in 0..(MAX_ROUTE_IPS + 60) {
            let ip = IpAddr::V4(std::net::Ipv4Addr::new(
                10,
                ((i >> 16) & 0xff) as u8,
                ((i >> 8) & 0xff) as u8,
                (i & 0xff) as u8,
            ));
            resolver.record_ip_rtt(ip, Duration::from_millis(10 + (i as u64 % 50)));
        }
        assert!(
            resolver.route_state.read().ip_rtt.len() <= MAX_ROUTE_IPS,
            "ip_rtt 未过期条目超限时必须硬淘汰"
        );
        assert_eq!(
            resolver.route_generation(),
            initial_route_gen,
            "ip_rtt 普通容量淘汰不得推进路由切网代数"
        );
    }

    #[tokio::test]
    async fn atomic_default_policy_concurrent_preferred_ip_and_cross_config_network_switch() {
        // 1. 默认策略与 policy_generation 原子同锁取样：
        //    锁外构造期间切换全局策略后，旧候选绝不污染新策略复用槽，后续默认读取返回新策略实例。
        let registry = FlightMutex::new(SharedResolverRegistry::new(4));
        let (old_policy, old_key, observed_gen) = {
            let mut guard = registry.lock();
            let policy = guard.shared_policy.clone().normalized();
            let key = DnsResolver::shared_cache_key(
                "https://127.0.0.1/dns-policy",
                None,
                false,
                None,
                None,
                &policy,
            );
            let (_, policy_gen, _) = guard.lookup(&key);
            (policy, key, policy_gen)
        };
        let mut new_policy = EchDnsPolicy::default();
        new_policy.enabled = false;
        let evicted = registry.lock().set_policy(new_policy.clone());
        drop(evicted);

        let mut stale_candidate =
            DnsResolver::new("https://127.0.0.1/dns-policy", None, false, None, None)
                .await
                .unwrap();
        stale_candidate.ech_dns_policy = old_policy.clone();
        let stale_arc = Arc::new(stale_candidate);
        let (_returned, to_drop) =
            registry
                .lock()
                .register(old_key.clone(), stale_arc.clone(), observed_gen);
        drop(to_drop);
        assert!(
            registry.lock().lru.is_empty(),
            "策略切换后，旧默认策略构造的候选不得进入新策略表 LRU"
        );

        let fresh = DnsResolver::shared_in(
            &registry,
            "https://127.0.0.1/dns-policy",
            None,
            false,
            None,
            None,
            None,
        )
        .await
        .unwrap();
        assert_eq!(fresh.ech_dns_policy, new_policy.normalized());
        assert!(!Arc::ptr_eq(&fresh, &stale_arc));

        // 2. 旧读遇并发新偏好不被误删：
        //    旧查询观测到 old_ip 后释放读锁，期间并发写入 new_ip；
        //    旧查询在单次写锁内复核发现已变更为 new_ip，绝不误删 new_ip！
        let route_resolver = DnsResolver::empty(false);
        let old_ip: IpAddr = "192.0.2.10".parse().unwrap();
        let new_ip: IpAddr = "192.0.2.20".parse().unwrap();
        let unrelated_ip: IpAddr = "192.0.2.30".parse().unwrap();
        route_resolver.record_host_success("race.example", old_ip);
        let observed = {
            let state = route_resolver.route_state.read();
            let entry = state.preferred_host_ips.get("race.example").unwrap();
            (entry.addr, entry.expires_at)
        };
        // 并发写入新偏好 new_ip（覆盖 old_ip）
        route_resolver.record_host_success("race.example", new_ip);
        // 旧查询拿不包含 old_ip 也不包含 new_ip 的旧 DNS 答案集调用写锁复核：不得误删并发新偏好！
        let reconciled = route_resolver.reconcile_preferred_host_ip_for_addrs(
            "race.example",
            &[unrelated_ip],
            observed,
        );
        assert_eq!(reconciled, None);
        assert_eq!(
            route_resolver.preferred_host_ip("race.example"),
            Some(new_ip),
            "旧读遇并发新偏好绝不可误删新偏好"
        );
        // 当偏好确实未变化且不在新答案集中时，单次写锁内正确移除。
        assert_eq!(
            route_resolver.preferred_host_ip_for_addrs("race.example", &[unrelated_ip]),
            None
        );
        assert_eq!(route_resolver.preferred_host_ip("race.example"), None);

        // 3. 配置 A -> B -> 切网 -> 切回 A：
        //    切回 A 复用 LRU 中的 resolver_a 时，其 DoH 传输连接池与路由记忆已全部重置，
        //    但仍在 TTL 内的有效 DNS 答案完整保留！
        let switch_registry = FlightMutex::new(SharedResolverRegistry::new(4));
        let policy = EchDnsPolicy::default();

        #[derive(Default)]
        struct CountingResetTransport {
            resets: std::sync::atomic::AtomicUsize,
            route_resets: std::sync::atomic::AtomicUsize,
        }
        impl DohTransport for CountingResetTransport {
            fn get<'a>(
                &'a self,
                _url: String,
            ) -> Pin<Box<dyn Future<Output = Result<DohResponse>> + Send + 'a>> {
                Box::pin(async { Err(NetError::Dns("unused".into())) })
            }
            fn reset_connections_sync(&self, clear_route_history: bool) {
                self.resets.fetch_add(1, Ordering::SeqCst);
                if clear_route_history {
                    self.route_resets.fetch_add(1, Ordering::SeqCst);
                }
            }
        }

        let transport_a = Arc::new(CountingResetTransport::default());
        let mut r_a = DnsResolver::empty(false);
        r_a.ech_dns_policy = policy.clone();
        r_a.transport = Some(transport_a.clone());
        let key_a = DnsResolver::shared_cache_key(
            "https://127.0.0.1/config-a",
            None,
            false,
            None,
            None,
            &policy,
        );
        let r_a = Arc::new(r_a);
        let query_gen_a = r_a.queries.lock().generation;
        r_a.put_ip_cache(
            "cached-a.test",
            vec![old_ip],
            Duration::from_secs(300),
            query_gen_a,
            false,
        );
        r_a.record_host_success("cached-a.test", old_ip);
        let route_gen_a_before = r_a.route_generation();
        let policy_gen = switch_registry.lock().policy_generation;
        let _ = switch_registry
            .lock()
            .register(key_a.clone(), r_a.clone(), policy_gen);
        drop(r_a); // 模拟从配置 A 切走，仅 LRU 强引用仍保留配置 A 的 resolver

        // 切到配置 B
        let r_b = DnsResolver::shared_with_policy_in(
            &switch_registry,
            "https://127.0.0.1/config-b",
            None,
            false,
            None,
            None,
            policy.clone(),
        )
        .await
        .unwrap();

        // 在配置 B 活动期间发生切网：统一重置全部存活/LRU 共享解析器（含 LRU 中的 A）
        DnsResolver::reset_shared_connections_in(&switch_registry, true, Some(&r_b));
        assert_eq!(transport_a.resets.load(Ordering::SeqCst), 1);
        assert_eq!(
            transport_a.route_resets.load(Ordering::SeqCst),
            1,
            "切网必须同步重置 LRU 中休眠配置 A 的 DoH 传输与路由状态"
        );

        // 切回配置 A：复用原实例，无残留旧路由记忆，但 TTL 有效的 DNS 答案完整保留！
        let r_a_reused = DnsResolver::shared_with_policy_in(
            &switch_registry,
            "https://127.0.0.1/config-a",
            None,
            false,
            None,
            None,
            policy,
        )
        .await
        .unwrap();
        assert!(r_a_reused.route_generation() > route_gen_a_before);
        assert_eq!(r_a_reused.preferred_host_ip("cached-a.test"), None);
        assert_eq!(
            r_a_reused.ip_cache.read().get("cached-a.test").map(|c| c.addrs.clone()),
            Some(vec![old_ip]),
            "切网后配置 A 仍在 TTL 内的有效 DNS 答案必须保留"
        );
    }
}

struct SharedResolverRegistry {
    max_lru: usize,
    shared_policy: EchDnsPolicy,
    /// 空闲复用强引用 LRU（头部最旧，尾部最新），长度硬上限 `max_lru`。
    lru: VecDeque<(String, Arc<DnsResolver>)>,
    /// 按完整配置键索引的弱引用表：被 LRU 淘汰但仍被活动 Core 持有的实例仍可升级复用。
    by_key: HashMap<String, Weak<DnsResolver>>,
    /// 全部仍存活的共享解析器弱引用列表：保证清理与诊断统计永不遗漏被 LRU 淘汰但仍在用的实例。
    live: Vec<Weak<DnsResolver>>,
    policy_generation: u64,
    clear_generation: u64,
}

impl SharedResolverRegistry {
    fn new(max_lru: usize) -> Self {
        Self {
            max_lru: max_lru.max(1),
            shared_policy: EchDnsPolicy::default(),
            lru: VecDeque::new(),
            by_key: HashMap::new(),
            live: Vec::new(),
            policy_generation: 0,
            clear_generation: 0,
        }
    }

    fn sweep_dead(&mut self) {
        self.by_key.retain(|_, weak| weak.strong_count() > 0);
        self.live.retain(|weak| weak.strong_count() > 0);
    }

    fn push_live_if_absent(&mut self, resolver: &Arc<DnsResolver>) {
        let ptr = Arc::as_ptr(resolver);
        if !self.live.iter().any(|w| w.as_ptr() == ptr) {
            self.live.push(Arc::downgrade(resolver));
        }
    }

    fn touch_lru(&mut self, key: String, resolver: Arc<DnsResolver>) -> Vec<Arc<DnsResolver>> {
        if let Some(pos) = self.lru.iter().position(|(k, _)| k == &key) {
            self.lru.remove(pos);
        }
        self.lru.push_back((key, resolver));
        let mut evicted = Vec::new();
        while self.lru.len() > self.max_lru {
            if let Some((_, old)) = self.lru.pop_front() {
                evicted.push(old);
            }
        }
        evicted
    }

    fn lookup(&mut self, key: &str) -> (Option<Arc<DnsResolver>>, u64, Vec<Arc<DnsResolver>>) {
        self.sweep_dead();
        let policy_gen = self.policy_generation;
        if let Some(pos) = self.lru.iter().position(|(k, _)| k == key) {
            let (entry_key, resolver) = self.lru.remove(pos).unwrap();
            self.lru.push_back((entry_key, resolver.clone()));
            return (Some(resolver), policy_gen, Vec::new());
        }
        if let Some(resolver) = self.by_key.get(key).and_then(Weak::upgrade) {
            let evicted = self.touch_lru(key.to_owned(), resolver.clone());
            return (Some(resolver), policy_gen, evicted);
        }
        (None, policy_gen, Vec::new())
    }

    fn register(
        &mut self,
        key: String,
        candidate: Arc<DnsResolver>,
        observed_policy_gen: u64,
    ) -> (Arc<DnsResolver>, Vec<Arc<DnsResolver>>) {
        self.sweep_dead();
        let mut to_drop = Vec::new();
        // 策略代数在锁外构造期间发生推进：不污染已清空的新表，但继承清理代数并纳入 live 管理。
        if self.policy_generation != observed_policy_gen {
            candidate.queries.lock().generation = self.clear_generation;
            self.push_live_if_absent(&candidate);
            return (candidate, to_drop);
        }
        if let Some(pos) = self.lru.iter().position(|(k, _)| k == &key) {
            let (entry_key, existing) = self.lru.remove(pos).unwrap();
            self.lru.push_back((entry_key, existing.clone()));
            to_drop.push(candidate);
            return (existing, to_drop);
        }
        if let Some(existing) = self.by_key.get(&key).and_then(Weak::upgrade) {
            let evicted = self.touch_lru(key, existing.clone());
            to_drop.extend(evicted);
            to_drop.push(candidate);
            return (existing, to_drop);
        }

        candidate.queries.lock().generation = self.clear_generation;
        self.by_key.insert(key.clone(), Arc::downgrade(&candidate));
        self.push_live_if_absent(&candidate);
        let evicted = self.touch_lru(key, candidate.clone());
        to_drop.extend(evicted);
        (candidate, to_drop)
    }

    fn collect_live(&mut self, bump_clear_generation: bool) -> Vec<Arc<DnsResolver>> {
        self.sweep_dead();
        if bump_clear_generation {
            self.clear_generation = self.clear_generation.wrapping_add(1);
        }
        let mut seen = HashSet::new();
        let mut result = Vec::new();
        for weak in &self.live {
            if let Some(resolver) = weak.upgrade()
                && seen.insert(Arc::as_ptr(&resolver) as usize)
            {
                result.push(resolver);
            }
        }
        for (_, resolver) in &self.lru {
            if seen.insert(Arc::as_ptr(resolver) as usize) {
                result.push(resolver.clone());
            }
        }
        result
    }

    fn set_policy(&mut self, policy: EchDnsPolicy) -> Option<Vec<Arc<DnsResolver>>> {
        let policy = policy.normalized();
        if self.shared_policy == policy {
            return None;
        }
        self.sweep_dead();
        self.shared_policy = policy;
        self.policy_generation = self.policy_generation.wrapping_add(1);
        self.clear_generation = self.clear_generation.wrapping_add(1);
        self.by_key.clear();
        Some(self.lru.drain(..).map(|(_, resolver)| resolver).collect())
    }
}

static SHARED_RESOLVERS: OnceLock<FlightMutex<SharedResolverRegistry>> = OnceLock::new();

/// DNS resolver with ECH config caching
pub struct DnsResolver {
    ech_dns_policy: EchDnsPolicy,
    // IP 解析用（A/AAAA 查询）
    doh_uri_ip: Option<Uri>,
    // ECH 配置用（HTTPS 记录查询）
    doh_uri_ech: Option<Uri>,
    /// DoH 查询自己的出口：解析 DoH 服务器用系统 DNS（不能再递归到自己），
    /// 但照样跟随上游 / 系统代理，代理环境下 DoH 才通。
    transport: Option<Arc<dyn DohTransport>>,
    queries: FlightMutex<DohQueries>,
    /// Cache for ECH configs (domain -> ECHConfigList)
    ech_cache: Arc<RwLock<HashMap<String, CachedEchConfig>>>,
    /// 确定无 ECH 的域名负缓存 (domain -> 过期时间)，避免每次 connect 重查 HTTPS 记录
    ech_negative_cache: Arc<RwLock<HashMap<String, std::time::Instant>>>,
    /// Cache for IP addresses
    ip_cache: Arc<RwLock<HashMap<String, CachedIpAddrs>>>,
    ech_inflight: Flights,
    ip_inflight: Flights,
    route_state: Arc<RwLock<DnsRouteState>>,
    pub(crate) ip_preference: IpPreference,
    pub(crate) ipv6: Arc<Ipv6Route>,
    proxied: bool,
    resolve_timeout: Duration,
    /// 查询计数器，用于定期清理缓存
    query_count: AtomicU64,
}

pub struct LookupHostResult {
    pub addrs: Vec<IpAddr>,
    pub ech_config: Option<Vec<u8>>,
    pub preferred_ip: Option<IpAddr>,
    pub ttl: Duration,
}

#[derive(Default, Clone, Copy)]
pub struct DnsCacheStats {
    pub resolver_count: usize,
    pub host_count: usize,
    pub ip_count: usize,
    pub ech_count: usize,
    pub ech_negative_count: usize,
    pub ip_rtt_count: usize,
    pub preferred_ip_count: usize,
}

impl DnsCacheStats {
    pub fn total_entries(&self) -> usize {
        self.ip_count
            + self.ech_count
            + self.ech_negative_count
            + self.ip_rtt_count
            + self.preferred_ip_count
    }
}

pub struct DnsCacheRecord {
    pub host: String,
    pub kind: &'static str,
    pub values: Vec<String>,
    pub ttl_ms: u64,
}

struct CachedEchConfig {
    config: Vec<u8>,
    expires_at: std::time::Instant,
}

struct CachedIpAddrs {
    skipped_aaaa: bool,
    addrs: Vec<IpAddr>,
    expires_at: std::time::Instant,
}

struct CachedIpRtt {
    rtt_ms: u128,
    expires_at: std::time::Instant,
}

struct CachedPreferredHostIp {
    addr: IpAddr,
    expires_at: std::time::Instant,
}

#[derive(Default)]
struct DnsRouteState {
    ip_rtt: HashMap<IpAddr, CachedIpRtt>,
    preferred_host_ips: HashMap<String, CachedPreferredHostIp>,
    generation: u64,
}

impl DnsRouteState {
    fn prune(&mut self, now: std::time::Instant) {
        self.prune_with_limits(now, MAX_ROUTE_HOSTS, MAX_ROUTE_IPS);
    }

    /// 先去过期，仍超限则按最早到期硬淘汰；普通容量淘汰绝不推进切网代数。
    fn prune_with_limits(&mut self, now: std::time::Instant, max_hosts: usize, max_ips: usize) {
        if self.preferred_host_ips.len() > max_hosts {
            self.preferred_host_ips.retain(|_, v| v.expires_at > now);
            while self.preferred_host_ips.len() > max_hosts {
                if let Some(oldest) = self
                    .preferred_host_ips
                    .iter()
                    .min_by_key(|(_, v)| v.expires_at)
                    .map(|(k, _)| k.clone())
                {
                    self.preferred_host_ips.remove(&oldest);
                } else {
                    break;
                }
            }
        }
        if self.ip_rtt.len() > max_ips {
            self.ip_rtt.retain(|_, v| v.expires_at > now);
            while self.ip_rtt.len() > max_ips {
                if let Some(oldest) = self
                    .ip_rtt
                    .iter()
                    .min_by_key(|(_, v)| v.expires_at)
                    .map(|(k, _)| *k)
                {
                    self.ip_rtt.remove(&oldest);
                } else {
                    break;
                }
            }
        }
    }
}

/// HTTPS 记录中提取的 hint 信息
#[derive(Default)]
pub struct HttpsHints {
    pub ech_config: Option<Vec<u8>>,
    pub ipv4_hints: Vec<IpAddr>,
    pub ipv6_hints: Vec<IpAddr>,
}

impl DnsResolver {
    fn shared_registry() -> &'static FlightMutex<SharedResolverRegistry> {
        SHARED_RESOLVERS.get_or_init(|| FlightMutex::new(SharedResolverRegistry::new(MAX_SHARED_RESOLVERS)))
    }

    /// 同步发布新 ECH DNS 策略并失效旧复用槽，不阻塞控制线程，淘汰析构在锁外完成。
    pub fn set_shared_ech_dns_policy_sync(policy: EchDnsPolicy) {
        let evicted = Self::shared_registry().lock().set_policy(policy);
        drop(evicted);
    }

    /// 仅影响后续查询；已有连接持有自己的策略快照。
    pub async fn set_shared_ech_dns_policy(policy: EchDnsPolicy) {
        Self::set_shared_ech_dns_policy_sync(policy);
    }

    fn shared_cache_key(
        doh_url: &str,
        doh_url_ech: Option<&str>,
        ip_preference: impl Into<IpPreference>,
        upstream_proxy: Option<&UpstreamProxyConfig>,
        system_proxy: Option<&UpstreamProxyConfig>,
        ech_dns_policy: &EchDnsPolicy,
    ) -> String {
        // 代理也要进键：DoH 查询本身经代理出站，换了代理就不能复用旧解析器的连接
        let proxy_key = |proxy: Option<&UpstreamProxyConfig>| {
            proxy
                .map(UpstreamProxyConfig::cache_key)
                .unwrap_or_default()
        };
        format!(
            "{}|{}|{}|{}|{}|{}",
            doh_url,
            doh_url_ech.unwrap_or(""),
            serde_json::to_string(&ip_preference.into()).unwrap(),
            proxy_key(upstream_proxy),
            proxy_key(system_proxy),
            serde_json::to_string(ech_dns_policy).unwrap(),
        )
    }

    pub async fn shared(
        doh_url: &str,
        doh_url_ech: Option<&str>,
        ip_preference: impl Into<IpPreference>,
        upstream_proxy: Option<UpstreamProxyConfig>,
        system_proxy: Option<UpstreamProxyConfig>,
    ) -> Result<Arc<Self>> {
        Self::shared_in(
            Self::shared_registry(),
            doh_url,
            doh_url_ech,
            ip_preference,
            upstream_proxy,
            system_proxy,
            None,
        )
        .await
    }

    pub async fn shared_with_policy(
        doh_url: &str,
        doh_url_ech: Option<&str>,
        ip_preference: impl Into<IpPreference>,
        upstream_proxy: Option<UpstreamProxyConfig>,
        system_proxy: Option<UpstreamProxyConfig>,
        ech_dns_policy: EchDnsPolicy,
    ) -> Result<Arc<Self>> {
        Self::shared_in(
            Self::shared_registry(),
            doh_url,
            doh_url_ech,
            ip_preference,
            upstream_proxy,
            system_proxy,
            Some(ech_dns_policy),
        )
        .await
    }

    /// 同 [`Self::shared_with_policy`]，另带 DoH 域名的备用 IP。
    pub async fn shared_with_bootstrap(
        doh_url: &str,
        doh_url_ech: Option<&str>,
        ip_preference: impl Into<IpPreference>,
        upstream_proxy: Option<UpstreamProxyConfig>,
        system_proxy: Option<UpstreamProxyConfig>,
        ech_dns_policy: EchDnsPolicy,
        bootstrap: DohBootstrap,
    ) -> Result<Arc<Self>> {
        Self::shared_in_with_bootstrap(
            Self::shared_registry(),
            doh_url,
            doh_url_ech,
            ip_preference,
            upstream_proxy,
            system_proxy,
            Some(ech_dns_policy),
            bootstrap,
        )
        .await
    }

    #[cfg(test)]
    async fn shared_with_policy_in(
        registry: &FlightMutex<SharedResolverRegistry>,
        doh_url: &str,
        doh_url_ech: Option<&str>,
        ip_preference: impl Into<IpPreference>,
        upstream_proxy: Option<UpstreamProxyConfig>,
        system_proxy: Option<UpstreamProxyConfig>,
        ech_dns_policy: EchDnsPolicy,
    ) -> Result<Arc<Self>> {
        Self::shared_in(
            registry,
            doh_url,
            doh_url_ech,
            ip_preference,
            upstream_proxy,
            system_proxy,
            Some(ech_dns_policy),
        )
        .await
    }

    async fn shared_in(
        registry: &FlightMutex<SharedResolverRegistry>,
        doh_url: &str,
        doh_url_ech: Option<&str>,
        ip_preference: impl Into<IpPreference>,
        upstream_proxy: Option<UpstreamProxyConfig>,
        system_proxy: Option<UpstreamProxyConfig>,
        explicit_policy: Option<EchDnsPolicy>,
    ) -> Result<Arc<Self>> {
        Self::shared_in_with_bootstrap(
            registry,
            doh_url,
            doh_url_ech,
            ip_preference,
            upstream_proxy,
            system_proxy,
            explicit_policy,
            DohBootstrap::default(),
        )
        .await
    }

    #[allow(clippy::too_many_arguments)]
    async fn shared_in_with_bootstrap(
        registry: &FlightMutex<SharedResolverRegistry>,
        doh_url: &str,
        doh_url_ech: Option<&str>,
        ip_preference: impl Into<IpPreference>,
        upstream_proxy: Option<UpstreamProxyConfig>,
        system_proxy: Option<UpstreamProxyConfig>,
        explicit_policy: Option<EchDnsPolicy>,
        bootstrap: DohBootstrap,
    ) -> Result<Arc<Self>> {
        let ip_preference = ip_preference.into();
        let normalized_doh_url_ech = doh_url_ech.filter(|value| *value != doh_url);

        // 默认策略与 policy_generation 在同一把注册表短锁内原子取样，
        // 避免策略与代际跨两次锁失配导致旧默认策略实例污染新策略表。
        let (ech_dns_policy, cache_key, observed_policy_gen) = {
            let mut guard = registry.lock();
            let ech_dns_policy = explicit_policy
                .unwrap_or_else(|| guard.shared_policy.clone())
                .normalized();
            let mut cache_key = Self::shared_cache_key(
                doh_url,
                normalized_doh_url_ech,
                ip_preference,
                upstream_proxy.as_ref(),
                system_proxy.as_ref(),
                &ech_dns_policy,
            );
            // 没配备用 IP 时键与以前完全一样。
            if !bootstrap.is_empty() {
                cache_key.push_str("|bootstrap=");
                cache_key.push_str(&bootstrap.cache_key());
            }
            let (hit, policy_gen, evicted) = guard.lookup(&cache_key);
            drop(guard);
            drop(evicted);
            if let Some(resolver) = hit {
                return Ok(resolver);
            }
            (ech_dns_policy, cache_key, policy_gen)
        };

        let mut resolver = Self::new_with_bootstrap(
            doh_url,
            normalized_doh_url_ech,
            ip_preference,
            upstream_proxy.clone(),
            system_proxy.clone(),
            &bootstrap,
        )
        .await?;
        resolver.ech_dns_policy = ech_dns_policy;
        let candidate = Arc::new(resolver);

        let (selected, to_drop) =
            registry
                .lock()
                .register(cache_key, candidate, observed_policy_gen);
        drop(to_drop);
        Ok(selected)
    }

    /// 同步清理全部存活共享解析器缓存并推进清理代数；清理与析构均在注册表锁外执行。
    pub fn clear_shared_caches_sync() {
        Self::clear_shared_caches_in(Self::shared_registry());
    }

    fn clear_shared_caches_in(registry: &FlightMutex<SharedResolverRegistry>) {
        let resolvers = registry.lock().collect_live(true);
        for resolver in &resolvers {
            resolver.clear_all_caches();
        }
        drop(resolvers);
    }

    /// 同步重置全部存活/LRU 共享解析器（及可选独立解析器）的 DoH 传输连接池与路由记忆，
    /// 保留仍在 TTL 内的有效 DNS 答案；避免配置 A -> B -> 切网 -> 切回 A 时复用旧网络传输状态。
    pub fn reset_shared_connections_sync(
        clear_route_history: bool,
        extra: Option<&Arc<DnsResolver>>,
    ) {
        Self::reset_shared_connections_in(Self::shared_registry(), clear_route_history, extra);
    }

    fn reset_shared_connections_in(
        registry: &FlightMutex<SharedResolverRegistry>,
        clear_route_history: bool,
        extra: Option<&Arc<DnsResolver>>,
    ) {
        let mut resolvers = registry.lock().collect_live(false);
        if let Some(extra) = extra
            && !resolvers.iter().any(|existing| Arc::ptr_eq(existing, extra))
        {
            resolvers.push(extra.clone());
        }
        for resolver in &resolvers {
            resolver.reset_connections_sync(clear_route_history);
        }
        drop(resolvers);
    }

    pub async fn reset_shared_connections_with_options(
        clear_route_history: bool,
        extra: Option<&Arc<DnsResolver>>,
    ) {
        let mut resolvers = Self::shared_registry().lock().collect_live(false);
        if let Some(extra) = extra
            && !resolvers.iter().any(|existing| Arc::ptr_eq(existing, extra))
        {
            resolvers.push(extra.clone());
        }
        for resolver in &resolvers {
            resolver
                .reset_connections_with_options(clear_route_history)
                .await;
        }
        drop(resolvers);
    }

    pub async fn clear_shared_caches() {
        Self::clear_shared_caches_sync();
    }

    pub fn shared_cache_stats_sync() -> DnsCacheStats {
        Self::shared_cache_stats_in(Self::shared_registry())
    }

    fn shared_cache_stats_in(registry: &FlightMutex<SharedResolverRegistry>) -> DnsCacheStats {
        let resolvers = registry.lock().collect_live(false);
        let mut stats = DnsCacheStats {
            resolver_count: resolvers.len(),
            ..Default::default()
        };
        for resolver in &resolvers {
            let item = resolver.cache_stats();
            stats.host_count += item.host_count;
            stats.ip_count += item.ip_count;
            stats.ech_count += item.ech_count;
            stats.ech_negative_count += item.ech_negative_count;
            stats.ip_rtt_count += item.ip_rtt_count;
            stats.preferred_ip_count += item.preferred_ip_count;
        }
        drop(resolvers);
        stats
    }

    pub async fn shared_cache_stats() -> DnsCacheStats {
        Self::shared_cache_stats_sync()
    }

    /// 同步失效到 DoH 服务器的池化连接与（可选）路由记忆，旧连接后台异步关闭。
    pub fn reset_connections_sync(&self, clear_route_history: bool) {
        if clear_route_history {
            self.clear_route_state();
        }
        if let Some(transport) = &self.transport {
            transport.reset_connections_sync(clear_route_history);
        }
    }

    /// 丢弃到 DoH 服务器的池化连接。同一网络恢复时保留路由偏好与有效 DNS 答案。
    pub async fn reset_connections(&self) {
        self.reset_connections_with_options(false).await;
    }

    /// 丢弃到 DoH 服务器的池化连接；`clear_route_history` 为真（切网、断网重连或手动重置）时，
    /// 同步失效 DoH 传输层的路由记忆与本解析器的首选 IP / RTT 记录，有效 DNS 答案仍按 TTL 保留。
    pub async fn reset_connections_with_options(&self, clear_route_history: bool) {
        if clear_route_history {
            self.clear_route_state();
        }
        if let Some(transport) = &self.transport {
            transport
                .reset_connections_with_options(clear_route_history)
                .await;
        }
    }

    pub fn route_generation(&self) -> u64 {
        self.route_state.read().generation
    }

    /// 失效本解析器中与旧网络相关的首选 IP 和 RTT，并推进代次拦截在途握手回写。
    pub fn clear_route_state(&self) {
        self.ipv6.reset();
        let mut state = self.route_state.write();
        state.generation = state.generation.wrapping_add(1);
        state.ip_rtt.clear();
        state.preferred_host_ips.clear();
    }

    pub fn shared_cache_records_sync() -> Vec<DnsCacheRecord> {
        Self::shared_cache_records_in(Self::shared_registry())
    }

    fn shared_cache_records_in(registry: &FlightMutex<SharedResolverRegistry>) -> Vec<DnsCacheRecord> {
        let resolvers = registry.lock().collect_live(false);
        let mut records = Vec::new();
        for resolver in &resolvers {
            records.extend(resolver.cache_records());
        }
        drop(resolvers);
        records
    }

    pub async fn shared_cache_records() -> Vec<DnsCacheRecord> {
        Self::shared_cache_records_sync()
    }

    /// Create a new DNS resolver using Cloudflare DOH
    pub async fn new_cloudflare(ip_preference: impl Into<IpPreference>) -> Result<Self> {
        Self::new("cloudflare", None, ip_preference, None, None).await
    }

    /// Create a new DNS resolver with custom DOH server URL
    ///
    /// Supported URL formats:
    /// - `https://dns.example.com/dns-query` - Custom DOH server
    /// - `cloudflare` - Use Cloudflare DOH
    /// - `google` - Use Google DOH
    /// - `quad9` - Use Quad9 DOH
    ///
    /// `doh_url_ech` specifies a separate DOH server for ECH config (HTTPS records).
    /// When None, ECH queries use the same server as DNS queries.
    pub async fn new(
        doh_url: &str,
        doh_url_ech: Option<&str>,
        ip_preference: impl Into<IpPreference>,
        upstream_proxy: Option<UpstreamProxyConfig>,
        system_proxy: Option<UpstreamProxyConfig>,
    ) -> Result<Self> {
        Self::new_with_bootstrap(
            doh_url,
            doh_url_ech,
            ip_preference,
            upstream_proxy,
            system_proxy,
            &DohBootstrap::default(),
        )
        .await
    }

    /// 同 [`Self::new`]，另带 DoH 域名的备用 IP。
    pub async fn new_with_bootstrap(
        doh_url: &str,
        doh_url_ech: Option<&str>,
        ip_preference: impl Into<IpPreference>,
        upstream_proxy: Option<UpstreamProxyConfig>,
        system_proxy: Option<UpstreamProxyConfig>,
        bootstrap: &DohBootstrap,
    ) -> Result<Self> {
        let mut resolver = Self::empty(ip_preference);
        let uri = Self::parse_doh_url(doh_url)?;
        let ech_uri = match doh_url_ech {
            Some(ech_url) => Self::parse_doh_url(ech_url)?,
            None => uri.clone(),
        };
        let bootstrap_hosts = bootstrap.hosts(&uri, &ech_uri);
        resolver.doh_uri_ip = Some(uri);
        resolver.doh_uri_ech = Some(ech_uri);
        // DoH 服务器自身的地址用系统 DNS 解析（dns=None），否则会递归回自己；配了备用 IP
        // 时先连备用 IP。代理照常跟随，两台 DoH 服务器共用一个客户端（按站点分连接池）。
        resolver.proxied = upstream_proxy
            .as_ref()
            .is_some_and(UpstreamProxyConfig::is_valid)
            || system_proxy
                .as_ref()
                .is_some_and(UpstreamProxyConfig::is_valid);
        resolver.transport = Some(Arc::new(HttpEgressClient::new(
            Arc::new(
                EgressConnector::new(
                    None,
                    upstream_proxy,
                    system_proxy,
                    None,
                    resolver.resolve_timeout,
                )
                .with_ip_policy(resolver.ip_preference, resolver.ipv6.clone())
                .with_bootstrap_ips(bootstrap_hosts),
            ),
            None,
        )));
        Ok(resolver)
    }

    /// 内置服务商名或自定义 DoH 地址 → DoH 查询 URL
    fn parse_doh_url(doh_url: &str) -> Result<Uri> {
        // Handle built-in providers
        let url_lower = doh_url.to_lowercase();
        let builtin = [
            (
                "cloudflare",
                "cloudflare-dns.com",
                "Cloudflare",
                "https://cloudflare-dns.com/dns-query",
            ),
            (
                "google",
                "dns.google",
                "Google",
                "https://dns.google/dns-query",
            ),
            (
                "quad9",
                "dns.quad9.net",
                "Quad9",
                "https://dns.quad9.net/dns-query",
            ),
        ];
        for (name, host, label, url) in builtin {
            if url_lower == name || url_lower.contains(host) {
                info!("Using {} DOH", label);
                return Ok(url.parse().unwrap());
            }
        }
        // 国内服务商：地址里出现其域名即用标准查询路径
        let domestic = [
            ("doh.pub", "DNSPod", "https://doh.pub/dns-query"),
            ("dns.pub", "Tencent", "https://dns.pub/dns-query"),
            ("alidns.com", "Alibaba", "https://dns.alidns.com/dns-query"),
        ];
        for (host, label, url) in domestic {
            if url_lower.contains(host) {
                info!("Using {} DOH", label);
                return Ok(url.parse().unwrap());
            }
        }

        let uri: Uri = doh_url
            .parse()
            .map_err(|e| NetError::InvalidUrl(format!("Invalid DOH URL: {e}")))?;
        let scheme = uri
            .scheme_str()
            .ok_or_else(|| NetError::InvalidUrl("Missing DOH URL scheme".into()))?;
        if scheme != "https" {
            return Err(NetError::InvalidUrl("DOH URL requires HTTPS".into()));
        }
        if uri.host().is_none() {
            return Err(NetError::InvalidUrl("Missing host in DOH URL".into()));
        }
        Ok(uri)
    }

    /// 尚未配置 DoH 客户端的空解析器（由 [`Self::new`] 补齐）
    fn empty(ip_preference: impl Into<IpPreference>) -> Self {
        Self {
            ech_dns_policy: EchDnsPolicy::default(),
            doh_uri_ip: None,
            doh_uri_ech: None,
            transport: None,
            queries: FlightMutex::new(DohQueries::default()),
            ech_cache: Arc::new(RwLock::new(HashMap::new())),
            ech_negative_cache: Arc::new(RwLock::new(HashMap::new())),
            ip_cache: Arc::new(RwLock::new(HashMap::new())),
            ech_inflight: Arc::new(FlightMutex::new(HashMap::new())),
            ip_inflight: Arc::new(FlightMutex::new(HashMap::new())),
            route_state: Arc::new(RwLock::new(DnsRouteState::default())),
            ip_preference: ip_preference.into(),
            ipv6: Arc::default(),
            proxied: false,
            resolve_timeout: Duration::from_secs(5),
            query_count: AtomicU64::new(0),
        }
    }

    /// Lookup ECH config for a domain via HTTPS DNS record
    pub async fn lookup_ech_config(&self, domain: &str) -> Result<Option<Vec<u8>>> {
        // 定期清理过期缓存
        self.maybe_cleanup_caches();

        // Check cache first
        {
            let cache = self.ech_cache.read();
            if let Some(cached) = cache.get(domain) {
                if cached.expires_at > std::time::Instant::now() {
                    debug!("ECH config cache hit for {}", domain);
                    return Ok(Some(cached.config.clone()));
                }
            }
        }

        // 命中负缓存（确定无 ECH）则直接返回，避免重复查 HTTPS 记录
        if self.ech_negative_hit(domain) {
            debug!("ECH negative cache hit for {}", domain);
            return Ok(None);
        }

        let query_name = self.ech_dns_policy.query_name(domain);
        info!(
            "Looking up HTTPS record for ECH config: {} (query: {})",
            domain, query_name
        );

        let (notify, is_leader) = {
            let mut inflight = self.ech_inflight.lock();
            if let Some(existing) = inflight.get(domain) {
                (existing.clone(), false)
            } else {
                let notify = Arc::new(tokio::sync::watch::channel(false).0);
                inflight.insert(domain.to_string(), notify.clone());
                (notify, true)
            }
        };

        if !is_leader {
            let _ = notify.subscribe().wait_for(|done| *done).await;
            let cache = self.ech_cache.read();
            if let Some(cached) = cache.get(domain) {
                if cached.expires_at > std::time::Instant::now() {
                    debug!("ECH config cache hit for {}", domain);
                    return Ok(Some(cached.config.clone()));
                }
            }
            return Ok(None);
        }

        let _flight = FlightGuard {
            table: self.ech_inflight.clone(),
            key: domain.to_owned(),
            signal: notify,
        };
        self.lookup_ech_config_via_doh_get(domain).await
    }

    /// 从 HTTPS/SVCB 记录中提取 ECH 配置和 IP hint
    fn extract_hints_from_https(&self, https: &HTTPS) -> HttpsHints {
        use hickory_proto::rr::rdata::svcb::{SvcParamKey, SvcParamValue};

        let mut hints = HttpsHints::default();

        for (key, value) in https.svc_params().iter() {
            match key {
                SvcParamKey::EchConfig => {
                    if let SvcParamValue::EchConfig(ech_config) = value {
                        let bytes = Self::ensure_ech_config_list_len_prefix(ech_config.0.clone());
                        hints.ech_config = Some(bytes);
                    }
                }
                SvcParamKey::Ipv4Hint => {
                    if let SvcParamValue::Ipv4Hint(ipv4_hint) = value {
                        hints
                            .ipv4_hints
                            .extend(ipv4_hint.0.iter().map(|ip| IpAddr::V4(**ip)));
                    }
                }
                SvcParamKey::Ipv6Hint => {
                    if let SvcParamValue::Ipv6Hint(ipv6_hint) = value {
                        hints
                            .ipv6_hints
                            .extend(ipv6_hint.0.iter().map(|ip| IpAddr::V6(**ip)));
                    }
                }
                _ => {}
            }
        }

        hints
    }

    /// 兼容旧接口：仅提取 ECH 配置
    fn extract_ech_from_https(&self, https: &HTTPS) -> Option<Vec<u8>> {
        self.extract_hints_from_https(https).ech_config
    }

    fn ensure_ech_config_list_len_prefix(bytes: Vec<u8>) -> Vec<u8> {
        if bytes.len() >= 2 {
            let declared = u16::from_be_bytes([bytes[0], bytes[1]]) as usize;
            if declared == bytes.len().saturating_sub(2) {
                return bytes;
            }
        }

        if bytes.len() > u16::MAX as usize {
            warn!(
                "ECH config list too large ({} bytes), returning as-is",
                bytes.len()
            );
            return bytes;
        }

        let mut prefixed = Vec::with_capacity(bytes.len() + 2);
        let len = bytes.len() as u16;
        prefixed.extend_from_slice(&len.to_be_bytes());
        prefixed.extend_from_slice(&bytes);
        prefixed
    }

    fn suppress_ipv6(&self) -> bool {
        !self.proxied && self.ip_preference != IpPreference::PreferIpv6 && !self.ipv6.available()
    }

    fn cached_ips(&self, domain: &str) -> Option<Vec<IpAddr>> {
        let cache = self.ip_cache.read();
        let entry = cache.get(domain)?;
        if entry.expires_at <= std::time::Instant::now() {
            return None;
        }
        let suppress = self.suppress_ipv6();
        if entry.skipped_aaaa && !suppress {
            // 恢复双栈时可复用底层 A 应答，需要补齐之前没有查询的 AAAA。
            return None;
        }
        let mut ips = entry.addrs.clone();
        if suppress {
            crate::ipv6_probe::filter_unavailable_ips(&mut ips);
        }
        Some(ips)
    }

    /// Lookup IP addresses for a domain
    pub async fn lookup_ip(&self, domain: &str) -> Result<Vec<IpAddr>> {
        self.maybe_cleanup_caches();
        if let Some(ips) = self.cached_ips(domain) {
            return Ok(ips);
        }

        let query_name = self.ech_dns_policy.query_name(domain);
        debug!("Looking up IP for {} (query: {})", domain, query_name);

        let mut retried_partial = false;
        let notify = loop {
            let notify = {
                let mut inflight = self.ip_inflight.lock();
                if let Some(existing) = inflight.get(domain) {
                    existing.clone()
                } else {
                    let notify = Arc::new(tokio::sync::watch::channel(false).0);
                    inflight.insert(domain.to_owned(), notify.clone());
                    break notify;
                }
            };
            let _ = notify.subscribe().wait_for(|done| *done).await;
            if let Some(ips) = self.cached_ips(domain) {
                return Ok(ips);
            }
            // 等候 A 应答期间 IPv6 已恢复，重新参与去重并补齐 AAAA。
            if !retried_partial
                && self
                    .ip_cache
                    .read()
                    .get(domain)
                    .is_some_and(|e| e.skipped_aaaa)
            {
                retried_partial = true;
                continue;
            }
            return Err(NetError::Dns(format!("No IP found for {}", domain)));
        };

        let _flight = FlightGuard {
            table: self.ip_inflight.clone(),
            key: domain.to_owned(),
            signal: notify,
        };
        self.lookup_ip_via_doh_get(domain).await
    }

    /// 并行查询 ECH 配置和 IP 地址
    /// 如果 HTTPS 记录中包含 ipv4hint/ipv6hint，将 hint IP 合并到结果前面
    pub async fn lookup_ech_and_ip(&self, domain: &str) -> (Option<Vec<u8>>, Result<Vec<IpAddr>>) {
        let (ech_result, ip_result) =
            tokio::join!(self.lookup_ech_config(domain), self.lookup_ip(domain),);

        let ech_config = match ech_result {
            Ok(config) => config,
            Err(e) => {
                warn!("ECH lookup failed for {}: {}", domain, e);
                None
            }
        };

        // 尝试从 HTTPS 记录中获取 IP hint 并合并
        let ip_result = match ip_result {
            Ok(addrs) => Ok(addrs),
            Err(e) => Err(e),
        };

        (ech_config, ip_result)
    }

    pub async fn lookup_host(&self, domain: &str, force_refresh: bool) -> Result<LookupHostResult> {
        if force_refresh {
            self.clear_host_cache(domain);
        }

        let (ech_config, ip_result) = self.lookup_ech_and_ip(domain).await;
        let addrs = match ip_result {
            Ok(addrs) => self.order_addrs_by_rtt(addrs),
            Err(error) => {
                if ech_config.is_none() {
                    return Err(error);
                }
                warn!(
                    "IP lookup failed for {}, keeping ECH-only result: {}",
                    domain, error
                );
                Vec::new()
            }
        };
        // 只返回已经“实际连通验证过”的 sticky IP。
        // 冷启动时不要把排序后的首个地址直接提升为 preferred_ip，
        // 否则 query 模式会把一个未验证的单 IP 提前钉死给 rhttp，
        // 一旦这个边缘节点不稳定，就会持续触发连接重置/超时。
        let sticky = self.preferred_host_ip_for_addrs(domain, &addrs);
        let addrs = crate::egress::order_families(addrs, sticky, self.ip_preference);
        let preferred_ip = sticky.filter(|ip| addrs.first() == Some(ip));
        let ttl = self
            .remaining_ttl_for_host(domain)
            .unwrap_or_else(|| Duration::from_secs(DEFAULT_TTL_SECS));

        Ok(LookupHostResult {
            addrs,
            ech_config,
            preferred_ip,
            ttl,
        })
    }

    pub fn clear_host_cache(&self, domain: &str) {
        let mut queries = self.queries.lock();
        self.clear_query_cache(&mut queries);
        self.ip_cache.write().remove(domain);
        self.ech_cache.write().remove(domain);
        self.ech_negative_cache.write().remove(domain);
        self.route_state.write().preferred_host_ips.remove(domain);
    }

    pub fn clear_all_caches(&self) {
        let mut queries = self.queries.lock();
        self.clear_query_cache(&mut queries);
        self.ip_cache.write().clear();
        self.ech_cache.write().clear();
        self.ech_negative_cache.write().clear();
        self.clear_route_state();
    }

    // 清理与写入共用 queries 锁，避免检查代数之后、写缓存之前再次被刷新。
    fn clear_query_cache(&self, queries: &mut DohQueries) {
        queries.generation = queries.generation.wrapping_add(1);
        queries.cache.clear();
        queries.flights.clear();
        // 新请求不能加入清理前的主机级查询。旧任务仍可完成，但不能回填新缓存。
        self.ip_inflight.lock().clear();
        self.ech_inflight.lock().clear();
    }

    pub fn cache_stats(&self) -> DnsCacheStats {
        let now = std::time::Instant::now();
        let mut hosts = HashSet::new();

        let ip_count = {
            let cache = self.ip_cache.read();
            cache
                .iter()
                .filter(|(_, entry)| entry.expires_at > now)
                .map(|(domain, _)| {
                    hosts.insert(domain.clone());
                })
                .count()
        };
        let ech_count = {
            let cache = self.ech_cache.read();
            cache
                .iter()
                .filter(|(_, entry)| entry.expires_at > now)
                .map(|(domain, _)| {
                    hosts.insert(domain.clone());
                })
                .count()
        };
        let ech_negative_count = {
            let cache = self.ech_negative_cache.read();
            cache
                .iter()
                .filter(|(_, expires_at)| **expires_at > now)
                .map(|(domain, _)| {
                    hosts.insert(domain.clone());
                })
                .count()
        };
        let (preferred_ip_count, ip_rtt_count) = {
            let state = self.route_state.read();
            let preferred = state
                .preferred_host_ips
                .iter()
                .filter(|(_, entry)| entry.expires_at > now)
                .map(|(domain, _)| {
                    hosts.insert(domain.clone());
                })
                .count();
            let rtt = state
                .ip_rtt
                .values()
                .filter(|entry| entry.expires_at > now)
                .count();
            (preferred, rtt)
        };

        DnsCacheStats {
            resolver_count: 1,
            host_count: hosts.len(),
            ip_count,
            ech_count,
            ech_negative_count,
            ip_rtt_count,
            preferred_ip_count,
        }
    }

    pub fn cache_records(&self) -> Vec<DnsCacheRecord> {
        let now = std::time::Instant::now();
        let mut records = Vec::new();

        {
            let cache = self.ip_cache.read();
            for (host, entry) in cache.iter() {
                if entry.expires_at <= now {
                    continue;
                }
                records.push(DnsCacheRecord {
                    host: host.clone(),
                    kind: "ip",
                    values: entry.addrs.iter().map(|addr| addr.to_string()).collect(),
                    ttl_ms: Self::remaining_ttl_ms(entry.expires_at, now),
                });
            }
        }

        {
            let cache = self.ech_cache.read();
            for (host, entry) in cache.iter() {
                if entry.expires_at <= now {
                    continue;
                }
                records.push(DnsCacheRecord {
                    host: host.clone(),
                    kind: "ech",
                    values: vec![STANDARD.encode(entry.config.as_slice())],
                    ttl_ms: Self::remaining_ttl_ms(entry.expires_at, now),
                });
            }
        }

        {
            let cache = self.ech_negative_cache.read();
            for (host, expires_at) in cache.iter() {
                if *expires_at <= now {
                    continue;
                }
                records.push(DnsCacheRecord {
                    host: host.clone(),
                    kind: "ech_negative",
                    values: Vec::new(),
                    ttl_ms: Self::remaining_ttl_ms(*expires_at, now),
                });
            }
        }

        {
            let state = self.route_state.read();
            for (host, entry) in state.preferred_host_ips.iter() {
                if entry.expires_at <= now {
                    continue;
                }
                records.push(DnsCacheRecord {
                    host: host.clone(),
                    kind: "preferred_ip",
                    values: vec![entry.addr.to_string()],
                    ttl_ms: Self::remaining_ttl_ms(entry.expires_at, now),
                });
            }
        }

        records.sort_by(|a, b| a.host.cmp(&b.host).then(a.kind.cmp(b.kind)));
        records
    }

    fn remaining_ttl_ms(expires_at: std::time::Instant, now: std::time::Instant) -> u64 {
        let ms = expires_at
            .checked_duration_since(now)
            .unwrap_or_default()
            .as_millis();
        ms.min(u64::MAX as u128) as u64
    }

    pub fn preferred_host_ip(&self, domain: &str) -> Option<IpAddr> {
        let now = std::time::Instant::now();
        self.route_state
            .read()
            .preferred_host_ips
            .get(domain)
            .filter(|entry| entry.expires_at > now)
            .map(|entry| entry.addr)
    }

    pub fn preferred_host_ip_for_addrs(&self, domain: &str, addrs: &[IpAddr]) -> Option<IpAddr> {
        let now = std::time::Instant::now();
        let stale_candidate = {
            let state = self.route_state.read();
            let entry = state.preferred_host_ips.get(domain)?;
            if entry.expires_at > now && addrs.contains(&entry.addr) {
                return Some(entry.addr);
            }
            (entry.addr, entry.expires_at)
        };
        self.reconcile_preferred_host_ip_for_addrs(domain, addrs, stale_candidate)
    }

    /// 在单次 route 写锁内复核并清理过期/失效偏好：若并发写者已写入新偏好，
    /// 绝不被旧读结果误删。
    fn reconcile_preferred_host_ip_for_addrs(
        &self,
        domain: &str,
        addrs: &[IpAddr],
        observed: (IpAddr, std::time::Instant),
    ) -> Option<IpAddr> {
        let now = std::time::Instant::now();
        let mut state = self.route_state.write();
        let current = state.preferred_host_ips.get(domain)?;
        if current.expires_at > now && addrs.contains(&current.addr) {
            return Some(current.addr);
        }
        if current.expires_at <= now
            || (current.addr == observed.0 && current.expires_at == observed.1)
        {
            state.preferred_host_ips.remove(domain);
        }
        None
    }

    pub fn record_host_success(&self, domain: &str, addr: IpAddr) {
        let now = std::time::Instant::now();
        let mut state = self.route_state.write();
        state.preferred_host_ips.insert(
            domain.to_string(),
            CachedPreferredHostIp {
                addr,
                expires_at: now + Duration::from_secs(STICKY_IP_TTL_SECS),
            },
        );
        state.prune(now);
    }

    /// 仅当路由代次未推进时写入首选 IP 与 RTT，阻止切网前的在途握手回写旧网络结果。
    pub fn record_route_success_for_generation(
        &self,
        domain: &str,
        addr: IpAddr,
        rtt: Duration,
        expected_generation: u64,
    ) {
        let now = std::time::Instant::now();
        let mut state = self.route_state.write();
        if state.generation != expected_generation {
            return;
        }
        state.preferred_host_ips.insert(
            domain.to_string(),
            CachedPreferredHostIp {
                addr,
                expires_at: now + Duration::from_secs(STICKY_IP_TTL_SECS),
            },
        );
        state.ip_rtt.insert(
            addr,
            CachedIpRtt {
                rtt_ms: rtt.as_millis(),
                expires_at: now + Duration::from_secs(600),
            },
        );
        state.prune(now);
    }

    pub fn record_host_preference(&self, domain: &str, addr: IpAddr, ttl: Duration) {
        let ttl = if ttl > Duration::from_secs(STICKY_IP_TTL_SECS) {
            Duration::from_secs(STICKY_IP_TTL_SECS)
        } else if ttl < Duration::from_secs(MIN_TTL_SECS) {
            Duration::from_secs(MIN_TTL_SECS)
        } else {
            ttl
        };

        let now = std::time::Instant::now();
        let mut state = self.route_state.write();
        state.preferred_host_ips.insert(
            domain.to_string(),
            CachedPreferredHostIp {
                addr,
                expires_at: now + ttl,
            },
        );
        state.prune(now);
    }

    pub fn clear_preferred_host_ip(&self, domain: &str) {
        self.route_state.write().preferred_host_ips.remove(domain);
    }

    pub fn clear_preferred_host_ip_for_generation(&self, domain: &str, expected_generation: u64) {
        let mut state = self.route_state.write();
        if state.generation != expected_generation {
            return;
        }
        state.preferred_host_ips.remove(domain);
    }

    pub fn record_ip_rtt(&self, addr: IpAddr, rtt: Duration) {
        let now = std::time::Instant::now();
        let cached = CachedIpRtt {
            rtt_ms: rtt.as_millis(),
            expires_at: now + Duration::from_secs(600),
        };
        let mut state = self.route_state.write();
        state.ip_rtt.insert(addr, cached);
        state.prune(now);
    }

    pub fn order_addrs_by_rtt(&self, mut addrs: Vec<IpAddr>) -> Vec<IpAddr> {
        let now = std::time::Instant::now();
        let state = self.route_state.read();
        addrs.sort_by_key(|addr| {
            let rtt = state
                .ip_rtt
                .get(addr)
                .filter(|entry| entry.expires_at > now)
                .map(|entry| entry.rtt_ms)
                .unwrap_or(u128::MAX);
            let family_bias = if self.ip_preference != IpPreference::PreferIpv4 {
                if addr.is_ipv6() { 0 } else { 1 }
            } else {
                if addr.is_ipv4() { 0 } else { 1 }
            };
            (rtt, family_bias)
        });
        addrs
    }

    #[cfg(test)]
    pub(crate) fn test_seed_ip_answer(&self, domain: &str, addrs: Vec<IpAddr>, ttl: Duration) {
        let generation = self.queries.lock().generation;
        self.put_ip_cache(domain, addrs, ttl, generation, false);
    }

    /// 写入 IP 缓存，超过上限时淘汰过期条目
    fn put_ip_cache(
        &self,
        domain: &str,
        addrs: Vec<IpAddr>,
        ttl: Duration,
        generation: u64,
        skipped_aaaa: bool,
    ) {
        let queries = self.queries.lock();
        if queries.generation != generation {
            return;
        }
        let mut cache = self.ip_cache.write();
        cache.insert(
            domain.to_string(),
            CachedIpAddrs {
                skipped_aaaa,
                addrs,
                expires_at: std::time::Instant::now() + ttl,
            },
        );
        if cache.len() > MAX_CACHE_SIZE {
            Self::evict_expired(&mut cache);
        }
    }

    /// 写入 ECH 缓存，超过上限时淘汰过期条目
    fn put_ech_cache(&self, domain: &str, config: Vec<u8>, ttl: Duration, generation: u64) {
        let queries = self.queries.lock();
        if queries.generation != generation {
            return;
        }
        // 找到 ECH，清除可能存在的负缓存
        self.ech_negative_cache.write().remove(domain);
        let mut cache = self.ech_cache.write();
        cache.insert(
            domain.to_string(),
            CachedEchConfig {
                config,
                expires_at: std::time::Instant::now() + ttl,
            },
        );
        if cache.len() > MAX_CACHE_SIZE {
            Self::evict_expired_ech(&mut cache);
        }
    }

    /// 写入 ECH 负缓存（仅收到权威无 ECH 结果时调用），严格遵守硬上限淘汰。
    fn put_ech_negative(&self, domain: &str, generation: u64) {
        let queries = self.queries.lock();
        if queries.generation != generation {
            return;
        }
        let now = std::time::Instant::now();
        let expires_at = now + Duration::from_secs(ECH_NEGATIVE_TTL_SECS);
        let mut cache = self.ech_negative_cache.write();
        cache.insert(domain.to_string(), expires_at);
        if cache.len() > MAX_ECH_NEGATIVE_CACHE_SIZE {
            Self::evict_expired_ech_negative(&mut cache, now, MAX_ECH_NEGATIVE_CACHE_SIZE);
        }
    }

    fn evict_expired_ech_negative(
        cache: &mut HashMap<String, std::time::Instant>,
        now: std::time::Instant,
        max_size: usize,
    ) {
        cache.retain(|_, exp| *exp > now);
        if cache.len() > max_size {
            let remove_count = cache.len() - max_size;
            let mut entries: Vec<_> = cache.iter().map(|(k, exp)| (k.clone(), *exp)).collect();
            entries.sort_by_key(|(_, exp)| *exp);
            for (key, _) in entries.into_iter().take(remove_count) {
                cache.remove(&key);
            }
        }
    }

    /// 查询 ECH 负缓存是否命中且未过期
    fn ech_negative_hit(&self, domain: &str) -> bool {
        let now = std::time::Instant::now();
        self.ech_negative_cache
            .read()
            .get(domain)
            .map(|exp| *exp > now)
            .unwrap_or(false)
    }

    /// 淘汰过期 IP 缓存条目
    fn evict_expired(cache: &mut HashMap<String, CachedIpAddrs>) {
        let now = std::time::Instant::now();
        cache.retain(|_, v| v.expires_at > now);
        // 仍然超限，淘汰最早过期的条目
        if cache.len() > MAX_CACHE_SIZE {
            let remove_count = cache.len() - MAX_CACHE_SIZE + MAX_CACHE_SIZE / 10;
            let mut entries: Vec<_> = cache
                .iter()
                .map(|(k, v)| (k.clone(), v.expires_at))
                .collect();
            entries.sort_by_key(|(_, exp)| *exp);
            for (key, _) in entries.into_iter().take(remove_count) {
                cache.remove(&key);
            }
        }
    }

    /// 淘汰过期 ECH 缓存条目
    fn evict_expired_ech(cache: &mut HashMap<String, CachedEchConfig>) {
        let now = std::time::Instant::now();
        cache.retain(|_, v| v.expires_at > now);
        if cache.len() > MAX_CACHE_SIZE {
            let remove_count = cache.len() - MAX_CACHE_SIZE + MAX_CACHE_SIZE / 10;
            let mut entries: Vec<_> = cache
                .iter()
                .map(|(k, v)| (k.clone(), v.expires_at))
                .collect();
            entries.sort_by_key(|(_, exp)| *exp);
            for (key, _) in entries.into_iter().take(remove_count) {
                cache.remove(&key);
            }
        }
    }

    /// 定期清理所有过期缓存
    fn maybe_cleanup_caches(&self) {
        let count = self.query_count.fetch_add(1, Ordering::Relaxed);
        if count % CLEANUP_INTERVAL != 0 {
            return;
        }
        let now = std::time::Instant::now();
        self.ip_cache.write().retain(|_, v| v.expires_at > now);
        self.ech_cache.write().retain(|_, v| v.expires_at > now);
        self.ech_negative_cache.write().retain(|_, exp| *exp > now);
        let mut route_state = self.route_state.write();
        route_state.ip_rtt.retain(|_, v| v.expires_at > now);
        route_state
            .preferred_host_ips
            .retain(|_, v| v.expires_at > now);
    }

    fn remaining_ttl_for_host(&self, domain: &str) -> Option<Duration> {
        let now = std::time::Instant::now();
        let ip_ttl = self
            .ip_cache
            .read()
            .get(domain)
            .and_then(|entry| entry.expires_at.checked_duration_since(now));
        let ech_ttl = self
            .ech_cache
            .read()
            .get(domain)
            .and_then(|entry| entry.expires_at.checked_duration_since(now));

        match (ip_ttl, ech_ttl) {
            (Some(ip), Some(ech)) => Some(ip.min(ech)),
            (Some(ip), None) => Some(ip),
            (None, Some(ech)) => Some(ech),
            (None, None) => None,
        }
    }

    /// 将 TTL 秒数限制在合理范围内
    fn clamp_ttl(ttl_secs: u32) -> Duration {
        let clamped = (ttl_secs as u64).clamp(MIN_TTL_SECS, MAX_TTL_SECS);
        Duration::from_secs(clamped)
    }

    async fn lookup_ech_config_via_doh_get(&self, domain: &str) -> Result<Option<Vec<u8>>> {
        let generation = self.queries.lock().generation;
        let start = std::time::Instant::now();
        let Some(message) = self
            .doh_get_message_with(
                self.doh_uri_ech.as_ref(),
                domain,
                hickory_proto::rr::RecordType::HTTPS,
            )
            .await?
        else {
            return Ok(None);
        };

        for record in message.answers() {
            if let Some(hickory_proto::rr::RData::HTTPS(https)) = record.data() {
                if let Some(ech_config) = self.extract_ech_from_https(https) {
                    let ttl = Self::clamp_ttl(record.ttl());
                    self.put_ech_cache(domain, ech_config.clone(), ttl, generation);
                    debug!(
                        "ECH DoH GET lookup succeeded for {} in {} ms (TTL: {}s)",
                        domain,
                        start.elapsed().as_millis(),
                        ttl.as_secs(),
                    );
                    return Ok(Some(ech_config));
                }
            }
        }

        // 收到响应但记录中没有 ECH 参数：确定无 ECH，写入负缓存
        self.put_ech_negative(domain, generation);
        Ok(None)
    }

    async fn lookup_ip_via_doh_get(&self, domain: &str) -> Result<Vec<IpAddr>> {
        let generation = self.queries.lock().generation;
        let start = std::time::Instant::now();
        let mut addrs = Vec::new();
        let mut min_ttl = MAX_TTL_SECS as u32;

        let a = self.doh_get_message_with(
            self.doh_uri_ip.as_ref(),
            domain,
            hickory_proto::rr::RecordType::A,
        );
        let aaaa = self.doh_get_message_with(
            self.doh_uri_ip.as_ref(),
            domain,
            hickory_proto::rr::RecordType::AAAA,
        );
        let a_first = self.suppress_ipv6();
        let (a_result, aaaa_result) = if a_first {
            let result = a.await;
            let fallback = if has_ipv4_answer(&result) {
                Ok(None)
            } else {
                aaaa.await
            };
            (result, fallback)
        } else {
            tokio::join!(a, aaaa)
        };

        let skipped_aaaa = a_first && has_ipv4_answer(&a_result);
        if let Ok(Some(message)) = a_result {
            for record in message.answers() {
                if let Some(hickory_proto::rr::RData::A(a)) = record.data() {
                    addrs.push(IpAddr::V4(a.0));
                    min_ttl = min_ttl.min(record.ttl());
                }
            }
        }

        if let Ok(Some(message)) = aaaa_result {
            for record in message.answers() {
                if let Some(hickory_proto::rr::RData::AAAA(aaaa)) = record.data() {
                    addrs.push(IpAddr::V6(aaaa.0));
                    min_ttl = min_ttl.min(record.ttl());
                }
            }
        }

        if addrs.is_empty() {
            return Err(NetError::Dns(format!("No IP found for {}", domain)));
        }

        let addrs = crate::egress::order_families(addrs, None, self.ip_preference);
        let ttl = Self::clamp_ttl(min_ttl);
        self.put_ip_cache(domain, addrs.clone(), ttl, generation, skipped_aaaa);

        debug!(
            "IP DoH GET lookup succeeded for {} in {} ms (TTL: {}s)",
            domain,
            start.elapsed().as_millis(),
            ttl.as_secs(),
        );
        Ok(addrs)
    }

    async fn doh_get_message_with(
        &self,
        uri: Option<&Uri>,
        domain: &str,
        record_type: hickory_proto::rr::RecordType,
    ) -> Result<Option<hickory_proto::op::Message>> {
        self.doh_query(uri, domain, record_type, false).await
    }

    /// 优选单独使用公共端点，复用 DNS 报文校验与连接池。
    pub(crate) async fn edge_candidate_query(
        &self,
        endpoint: &str,
        domain: &str,
        record_type: hickory_proto::rr::RecordType,
    ) -> Option<hickory_proto::op::Message> {
        let uri = endpoint.parse().ok()?;
        self.doh_query(Some(&uri), domain, record_type, true)
            .await
            .ok()
            .flatten()
    }

    async fn doh_query(
        &self,
        uri: Option<&Uri>,
        domain: &str,
        record_type: hickory_proto::rr::RecordType,
        allow_nxdomain: bool,
    ) -> Result<Option<hickory_proto::op::Message>> {
        let (Some(_), Some(uri)) = (self.transport.as_ref(), uri) else {
            return Ok(None);
        };
        let start = std::time::Instant::now();

        use hickory_proto::op::{Edns, Message, Query};
        use hickory_proto::rr::Name;
        use std::str::FromStr;

        // 仅替换 DNS 查询名；缓存、TLS SNI 和证书校验仍使用真实目标域名。
        let query_name = self.ech_dns_policy.query_name(domain);
        let fqdn = if query_name.ends_with('.') {
            query_name.to_string()
        } else {
            format!("{}.", query_name)
        };
        let name = Name::from_str(&fqdn)
            .map_err(|e| NetError::Dns(format!("Invalid domain {}: {}", domain, e)))?;

        let mut request = Message::new();
        request.add_query(Query::query(name, record_type));
        request.set_recursion_desired(true);
        let mut edns = Edns::new();
        edns.set_version(0);
        edns.set_max_payload(1232);
        *request.extensions_mut() = Some(edns);

        let bytes = request
            .to_vec()
            .map_err(|e| NetError::Dns(format!("Failed to encode DNS query: {}", e)))?;
        let encoded = URL_SAFE_NO_PAD.encode(bytes);

        let scheme = uri.scheme_str().unwrap_or("https");
        let authority = uri
            .authority()
            .ok_or_else(|| NetError::InvalidUrl("Missing DOH authority".to_string()))?;
        let path = uri
            .path()
            .map_or_else(|| "/".to_owned(), |path| path.as_encoded_str().into_owned());
        let url = format!("{}://{}{}?dns={}", scheme, authority, path, encoded);

        let (gate, generation) = {
            let mut queries = self.queries.lock();
            if let Some(cached) = queries.cache.get(&url)
                && cached.expires > std::time::Instant::now()
            {
                debug!("DoH answer reused for {domain} {record_type} (query: {query_name})");
                return Ok(Some(cached.remaining()));
            }
            queries.flights.retain(|_, gate| gate.strong_count() > 0);
            let gate = queries
                .flights
                .get(&url)
                .and_then(Weak::upgrade)
                .unwrap_or_else(|| {
                    let gate = Arc::new(AsyncMutex::new(None));
                    queries.flights.insert(url.clone(), Arc::downgrade(&gate));
                    gate
                });
            (gate, queries.generation)
        };
        // 同批调用共享成功或失败；leader 被取消会释放锁，等待者能重新查询。
        // 表里只持弱引用，失败不会变成长时间负缓存，也不会串行重试同一批失败。
        let mut shared_result = gate.lock().await;
        if let Some(result) = shared_result.as_ref() {
            return result
                .as_ref()
                .map(|message| Some(message.clone()))
                .map_err(NetError::replicate);
        }
        let result = self.fetch_doh_message(&url, &request, allow_nxdomain).await;
        if let Ok(message) = &result {
            let ttl = message.answers().iter().map(|r| r.ttl()).min().unwrap_or(0) as u64;
            if ttl > 0 {
                let now = std::time::Instant::now();
                let mut queries = self.queries.lock();
                // 清缓存期间完成的旧查询不得重新填入公共缓存。
                if queries.generation == generation {
                    queries.cache.retain(|_, entry| entry.expires > now);
                    if queries.cache.len() >= MAX_CACHE_SIZE
                        && let Some(oldest) = queries
                            .cache
                            .iter()
                            .min_by_key(|(_, entry)| entry.expires)
                            .map(|(key, _)| key.clone())
                    {
                        queries.cache.remove(&oldest);
                    }
                    queries.cache.insert(
                        url,
                        CachedDohMessage {
                            message: message.clone(),
                            stored: now,
                            expires: now + Duration::from_secs(ttl.min(MAX_TTL_SECS)),
                        },
                    );
                }
            }
        }
        *shared_result = Some(result.as_ref().cloned().map_err(NetError::replicate));
        debug!(
            "DoH GET {domain} {record_type} (query: {query_name}) completed in {} ms",
            start.elapsed().as_millis()
        );
        result.map(Some)
    }

    async fn fetch_doh_message(
        &self,
        url: &str,
        request: &hickory_proto::op::Message,
        allow_nxdomain: bool,
    ) -> Result<hickory_proto::op::Message> {
        let transport = self
            .transport
            .as_ref()
            .expect("transport checked by caller");

        // RFC 8484 的 GET 形式：查询放在 ?dns= 里，便于 DoH 服务端与 CDN 缓存
        let response = tokio::time::timeout(self.resolve_timeout, transport.get(url.to_owned()))
            .await
            .map_err(|_| NetError::Timeout)??;

        if !(200..300).contains(&response.status) {
            return Err(NetError::Dns(format!(
                "DoH GET http error: {}",
                response.status
            )));
        }
        if let Some(content_type) = response.content_type.as_deref()
            && !content_type.starts_with("application/dns-message")
        {
            return Err(NetError::Dns(format!(
                "Unsupported Content-Type: {content_type}"
            )));
        }
        let body = response.body;

        let message = hickory_proto::op::Message::from_vec(&body)
            .map_err(|e| NetError::Dns(format!("Invalid DNS response: {}", e)))?;

        if message.message_type() != hickory_proto::op::MessageType::Response
            || message.id() != request.id()
            || message.op_code() != request.op_code()
            || message.queries() != request.queries()
            || message.truncated()
        {
            return Err(NetError::Dns("Mismatched or truncated DoH response".into()));
        }
        if message.response_code() != hickory_proto::op::ResponseCode::NoError
            && !(allow_nxdomain
                && message.response_code() == hickory_proto::op::ResponseCode::NXDomain)
        {
            return Err(NetError::Dns(format!(
                "DoH DNS error: {}",
                message.response_code()
            )));
        }
        Ok(message)
    }
}

#[cfg(test)]
mod bootstrap_tests {
    use super::*;

    fn ip(value: &str) -> IpAddr {
        value.parse().unwrap()
    }

    fn strings(values: &[&str]) -> Vec<String> {
        values.iter().map(|value| (*value).to_owned()).collect()
    }

    #[test]
    fn bootstrap_config_reads_both_lists_and_defaults_to_empty() {
        let config: crate::NetConfig = serde_json::from_str(
            r#"{"doh_server_bootstrap_ips":["1.1.1.1","2606:4700:4700::1111"],
                "doh_server_ech_bootstrap_ips":["223.5.5.5"]}"#,
        )
        .unwrap();
        assert_eq!(
            DohBootstrap::parse(
                &config.doh_server_bootstrap_ips,
                &config.doh_server_ech_bootstrap_ips
            ),
            DohBootstrap {
                server: vec![ip("1.1.1.1"), ip("2606:4700:4700::1111")],
                ech: vec![ip("223.5.5.5")],
            }
        );

        let absent: crate::NetConfig = serde_json::from_str("{}").unwrap();
        assert!(
            DohBootstrap::parse(
                &absent.doh_server_bootstrap_ips,
                &absent.doh_server_ech_bootstrap_ips
            )
            .is_empty()
        );
    }

    #[test]
    fn bootstrap_parse_ignores_invalid_and_duplicate_entries() {
        let parsed = DohBootstrap::parse(
            &strings(&[" 1.1.1.1 ", "dns.example", "", "1.1.1.1", "1.0.0.1:443"]),
            &strings(&["not-an-ip"]),
        );
        assert_eq!(parsed.server, vec![ip("1.1.1.1")]);
        assert!(parsed.ech.is_empty());
    }

    #[test]
    fn bootstrap_hosts_are_keyed_by_doh_domain() {
        let bootstrap = DohBootstrap {
            server: vec![ip("1.1.1.1")],
            ech: vec![ip("1.1.1.1"), ip("1.0.0.1")],
        };
        let same = DnsResolver::parse_doh_url("https://DNS.Example/dns-query").unwrap();
        let hosts = bootstrap.hosts(&same, &same);
        assert_eq!(hosts.len(), 1);
        assert_eq!(hosts["dns.example"], vec![ip("1.1.1.1"), ip("1.0.0.1")]);

        let other = DnsResolver::parse_doh_url("https://ech.example/dns-query").unwrap();
        let hosts = bootstrap.hosts(&same, &other);
        assert_eq!(hosts["dns.example"], vec![ip("1.1.1.1")]);
        assert_eq!(hosts["ech.example"], vec![ip("1.1.1.1"), ip("1.0.0.1")]);

        assert!(DohBootstrap::default().hosts(&same, &other).is_empty());
    }

    /// 换了备用 IP 要换解析器（连接器里带着旧地址）；没配时与原来的共享实例是同一个。
    #[tokio::test]
    async fn shared_resolver_is_keyed_by_bootstrap_addresses() {
        let registry = FlightMutex::new(SharedResolverRegistry::new(4));
        let url = "https://bootstrap-key.example/dns-query";
        let shared = |bootstrap: DohBootstrap| {
            DnsResolver::shared_in_with_bootstrap(
                &registry,
                url,
                None,
                false,
                None,
                None,
                Some(EchDnsPolicy::default()),
                bootstrap,
            )
        };
        let one = DohBootstrap {
            server: vec![ip("192.0.2.1")],
            ech: Vec::new(),
        };
        let two = DohBootstrap {
            server: vec![ip("192.0.2.2")],
            ech: Vec::new(),
        };
        let first = shared(one.clone()).await.unwrap();
        assert!(Arc::ptr_eq(&first, &shared(one).await.unwrap()));
        assert!(!Arc::ptr_eq(&first, &shared(two).await.unwrap()));

        let plain = shared(DohBootstrap::default()).await.unwrap();
        assert!(!Arc::ptr_eq(&first, &plain));
        let legacy = DnsResolver::shared_in(
            &registry,
            url,
            None,
            false,
            None,
            None,
            Some(EchDnsPolicy::default()),
        )
        .await
        .unwrap();
        assert!(Arc::ptr_eq(&plain, &legacy));
    }
}
