//! 实例级 Cloudflare 节点优选。接入约定见 docs/edge-select.md。

mod candidates;
mod cfnet;
mod race;

use std::{
    collections::VecDeque,
    net::{IpAddr, SocketAddr},
    sync::{Arc, OnceLock},
    time::Duration,
};

use jiff::Timestamp;
use parking_lot::Mutex;
use rama::http::{Body, Request};
use rama::net::{
    address::{HostRef, OptPort},
    uri::Uri,
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tokio::{runtime::Handle, sync::OnceCell, task::AbortHandle, time::Instant};

use crate::{
    IpPreference, UpstreamProxyConfig,
    client::HttpEgressClient,
    dns::DnsResolver,
    egress::EgressConnector,
    error::{NetError, causes},
    ipv6_probe::Ipv6Route,
    mirror::FingerprintTemplates,
    system_proxy::{self, ProxyChoice},
};

use candidates::AtlasCache;
use race::{Family, ProbeFailure, ProbeResult, RaceResult};

const AUTO_INTERVAL: Duration = Duration::from_secs(60);
const AUTO_WINDOW: Duration = Duration::from_secs(3600);
const AUTO_LIMIT: usize = 4;
const MANUAL_COOLDOWN: Duration = Duration::from_secs(10);
const OFFLINE_RETRY: Duration = Duration::from_secs(10);
const FAILED_RETRY: Duration = Duration::from_secs(300);
const WINNER_FAILURE_WINDOW: Duration = Duration::from_secs(60);
const CONFIG_CHANGE_DEBOUNCE: Duration = Duration::from_millis(500);

// 不派生 Debug：Atlas 地址的路径和查询参数可能带访问凭证，避免整份配置被打进日志。
#[derive(Clone, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Config {
    enabled: bool,
    #[serde(default)]
    hosts: Vec<String>,
    #[serde(default)]
    probe_host: String,
    #[serde(default, deserialize_with = "deserialize_atlas_url")]
    atlas_routes_url: Option<Uri>,
    #[serde(default)]
    community_domains: bool,
    #[serde(default)]
    state: Option<Value>,
}

fn deserialize_atlas_url<'de, D>(input: D) -> Result<Option<Uri>, D::Error>
where
    D: serde::Deserializer<'de>,
{
    // 设计依据见 docs/edge-select.md §Atlas 接口。解析错误不能带出原始地址。
    let raw = Option::<String>::deserialize(input)?;
    raw.as_deref()
        .map(str::trim)
        .filter(|raw| !raw.is_empty())
        .map(|raw| {
            let invalid = || serde::de::Error::custom("invalid Atlas URL");
            if !raw.is_ascii() || raw.chars().any(char::is_whitespace) {
                return Err(invalid());
            }
            let url: Uri = raw.parse().map_err(|_| invalid())?;
            if url.scheme_str() != Some("https")
                || url.userinfo().is_some()
                || url.host().is_none_or(HostRef::is_empty)
                || matches!(url.port(), OptPort::Empty | OptPort::Set(0))
                || url.fragment().is_some()
            {
                return Err(invalid());
            }
            Ok(url)
        })
        .transpose()
}

fn normalize_host(host: &str) -> String {
    host.trim().trim_end_matches('.').to_ascii_lowercase()
}

fn valid_host(host: &str) -> bool {
    !host.is_empty()
        && host.len() <= 253
        && host.parse::<IpAddr>().is_err()
        && host.split('.').all(|label| {
            !label.is_empty()
                && label.len() <= 63
                && !label.starts_with('-')
                && !label.ends_with('-')
                && label
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'-')
        })
}

pub(crate) fn host_matches(hosts: &[String], host: &str) -> bool {
    let host = normalize_host(host);
    hosts.iter().any(|suffix| {
        host == *suffix
            || host
                .strip_suffix(suffix)
                .is_some_and(|prefix| prefix.ends_with('.'))
    })
}

impl Config {
    pub(crate) fn parse(json: &str) -> Option<Self> {
        let mut config: Self = serde_json::from_str(json).ok()?;
        config
            .hosts
            .iter_mut()
            .for_each(|host| *host = normalize_host(host));
        config.hosts.sort_unstable();
        config.hosts.dedup();
        config.probe_host = normalize_host(&config.probe_host);
        if config.enabled
            && (config.hosts.is_empty()
                || !config.hosts.iter().all(|host| valid_host(host))
                || !valid_host(&config.probe_host))
        {
            return None;
        }
        Some(config)
    }
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct Winner {
    ip: IpAddr,
    rtt_ms: u64,
    selected_at: String,
}

impl Winner {
    fn status(&self) -> Value {
        json!({
            "ip": self.ip,
            "family": if self.ip.is_ipv4() { "v4" } else { "v6" },
            "rttMs": self.rtt_ms,
            "selectedAt": self.selected_at,
        })
    }
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct Persisted {
    probe_host: String,
    winner: Option<Winner>,
    #[serde(default)]
    budget: PersistedBudget,
}

#[derive(Default, Deserialize, Serialize)]
struct PersistedBudget {
    auto: Vec<i64>,
    last_attempt: Option<i64>,
    manual: Option<i64>,
}

#[derive(Clone, Copy, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
enum Phase {
    #[default]
    Idle,
    Racing,
    Ready,
    Failed,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum RaceTrigger {
    Automatic,
    Manual,
    ConfigurationChanged,
}

#[derive(Default)]
struct Budget {
    auto: VecDeque<Instant>,
    last_attempt: Option<Instant>,
    manual: Option<Instant>,
    clock: Option<(Instant, i64)>,
}

impl Budget {
    fn snapshot(&self) -> PersistedBudget {
        let Some((anchor, unix)) = self.clock else {
            return PersistedBudget::default();
        };
        // 固定两种时钟的换算原点，连续轮询时相同状态的落盘值保持一致。
        let time = |at: Instant| match at.checked_duration_since(anchor) {
            Some(after) => unix + after.as_secs() as i64,
            None => unix - anchor.duration_since(at).as_secs() as i64,
        };
        PersistedBudget {
            auto: self.auto.iter().copied().map(time).collect(),
            last_attempt: self.last_attempt.map(time),
            manual: self.manual.map(time),
        }
    }

