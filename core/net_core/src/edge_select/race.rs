//! 探测收敛、超时复测及地址族选优。

use std::{future::Future, net::IpAddr, time::Duration};

use tokio::{task::JoinSet, time::Instant};

use crate::IpPreference;

#[derive(Clone, Copy)]
pub(super) struct Family {
    pub preference: IpPreference,
    pub ipv6: bool,
}

impl Family {
    pub fn prefer_v6(self) -> bool {
        match self.preference {
            IpPreference::PreferIpv4 => false,
            IpPreference::PreferIpv6 => true,
            IpPreference::Auto => self.ipv6,
        }
    }

    fn pick(self, passes: &[(IpAddr, Duration)]) -> Option<(IpAddr, Duration)> {
        let fastest = |v6| {
            passes
                .iter()
                .copied()
                .filter(|(ip, _)| ip.is_ipv6() == v6)
                .min_by_key(|(_, latency)| *latency)
        };
        match (fastest(self.prefer_v6()), fastest(!self.prefer_v6())) {
            (Some((_, preferred)), Some(other))
                if self.preference == IpPreference::Auto
                    && preferred > other.1 + other.1.max(Duration::from_millis(300)) =>
            {
                Some(other)
            }
            (Some(preferred), _) => Some(preferred),
            (None, other) => other,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum ProbeFailure {
    Timeout,
    Offline,
    /// 连接被拒、不许联网、网络已关闭：多半是设备自己出不去，但连接被拒也可能来自对端，
    /// 要有别的候选对照才能当作断网。
    Refused,
    Rejected,
}

pub(super) type ProbeResult = Result<Duration, ProbeFailure>;

#[derive(Default)]
pub(super) struct RaceResult {
    pub winner: Option<(IpAddr, Duration)>,
    pub tested: usize,
    pub passed: usize,
    pub offline: bool,
    pub error: Option<&'static str>,
}

const CONCURRENCY: usize = 8;
const GRACE: Duration = Duration::from_millis(400);
const FAMILY_GRACE: Duration = Duration::from_millis(1500);
const BUDGET: Duration = Duration::from_secs(4);
// 队列仍有地址时，将一半预算留给后续候选。见 docs/edge-select.md §候选与竞速。
const QUEUED_PROBE_TIMEOUT: Duration = Duration::from_secs(2);
const MAX_PASSES: usize = 4;
const PATIENT_CANDIDATES: usize = 4;

async fn run_pass<F, Fut>(
    candidates: &[IpAddr],
    family: Family,
    patient: bool,
    probe: &F,
) -> Vec<(IpAddr, ProbeResult)>
where
    F: Fn(IpAddr, bool) -> Fut,
    Fut: Future<Output = ProbeResult> + Send + 'static,
{
    let deadline = Instant::now() + BUDGET;
    let preferred = family.prefer_v6();
    let mut preferred_pending = candidates
        .iter()
        .filter(|ip| ip.is_ipv6() == preferred)
        .count();
    let mut preferred_passed = false;
    let mut passed = 0;
    let mut first_pass = None;
    let mut outcomes = Vec::new();
    let mut pending = candidates.iter().copied();
    // 隔离探测与竞速的轮询栈，竞速收敛或被取消时一并终止在途任务。
    let mut tasks = JoinSet::new();
    loop {
        let await_preferred = !preferred_passed && preferred_pending > 0;
        if passed >= MAX_PASSES && !await_preferred {
            break;
        }
        let until = first_pass.map_or(deadline, |at: Instant| {
            deadline.min(at + if await_preferred { FAMILY_GRACE } else { GRACE })
        });
        if Instant::now() >= until {
            break;
        }
        while tasks.len() < CONCURRENCY
            && let Some(ip) = pending.next()
        {
            let probe = probe(ip, patient);
            let slot_deadline =
                (!patient && pending.len() != 0).then(|| Instant::now() + QUEUED_PROBE_TIMEOUT);
            tasks.spawn(async move {
                let result = match slot_deadline {
                    Some(at) => tokio::time::timeout_at(at, probe)
                        .await
                        .unwrap_or(Err(ProbeFailure::Timeout)),
                    None => probe.await,
                };
                (ip, result)
            });
        }
        let Ok(Some(joined)) = tokio::time::timeout_at(until, tasks.join_next()).await else {
            break;
        };
        let Ok((ip, result)) = joined else {
            continue;
        };
        if ip.is_ipv6() == preferred {
            preferred_pending -= 1;
            preferred_passed |= result.is_ok();
        }
        if result.is_ok() {
            passed += 1;
            first_pass.get_or_insert_with(Instant::now);
        }
        outcomes.push((ip, result));
    }
    outcomes
}

pub(super) async fn run<F, Fut>(candidates: Vec<IpAddr>, family: Family, probe: F) -> RaceResult
where
    F: Fn(IpAddr, bool) -> Fut,
    Fut: Future<Output = ProbeResult> + Send + 'static,
{
    let first = run_pass(&candidates, family, false, &probe).await;
    let mut tested = first.len();
    let mut outcomes = first;
    if !outcomes.is_empty()
        && outcomes
            .iter()
            .all(|(_, result)| *result == Err(ProbeFailure::Timeout))
    {
        // 未领到探测名额的地址不参与复测，已测速的地址沿候选原顺序复测。
        let retry = candidates
            .into_iter()
            .take(PATIENT_CANDIDATES)
            .filter(|ip| outcomes.iter().any(|(tested, _)| ip == tested))
            .collect::<Vec<_>>();
        if !retry.is_empty() {
            outcomes = run_pass(&retry, family, true, &probe).await;
            tested += outcomes.len();
        }
    }
    let passes = outcomes
        .iter()
        .filter_map(|(ip, result)| result.ok().map(|rtt| (*ip, rtt)))
        .collect::<Vec<_>>();
    let winner = family.pick(&passes);
    RaceResult {
        winner,
        tested,
        passed: passes.len(),
        offline: is_offline(&outcomes),
        error: winner.is_none().then_some("no candidate passed"),
    }
}

/// 全部候选都是路由不可达，或至少两个候选全部被本机挡下，才认定这一轮是断网。
/// 只有一个候选被拒时没有对照，分不清是它自己坏了还是设备出不去，不算断网。
fn is_offline(outcomes: &[(IpAddr, ProbeResult)]) -> bool {
    let local = |accept_refused: bool| {
        outcomes.iter().all(|(_, result)| match result {
            Err(ProbeFailure::Offline) => true,
            Err(ProbeFailure::Refused) => accept_refused,
            _ => false,
        })
    };
    !outcomes.is_empty() && (local(false) || (outcomes.len() >= 2 && local(true)))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };
    use tokio::sync::Semaphore;

    fn family(preference: IpPreference) -> Family {
        Family {
            preference,
            ipv6: true,
        }
    }

    #[test]
    fn family_preference_and_auto_tolerance_match_downstream() {
        let v4 = "104.18.0.1".parse().unwrap();
        let v6 = "2606:4700::6812:1".parse().unwrap();
        let picks = |preference, v4_ms, v6_ms| {
            family(preference)
                .pick(&[
                    (v4, Duration::from_millis(v4_ms)),
                    (v6, Duration::from_millis(v6_ms)),
                ])
                .unwrap()
                .0
        };
        assert_eq!(picks(IpPreference::PreferIpv4, 600, 30), v4);
        assert_eq!(picks(IpPreference::PreferIpv6, 30, 600), v6);
        assert_eq!(picks(IpPreference::Auto, 30, 330), v6);
        assert_eq!(picks(IpPreference::Auto, 30, 331), v4);
        assert_eq!(picks(IpPreference::Auto, 350, 700), v6);
        assert_eq!(picks(IpPreference::Auto, 350, 701), v4);
    }

    #[tokio::test]
    async fn all_timeouts_retry_only_the_first_four_and_keep_sticky_first() {
        let candidates = (1..=8)
            .map(|n| IpAddr::from([104, 18, 0, n]))
            .collect::<Vec<_>>();
        let retried = parking_lot::Mutex::new(Vec::new());
        let result = run(
            candidates.clone(),
            family(IpPreference::PreferIpv4),
            |ip, patient| {
                if patient {
                    retried.lock().push(ip);
                }
                std::future::ready(if patient {
                    Ok(Duration::ZERO)
                } else {
                    Err(ProbeFailure::Timeout)
                })
            },
        )
        .await;
        assert_eq!(*retried.lock(), candidates[..4]);
        assert_eq!((result.tested, result.passed), (12, 4));
        assert_eq!(result.winner.unwrap().0, candidates[0]);
    }

    #[tokio::test]
    async fn rejected_and_offline_probes_do_not_get_a_patient_retry() {
        for (failure, offline) in [
            (ProbeFailure::Rejected, false),
            (ProbeFailure::Offline, true),
        ] {
            let result = run(
                vec![IpAddr::from([104, 18, 0, 1])],
                family(IpPreference::Auto),
                |_, patient| {
                    assert!(!patient);
                    std::future::ready(Err(failure))
                },
            )
            .await;
            assert!(result.winner.is_none());
            assert_eq!(result.offline, offline);
        }
    }

    #[tokio::test]
    async fn locally_refused_probes_count_as_offline_only_with_a_second_candidate() {
        let candidates: Vec<IpAddr> = (1..=3).map(|n| IpAddr::from([104, 18, 0, n])).collect();
        for (count, failures, offline) in [
            // App 在后台被系统断网：所有候选都被本机挡下。
            (3, [ProbeFailure::Refused; 3], true),
            (
                3,
                [
                    ProbeFailure::Refused,
                    ProbeFailure::Offline,
                    ProbeFailure::Refused,
                ],
                true,
            ),
            // 只有一个候选时没有对照，连接被拒不能当作断网。
            (1, [ProbeFailure::Refused; 3], false),
            // 有候选是被站点拒绝或超时的，说明设备出得去。
            (
                3,
                [
                    ProbeFailure::Refused,
                    ProbeFailure::Rejected,
                    ProbeFailure::Refused,
                ],
                false,
            ),
        ] {
            let result = run(
                candidates[..count].to_vec(),
                family(IpPreference::Auto),
                |ip, patient| {
                    assert!(!patient);
                    let IpAddr::V4(ip) = ip else { unreachable!() };
                    std::future::ready(Err(failures[usize::from(ip.octets()[3]) - 1]))
                },
            )
            .await;
            assert!(result.winner.is_none());
            assert_eq!(result.offline, offline, "{count} {failures:?}");
        }
    }

    #[tokio::test]
    async fn grace_collects_a_faster_result_and_waits_for_the_preferred_family() {
        let slow = "104.18.0.1".parse().unwrap();
        let fast = "104.18.0.2".parse().unwrap();
        let v6 = "2606:4700::6812:1".parse().unwrap();
        let result = run(
            vec![slow, fast, v6],
            family(IpPreference::PreferIpv6),
            |ip, _| async move {
                let (wait, measured) = if ip == slow {
                    (0, 90)
                } else if ip == fast {
                    (20, 40)
                } else {
                    (450, 100)
                };
                tokio::time::sleep(Duration::from_millis(wait)).await;
                Ok(Duration::from_millis(measured))
            },
        )
        .await;
        assert_eq!(result.passed, 3);
        assert_eq!(result.winner.unwrap().0, v6);
        let result = run(
            vec![slow, fast],
            family(IpPreference::PreferIpv4),
            |ip, _| async move {
                if ip == fast {
                    tokio::time::sleep(Duration::from_millis(20)).await;
                }
                Ok(Duration::from_millis(if ip == fast { 40 } else { 90 }))
            },
        )
        .await;
        assert_eq!(result.winner.unwrap().0, fast);
    }

    #[tokio::test]
    async fn four_passes_converge_without_waiting_for_queued_probes() {
        let started = Arc::new(AtomicUsize::new(0));
        let result = run(
            (1..=32).map(|n| IpAddr::from([104, 18, 0, n])).collect(),
            family(IpPreference::PreferIpv4),
            |_, _| {
                let started = started.clone();
                async move {
                    started.fetch_add(1, Ordering::Relaxed);
                    tokio::task::yield_now().await;
                    Ok(Duration::ZERO)
                }
            },
        )
        .await;
        assert_eq!(result.passed, 4);
        assert!(started.load(Ordering::Relaxed) <= CONCURRENCY + MAX_PASSES);
    }

    #[tokio::test]
    async fn queued_candidate_runs_after_all_initial_slots_stall() {
        let queued = IpAddr::from([104, 18, 0, 9]);
        let result = tokio::time::timeout(
            Duration::from_secs(3),
            run(
                (1..=9).map(|n| IpAddr::from([104, 18, 0, n])).collect(),
                family(IpPreference::PreferIpv4),
                |ip, patient| async move {
                    assert!(!patient);
                    if ip == queued {
                        Ok(Duration::from_millis(20))
                    } else {
                        std::future::pending().await
                    }
                },
            ),
        )
        .await
        .expect("后续地址应在正常测速预算内得到名额");
        assert_eq!(result.tested, CONCURRENCY + 1);
        assert_eq!(result.winner.unwrap().0, queued);
    }

    #[tokio::test]
    async fn cancelling_race_aborts_in_flight_probes() {
        struct SignalOnDrop(Arc<Semaphore>);

        impl Drop for SignalOnDrop {
            fn drop(&mut self) {
                self.0.add_permits(1);
            }
        }

        let started = Arc::new(Semaphore::new(0));
        let stopped = Arc::new(Semaphore::new(0));
        let runner = tokio::spawn(run(
            (1..=32).map(|n| IpAddr::from([104, 18, 0, n])).collect(),
            family(IpPreference::PreferIpv4),
            {
                let started = started.clone();
                let stopped = stopped.clone();
                move |_, _| {
                    let started = started.clone();
                    let stopped = stopped.clone();
                    async move {
                        let _signal = SignalOnDrop(stopped);
                        started.add_permits(1);
                        std::future::pending::<ProbeResult>().await
                    }
                }
            },
        ));
        tokio::time::timeout(
            Duration::from_secs(2),
            started.acquire_many(CONCURRENCY as u32),
        )
        .await
        .unwrap()
        .unwrap()
        .forget();
        runner.abort();
        assert!(matches!(runner.await, Err(error) if error.is_cancelled()));
        tokio::time::timeout(
            Duration::from_secs(2),
            stopped.acquire_many(CONCURRENCY as u32),
        )
        .await
        .unwrap()
        .unwrap()
        .forget();
        assert_eq!(started.available_permits(), 0);
    }
}
