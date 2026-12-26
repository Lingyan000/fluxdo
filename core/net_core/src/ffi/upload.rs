//! 每个上传队列只有一个宿主写入者。仅在写满并订阅后投递一次可写事件。

use std::ffi::c_int;
use std::sync::{Arc, atomic::Ordering};
use std::task::{Poll, ready};

use parking_lot::Mutex;
use rama::futures::{Stream, stream::poll_fn};
use tokio::sync::{OwnedSemaphorePermit, Semaphore, mpsc};

use super::{
    Counters, EventKind, MAX_UPLOAD_CHUNK, RequestEvents, WRITE_FILL_FAILED, WRITE_WOULD_BLOCK,
    emit, metrics::UploadChunk,
};

/// 大块仍只排八块，小块可共用同一份字节预算。另限条数，避免碎片耗尽队列元数据。
const MAX_QUEUED_BYTES: usize = 8 * MAX_UPLOAD_CHUNK;
pub(super) const MAX_CHUNKS: usize = 128;

#[derive(Default)]
struct Watch {
    required: usize,
    subscribed: bool,
}

struct Window {
    bytes: Arc<Semaphore>,
    watch: Mutex<Watch>,
}

impl Window {
    /// 持有登记锁时复查。出队空出的槽位可能已被填回，小块释放的字节也可能不足。
    fn writable(&self, slots: usize, required: usize) -> bool {
        slots > 0 && self.bytes.available_permits() >= required.max(1)
    }
}

struct Packet {
    chunk: UploadChunk,
    permit: OwnedSemaphorePermit,
}

pub(super) struct Sender {
    chunks: mpsc::Sender<Packet>,
    window: Arc<Window>,
}

pub(super) struct Receiver {
    chunks: mpsc::Receiver<Packet>,
    window: Arc<Window>,
}

pub(super) fn channel(capacity: usize) -> (Arc<Sender>, Receiver) {
    let (tx, rx) = mpsc::channel(capacity);
    let window = Arc::new(Window {
        bytes: Arc::new(Semaphore::new(MAX_QUEUED_BYTES)),
        watch: Mutex::default(),
    });
    (
        Arc::new(Sender {
            chunks: tx,
            window: window.clone(),
        }),
        Receiver { chunks: rx, window },
    )
}

impl Sender {
    /// 两种许可都拿到才填充。宿主短写或提前退出时，局部许可随作用域归还。
    pub(super) fn enqueue(
        &self,
        counters: &Arc<Counters>,
        len: usize,
        copy: impl FnOnce() -> Option<Vec<u8>>,
    ) -> c_int {
        let blocked = || {
            self.window.watch.lock().required = len;
            counters.upload_would_block.fetch_add(1, Ordering::Relaxed);
            WRITE_WOULD_BLOCK
        };
        let slot = match self.chunks.try_reserve() {
            Ok(slot) => slot,
            Err(mpsc::error::TrySendError::Full(_)) => return blocked(),
            Err(mpsc::error::TrySendError::Closed(_)) => return -1,
        };
        let Ok(permit) = self.window.bytes.clone().try_acquire_many_owned(len as u32) else {
            return blocked();
        };
        let Some(bytes) = copy() else {
            return WRITE_FILL_FAILED;
        };
        slot.send(Packet {
            chunk: counters.upload(bytes),
            permit,
        });
        0
    }

    pub(super) fn watch_writable(&self) -> c_int {
        // 登记和出队在同一把锁下复查，出队发生在写满和登记之间也不会漏唤醒。
        let mut watch = self.window.watch.lock();
        if self.chunks.is_closed() {
            return -1;
        }
        if !watch.subscribed && self.window.writable(self.chunks.capacity(), watch.required) {
            watch.required = 0;
            return 0;
        }
        watch.subscribed = true;
        WRITE_WOULD_BLOCK
    }
}

impl Receiver {
    fn take_notification(&self) -> bool {
        let mut watch = self.window.watch.lock();
        if watch.subscribed && self.window.writable(self.chunks.capacity(), watch.required) {
            *watch = Watch::default();
            return true;
        }
        false
    }

    pub(super) fn into_stream(mut self, events: RequestEvents) -> impl Stream<Item = Vec<u8>> {
        // 不持有发送端，否则宿主调用 finish 后请求体永远收不到 EOF。
        poll_fn(move |cx| {
            let Some(Packet { chunk, permit }) = ready!(self.chunks.poll_recv(cx)) else {
                return Poll::Ready(None);
            };
            let bytes = chunk.into_bytes();
            drop(permit);
            if self.take_notification() {
                // 投递失败可能触发宿主注销，不能持有队列锁或请求表锁。
                emit(&events, EventKind::Writable, Vec::new());
            }
            Poll::Ready(Some(bytes))
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_refilled_slot_does_not_consume_the_next_subscription() {
        let (tx, mut rx) = channel(1);
        let counters = Arc::new(Counters::default());
        let write = || tx.enqueue(&counters, 1, || Some(vec![1]));
        assert_eq!(write(), 0);
        assert_eq!(write(), WRITE_WOULD_BLOCK);
        // 出队已释放位置，但取通知前，写入者先看到空位、补满队列并登记了下一次等待。
        let first = rx.chunks.try_recv().unwrap();
        assert_eq!(tx.watch_writable(), 0);
        assert_eq!(write(), 0);
        assert_eq!(write(), WRITE_WOULD_BLOCK);
        assert_eq!(tx.watch_writable(), WRITE_WOULD_BLOCK);
        drop(first);
        assert!(!rx.take_notification());
        drop(rx.chunks.try_recv().unwrap());
        assert!(rx.take_notification());
        assert!(!rx.take_notification());
    }

    #[test]
    fn byte_budget_and_packet_limit_both_apply_before_filling() {
        for (len, count) in [
            (1, MAX_CHUNKS),
            (4096, 128),
            (16384, 32),
            (MAX_UPLOAD_CHUNK, 8),
        ] {
            let (tx, rx) = channel(MAX_CHUNKS);
            let counters = Arc::new(Counters::default());
            // 短写退还字节和位置，下一次仍能用满队列。
            assert_eq!(
                tx.enqueue(&counters, MAX_UPLOAD_CHUNK, || None),
                WRITE_FILL_FAILED
            );
            for _ in 0..count {
                assert_eq!(tx.enqueue(&counters, len, || Some(vec![1; len])), 0);
            }
            assert_eq!(
                tx.enqueue(&counters, 1, || panic!("队列满时不能填充")),
                WRITE_WOULD_BLOCK
            );
            assert_eq!(tx.watch_writable(), WRITE_WOULD_BLOCK);
            let metrics = counters.snapshot(0);
            assert_eq!(metrics.queued_upload_bytes, (len * count) as u64);
            assert_eq!(
                metrics.peak_queued_upload_bytes,
                metrics.queued_upload_bytes
            );
            assert_eq!(metrics.upload_would_block, 1);
            drop(rx);
            assert_eq!(counters.snapshot(0).queued_upload_bytes, 0);
            assert_eq!(tx.window.bytes.available_permits(), MAX_QUEUED_BYTES);
            assert_eq!(tx.watch_writable(), -1);
        }
    }
}