    fn restore(&mut self, saved: &PersistedBudget) {
        let now = Instant::now();
        let unix = Timestamp::now().as_second();
        self.clock = Some((now, unix));
        let time = |at: i64| {
            let age = unix
                .checked_sub(at)
                .and_then(|age| u64::try_from(age).ok())?;
            (age < AUTO_WINDOW.as_secs())
                .then(|| now.checked_sub(Duration::from_secs(age)))
                .flatten()
        };
        let mut auto = saved
            .auto
            .iter()
            .copied()
            .filter_map(time)
            .collect::<Vec<_>>();
        auto.sort_unstable();
        auto.dedup();
        self.auto = auto.into_iter().rev().take(AUTO_LIMIT).rev().collect();
        self.last_attempt = saved
            .last_attempt
            .and_then(time)
            .max(self.auto.back().copied());
        self.manual = saved.manual.and_then(time);
    }

    fn manual_ready(&self, now: Instant) -> bool {
        self.manual
            .is_none_or(|at| now.duration_since(at) >= MANUAL_COOLDOWN)
    }

    fn begin(&mut self, now: Instant, trigger: RaceTrigger) -> bool {
        while self
            .auto
            .front()
            .is_some_and(|at| now.duration_since(*at) >= AUTO_WINDOW)
        {
            self.auto.pop_front();
        }
        if trigger == RaceTrigger::Manual {
            if !self.manual_ready(now) {
                return false;
            }
            self.manual = Some(now);
        } else if trigger == RaceTrigger::Automatic {
            if self.auto.len() >= AUTO_LIMIT
                || self
                    .last_attempt
                    .is_some_and(|at| now.duration_since(at) < AUTO_INTERVAL)
            {
                return false;
            }
            self.auto.push_back(now);
        }
        self.clock
            .get_or_insert_with(|| (now, Timestamp::now().as_second()));
        self.last_attempt = Some(now);
        true
    }

