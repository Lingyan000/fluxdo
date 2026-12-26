//! 逐帧驱动响应流，分开验证数据就绪、计时和宿主回执。

use super::*;
use bytes::Bytes;
use tokio::time::{Instant, advance};
use tokio_stream::wrappers::ReceiverStream;

struct Port {
    id: u64,
    events: RequestEvents,
    messages: std::sync::mpsc::Receiver<(u64, Vec<u8>)>,
}

impl Port {
    fn new() -> Self {
        let (tx, messages) = std::sync::mpsc::channel();
        let id = register_event_port(move |_, _, receipt, bytes| {
            tx.send((receipt, bytes.to_vec())).is_ok()
        });
        let events = RequestBatch::default().events(1, host_callbacks()[&id].clone());
        Self {
            id,
            events,
            messages,
        }
    }

    fn take(&self) -> Option<Vec<u8>> {
        let (receipt, bytes) = self.messages.try_recv().ok()?;
        assert_ne!(receipt, 0);
        fluxdo_net_ack_event(self.id, receipt);
        Some(bytes)
    }
}

impl Drop for Port {
    fn drop(&mut self) {
        fluxdo_net_unregister_event_host(self.id);
    }
}

#[tokio::test(start_paused = true)]
async fn large_download_posts_first_and_tail_immediately_and_joins_separate_wakeups() {
    let _guard = crate::host_callback::TEST_HOST_LOCK.lock();
    let port = Port::new();
    let (_tx, mut paused) = watch::channel(false);
    let (send, rx) = mpsc::channel(1);
    let size = MAX_PENDING_RESPONSE_BYTES + 2;
    let body = stream_response_body(
        &port.events,
        ReceiverStream::new(rx),
        &mut paused,
        None,
        Some(size as u64),
    );
    tokio::pin!(body);
    let start = Instant::now();
    send.try_send(Ok(Bytes::from_static(b"a"))).unwrap();
    assert!(body.as_mut().now_or_never().is_none());
    assert_eq!(port.take().unwrap(), b"a");

    let frame_size = MAX_EVENT_PAYLOAD / 4;
    for _ in 0..MAX_PENDING_RESPONSE_BYTES / MAX_EVENT_PAYLOAD {
        for i in 0..4 {
            send.try_send(Ok(Bytes::from(vec![i; frame_size]))).unwrap();
            assert!(body.as_mut().now_or_never().is_none());
            if i < 3 {
                assert!(port.take().is_none());
            }
        }
        let bytes = port.take().unwrap();
        assert_eq!(bytes.len(), MAX_EVENT_PAYLOAD);
        assert!(
            bytes
                .iter()
                .enumerate()
                .all(|(i, b)| *b as usize == i / frame_size)
        );
    }
    // 最后一个短块应在发送方关闭之前到达。
    send.try_send(Ok(Bytes::from_static(b"z"))).unwrap();
    assert!(body.as_mut().now_or_never().is_none());
    assert_eq!(port.take().unwrap(), b"z");
    assert_eq!(start.elapsed(), Duration::ZERO);
    drop(send);
    body.await.unwrap();
    assert_eq!(
        port.events
            .counters
            .snapshot(0)
            .pending_response_budget_bytes,
        0
    );
}

#[tokio::test(start_paused = true)]
async fn medium_response_only_waits_for_bulk_data_and_never_waits_for_eof() {
    let _guard = crate::host_callback::TEST_HOST_LOCK.lock();
    let port = Port::new();
    let (_tx, mut paused) = watch::channel(false);
    let (send, rx) = mpsc::channel(1);
    let size = 2 * MAX_EVENT_PAYLOAD;
    let body = stream_response_body(
        &port.events,
        ReceiverStream::new(rx),
        &mut paused,
        None,
        Some(size as u64),
    );
    tokio::pin!(body);
    let start = Instant::now();
    let mut chunks = Vec::new();
    for i in 0..size / MIN_RESPONSE_BATCH {
        send.try_send(Ok(Bytes::from(vec![i as u8; MIN_RESPONSE_BATCH])))
            .unwrap();
        assert!(body.as_mut().now_or_never().is_none());
        if let Some(bytes) = port.take() {
            chunks.push(bytes);
        }
    }
    assert_eq!(
        chunks.iter().map(Vec::len).collect::<Vec<_>>(),
        [
            MIN_RESPONSE_BATCH,
            MAX_EVENT_PAYLOAD,
            MAX_EVENT_PAYLOAD - MIN_RESPONSE_BATCH
        ]
    );
    assert!(
        chunks
            .iter()
            .flatten()
            .enumerate()
            .all(|(i, b)| *b as usize == i / MIN_RESPONSE_BATCH)
    );
    assert_eq!(start.elapsed(), Duration::ZERO);
    drop(send);
    body.await.unwrap();
}

