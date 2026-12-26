//! 宿主各自持有有界队列。异步通知只带宿主号，Dart 真正消费时才交接字符串。

use std::{collections::VecDeque, io::Write as _};

use crate::host_callback::HostCallback;
use bytes::Bytes;
use parking_lot::Mutex;

const MAX_RECORDS: usize = 256;
const MAX_BYTES: usize = 256 * 1024;
const BATCH_RECORDS: usize = 32;
const BATCH_BYTES: usize = 64 * 1024;
// 给 JSON 外层、丢弃计数和分隔符留出空间，保证队首始终可取。
const MAX_RECORD_BYTES: usize = BATCH_BYTES - 128;

type Post = Box<dyn Fn(u64) -> bool + Send>;

pub(super) struct BatchHost {
    id: u64,
    ready: HostCallback<Post>,
    queue: Mutex<Queue>,
}

impl BatchHost {
    pub(super) fn new(id: u64, post: impl Fn(u64) -> bool + Send + 'static) -> Self {
        Self {
            id,
            ready: HostCallback::with_value(Box::new(post)),
            queue: Mutex::default(),
        }
    }

    pub(super) fn close(&self) {
        self.ready.set(None);
    }

    pub(super) fn push(&self, level: u8, record: Bytes) {
        let notify = self.queue.lock().push(level, record);
        if notify {
            self.notify();
        }
    }

    fn notify(&self) {
        // 只在回调槽内互斥，不能持有队列锁或宿主表锁调用外部函数。
        let delivered = self.ready.with_mut(|post| post(self.id));
        if delivered == Some(false) {
            // 投递已退出，端口没有待释放的回调指针。日志可能在持有核心锁时产生，
            // 此处按不复用的宿主号直接摘除，不能反向等待宿主交接锁。
            super::remove_host(self.id);
        }
    }

    pub(super) fn take(&self, flush: bool) -> Option<Vec<u8>> {
        let (batch, notify) = self.queue.lock().take(flush);
        if notify {
            self.notify();
        }
        // 拼接和向 C 转移所有权都在锁外进行。
        batch.map(Batch::encode)
    }
}

struct Record {
    sequence: u64,
    json: Bytes,
}

#[derive(Default)]
struct LevelQueue {
    records: VecDeque<Record>,
    bytes: usize,
}

impl LevelQueue {
    fn pop_front(&mut self) -> Option<Record> {
        let row = self.records.pop_front()?;
        self.bytes -= row.json.len();
        Some(row)
    }
}

#[derive(Default)]
struct Queue {
    // 与日志级别 1..=4 对应，按级别淘汰，按入队顺序投递。
    levels: [LevelQueue; 4],
    next_sequence: u64,
    dropped: u64,
    notified: bool,
}

impl Queue {
    fn len(&self) -> usize {
        self.levels.iter().map(|level| level.records.len()).sum()
    }

    fn bytes(&self) -> usize {
        self.levels.iter().map(|level| level.bytes).sum()
    }

    fn push(&mut self, level: u8, json: Bytes) -> bool {
        let index = usize::from(level - 1);
        if json.len() > MAX_RECORD_BYTES || !self.make_room(index, json.len()) {
            self.dropped = self.dropped.saturating_add(1);
        } else {
            self.levels[index].bytes += json.len();
            self.next_sequence = self.next_sequence.wrapping_add(1);
            self.levels[index].records.push_back(Record {
                sequence: self.next_sequence,
                json,
            });
        }
        // 仅丢弃超大记录时也需要唤醒宿主，确保丢弃总数可见。
        !std::mem::replace(&mut self.notified, true)
    }

    fn make_room(&mut self, index: usize, bytes: usize) -> bool {
        // 更高级别已占用的容量不可回收。先确认能容纳新记录，避免无效淘汰。
        let protected: usize = self.levels[..index].iter().map(|level| level.bytes).sum();
        if protected + bytes > MAX_BYTES {
            return false;
        }
        // 只淘汰同级或更低的日志。同级保留最新现场，生产线程不等待宿主消费。
        while self.len() >= MAX_RECORDS || self.bytes() + bytes > MAX_BYTES {
            if self.levels[index..]
                .iter_mut()
                .rev()
                .find_map(LevelQueue::pop_front)
                .is_none()
            {
                return false;
            }
            self.dropped = self.dropped.saturating_add(1);
        }
        true
    }