    fn offline(&mut self, started: Instant, trigger: RaceTrigger) {
        // 断网的这一轮退还自动额度。更早的有效竞速仍受原有间隔约束。
        if trigger == RaceTrigger::Automatic && self.auto.back() == Some(&started) {
            self.auto.pop_back();
        }
        self.last_attempt = self
            .auto
            .back()
            .copied()
            .max(self.manual.filter(|at| *at != started));
    }
}

#[derive(Default)]
struct State {
    configured: bool,
    config: Option<Config>,
    phase: Phase,
    winner: Option<Winner>,
    last_good: Option<Winner>,
    revision: u64,
    failures: Option<Instant>,
    job_id: u64,
    job: Option<(AbortHandle, RaceTrigger)>,
    tested: usize,
    passed: usize,
    last_error: Option<&'static str>,
    last_race_at: Option<String>,
    retry_at: Option<Instant>,
    budget: Budget,
    atlas: AtlasCache,
    public_dns: Arc<OnceCell<DnsResolver>>,
}

impl State {
    fn cancel(&mut self) {
        if let Some((job, _)) = self.job.take() {
            job.abort();
        }
        self.job_id = self.job_id.wrapping_add(1);
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SelectedEdge {
    pub(crate) addr: SocketAddr,
    pub(crate) revision: u64,
}

type Invalidate = Box<dyn Fn(&[String], Option<u64>) + Send + Sync>;

pub(crate) struct EdgeSelect {
    state: Mutex<State>,
    runtime: Handle,
    network: Arc<ProbeNetwork>,
    invalidate: OnceLock<Invalidate>,
}

impl EdgeSelect {
    pub(crate) fn new(network: ProbeNetwork) -> Arc<Self> {
        Arc::new(Self {
            state: Mutex::default(),
            runtime: Handle::current(),
            network: Arc::new(network),
            invalidate: OnceLock::new(),
        })
    }

    pub(crate) fn on_change(
        &self,
        callback: impl Fn(&[String], Option<u64>) + Send + Sync + 'static,
    ) {
        assert!(self.invalidate.set(Box::new(callback)).is_ok());
    }

    pub(crate) fn configure(self: &Arc<Self>, mut config: Config) {
        let restore = config
            .state
            .take()
            .and_then(|state| serde_json::from_value::<Persisted>(state).ok());
        let mut state = self.state.lock();
        // 同实例先收到停用再收到启用，才算主动开启。重建后的首次下发沿用自动预算。
        let reenabled = state.configured && state.config.is_none() && config.enabled;
        state.configured = true;
        let next = config.enabled.then_some(config);
        if state.config == next {
            return;
        }
        let old = state.config.take();
        let sources_changed = matches!((&old, &next), (Some(old), Some(next))
            if old.atlas_routes_url != next.atlas_routes_url
                || old.community_domains != next.community_domains);
        let restore = restore.filter(|_| !reenabled);
        if old.is_none()
            && state.budget.last_attempt.is_none()
            && let (Some(saved), Some(next)) = (&restore, &next)
            && saved.probe_host == next.probe_host
        {
            state.budget.restore(&saved.budget);
        }
        if let Some(config) = &old {
            self.publish(&mut state, None, &config.hosts);
        }
        state.cancel();
        state.last_good = match (&old, &next) {
            (Some(old), Some(new)) if old.probe_host == new.probe_host => state.last_good.take(),
            (None, Some(new)) => restore
                .filter(|saved| saved.probe_host == new.probe_host)
                .and_then(|saved| saved.winner)
                .filter(|winner| {
                    cfnet::is_cloudflare(winner.ip)
                        && !cfnet::is_skipped(winner.ip)
                        && winner.selected_at.parse::<Timestamp>().is_ok()
                }),
            _ => None,
        };
        if old
            .as_ref()
            .and_then(|config| config.atlas_routes_url.as_ref())
            != next
                .as_ref()
                .and_then(|config| config.atlas_routes_url.as_ref())
        {
            state.atlas = AtlasCache::default();
        }
        state.config = next;
        state.phase = Phase::Idle;
        state.tested = 0;
        state.passed = 0;
        state.last_error = None;
        state.last_race_at = None;
        state.retry_at = None;
        self.start(
            &mut state,
            if sources_changed || reenabled {
                RaceTrigger::ConfigurationChanged
            } else {
                RaceTrigger::Automatic
            },
        );
    }

    pub(crate) fn reset_network(self: &Arc<Self>) {
        let mut state = self.state.lock();
        // 新任务使用新解析器。仍在退出的旧任务只持有旧缓存和旧连接池。
        state.public_dns = Arc::default();
        let Some(config) = state.config.clone() else {
            return;
        };
        let trigger = match state.job {
            Some((_, RaceTrigger::ConfigurationChanged)) => RaceTrigger::ConfigurationChanged,
            _ => RaceTrigger::Automatic,
        };
        state.cancel();
        self.publish(&mut state, None, &config.hosts);
        state.phase = Phase::Idle;
        state.retry_at = None;
        self.start(&mut state, trigger);
    }

    pub(crate) fn touch(self: &Arc<Self>, host: &str) {
        let mut state = self.state.lock();
        if !matches!(state.phase, Phase::Idle | Phase::Failed)
            || state.retry_at.is_some_and(|retry| retry > Instant::now())
            || state
                .config
                .as_ref()
                .is_none_or(|config| !host_matches(&config.hosts, host))
        {
            return;
        }
        self.start(&mut state, RaceTrigger::Automatic);
    }

    pub(crate) fn target(&self, host: &str, port: u16) -> Option<SelectedEdge> {
        let state = self.state.lock();
        let config = state.config.as_ref()?;
        let winner = state.winner.as_ref()?;
        host_matches(&config.hosts, host).then_some(SelectedEdge {
            addr: SocketAddr::new(winner.ip, port),
            revision: state.revision,
        })
    }

    pub(crate) fn record(self: &Arc<Self>, edge: SelectedEdge, success: bool) {
        let mut state = self.state.lock();
        if edge.revision != state.revision
            || state.winner.as_ref().map(|winner| winner.ip) != Some(edge.addr.ip())
        {
            return;
        }
        if success {
            state.failures = None;
            return;
        }
        let now = Instant::now();
        if state
            .failures
            .replace(now)
            .is_some_and(|at| now.duration_since(at) <= WINNER_FAILURE_WINDOW)
        {
            let hosts = state
                .config
                .as_ref()
                .expect("赢家只在启用时可用")
                .hosts
                .clone();
            self.publish(&mut state, None, &hosts);
            state.last_good = None;
            if state.job.is_none() && !self.start(&mut state, RaceTrigger::Automatic) {
                state.phase = Phase::Failed;
                state.last_error = Some("winner connection failed");
                state.retry_at = Some(now + FAILED_RETRY);
            }
        }
    }

    pub(crate) fn with_current_edge(&self, edge: SelectedEdge, register: impl FnOnce()) -> bool {
        let state = self.state.lock();
        if edge.revision != state.revision {
            return false;
        }
        // 登记已连上的旧节点与赢家更新共用同一把锁，清理不会漏掉刚完成的连接。
        register();
        true
    }

    pub(crate) fn reselect(self: &Arc<Self>, reason: &str) -> i32 {
        let mut state = self.state.lock();
        if state.config.is_none() || self.network.fixed_override() {
            return -1;
        }
        if !state.budget.manual_ready(Instant::now()) {
            return 1;
        }
        state.cancel();
        if self.start(&mut state, RaceTrigger::Manual) {
            tracing::debug!(reason, "Cloudflare edge reselect started");
            0
        } else {
            -1
        }
    }

    pub(crate) fn status(&self) -> Value {
        let state = self.state.lock();
        if state.config.is_none() {
            let mut status = disabled_status();
            // 空对象由宿主写回，停用后重新开启时不会复用旧赢家。
            status["state"] = json!({});
            return status;
        }
        let persisted = state.config.as_ref().map(|config| Persisted {
            probe_host: config.probe_host.clone(),
            winner: state.last_good.clone(),
            budget: state.budget.snapshot(),
        });
        json!({
            "enabled": state.config.is_some(),
            "phase": state.phase,
            "winner": state.winner.as_ref().map(Winner::status),
            "tested": state.tested,
            "passed": state.passed,
            "lastError": state.last_error,
            "lastRaceAt": state.last_race_at,
            "state": persisted,
        })
    }

    fn publish(&self, state: &mut State, winner: Option<Winner>, hosts: &[String]) {
        let retired = state.winner.as_ref().map(|_| state.revision);
        let changed = state.winner.as_ref().map(|winner| winner.ip)
            != winner.as_ref().map(|winner| winner.ip);
        state.winner = winner;
        state.failures = None;
        if changed {
            state.revision = state.revision.wrapping_add(1);
            if let Some(invalidate) = self.invalidate.get() {
                invalidate(hosts, retired);
            }
        }
    }

    fn start(self: &Arc<Self>, state: &mut State, trigger: RaceTrigger) -> bool {
        let Some(config) = state.config.clone() else {
            return false;
        };
        let started = Instant::now();
        if self.network.fixed_override() || state.job.is_some() {
            return false;
        }
        let delayed = trigger == RaceTrigger::ConfigurationChanged;
        let validate = !delayed && trigger == RaceTrigger::Automatic && state.last_good.is_some();
        if !validate && !delayed && !state.budget.begin(started, trigger) {
            return false;
        }
        state.phase = Phase::Racing;
        state.tested = 0;
        state.passed = 0;
        state.last_error = None;
        if !delayed {
            state.last_race_at = Some(Timestamp::now().to_string());
        }
        state.job_id = state.job_id.wrapping_add(1);
        let job_id = state.job_id;
        let weak = Arc::downgrade(self);
        let network = self.network.clone();
        let public_dns = state.public_dns.clone();
        let sticky = state.last_good.as_ref().map(|winner| winner.ip);
        let mut atlas = state.atlas.clone();
        let task = self.runtime.spawn(async move {
            let started = if delayed {
                // 每次变更替换定时任务。到期后才开始收集来源并记录测速时间。
                tokio::time::sleep_until(started + CONFIG_CHANGE_DEBOUNCE).await;
                let Some(selector) = weak.upgrade() else {
                    return;
                };
                let mut state = selector.state.lock();
                if state.job_id != job_id {
                    return;
                }
                let now = Instant::now();
                state.budget.begin(now, trigger);
                state.last_race_at = Some(Timestamp::now().to_string());
                now
            } else {
                started
            };
            let result = network.run(&config, sticky, validate, &mut atlas, &public_dns).await;
            let Some(selector) = weak.upgrade() else {
                return;
            };
            let mut state = selector.state.lock();
            if state.job_id != job_id {
                return;
            }
            state.job = None;
            state.atlas = atlas;
            state.tested = result.tested;
            state.passed = result.passed;
            state.last_error = result.error;
            if result.offline && !validate {
                state.budget.offline(started, trigger);
            }
            if let Some((ip, rtt)) = result.winner {
                let winner = Winner {
                    ip,
                    rtt_ms: rtt.as_millis().min(u64::MAX as u128) as u64,
                    selected_at: Timestamp::now().to_string(),
                };
                state.last_good = Some(winner.clone());
                state.phase = Phase::Ready;
                state.retry_at = None;
                selector.publish(&mut state, Some(winner), &config.hosts);
            } else if validate && result.offline {
                // 设备此刻连不出去，说明不了上次赢家的好坏：留着它，稍后有请求时再校验。
                state.phase = Phase::Failed;
                state.retry_at = Some(Instant::now() + OFFLINE_RETRY);
                selector.publish(&mut state, None, &config.hosts);
            } else if validate {
                // 上次赢家确实不通：丢掉它，回到原有的自动竞速，额度在这里才消耗。
                // 额度不够时停在空闲，等后续请求在额度允许时触发，与没有上次赢家时一致。
                state.last_good = None;
                selector.publish(&mut state, None, &config.hosts);
                state.phase = Phase::Idle;
                state.last_error = None;
                state.retry_at = None;
                selector.start(&mut state, RaceTrigger::Automatic);
            } else {
                state.phase = Phase::Failed;
                state.retry_at = Some(
                    Instant::now()
                        + if result.offline {
                            OFFLINE_RETRY
                        } else {
                            FAILED_RETRY
                        },
                );
                selector.publish(&mut state, None, &config.hosts);
            }
        });
        state.job = Some((task.abort_handle(), trigger));
        true
    }

    #[cfg(test)]
    pub(crate) fn install_test_winner(&self, hosts: &[&str], ip: IpAddr) {
        let mut state = self.state.lock();
        let hosts = hosts
            .iter()
            .map(|host| host.to_string())
            .collect::<Vec<_>>();
        state.config = Some(Config {
            enabled: true,
            hosts: hosts.clone(),
            probe_host: hosts[0].clone(),
            atlas_routes_url: None,
            community_domains: false,
            state: None,
        });
        self.publish(
            &mut state,
            Some(Winner {
                ip,
                rtt_ms: 1,
                selected_at: Timestamp::now().to_string(),
            }),
            &hosts,
        );
        state.phase = Phase::Ready;
    }
}

impl Drop for EdgeSelect {
    fn drop(&mut self) {
        self.state.get_mut().cancel();
    }
}

#[cfg(test)]
type TestRace = Box<
    dyn Fn(&Config) -> std::pin::Pin<Box<dyn std::future::Future<Output = RaceResult> + Send>>
        + Send
        + Sync,
>;

pub(crate) struct ProbeNetwork {
    preference: IpPreference,
    dns: Option<Arc<DnsResolver>>,
    ipv6: Arc<Ipv6Route>,
    templates: Arc<FingerprintTemplates>,
    upstream_proxy: Option<UpstreamProxyConfig>,
    system_proxy: Option<UpstreamProxyConfig>,
    server_ip: bool,
    #[cfg(test)]
    test_race: Option<TestRace>,
    /// 只在校验上次赢家时使用；不设则沿用 `test_race`。
    #[cfg(test)]
    test_validate: Option<TestRace>,
}

impl ProbeNetwork {
    pub(crate) fn new(
        config: &crate::NetConfig,
        dns: Option<Arc<DnsResolver>>,
        ipv6: Arc<Ipv6Route>,
        templates: Arc<FingerprintTemplates>,
    ) -> Self {
        Self {
            preference: config.effective_ip_preference(),
            dns,
            ipv6,
            templates,
            upstream_proxy: config
                .upstream_proxy
                .clone()
                .filter(UpstreamProxyConfig::is_valid),
            system_proxy: config
                .system_proxy
                .clone()
                .filter(UpstreamProxyConfig::is_valid),
            server_ip: config
                .server_ip
                .as_deref()
                .is_some_and(|ip| ip.trim().parse::<IpAddr>().is_ok()),
            #[cfg(test)]
            test_race: None,
            #[cfg(test)]
            test_validate: None,
        }
    }

    fn fixed_override(&self) -> bool {
        self.upstream_proxy.is_some() || self.system_proxy.is_some() || self.server_ip
    }

    async fn run(
        self: &Arc<Self>,
        config: &Config,
        sticky: Option<IpAddr>,
        validate: bool,
        atlas: &mut AtlasCache,
        public_dns: &OnceCell<DnsResolver>,
    ) -> RaceResult {
        #[cfg(test)]
        if let Some(test_race) = validate
            .then_some(self.test_validate.as_ref())
            .flatten()
            .or(self.test_race.as_ref())
        {
            return test_race(config).await;
        }
        if matches!(
            system_proxy::choose_async(self.system_proxy.as_ref(), &config.probe_host, 443).await,
            ProxyChoice::Proxy(_)
        ) {
            return RaceResult {
                error: Some("probe host uses a proxy"),
                ..Default::default()
            };
        }
        let Ok(public_dns) = public_dns
            .get_or_try_init(|| {
                DnsResolver::new(
                    candidates::PUBLIC_DOH_ENDPOINTS[0],
                    None,
                    self.preference,
                    None,
                    self.system_proxy.clone(),
                )
            })
            .await
        else {
            return RaceResult {
                error: Some("public DoH setup failed"),
                ..Default::default()
            };
        };
        let family = Family {
            preference: self.preference,
            ipv6: self.preference == IpPreference::PreferIpv6 || self.ipv6.available(),
        };
        let ips = if validate {
            sticky
                .into_iter()
                .filter(|ip| match family.preference {
                    IpPreference::PreferIpv4 => ip.is_ipv4(),
                    IpPreference::PreferIpv6 => ip.is_ipv6() && family.ipv6,
                    IpPreference::Auto => family.ipv6 || ip.is_ipv4(),
                })
                .collect()
        } else {
            let atlas_client = self.client(None, false);
            candidates::gather(config, sticky, family, &atlas_client, public_dns, atlas).await
        };
        let host: Arc<str> = config.probe_host.as_str().into();
        race::run(ips, family, |ip, patient| {
            let network = self.clone();
            let host = host.clone();
            async move { network.probe(&host, ip, patient).await }
        })
        .await
    }

    fn client(&self, pin: Option<IpAddr>, patient: bool) -> HttpEgressClient {
        let (tcp, tls) = if patient { (5, 6) } else { (2, 3) };
        let mut egress = EgressConnector::new(
            self.dns.clone(),
            self.upstream_proxy.clone(),
            self.system_proxy.clone(),
            None,
            Duration::from_secs(tcp + tls),
        )
        .with_ip_policy(self.preference, self.ipv6.clone());
        if let Some(ip) = pin {
            egress = egress
                .with_pins(vec![ip])
                .with_probe_timeouts(Duration::from_secs(tcp), Duration::from_secs(tls));
        }
        HttpEgressClient::new(Arc::new(egress), Some(self.templates.clone()))
    }

    async fn probe(&self, host: &str, ip: IpAddr, patient: bool) -> ProbeResult {
        let start = Instant::now();
        let client = self.client(Some(ip), patient);
        let mut request = Request::builder().uri(format!("https://{host}/cdn-cgi/trace"));
        if let Some(agent) = self
            .templates
            .prepared_snapshot()
            .and_then(|template| template.user_agent.clone())
        {
            request = request.header("user-agent", agent);
        }
        let request = request
            .body(Body::empty())
            .map_err(|_| ProbeFailure::Rejected)?;
        let http_timeout = Duration::from_secs(if patient { 4 } else { 2 });
        // 探测任务仅持有请求 future 的指针，避免在派发和轮询时搬运完整建连状态。
        let response = Box::pin(client.send(request, None, Some(http_timeout)))
            .await
            .map_err(|error| {
                if causes(error.as_ref()).any(|cause| {
                    matches!(
                        cause.downcast_ref::<NetError>(),
                        Some(NetError::Timeout | NetError::ReceiveTimeout)
                    )
                }) {
                    ProbeFailure::Timeout
                } else if crate::error::is_route_unreachable(error.as_ref()) {
                    ProbeFailure::Offline
                } else {
                    ProbeFailure::Rejected
                }
            })?;
        if response.status().as_u16() != 200 {
            return Err(ProbeFailure::Rejected);
        }
        let body = tokio::time::timeout(
            http_timeout,
            candidates::read_body(response.into_body(), 8192),
        )
        .await
        .map_err(|_| ProbeFailure::Timeout)?
        .map_err(|_| ProbeFailure::Rejected)?;
        if !trace_matches(&body, host) {
            return Err(ProbeFailure::Rejected);
        }
        Ok(start.elapsed())
    }
}

pub(crate) fn disabled_status() -> Value {
    json!({
        "enabled": false, "phase": Phase::Idle, "winner": null,
        "tested": 0, "passed": 0, "lastError": null, "lastRaceAt": null, "state": null,
    })
}

fn trace_matches(body: &[u8], host: &str) -> bool {
    std::str::from_utf8(body).is_ok_and(|body| {
        body.lines()
            .any(|line| line.strip_prefix("h=") == Some(host))
    })
}

#[cfg(test)]
pub(crate) fn test_selector(fixed: bool) -> Arc<EdgeSelect> {
    let config = crate::NetConfig {
        server_ip: fixed.then(|| "192.0.2.1".to_owned()),
        ..Default::default()
    };
    EdgeSelect::new(test_network(&config))
}

#[cfg(test)]
fn test_network(config: &crate::NetConfig) -> ProbeNetwork {
    ProbeNetwork::new(
        config,
        None,
        Arc::default(),
        Arc::new(
            FingerprintTemplates::with_runtime_selection(
                None,
                std::env::consts::OS,
                None,
                None,
                None,
            )
            .unwrap(),
        ),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn at(start: Instant, seconds: u64) -> Instant {
        start + Duration::from_secs(seconds)
    }

    #[test]
    fn auto_budget_counts_four_starts_per_rolling_hour_and_manual_has_own_cooldown() {
        let now = Instant::now();
        let mut budget = Budget::default();
        assert!(budget.begin(now, RaceTrigger::Automatic));
        assert!(!budget.begin(at(now, 59), RaceTrigger::Automatic));
        for second in [60, 120, 180] {
            assert!(budget.begin(at(now, second), RaceTrigger::Automatic));
        }
        assert!(!budget.begin(at(now, 240), RaceTrigger::Automatic));
        assert!(budget.begin(at(now, 240), RaceTrigger::Manual));
        assert!(!budget.begin(at(now, 249), RaceTrigger::Manual));
        assert!(budget.begin(at(now, 250), RaceTrigger::Manual));
        assert!(!budget.begin(at(now, 3599), RaceTrigger::Automatic));
        assert!(budget.begin(at(now, 3600), RaceTrigger::Automatic));
    }

    #[test]
    fn restoring_state_preserves_the_recent_race_budget() {
        let mut budget = Budget::default();
        assert!(budget.begin(Instant::now(), RaceTrigger::Automatic));
        let mut restored = Budget::default();
        restored.restore(&budget.snapshot());
        assert_eq!(restored.auto.len(), 1);
        assert!(!restored.begin(Instant::now(), RaceTrigger::Automatic));
    }

    #[test]
    fn outage_refunds_the_round_without_refunding_prior_rounds() {
        let now = Instant::now();
        let mut budget = Budget::default();
        assert!(budget.begin(now, RaceTrigger::Automatic));
        assert!(budget.begin(at(now, 60), RaceTrigger::Automatic));
        budget.offline(at(now, 60), RaceTrigger::Automatic);
        assert_eq!(budget.auto.len(), 1);
        assert!(budget.begin(at(now, 70), RaceTrigger::Automatic));
    }

    #[test]
    fn config_normalizes_suffixes_and_validates_probe_and_atlas() {
        let config = Config::parse(
            r#"{
            "enabled":true, "hosts":["Example.Com.","example.com"],
            "probeHost":" EXAMPLE.COM ", "atlasRoutesUrl":" "
        }"#,
        )
        .unwrap();
        assert_eq!(config.hosts, vec!["example.com"]);
        assert_eq!(config.probe_host, "example.com");
        assert!(config.atlas_routes_url.is_none());
        for host in ["example.com", "cdn.Example.com."] {
            assert!(host_matches(&config.hosts, host));
        }
        for host in ["fakeexample.com", "example.com.other"] {
            assert!(!host_matches(&config.hosts, host));
        }
        assert!(
            Config::parse(r#"{"enabled":true,"hosts":["a.test"],"probeHost":"https://b.test"}"#)
                .is_none()
        );
        assert!(Config::parse(r#"{"enabled":true,"hosts":["a.test"],"probeHost":"b.test","atlasRoutesUrl":"http://b.test"}"#).is_none());
    }

    #[test]
    fn atlas_url_validation_matches_shared_cases() {
        let cases = [
            ("https://atlas.test/v1/routes", true),
            ("https://atlas.test", true),
            ("https://atlas.test:8443/v1/routes?key=abc", true),
            ("https://ATLAS.test/V1/Routes", true),
            ("https://192.0.2.1/v1/routes", true),
            ("https://[2001:db8::1]:8443/v1/routes", true),
            ("http://atlas.test/v1/routes", false),
            ("ftp://atlas.test/v1/routes", false),
            ("atlas.test/v1/routes", false),
            ("https:///v1/routes", false),
            ("https://user@atlas.test/v1/routes", false),
            ("https://user:pass@atlas.test/v1/routes", false),
            ("https://atlas.test:65536/v1/routes", false),
            ("https://atlas.test:0/v1/routes", false),
            ("https://atlas.test:/v1/routes", false),
            ("https://atlas.test:abc/v1/routes", false),
            ("https://atlas.test/v1/routes#frag", false),
            ("https://atlas.test/v1/ routes", false),
            ("https://例子.test/v1/routes", false),
            (" \t https://atlas.test:65535/v1/routes\r\n", true),
            ("https://@atlas.test/v1/routes", false),
            ("https://atlas.test/v1/routes#", false),
        ];
        for (url, accepted) in cases {
            let json = json!({"enabled": false, "atlasRoutesUrl": url}).to_string();
            let config = serde_json::from_str::<Config>(&json);
            assert_eq!(config.is_ok(), accepted, "{url:?}");
            if let Ok(config) = config {
                assert!(config.atlas_routes_url.is_some());
            }
        }
        for value in [Value::Null, json!(""), json!(" \t\n")] {
            let json = json!({"enabled": false, "atlasRoutesUrl": value}).to_string();
            assert!(Config::parse(&json).unwrap().atlas_routes_url.is_none());
        }
    }

    #[tokio::test]
    async fn invalid_atlas_config_returns_minus_one_without_changing_live_state() {
        let selector = test_selector(true);
        selector.install_test_winner(&["a.test"], "104.18.1.1".parse().unwrap());
        let url = "https://original.test/private/routes?key=original";
        {
            let mut state = selector.state.lock();
            let config = state.config.as_mut().unwrap();
            config.atlas_routes_url = Some(url.parse().unwrap());
            config.community_domains = true;
        }
        let before = selector.status();
        let winner = selector.target("a.test", 443).unwrap();
        let invalid = json!({
            "enabled": false, "hosts": ["b.test"], "probeHost": "b.test",
            "atlasRoutesUrl": "https://atlas.test:65536/v1/routes", "communityDomains": false,
        })
        .to_string();

        let code = crate::ffi::set_edge_select_config(Some(&invalid), || Some(selector.clone()));

        assert_eq!(code, -1);
        assert_eq!(selector.status(), before);
        assert_eq!(selector.target("a.test", 443), Some(winner));
        let state = selector.state.lock();
        let config = state.config.as_ref().unwrap();
        assert!(config.enabled && config.community_domains);
        assert_eq!(config.atlas_routes_url.as_ref().unwrap().to_string(), url);
    }

    #[tokio::test]
    async fn custom_atlas_urls_with_ports_paths_and_queries_invalidate_cached_tables() {
        let selector = test_selector(true);
        let config = |url| {
            Config::parse(
                &json!({"enabled": true, "hosts": ["a.test"], "probeHost": "a.test",
                    "atlasRoutesUrl": url})
                .to_string(),
            )
            .unwrap()
        };
        let first = "https://nodes.example.net:8443/custom/routes?family=all";
        let second = "https://nodes.example.net:8443/custom/routes?region=cn";
        selector.configure(config(first));
        let ip = "104.18.1.1".parse().unwrap();
        {
            let mut state = selector.state.lock();
            let url = state
                .config
                .as_ref()
                .unwrap()
                .atlas_routes_url
                .as_ref()
                .unwrap();
            assert_eq!(url.to_string(), first);
            state
                .atlas
                .store(Instant::now(), Duration::from_secs(120), vec![ip]);
        }
        selector.configure(config(first));
        assert_eq!(selector.state.lock().atlas.ips_at(Instant::now()), &[ip]);
        // 状态会回传宿主并落盘，不能带出 Atlas 地址的任何部分。
        let status = selector.status().to_string();
        for part in ["nodes.example.net", "custom/routes", "family=all"] {
            assert!(!status.contains(part), "{status}");
        }
        selector.configure(config(second));
        assert!(
            selector
                .state
                .lock()
                .atlas
                .ips_at(Instant::now())
                .is_empty()
        );
        selector.configure(config(first));
        assert!(
            selector
                .state
                .lock()
                .atlas
                .ips_at(Instant::now())
                .is_empty()
        );
    }

    #[tokio::test]
    async fn source_changes_debounce_and_bypass_a_recent_automatic_race() {
        let mut network = test_network(&crate::NetConfig::default());
        let (started, mut events) = tokio::sync::mpsc::unbounded_channel();
        network.test_race = Some(Box::new(move |config| {
            let sources = (config.atlas_routes_url.clone(), config.community_domains);
            let started = started.clone();
            Box::pin(async move {
                started.send(sources).unwrap();
                RaceResult {
                    winner: Some(("104.18.0.1".parse().unwrap(), Duration::from_millis(4))),
                    ..Default::default()
                }
            })
        }));
        let selector = EdgeSelect::new(network);
        let initial =
            Config::parse(r#"{"enabled":true,"hosts":["a.test"],"probeHost":"a.test"}"#).unwrap();
        selector.configure(initial.clone());
        assert_eq!(events.recv().await, Some((None, false)));
        assert_eq!(selector.status()["phase"], "ready");

        let mut final_config = initial;
        final_config.atlas_routes_url = Some("https://nodes.example.net/routes".parse().unwrap());
        selector.configure(final_config.clone());
        tokio::task::yield_now().await;
        assert!(events.try_recv().is_err());
        final_config.community_domains = true;
        selector.configure(final_config.clone());
        selector.configure(final_config.clone());
        assert_eq!(selector.status()["phase"], "racing");
        assert_eq!(
            tokio::time::timeout(Duration::from_secs(2), events.recv())
                .await
                .unwrap(),
            Some((final_config.atlas_routes_url, true))
        );
        assert_eq!(selector.status()["phase"], "ready");
        assert_eq!(selector.state.lock().budget.auto.len(), 1);
        assert!(events.try_recv().is_err());
    }

    #[tokio::test]
    async fn reenabling_debounces_and_races_again_with_a_full_automatic_budget() {
        let (selector, mut races) = selector_with_test_races();
        let enabled =
            Config::parse(r#"{"enabled":true,"hosts":["a.test"],"probeHost":"a.test"}"#).unwrap();
        let disabled = Config::parse(r#"{"enabled":false}"#).unwrap();
        selector.configure(enabled.clone());
        assert_eq!(races.recv().await, Some(()));
        assert!(selector.target("a.test", 443).is_some());
        let auto = {
            let mut state = selector.state.lock();
            let first = state.budget.auto[0];
            for seconds in [60, 120, 180] {
                state
                    .budget
                    .auto
                    .push_front(first - Duration::from_secs(seconds));
            }
            assert_eq!(state.budget.auto.len(), AUTO_LIMIT);
            state.budget.auto.clone()
        };

        selector.configure(disabled.clone());
        assert!(selector.target("a.test", 443).is_none());
        let queued_at = Instant::now();
        selector.configure(enabled.clone());
        tokio::task::yield_now().await;
        assert!(races.try_recv().is_err());
        selector.configure(disabled);
        selector.configure(enabled);
        assert_eq!(selector.status()["phase"], "racing");
        assert!(selector.status()["lastRaceAt"].is_null());
        assert_eq!(
            tokio::time::timeout(Duration::from_secs(2), races.recv())
                .await
                .unwrap(),
            Some(())
        );
        assert!(queued_at.elapsed() >= CONFIG_CHANGE_DEBOUNCE);
        assert_eq!(selector.status()["phase"], "ready");
        assert!(selector.target("a.test", 443).is_some());
        let state = selector.state.lock();
        assert_eq!(state.budget.auto, auto);
        assert!(state.budget.manual.is_none());
        assert!(races.try_recv().is_err());
    }

    /// 跑一轮真竞速，取出宿主会回传的状态：带赢家 104.18.0.1，自动额度刚用过一次。
    async fn persisted_state_after_one_race() -> (Config, Value) {
        let (initial, mut races) = selector_with_test_races();
        let enabled =
            Config::parse(r#"{"enabled":true,"hosts":["a.test"],"probeHost":"a.test"}"#).unwrap();
        initial.configure(enabled.clone());
        assert_eq!(races.recv().await, Some(()));
        (enabled, initial.status()["state"].clone())
    }

    /// 校验与整轮竞速分开给结果、分开计数。整轮竞速固定选出 104.18.0.2。
    fn selector_with_validation(
        validation: impl Fn() -> RaceResult + Send + Sync + 'static,
    ) -> (
        Arc<EdgeSelect>,
        tokio::sync::mpsc::UnboundedReceiver<&'static str>,
    ) {
        let mut network = test_network(&crate::NetConfig::default());
        let (events, received) = tokio::sync::mpsc::unbounded_channel();
        let validated = events.clone();
        network.test_validate = Some(Box::new(move |_| {
            let result = validation();
            let validated = validated.clone();
            Box::pin(async move {
                validated.send("validate").unwrap();
                result
            })
        }));
        network.test_race = Some(Box::new(move |_| {
            let events = events.clone();
            Box::pin(async move {
                events.send("race").unwrap();
                RaceResult {
                    winner: Some(("104.18.0.2".parse().unwrap(), Duration::from_millis(4))),
                    ..Default::default()
                }
            })
        }));
        (EdgeSelect::new(network), received)
    }

    fn passing_validation() -> RaceResult {
        RaceResult {
            winner: Some(("104.18.0.1".parse().unwrap(), Duration::from_millis(4))),
            tested: 1,
            passed: 1,
            ..Default::default()
        }
    }

    #[tokio::test]
    async fn first_enabled_config_on_a_rebuilt_core_uses_the_restored_automatic_budget() {
        let (mut enabled, state) = persisted_state_after_one_race().await;
        enabled.state = Some(state);
        let (rebuilt, mut events) = selector_with_validation(passing_validation);
        rebuilt.configure(enabled.clone());
        rebuilt.configure(enabled);
        // 额度刚用过，整轮竞速发不了车；上次的赢家只校验一次就恢复可用。
        assert_eq!(events.recv().await, Some("validate"));
        assert!(events.try_recv().is_err());
        assert_eq!(rebuilt.status()["phase"], "ready");
        assert_eq!(
            rebuilt.target("a.test", 443).unwrap().addr.ip(),
            "104.18.0.1".parse::<IpAddr>().unwrap()
        );
        let state = rebuilt.state.lock();
        assert_eq!(state.budget.auto.len(), 1);
        assert!(state.last_good.is_some());
        assert!(state.job.is_none());
    }

    #[tokio::test]
    async fn stale_restored_winner_waits_for_the_automatic_budget_when_it_is_spent() {
        let (mut enabled, state) = persisted_state_after_one_race().await;
        enabled.state = Some(state);
        let (rebuilt, mut events) = selector_with_validation(RaceResult::default);
        rebuilt.configure(enabled);
        assert_eq!(events.recv().await, Some("validate"));
        tokio::task::yield_now().await;
        // 上次的赢家不通，额度又没到：和没有上次赢家时一样停在空闲，不再反复校验。
        assert!(events.try_recv().is_err());
        assert_eq!(rebuilt.status()["phase"], "idle");
        assert!(rebuilt.status()["lastError"].is_null());
        assert!(rebuilt.target("a.test", 443).is_none());
        rebuilt.touch("a.test");
        tokio::task::yield_now().await;
        assert!(events.try_recv().is_err());
        let state = rebuilt.state.lock();
        assert_eq!(state.budget.auto.len(), 1);
        assert!(state.last_good.is_none());
        assert!(state.retry_at.is_none());
        assert!(state.job.is_none());
    }

    #[tokio::test]
    async fn stale_restored_winner_falls_back_to_a_budgeted_automatic_race() {
        let (mut enabled, mut state) = persisted_state_after_one_race().await;
        // 上一轮竞速发生在两分钟前，自动额度的间隔已过。
        let budget = &mut state["budget"];
        let earlier = budget["last_attempt"].as_i64().unwrap() - 120;
        budget["last_attempt"] = json!(earlier);
        budget["auto"] = json!([earlier]);
        enabled.state = Some(state);
        let (rebuilt, mut events) = selector_with_validation(RaceResult::default);
        rebuilt.configure(enabled);
        assert_eq!(events.recv().await, Some("validate"));
        assert_eq!(events.recv().await, Some("race"));
        assert_eq!(rebuilt.status()["phase"], "ready");
        assert_eq!(
            rebuilt.target("a.test", 443).unwrap().addr.ip(),
            "104.18.0.2".parse::<IpAddr>().unwrap()
        );
        // 校验没占额度，随后的整轮竞速占了一次。
        assert_eq!(rebuilt.state.lock().budget.auto.len(), 2);
        assert!(events.try_recv().is_err());
    }

    #[tokio::test]
    async fn network_reset_revalidates_the_previous_winner_before_racing() {
        let (selector, mut events) = selector_with_validation(passing_validation);
        selector.configure(
            Config::parse(r#"{"enabled":true,"hosts":["a.test"],"probeHost":"a.test"}"#).unwrap(),
        );
        assert_eq!(events.recv().await, Some("race"));
        assert!(selector.target("a.test", 443).is_some());

        selector.reset_network();
        // 重置时先撤赢家，校验通过后才恢复；不等额度，也不整轮重测。
        assert!(selector.target("a.test", 443).is_none());
        assert_eq!(events.recv().await, Some("validate"));
        assert!(events.try_recv().is_err());
        assert_eq!(selector.status()["phase"], "ready");
        assert!(selector.target("a.test", 443).is_some());
        assert_eq!(selector.state.lock().budget.auto.len(), 1);
    }

    #[tokio::test]
    async fn offline_validation_keeps_the_previous_winner_for_a_later_retry() {
        let (mut enabled, state) = persisted_state_after_one_race().await;
        enabled.state = Some(state);
        let (rebuilt, mut events) = selector_with_validation(|| RaceResult {
            error: Some("no candidate passed"),
            offline: true,
            tested: 1,
            ..Default::default()
        });
        rebuilt.configure(enabled);
        assert_eq!(events.recv().await, Some("validate"));
        // 设备自己断网时不丢上次的赢家，按断网的间隔稍后重新校验。
        assert_eq!(rebuilt.status()["phase"], "failed");
        assert!(rebuilt.target("a.test", 443).is_none());
        rebuilt.touch("a.test");
        tokio::task::yield_now().await;
        assert!(events.try_recv().is_err());
        let state = rebuilt.state.lock();
        assert!(state.last_good.is_some());
        assert_eq!(state.budget.auto.len(), 1);
        let retry = state.retry_at.unwrap().duration_since(Instant::now());
        assert!(retry <= OFFLINE_RETRY && retry > OFFLINE_RETRY / 2);
    }

    fn selector_with_test_races() -> (Arc<EdgeSelect>, tokio::sync::mpsc::UnboundedReceiver<()>) {
        let mut network = test_network(&crate::NetConfig::default());
        let (started, races) = tokio::sync::mpsc::unbounded_channel();
        network.test_race = Some(Box::new(move |_| {
            let started = started.clone();
            Box::pin(async move {
                started.send(()).unwrap();
                RaceResult {
                    winner: Some(("104.18.0.1".parse().unwrap(), Duration::from_millis(4))),
                    ..Default::default()
                }
            })
        }));
        (EdgeSelect::new(network), races)
    }

    #[tokio::test]
    async fn network_reset_discards_the_dedicated_public_resolver_even_when_disabled() {
        let selector = test_selector(true);
        let old = selector.state.lock().public_dns.clone();
        assert!(
            old.set(
                DnsResolver::new(
                    candidates::PUBLIC_DOH_ENDPOINTS[0],
                    None,
                    IpPreference::Auto,
                    None,
                    None,
                )
                .await
                .unwrap()
            )
            .is_ok()
        );

        selector.reset_network();

        let state = selector.state.lock();
        assert!(!Arc::ptr_eq(&old, &state.public_dns));
        assert!(state.public_dns.get().is_none());
    }

    #[tokio::test]
    async fn network_reset_cancels_old_work_and_manual_reselect_obeys_cooldown() {
        let mut network = test_network(&crate::NetConfig::default());
        let (started, mut events) = tokio::sync::mpsc::unbounded_channel();
        let first_dropped = Arc::new(tokio::sync::Notify::new());
        let dropped = first_dropped.clone();
        let calls = std::sync::atomic::AtomicUsize::new(0);
        network.test_race = Some(Box::new(move |_| {
            let call = calls.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
            let dropped = dropped.clone();
            let started = started.clone();
            Box::pin(async move {
                struct DropSignal(Arc<tokio::sync::Notify>);
                impl Drop for DropSignal {
                    fn drop(&mut self) {
                        self.0.notify_one();
                    }
                }
                let _guard = (call == 0).then(|| DropSignal(dropped));
                started.send(call).unwrap();
                if call == 0 {
                    return std::future::pending().await;
                }
                RaceResult {
                    winner: Some(("104.18.0.1".parse().unwrap(), Duration::from_millis(4))),
                    tested: 1,
                    passed: 1,
                    ..Default::default()
                }
            })
        }));
        let selector = EdgeSelect::new(network);
        let config =
            Config::parse(r#"{"enabled":true,"hosts":["example.com"],"probeHost":"example.com"}"#)
                .unwrap();
        selector.configure(config.clone());
        assert_eq!(events.recv().await, Some(0));
        selector.configure(config);
        assert_eq!(selector.status()["phase"], "racing");

        selector.reset_network();
        first_dropped.notified().await;
        assert_eq!(selector.status()["phase"], "idle");
        assert_eq!(selector.reselect("test"), 0);
        assert_eq!(selector.reselect("test"), 1);
        assert_eq!(events.recv().await, Some(1));
        assert_eq!(selector.status()["phase"], "ready");
        assert_eq!(
            selector.target("cdn.example.com", 443).unwrap().addr.ip(),
            "104.18.0.1".parse::<IpAddr>().unwrap()
        );
    }

    #[test]
    fn trace_requires_the_exact_host_line() {
        assert!(trace_matches(
            b"ip=192.0.2.1\r\nh=example.com\r\n",
            "example.com"
        ));
        for body in [
            b"h=example.com.fake".as_slice(),
            b"other=h=example.com",
            b"h=www.example.com",
            b"h=example.com ",
        ] {
            assert!(!trace_matches(body, "example.com"));
        }
    }

    #[tokio::test]
    async fn state_roundtrip_restores_only_a_candidate_and_disable_clears_it() {
        let selector = test_selector(true);
        let host = "example.com";
        let ip = "104.18.1.2".parse().unwrap();
        selector.install_test_winner(&[host], ip);
        {
            let mut state = selector.state.lock();
            state.last_good = state.winner.clone();
        }
        let initial = selector.status();
        assert_eq!(initial["winner"]["family"], "v4");
        assert!(
            initial["winner"]["selectedAt"]
                .as_str()
                .unwrap()
                .ends_with('Z')
        );
        let config =
            json!({"enabled":true, "hosts":[host], "probeHost":host, "state":initial["state"]});
        let next = test_selector(true);
        next.configure(Config::parse(&config.to_string()).unwrap());
        assert_eq!(next.status()["state"], initial["state"]);
        assert!(next.status()["winner"].is_null());

        selector.configure(Config::parse(r#"{"enabled":false}"#).unwrap());
        assert_eq!(selector.status()["state"], json!({}));
        assert_eq!(selector.status()["enabled"], false);
        assert!(selector.target(host, 443).is_none());
    }

    #[tokio::test]
    async fn second_failure_demotes_the_winner_and_old_feedback_cannot_demote_a_new_winner() {
        let selector = test_selector(true);
        let host = "example.com";
        let ip = "104.18.1.2".parse().unwrap();
        selector.install_test_winner(&[host], ip);
        let first = selector.target(host, 443).unwrap();
        selector.record(first, false);
        assert!(selector.target(host, 443).is_some());
        selector.record(first, true);
        selector.record(first, false);
        assert!(selector.target(host, 443).is_some());
        selector.record(first, false);
        assert!(selector.target(host, 443).is_none());
        assert_eq!(selector.status()["phase"], "failed");

        selector.install_test_winner(&[host], ip);
        selector.record(first, false);
        selector.record(first, false);
        assert!(selector.target(host, 443).is_some());
    }
}
