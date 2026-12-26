//! 单块沿用协议栈的字节，遇到第二个非空块才合并。只移交装满的独占缓冲。

use bytes::{Buf as _, Bytes};

use super::{MAX_EVENT_PAYLOAD, MIN_RESPONSE_BATCH};

/// 打包壳只有在确定可以移交时才取走独占缓冲，否则下批继续复用。
pub enum PortPayload<'a> {
    Borrowed(&'a [u8]),
    Transferable(&'a mut Vec<u8>),
}

impl std::ops::Deref for PortPayload<'_> {
    type Target = [u8];

    fn deref(&self) -> &[u8] {
        match self {
            Self::Borrowed(bytes) => bytes,
            Self::Transferable(bytes) => bytes,
        }
    }
}

pub(super) trait EventPayload: AsRef<[u8]> + Into<Vec<u8>> {
    fn for_port(&mut self) -> PortPayload<'_>;
}

impl EventPayload for Vec<u8> {
    fn for_port(&mut self) -> PortPayload<'_> {
        PortPayload::Borrowed(self)
    }
}

pub(super) struct ResponseBatch<'a> {
    single: Bytes,
    joined: &'a mut Vec<u8>,
    target: usize,
}

impl<'a> ResponseBatch<'a> {
    pub(super) fn new(scratch: &'a mut Vec<u8>, remaining: u64) -> Self {
        scratch.clear();
        Self {
            single: Bytes::new(),
            joined: scratch,
            target: remaining.min(MAX_EVENT_PAYLOAD as u64) as usize,
        }
    }

    pub(super) fn append(&mut self, chunk: &mut Bytes) {
        let len = self.as_ref().len();
        let count = chunk.len().min(MAX_EVENT_PAYLOAD - len);
        if count == 0 {
            return;
        }
        if len == 0 {
            self.single = chunk.split_to(count);
            return;
        }

        // 同时为首块和新块留出空间，扩容上限与单次投递的字节上限一致。
        let needed = len + count;
        if needed > self.joined.capacity() {
            let capacity = if needed >= MIN_RESPONSE_BATCH && needed <= self.target {
                self.target
            } else {
                needed.next_power_of_two().min(MAX_EVENT_PAYLOAD)
            };
            self.joined.reserve_exact(capacity - self.joined.len());
        }
        if !self.single.is_empty() {
            self.joined.extend_from_slice(&self.single);
            self.single = Bytes::new();
        }
        self.joined.extend_from_slice(&chunk[..count]);
        chunk.advance(count);
    }
}

impl AsRef<[u8]> for ResponseBatch<'_> {
    fn as_ref(&self) -> &[u8] {
        if self.single.is_empty() {
            self.joined
        } else {
            &self.single
        }
    }
}

impl EventPayload for ResponseBatch<'_> {
    fn for_port(&mut self) -> PortPayload<'_> {
        if !self.single.is_empty() {
            return PortPayload::Borrowed(&self.single);
        }
        // 只移交独占且装满的合并缓冲，避免短尾片长期占用整个分配。
        if self.joined.len() >= MIN_RESPONSE_BATCH && self.joined.len() == self.joined.capacity() {
            return PortPayload::Transferable(self.joined);
        }
        PortPayload::Borrowed(self.joined)
    }
}