    fn take(&mut self, flush: bool) -> (Option<Batch>, bool) {
        // 主动落盘只取当前快照，不确认尚在 Dart 端排队的通知。由原通知继续处理新记录。
        if !flush {
            self.notified = false;
        }
        if self.len() == 0 && self.dropped == 0 {
            return (None, false);
        }
        let mut batch = Batch {
            rows: Vec::with_capacity(self.len().min(BATCH_RECORDS)),
            dropped: std::mem::take(&mut self.dropped),
            bytes: 0,
        };
        while let Some((index, first)) = self
            .levels
            .iter()
            .enumerate()
            .filter_map(|(index, rows)| Some((index, rows.records.front()?)))
            .min_by_key(|(_, row)| row.sequence)
        {
            if !flush
                && (batch.rows.len() == BATCH_RECORDS
                    || batch.bytes + first.json.len() + 1 > BATCH_BYTES - 64)
            {
                break;
            }
            let row = self.levels[index].pop_front().expect("已选中非空队列");
            batch.bytes += row.json.len() + 1;
            batch.rows.push(row.json);
        }
        let notify = !flush && self.len() > 0;
        if notify {
            self.notified = true;
        }
        (Some(batch), notify)
    }
}

struct Batch {
    rows: Vec<Bytes>,
    dropped: u64,
    bytes: usize,
}

