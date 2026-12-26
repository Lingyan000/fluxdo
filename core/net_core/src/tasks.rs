//! 后台任务跟随其资源所有者退出。关停先禁止新任务，再发信号，最后在锁外等待析构。

use std::{future::Future, time::Duration};

use tokio::{runtime::Handle, task::AbortHandle};
use tokio_util::{
    sync::CancellationToken,
    task::{AbortOnDropHandle, TaskTracker},
};

/// 握手等子任务有返回值。父请求取消或竞速结束时，句柄析构会中止子任务。
#[expect(clippy::disallowed_methods, reason = "返回随父任务释放的中止句柄")]
pub(crate) fn spawn_child<F>(future: F) -> AbortOnDropHandle<F::Output>
where
    F: Future + Send + 'static,
    F::Output: Send + 'static,
{
    AbortOnDropHandle::new(tokio::spawn(future))
}

/// 不持有业务对象，任务只带走取消令牌和跟踪凭据，避免自己延长所有者的寿命。
#[derive(Default)]
pub(crate) struct TaskGroup {
    tracker: TaskTracker,
    cancel: CancellationToken,
}

impl TaskGroup {
    pub(crate) fn token(&self) -> &CancellationToken {
        &self.cancel
    }

    pub(crate) fn is_closed(&self) -> bool {
        self.tracker.is_closed()
    }

    /// 适用于可直接丢弃 Future 的后台探测。控制线程可能没有 Tokio 上下文。
    pub(crate) fn spawn_on(
        &self,
        runtime: &Handle,
        future: impl Future<Output = ()> + Send + 'static,
    ) -> Option<AbortHandle> {
        let cancel = self.cancel.clone();
        self.register(runtime, async move {
            tokio::select! {
                biased;
                () = cancel.cancelled() => {}
                () = future => {}
            }
        })
    }

    /// 监听任务自己观察取消令牌，关闭端点并回收连接后才算退出。
    pub(crate) fn spawn_draining(&self, future: impl Future<Output = ()> + Send + 'static) {
        let _ = self.register(&Handle::current(), future);
    }

    #[expect(clippy::disallowed_methods, reason = "提交前登记到所属的 TaskTracker")]
    fn register(
        &self,
        runtime: &Handle,
        future: impl Future<Output = ()> + Send + 'static,
    ) -> Option<AbortHandle> {
        // TaskTracker::close 本身不会阻止 spawn。先登记再判定，保证与关停并发时
        // 要么任务已计入等待范围，要么直接析构，不会在等待完成后启动任务。
        let tracked = self.tracker.track_future(future);
        if self.tracker.is_closed() {
            return None;
        }
        Some(runtime.spawn(tracked).abort_handle())
    }

    #[cfg(test)]
    pub(crate) fn len(&self) -> usize {
        self.tracker.len()
    }

    pub(crate) fn stop(&self) {
        self.tracker.close();
        self.cancel.cancel();
    }

    pub(crate) async fn wait(&self, name: &'static str) {
        wait_for_tasks(&self.tracker, name).await;
    }
}

impl Drop for TaskGroup {
    fn drop(&mut self) {
        self.stop();
    }
}

/// 仅用于已经关闭的任务组。超时后保留取消信号，避免卡住同步 FFI 调用。
pub(crate) async fn wait_for_tasks(tracker: &TaskTracker, name: &'static str) {
    debug_assert!(tracker.is_closed());
    if tokio::time::timeout(Duration::from_secs(2), tracker.wait())
        .await
        .is_err()
    {
        tracing::warn!(
            group = name,
            remaining = tracker.len(),
            "Background task shutdown timed out"
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::sync::oneshot;

    #[tokio::test]
    async fn child_returns_its_result_or_stops_when_the_parent_drops_the_handle() {
        assert_eq!(spawn_child(async { 42 }).await.unwrap(), 42);
        let (ready, started) = oneshot::channel();
        let (guard, released) = oneshot::channel::<()>();
        let child = spawn_child(async move {
            let _guard = guard;
            ready.send(()).unwrap();
            std::future::pending::<()>().await;
        });
        started.await.unwrap();
        drop(child);
        assert!(
            tokio::time::timeout(Duration::from_secs(1), released)
                .await
                .unwrap()
                .is_err()
        );
    }

    #[tokio::test]
    async fn stop_before_first_poll_skips_probes_but_runs_listener_cleanup() {
        let tasks = TaskGroup::default();
        let runtime = Handle::current();
        let (started, probe) = oneshot::channel();
        let _ = tasks.spawn_on(&runtime, async move {
            let _ = started.send(());
        });
        let signal = tasks.token().clone();
        let (finished, cleanup) = oneshot::channel();
        tasks.spawn_draining(async move {
            signal.cancelled().await;
            tokio::task::yield_now().await;
            finished.send(()).unwrap();
        });
        assert_eq!(tasks.len(), 2);
        tasks.stop();
        tasks.stop();
        assert!(tasks.spawn_on(&runtime, async {}).is_none());
        tokio::join!(tasks.wait("first"), tasks.wait("second"));
        assert_eq!(tasks.len(), 0);
        assert!(probe.await.is_err());
        cleanup.await.unwrap();
    }

    #[tokio::test]
    async fn dropping_owner_cancels_running_tasks_and_releases_captured_objects() {
        let tasks = TaskGroup::default();
        let (started, ready) = oneshot::channel();
        let (guard, released) = oneshot::channel::<()>();
        let _ = tasks.spawn_on(&Handle::current(), async move {
            let _guard = guard;
            started.send(()).unwrap();
            std::future::pending().await
        });
        ready.await.unwrap();
        drop(tasks);
        assert!(
            tokio::time::timeout(Duration::from_secs(1), released)
                .await
                .unwrap()
                .is_err()
        );
    }
}
