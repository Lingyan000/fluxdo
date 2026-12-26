//! 统计宿主提交的请求及其队列。计数随请求批次存活，迟到的回执只影响原批次。

use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering::Relaxed};
use std::time::Instant;
use tokio::sync::{OwnedSemaphorePermit, Semaphore, TryAcquireError};

use crate::error::NetError;

/// 字节数只计算桥接队列里的载荷，不含协议栈、解压器和宿主消费后的缓存。
#[derive(Debug, Default, PartialEq, Eq)]
pub struct RequestMetrics {
    pub in_flight: u64,
    pub cancelled: u64,
    pub queued_upload_bytes: u64,
    pub peak_queued_upload_bytes: u64,
    pub upload_would_block: u64,
    pub pending_response_bytes: u64,
    pub peak_pending_response_bytes: u64,
    pub pending_response_budget_bytes: u64,
    pub response_budget_waiters: u64,
    pub response_budget_waits: u64,
    pub response_budget_wait_micros: u64,
}

#[derive(Default)]
struct BufferedBytes {
    current: AtomicU64,
    peak: AtomicU64,
}

impl BufferedBytes {
    fn add(&self, len: u64) {
        let current = self.current.fetch_add(len, Relaxed) + len;
        self.peak.fetch_max(current, Relaxed);
    }
}

/// 指标不参与流控决策。分块收发只更新计数，采样不遍历请求、端口或缓冲区。
#[derive(Default)]
pub(super) struct Counters {
    pub(super) cancelled: AtomicU64,
    upload: BufferedBytes,
    pub(super) upload_would_block: AtomicU64,
    response: BufferedBytes,
    response_budget: AtomicU64,
    waiters: AtomicU64,
    waits: AtomicU64,
    wait_micros: AtomicU64,
}

impl Counters {
    pub(super) fn snapshot(&self, in_flight: usize) -> RequestMetrics {
        RequestMetrics {
            in_flight: in_flight as u64,
            cancelled: self.cancelled.load(Relaxed),
            queued_upload_bytes: self.upload.current.load(Relaxed),
            peak_queued_upload_bytes: self.upload.peak.load(Relaxed),
            upload_would_block: self.upload_would_block.load(Relaxed),
            pending_response_bytes: self.response.current.load(Relaxed),
            peak_pending_response_bytes: self.response.peak.load(Relaxed),
            pending_response_budget_bytes: self.response_budget.load(Relaxed),
            response_budget_waiters: self.waiters.load(Relaxed),
            response_budget_waits: self.waits.load(Relaxed),
            response_budget_wait_micros: self.wait_micros.load(Relaxed),
        }
    }

    pub(super) fn upload(self: &Arc<Self>, bytes: Vec<u8>) -> UploadChunk {
        let len = bytes.len() as u64;
        self.upload.add(len);
        UploadChunk {
            bytes,
            _queued: QueuedUpload {
                counters: self.clone(),
                len,
            },
        }
    }

    pub(super) fn pending(
        self: &Arc<Self>,
        permit: OwnedSemaphorePermit,
        len: usize,
    ) -> ResponsePermit {
        let len = len as u64;
        self.response.add(len);
        self.response_budget
            .fetch_add(permit.num_permits() as u64, Relaxed);
        ResponsePermit {
            counters: self.clone(),
            permit,
            len,
        }
    }

    /// 只有预算不足才计时。等待订阅、暂停读取、网络收包均不算在内。
    pub(super) async fn acquire(
        &self,
        budget: &Arc<Semaphore>,
        amount: u32,
    ) -> Result<OwnedSemaphorePermit, NetError> {
        match budget.clone().try_acquire_many_owned(amount) {
            Ok(permit) => Ok(permit),
            Err(TryAcquireError::Closed) => Err(NetError::Cancelled),
            Err(TryAcquireError::NoPermits) => {
                let _wait = BudgetWait {
                    counters: self,
                    started: Instant::now(),
                };
                self.waits.fetch_add(1, Relaxed);
                self.waiters.fetch_add(1, Relaxed);
                budget
                    .clone()
                    .acquire_many_owned(amount)
                    .await
                    .map_err(|_| NetError::Cancelled)
            }
        }
    }
}

/// 出队时只移动字节，排队凭据随即释放。接收端提前关闭时同样归还整条队列。
pub(super) struct UploadChunk {
    bytes: Vec<u8>,
    _queued: QueuedUpload,
}

impl UploadChunk {
    /// 先扣除队列计数，再由调用方归还字节预算并唤醒上传者。
    pub(super) fn into_bytes(self) -> Vec<u8> {
        self.bytes
    }
}

struct QueuedUpload {
    counters: Arc<Counters>,
    len: u64,
}

impl Drop for QueuedUpload {
    fn drop(&mut self) {
        self.counters.upload.current.fetch_sub(self.len, Relaxed);
    }
}

/// 与实际许可一起移交给端口回执表或原生缓冲区表，可晚于请求终态释放。
pub(crate) struct ResponsePermit {
    counters: Arc<Counters>,
    permit: OwnedSemaphorePermit,
    len: u64,
}

impl Drop for ResponsePermit {
    fn drop(&mut self) {
        self.counters.response.current.fetch_sub(self.len, Relaxed);
        self.counters
            .response_budget
            .fetch_sub(self.permit.num_permits() as u64, Relaxed);
    }
}

struct BudgetWait<'a> {
    counters: &'a Counters,
    started: Instant,
}

impl Drop for BudgetWait<'_> {
    fn drop(&mut self) {
        // 取消、异常展开和正常唤醒均结算一次等待。
        self.counters
            .wait_micros
            .fetch_add(self.started.elapsed().as_micros() as u64, Relaxed);
        self.counters.waiters.fetch_sub(1, Relaxed);
    }
}