impl Batch {
    fn encode(self) -> Vec<u8> {
        let mut result = Vec::with_capacity(self.bytes + 64);
        write!(result, r#"{{"dropped":{},"records":["#, self.dropped).expect("写入内存缓冲区");
        for (i, json) in self.rows.iter().enumerate() {
            if i > 0 {
                result.push(b',');
            }
            result.extend_from_slice(json);
        }
        result.extend_from_slice(b"]}");
        result
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::Value;
    use std::sync::Arc;
    use std::sync::atomic::{AtomicUsize, Ordering};

    #[test]
    fn failed_follow_up_notification_releases_backlog_after_returning_current_batch() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        let posts = Arc::new(AtomicUsize::new(0));
        let count = posts.clone();
        let id = crate::ffi::register_log_port(move |_| count.fetch_add(1, Ordering::Relaxed) == 0);
        let crate::log::LogHost::Batch(batch) = crate::log::LOG_HOSTS.lock()[&id].clone() else {
            unreachable!();
        };
        let queued = Arc::downgrade(&batch);
        for n in 0..=BATCH_RECORDS {
            batch.push(3, n.to_string().into());
        }
        drop(batch);
        assert_eq!(posts.load(Ordering::Relaxed), 1);
        let first = crate::log::take_batch(id, false).unwrap();
        let batch: Value = serde_json::from_slice(&first).unwrap();
        assert_eq!(batch["records"].as_array().unwrap().len(), BATCH_RECORDS);
        assert_eq!(posts.load(Ordering::Relaxed), 2);
        assert!(queued.upgrade().is_none());
        assert!(!crate::log::LOG_HOSTS.lock().contains_key(&id));
        assert!(crate::log::take_batch(id, true).is_none());
    }

    #[test]
    fn slow_consumer_gets_one_wakeup_per_batch_and_bounded_backlog() {
        static WAKES: AtomicUsize = AtomicUsize::new(0);
        fn ready(_: u64) -> bool {
            WAKES.fetch_add(1, Ordering::Relaxed);
            true
        }
        let host = BatchHost::new(1, ready);
        for n in 0..10_000 {
            host.push(4, n.to_string().into());
        }
        assert_eq!(WAKES.load(Ordering::Relaxed), 1);
        assert_eq!(host.queue.lock().len(), MAX_RECORDS);
        let mut retained = Vec::new();
        let mut discarded = 0;
        while let Some(json) = host.take(false) {
            let batch: Value = serde_json::from_slice(&json).unwrap();
            let records = batch["records"].as_array().unwrap();
            assert!(json.len() <= BATCH_BYTES && records.len() <= BATCH_RECORDS);
            discarded += batch["dropped"].as_u64().unwrap();
            retained.extend(records.iter().map(|v| v.as_u64().unwrap() as usize));
        }
        assert_eq!(retained, (10_000 - MAX_RECORDS..10_000).collect::<Vec<_>>());
        assert_eq!(discarded as usize + retained.len(), 10_000);
        assert_eq!(
            WAKES.load(Ordering::Relaxed),
            MAX_RECORDS.div_ceil(BATCH_RECORDS)
        );
        assert_eq!(host.queue.lock().bytes(), 0);
    }

    #[test]
    fn prioritizes_failures_and_preserves_the_order_of_retained_rows() {
        let mut queue = Queue::default();
        for (level, json) in [(1, "1"), (4, "2"), (2, "3"), (3, "4")] {
            queue.push(level, json.into());
        }
        for _ in 4..MAX_RECORDS {
            queue.push(2, "5".into());
        }
        queue.push(3, "6".into()); // 替换 debug
        queue.push(2, "7".into()); // 替换最早的 info
        queue.push(1, "8".into()); // 替换剩余的 info
        queue.push(4, "9".into()); // 不得挤掉警告或错误
        let json = queue.take(true).0.unwrap().encode();
        let batch: Value = serde_json::from_slice(&json).unwrap();
        let rows = batch["records"].as_array().unwrap();
        assert_eq!(rows.len(), MAX_RECORDS);
        assert_eq!(batch["dropped"], 4);
        assert_eq!(rows[0], 1);
        assert_eq!(rows[1], 3);
        assert_eq!(rows[rows.len() - 2], 7);
        assert_eq!(rows[rows.len() - 1], 8);
    }

    #[test]
    fn caps_bytes_keeps_utf8_intact_and_reports_oversized_rows_even_if_empty() {
        let mut queue = Queue::default();
        assert!(queue.push(3, "a".repeat(MAX_RECORD_BYTES + 1).into()));
        let batch: Value = serde_json::from_slice(&queue.take(false).0.unwrap().encode()).unwrap();
        assert_eq!(batch["records"], serde_json::json!([]));
        assert_eq!(batch["dropped"], 1);
        let message = "中文".repeat(8_000);
        let row: Bytes = serde_json::to_vec(&message).unwrap().into();
        for _ in 0..100 {
            queue.push(3, row.clone());
            assert!(queue.bytes() <= MAX_BYTES);
        }
        let keep = MAX_BYTES / row.len();
        assert_eq!(queue.len(), keep);
        for i in 0..keep {
            let (batch, notify) = queue.take(false);
            let json = batch.unwrap().encode();
            assert!(json.len() <= BATCH_BYTES);
            let parsed: Value = serde_json::from_slice(&json).unwrap();
            assert_eq!(parsed["records"][0], message);
            assert_eq!(parsed["dropped"], if i == 0 { 100 - keep } else { 0 });
            assert_eq!(notify, i + 1 < keep);
        }
    }

    #[test]
    fn rejected_record_does_not_evict_rows_if_protected_bytes_leave_too_little_space() {
        let mut queue = Queue::default();
        let error: Bytes = serde_json::to_vec(&"e".repeat(60 * 1024)).unwrap().into();
        for _ in 0..4 {
            queue.push(1, error.clone());
        }
        queue.push(4, "1".into());
        let bytes = queue.bytes();
        queue.push(
            3,
            serde_json::to_string(&"i".repeat(32 * 1024))
                .unwrap()
                .into(),
        );
        assert_eq!(queue.dropped, 1);
        assert_eq!(queue.bytes(), bytes);
        assert_eq!(queue.len(), 5);
        assert_eq!(
            queue.take(true).0.unwrap().rows.last().unwrap().as_ref(),
            b"1"
        );
    }

    #[test]
    fn explicit_flush_preserves_the_outstanding_notification() {
        let mut queue = Queue::default();
        assert!(queue.push(3, "1".into()));
        for _ in 0..BATCH_RECORDS {
            assert!(!queue.push(3, "2".into()));
        }
        let (batch, notify) = queue.take(true);
        assert!(!notify);
        assert_eq!(batch.unwrap().rows.len(), BATCH_RECORDS + 1);
        assert!(!queue.push(3, "3".into()));
        let (batch, notify) = queue.take(false);
        assert!(!notify);
        assert_eq!(batch.unwrap().rows[0].as_ref(), b"3");
        assert!(queue.push(3, "4".into()));
        assert!(queue.take(true).0.is_some());
        assert!(queue.take(false).0.is_none());
        assert!(queue.push(3, "5".into()));
    }
}
