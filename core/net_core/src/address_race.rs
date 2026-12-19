//! TCP 与 QUIC 共用的错开竞速。返回时所有在途 future 都已释放。
use std::{collections::VecDeque, future::Future, time::Duration};

use rama::futures::{StreamExt, stream::FuturesUnordered};

pub(crate) const STAGGER: Duration = Duration::from_millis(250);
const MAX_IN_FLIGHT: usize = 4;

pub(crate) async fn race<A, T, E, F, Fut>(
    pending: &mut VecDeque<A>,
    eligible: impl Fn(&A) -> bool,
    mut connect: F,
) -> Option<(A, Result<T, E>)>
where
    A: Clone,
    F: FnMut(A) -> Fut,
    Fut: Future<Output = Result<T, E>>,
{
    let mut attempts = FuturesUnordered::new();
    let mut active = Vec::with_capacity(MAX_IN_FLIGHT);
    let mut next_id = 0;
    let mut last_failure = None;
    loop {
        if let Some(candidate) = pending.pop_front() {
            if !eligible(&candidate) {
                continue;
            }
            let id = next_id;
            next_id += 1;
            active.push((id, candidate.clone()));
            let future = connect(candidate);
            attempts.push(async move { (id, future.await) });
        }
        while pending
            .front()
            .is_some_and(|candidate| !eligible(candidate))
        {
            pending.pop_front();
        }
        if attempts.is_empty() {
            return last_failure;
        }
        let (id, result) = if pending.is_empty() || attempts.len() >= MAX_IN_FLIGHT {
            attempts.next().await?
        } else {
            tokio::select! {
                biased;
                result = attempts.next() => result?,
                _ = tokio::time::sleep(STAGGER) => continue,
            }
        };
        let index = active
            .iter()
            .position(|(running, _)| *running == id)
            .unwrap();
        let (_, candidate) = active.remove(index);
        if result.is_ok() {
            pending.extend(active.into_iter().map(|(_, candidate)| candidate));
            return Some((candidate, result));
        }
        last_failure = Some((candidate, result));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rama::futures::FutureExt;

    #[tokio::test]
    async fn fast_failure_immediately_starts_next_candidate() {
        let mut pending = [1, 2, 3].into();
        let (winner, result) = race(
            &mut pending,
            |_| true,
            |i| async move { if i < 3 { Err(i) } else { Ok(i) } },
        )
        .now_or_never()
        .expect("同步失败后应在同一次轮询内推进")
        .unwrap();
        assert_eq!((winner, result), (3, Ok(3)));
        assert!(pending.is_empty());
    }

    #[tokio::test]
    async fn fourth_candidate_can_win_while_first_three_stall_and_fifth_waits() {
        let mut pending = [1, 2, 3, 4, 5].into();
        let race = race(
            &mut pending,
            |_| true,
            |i| async move {
                match i {
                    1..=3 => std::future::pending::<()>().await,
                    4 => tokio::time::sleep(STAGGER * 2).await,
                    _ => panic!("已达并发上限"),
                }
                Ok::<_, ()>(i)
            },
        );
        let winner = tokio::time::timeout(Duration::from_secs(3), race)
            .await
            .unwrap()
            .unwrap();
        assert_eq!(winner, (4, Ok(4)));
        assert_eq!(pending, [5, 1, 2, 3]);
    }

    #[tokio::test]
    async fn suppressed_tail_is_discarded_before_waiting_for_winner() {
        let mut pending = [1, 2, 3].into();
        let result = race(&mut pending, |&i| i == 1, |i| async move { Ok::<_, ()>(i) }).await;
        assert_eq!(result, Some((1, Ok(1))));
        assert!(pending.is_empty());
    }

    #[tokio::test]
    async fn winner_cancels_inflight_and_requeues_it_after_untried_candidates() {
        let mut pending = [1, 2, 3].into();
        let (closed, mut notice) = tokio::sync::oneshot::channel::<()>();
        let mut closed = Some(closed);
        let winner = race(
            &mut pending,
            |_| true,
            |i| {
                let closed = closed.take();
                async move {
                    if i == 1 {
                        let _until_cancelled = closed;
                        std::future::pending::<()>().await;
                    }
                    Ok::<_, ()>(i)
                }
            },
        )
        .await
        .unwrap();
        assert_eq!(winner, (2, Ok(2)));
        assert!(matches!(
            notice.try_recv(),
            Err(tokio::sync::oneshot::error::TryRecvError::Closed)
        ));
        assert_eq!(pending, VecDeque::from([3, 1]));
        assert_eq!(
            race(
                &mut pending,
                |_| true,
                |i| async move { if i == 3 { Err(()) } else { Ok(i) } }
            )
            .await
            .unwrap(),
            (1, Ok(1))
        );
    }
}
