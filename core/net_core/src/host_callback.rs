//! Dart 回调只在创建它的 isolate 存活期间有效。
//! 清除回调必须与调用互斥：仅复制锁内指针、锁外调用仍会与热重启竞态。

use parking_lot::{Mutex, RwLock};
use std::sync::atomic::{AtomicU64, Ordering};

/// 事件与日志共用宿主代际。注册遇到交接直接失败，不能排到下一代再写入旧回调。
/// 注销必须等交接完成，反向也一样：从表中摘除的回调可能仍在执行。
/// 日常投递、回执和取批不持有这把锁，各宿主仍按自己的回调槽互斥。
static HANDOFF: RwLock<()> = RwLock::new(());
static NEXT_HOST_ID: AtomicU64 = AtomicU64::new(1);

/// 事件与日志的宿主号都用作 NativeFinalizer 令牌。保留 0，跨代不复用，
/// 并保证在 32 位平台上也能无损地放入指针。
pub(crate) fn register(install: impl FnOnce(u64)) -> u64 {
    let Some(_guard) = HANDOFF.try_read() else {
        return 0;
    };
    let Ok(id) = NEXT_HOST_ID.fetch_update(Ordering::Relaxed, Ordering::Relaxed, |id| {
        (id <= isize::MAX as u64).then(|| id + 1)
    }) else {
        return 0;
    };
    install(id);
    id
}

pub(crate) fn unregister(remove: impl FnOnce()) {
    let _guard = HANDOFF.read();
    remove();
}

/// 原生诊断宿主使用固定回调槽，传空指针时履行与显式注销相同的等待约定。
pub(crate) fn set_fixed<T>(callback: Option<T>, update: impl FnOnce(Option<T>)) {
    if let Some(_guard) = HANDOFF.try_read() {
        update(callback);
    } else if callback.is_none() {
        // 交接会清空旧槽。只等它完成，不能把本次清空操作排到下一代的同名槽上。
        drop(HANDOFF.read());
    }
}

pub(crate) fn detach<T>(clear_and_advance: impl FnOnce() -> T) -> T {
    let _guard = HANDOFF.write();
    clear_and_advance()
}

pub(crate) struct HostCallback<T> {
    callback: Mutex<Option<T>>,
}

impl<T> HostCallback<T> {
    pub(crate) const fn new() -> Self {
        Self {
            callback: Mutex::new(None),
        }
    }

    pub(crate) const fn with_value(callback: T) -> Self {
        Self {
            callback: Mutex::new(Some(callback)),
        }
    }

    pub(crate) fn is_set(&self) -> bool {
        self.callback.lock().is_some()
    }

    /// 返回时，旧回调已没有正在执行的原生调用。
    pub(crate) fn set(&self, callback: Option<T>) {
        *self.callback.lock() = callback;
    }

    /// 只允许异步投递，不能同步重入宿主。注销和投递共用同一把锁。
    pub(crate) fn with_mut<R>(&self, invoke: impl FnOnce(&mut T) -> R) -> Option<R> {
        self.callback.lock().as_mut().map(invoke)
    }

    pub(crate) fn with<R>(&self, invoke: impl FnOnce(T) -> R) -> Option<R>
    where
        T: Copy,
    {
        self.with_mut(|callback| invoke(*callback))
    }
}

#[cfg(test)]
pub(crate) static TEST_HOST_LOCK: Mutex<()> = Mutex::new(());

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Arc, mpsc};
    use std::time::Duration;

    #[test]
    fn clearing_a_fixed_slot_during_detach_cannot_replay_after_handoff() {
        let _host = TEST_HOST_LOCK.lock();
        let (entered, ready) = mpsc::channel();
        let (done, completion) = mpsc::channel();
        let (worker, early) = super::detach(|| {
            let worker = std::thread::spawn(move || {
                let mut replayed = false;
                entered.send(()).unwrap();
                super::set_fixed(None::<u64>, |_| replayed = true);
                let _ = done.send(());
                replayed
            });
            ready.recv_timeout(Duration::from_secs(2)).unwrap();
            let early = completion.recv_timeout(Duration::from_millis(50)).is_ok();
            (worker, early)
        });
        let replayed = worker.join().unwrap();
        assert!(!early && !replayed);
    }

    #[test]
    fn detach_waits_for_in_flight_invocation_and_allows_new_host() {
        let slot = Arc::new(HostCallback::new());
        slot.set(Some(1));
        let (entered_tx, entered_rx) = mpsc::channel();
        let (release_tx, release_rx) = mpsc::channel();
        let worker_slot = slot.clone();
        let worker = std::thread::spawn(move || {
            worker_slot.with(|value| {
                assert_eq!(value, 1);
                entered_tx.send(()).unwrap();
                release_rx.recv_timeout(Duration::from_secs(5)).unwrap();
            });
        });
        entered_rx.recv_timeout(Duration::from_secs(5)).unwrap();
        // 与清理路径使用同一把锁；在途投递结束前，清理不能取得它。
        assert!(slot.callback.try_lock().is_none());
        let (detached_tx, detached_rx) = mpsc::channel();
        let detach_slot = slot.clone();
        let detach = std::thread::spawn(move || {
            detach_slot.set(None);
            detached_tx.send(()).unwrap();
        });
        assert!(detached_rx.recv_timeout(Duration::from_millis(30)).is_err());
        release_tx.send(()).unwrap();
        detached_rx.recv_timeout(Duration::from_secs(5)).unwrap();
        worker.join().unwrap();
        detach.join().unwrap();
        assert!(slot.with(|_| panic!("detached callback invoked")).is_none());
        slot.set(Some(2));
        assert_eq!(slot.with(|value| value), Some(2));
    }
}
