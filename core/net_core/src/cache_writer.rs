//! 延迟合并缓存写入。异步任务持有调度权，任务取消时自动允许后续写入。
use std::{sync::Arc, time::Duration};

use parking_lot::Mutex;
use rama::error::BoxError;

#[derive(Default, PartialEq)]
enum Phase {
    #[default]
    Idle,
    Pending,
    Writing,
}

#[derive(Default)]
pub(crate) struct CacheWriter(Mutex<Phase>);

struct WriteTask {
    writer: Arc<CacheWriter>,
    finished: bool,
}

impl Drop for WriteTask {
    fn drop(&mut self) {
        if !self.finished {
            *self.writer.0.lock() = Phase::Idle;
        }
    }
}

impl CacheWriter {
    pub(crate) fn schedule(
        self: &Arc<Self>,
        delay: Duration,
        name: &'static str,
        flush: impl FnOnce() -> Result<(), BoxError> + Clone + Send + 'static,
    ) {
        // 延迟期间的更新合并进本轮，写盘期间的更新再安排一轮。
        if std::mem::replace(&mut *self.0.lock(), Phase::Pending) != Phase::Idle {
            return;
        }
        let task = WriteTask {
            writer: self.clone(),
            finished: false,
        };
        let handle = tokio::runtime::Handle::try_current()
            .unwrap_or_else(|_| crate::ffi::runtime().handle().clone());
        #[expect(
            clippy::disallowed_methods,
            reason = "跨实例共享的 WriteTask 负责合并写入并等待阻塞写盘完成"
        )]
        handle.spawn(async move {
            let mut task = task;
            loop {
                tokio::time::sleep(delay).await;
                *task.writer.0.lock() = Phase::Writing;
                let result = tokio::task::spawn_blocking(flush.clone()).await;
                if !matches!(result, Ok(Ok(()))) {
                    tracing::warn!("{name} cache write failed; continuing with memory cache");
                }
                let mut phase = task.writer.0.lock();
                if *phase == Phase::Writing {
                    // 与交出调度权同时解除守卫，旧任务析构不能清掉后继任务的状态。
                    *phase = Phase::Idle;
                    task.finished = true;
                    return;
                }
            }
        });
    }

    #[cfg(test)]
    pub(crate) fn is_active(&self) -> bool {
        *self.0.lock() != Phase::Idle
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};

    #[tokio::test]
    async fn merges_pending_changes_and_retries_new_work_after_a_failed_write() {
        let writer = Arc::new(CacheWriter::default());
        let calls = Arc::new(AtomicUsize::new(0));
        let schedule = || {
            let next = writer.clone();
            let count = calls.clone();
            writer.schedule(Duration::ZERO, "test", move || {
                if count.fetch_add(1, Ordering::Relaxed) == 0 {
                    // 模拟写盘期间又发生更新。下一轮必须重新读取同一缓存的最新快照。
                    next.schedule(Duration::ZERO, "test", || unreachable!());
                    panic!("注入后台写盘异常");
                }
                Ok(())
            });
        };
        schedule();
        schedule();
        tokio::time::timeout(Duration::from_secs(3), async {
            while writer.is_active() {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
        assert_eq!(calls.load(Ordering::Relaxed), 2);
    }
}