#[tokio::test(start_paused = true)]
async fn medium_response_sends_small_frames_immediately_and_bounds_bulk_wait() {
    let _guard = crate::host_callback::TEST_HOST_LOCK.lock();
    let port = Port::new();
    let (_tx, mut paused) = watch::channel(false);
    let (send, rx) = mpsc::channel(1);
    let body = stream_response_body(
        &port.events,
        ReceiverStream::new(rx),
        &mut paused,
        None,
        Some(MAX_PENDING_RESPONSE_BYTES as u64),
    );
    tokio::pin!(body);
    for len in [MIN_RESPONSE_BATCH, MIN_RESPONSE_BATCH - 1] {
        send.try_send(Ok(Bytes::from(vec![3; len]))).unwrap();
        assert!(body.as_mut().now_or_never().is_none());
        assert_eq!(port.take().unwrap().len(), len);
    }
    send.try_send(Ok(Bytes::from(vec![4; MIN_RESPONSE_BATCH])))
        .unwrap();
    assert!(body.as_mut().now_or_never().is_none());
    assert!(port.take().is_none());
    advance(RESPONSE_BATCH_WINDOW).await;
    assert!(body.as_mut().now_or_never().is_none());
    assert_eq!(port.take().unwrap().len(), MIN_RESPONSE_BATCH);
    drop(send);
    body.await.unwrap();
}

#[tokio::test(start_paused = true)]
async fn small_unknown_and_short_timeout_responses_never_wait_for_another_frame() {
    let _guard = crate::host_callback::TEST_HOST_LOCK.lock();
    let budget = MAX_PENDING_RESPONSE_BYTES as u64;
    for (size, timeout) in [
        (None, None),
        (Some(MAX_EVENT_PAYLOAD as u64), None),
        (Some(budget), Some(RESPONSE_BATCH_WINDOW)),
        (Some(budget + 1), Some(RESPONSE_BATCH_WINDOW)),
    ] {
        let port = Port::new();
        let (_tx, mut paused) = watch::channel(false);
        let (send, rx) = mpsc::channel(1);
        let body = stream_response_body(
            &port.events,
            ReceiverStream::new(rx),
            &mut paused,
            timeout,
            size,
        );
        tokio::pin!(body);
        for _ in 0..3 {
            send.try_send(Ok(Bytes::from(vec![7; MIN_RESPONSE_BATCH])))
                .unwrap();
            assert!(body.as_mut().now_or_never().is_none());
            assert_eq!(port.take().unwrap(), vec![7; MIN_RESPONSE_BATCH]);
        }
        drop(send);
        body.await.unwrap();
    }
}