/// 原生诊断回调取得所有权。
impl From<ResponseBatch<'_>> for Vec<u8> {
    fn from(batch: ResponseBatch<'_>) -> Self {
        if batch.single.is_empty() {
            std::mem::take(batch.joined)
        } else {
            batch.single.into()
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn port_borrows_partial_allocations_without_exposing_spare_capacity() {
        let mut scratch = Vec::new();
        let mut joined = ResponseBatch::new(&mut scratch, MAX_EVENT_PAYLOAD as u64);
        joined.append(&mut Bytes::from_static(b"a"));
        joined.append(&mut Bytes::from(vec![2; MIN_RESPONSE_BATCH]));
        assert!(matches!(joined.for_port(), PortPayload::Borrowed(_)));
    }

    #[test]
    fn full_download_batches_reuse_storage_when_the_port_copies() {
        let mut scratch = Vec::new();
        let mut batch = ResponseBatch::new(&mut scratch, MAX_EVENT_PAYLOAD as u64);
        batch.append(&mut Bytes::from_static(b"a"));
        assert_eq!(batch.joined.capacity(), 0);
        batch.append(&mut Bytes::from_static(b"b"));
        assert!(batch.joined.capacity() < MIN_RESPONSE_BATCH);
        batch.append(&mut Bytes::from(vec![1; MAX_EVENT_PAYLOAD - 2]));
        let allocation = batch.as_ref().as_ptr();
        assert!(matches!(batch.for_port(), PortPayload::Transferable(_)));

        let mut next = ResponseBatch::new(&mut scratch, MAX_EVENT_PAYLOAD as u64);
        next.append(&mut Bytes::from_static(b"c"));
        next.append(&mut Bytes::from(vec![2; MAX_EVENT_PAYLOAD - 1]));
        assert_eq!(next.as_ref().as_ptr(), allocation);
        assert_eq!(next.as_ref()[0], b'c');
        assert!(next.as_ref()[1..].iter().all(|&b| b == 2));
    }

    #[test]
    fn port_only_takes_exclusive_storage_and_keeps_earlier_bytes_alive() {
        let mut scratch = Vec::new();
        let shared = Bytes::from(vec![1; MAX_EVENT_PAYLOAD]);
        let mut first = ResponseBatch::new(&mut scratch, 0);
        first.append(&mut shared.clone());
        assert!(
            matches!(first.for_port(), PortPayload::Borrowed(b) if b.as_ptr() == shared.as_ptr())
        );

        let mut batch = ResponseBatch::new(&mut scratch, MAX_EVENT_PAYLOAD as u64);
        batch.append(&mut Bytes::from_static(b"A"));
        batch.append(&mut shared.clone());
        let address = batch.as_ref().as_ptr();
        let PortPayload::Transferable(bytes) = batch.for_port() else {
            panic!("合并满一批后应移交独占缓冲");
        };
        let mut sent = std::mem::take(bytes);
        assert_eq!(sent.as_ptr(), address);
        assert_eq!(scratch.capacity(), 0);
        let mut next = ResponseBatch::new(&mut scratch, 0);
        next.append(&mut Bytes::from_static(b"B"));
        next.append(&mut Bytes::from_static(b"tail"));
        assert!(matches!(next.for_port(), PortPayload::Borrowed(b"Btail")));
        assert_eq!(sent[0], b'A');
        assert_eq!(&sent[1..], &shared[..MAX_EVENT_PAYLOAD - 1]);
        sent[1] = 2;
        assert_eq!(shared[0], 1);
    }

    #[test]
    fn empty_chunks_do_not_force_a_copy_and_joined_storage_is_reused() {
        let mut scratch = Vec::new();
        let first = Bytes::from_static(b"first");
        let mut batch = ResponseBatch::new(&mut scratch, 0);
        batch.append(&mut Bytes::new());
        batch.append(&mut first.clone());
        batch.append(&mut Bytes::new());
        assert_eq!(batch.as_ref().as_ptr(), first.as_ptr());
        batch.append(&mut Bytes::from_static(b" second"));
        assert_eq!(batch.as_ref(), b"first second");
        let reused = batch.as_ref().as_ptr();

        let mut next = ResponseBatch::new(&mut scratch, 0);
        assert!(next.as_ref().is_empty());
        next.append(&mut Bytes::from_static(b"ab"));
        next.append(&mut Bytes::from_static(b"c"));
        assert_eq!(next.as_ref(), b"abc");
        assert_eq!(next.as_ref().as_ptr(), reused);
        let native: Vec<u8> = next.into();
        assert_eq!(native.as_ptr(), reused);
        assert_eq!(scratch.capacity(), 0);
    }

    #[test]
    fn fragmented_stream_never_exceeds_the_event_limit_or_loses_a_tail() {
        let bytes = Bytes::from(
            (0..MAX_EVENT_PAYLOAD * 3 + 11)
                .map(|n| (n % 251) as u8)
                .collect::<Vec<_>>(),
        );
        let mut scratch = Vec::new();
        let mut rest = bytes.clone();
        let mut chunk = Bytes::new();
        let mut delivered = 0;
        while !rest.is_empty() || !chunk.is_empty() {
            let mut batch = ResponseBatch::new(&mut scratch, 0);
            while batch.as_ref().len() < MAX_EVENT_PAYLOAD {
                if chunk.is_empty() {
                    if rest.is_empty() {
                        break;
                    }
                    chunk = rest.split_to(rest.len().min(16 * 1024 - 3));
                }
                batch.append(&mut chunk);
            }
            let end = (delivered + MAX_EVENT_PAYLOAD).min(bytes.len());
            assert_eq!(batch.as_ref(), &bytes[delivered..end]);
            assert!(scratch.capacity() <= MAX_EVENT_PAYLOAD);
            delivered = end;
        }
        assert_eq!(delivered, bytes.len());
    }
}