#[tokio::test(start_paused = true)]
async fn batch_deadline_is_shared_and_time_waiting_for_data_counts_towards_timeout() {
    let _guard = crate::host_callback::TEST_HOST_LOCK.lock();
    let port = Port::new();
    let (_tx, mut paused) = watch::channel(false);
    let (send, rx) = mpsc::channel(1);
    let timeout = Duration::from_millis(20);
    let body = stream_response_body(
        &port.events,
        ReceiverStream::new(rx),
        &mut paused,
        Some(timeout),
        Some(2 * MAX_PENDING_RESPONSE_BYTES as u64),
    );
    tokio::pin!(body);
    for frame in [b"a", b"b"] {
        send.try_send(Ok(Bytes::from_static(frame))).unwrap();
        assert!(body.as_mut().now_or_never().is_none());
    }
    assert_eq!(port.take().unwrap(), b"a");
    advance(RESPONSE_BATCH_WINDOW / 2).await;
    send.try_send(Ok(Bytes::from_static(b"c"))).unwrap();
    assert!(body.as_mut().now_or_never().is_none());
    assert!(port.take().is_none());
    advance(RESPONSE_BATCH_WINDOW / 2).await;
    assert!(body.as_mut().now_or_never().is_none());
    assert_eq!(port.take().unwrap(), b"bc");

    // 从整毫秒边界另起一批，避免半毫秒的误差被定时器向上取整掩盖。
    let last_frame = Instant::now();
    send.try_send(Ok(Bytes::from_static(b"d"))).unwrap();
    assert!(body.as_mut().now_or_never().is_none());
    assert!(port.take().is_none());
    advance(RESPONSE_BATCH_WINDOW).await;
    assert!(body.as_mut().now_or_never().is_none());
    assert_eq!(port.take().unwrap(), b"d");
    assert!(matches!(body.await, Err(NetError::ReceiveTimeout)));
    assert_eq!(last_frame.elapsed(), timeout);
}

#[tokio::test(start_paused = true)]
async fn pause_defers_buffered_bytes_and_an_error_flushes_them_before_failing() {
    let _guard = crate::host_callback::TEST_HOST_LOCK.lock();
    let port = Port::new();
    let (pause, mut paused) = watch::channel(false);
    let (send, rx) = mpsc::channel(1);
    let body = stream_response_body(
        &port.events,
        ReceiverStream::new(rx),
        &mut paused,
        Some(Duration::from_millis(20)),
        Some(2 * MAX_PENDING_RESPONSE_BYTES as u64),
    );
    tokio::pin!(body);
    for frame in [b"a", b"b"] {
        send.try_send(Ok(Bytes::from_static(frame))).unwrap();
        assert!(body.as_mut().now_or_never().is_none());
    }
    assert_eq!(port.take().unwrap(), b"a");
    pause.send(true).unwrap();
    assert!(body.as_mut().now_or_never().is_none());
    advance(Duration::from_secs(1)).await;
    assert!(body.as_mut().now_or_never().is_none());
    assert!(port.take().is_none());
    pause.send(false).unwrap();
    assert!(body.as_mut().now_or_never().is_none());
    assert_eq!(port.take().unwrap(), b"b");

    send.try_send(Ok(Bytes::from_static(b"c"))).unwrap();
    assert!(body.as_mut().now_or_never().is_none());
    assert!(port.take().is_none());
    let reset = std::io::Error::from(std::io::ErrorKind::ConnectionReset);
    send.try_send(Err(reset.into())).unwrap();
    assert!(body.await.is_err());
    assert_eq!(port.take().unwrap(), b"c");
    assert!(port.take().is_none());
}

#[tokio::test(start_paused = true)]
async fn cancellation_during_batching_only_leaves_receipts_for_posted_bytes() {
    let _guard = crate::host_callback::TEST_HOST_LOCK.lock();
    let port = Port::new();
    let (_tx, mut paused) = watch::channel(false);
    let (send, rx) = mpsc::channel(1);
    let mut body = Box::pin(stream_response_body(
        &port.events,
        ReceiverStream::new(rx),
        &mut paused,
        None,
        Some(2 * MAX_PENDING_RESPONSE_BYTES as u64),
    ));
    for frame in [b"a", b"b", b"c"] {
        send.try_send(Ok(Bytes::from_static(frame))).unwrap();
        assert!(body.as_mut().now_or_never().is_none());
    }
    // 外层取消分支赢得 select 后会丢弃响应任务。此时首块还未确认。
    drop(body);
    advance(RESPONSE_BATCH_WINDOW * 2).await;
    assert!(send.is_closed());
    assert_eq!(port.events.counters.snapshot(0).pending_response_bytes, 1);
    assert_eq!(port.take().unwrap(), b"a");
    assert!(port.take().is_none());
    let metrics = port.events.counters.snapshot(0);
    assert_eq!(metrics.pending_response_budget_bytes, 0);
    assert_eq!(metrics.response_budget_waiters, 0);
}
