//! 有界 TLS 票据持久化。密钥由宿主系统安全存储提供，文件只含 AES-GCM 密文。
use base64::{Engine as _, engine::general_purpose::STANDARD};
use parking_lot::Mutex;
use rama::error::BoxError;
use rama_crypto::dep::boring::{
    rand::rand_bytes,
    ssl::{SslSession, SslSessionRef},
    symm::{Cipher, decrypt_aead, encrypt_aead},
};
use serde::{Deserialize, Serialize};
use std::{
    collections::VecDeque,
    path::PathBuf,
    sync::{
        Arc, OnceLock, Weak,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, SystemTime, UNIX_EPOCH},
};

const MAX_BYTES: usize = 512 * 1024;
const MAX_TICKETS: usize = 128;
const AAD: &[u8] = b"fluxdo TLS tickets v1 TCP platform verifier";
#[derive(Clone, Serialize, Deserialize)]
struct Ticket {
    scope: String,
    expires: u64,
    der: Vec<u8>,
}

struct TicketStoreState {
    tickets: VecDeque<Ticket>,
    generation: u64,
}

pub struct TicketStore {
    path: PathBuf,
    key: [u8; 32],
    state: Mutex<TicketStoreState>,
    dirty: AtomicBool,
    saving: AtomicBool,
    file_lock: Mutex<()>,
}
fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}
impl TicketStore {
    pub fn open(path: PathBuf, key: &str) -> Result<Arc<Self>, BoxError> {
        let key: [u8; 32] = STANDARD
            .decode(key)?
            .try_into()
            .map_err(|_| BoxError::from("invalid ticket key length"))?;
        static STORES: OnceLock<Mutex<Vec<Weak<TicketStore>>>> = OnceLock::new();
        let mut stores = STORES.get_or_init(Default::default).lock();
        stores.retain(|store| store.strong_count() > 0);
        if let Some(store) = stores
            .iter()
            .filter_map(Weak::upgrade)
            .find(|s| s.path == path && s.key == key)
        {
            return Ok(store);
        }
        let mut tickets: VecDeque<Ticket> = std::fs::metadata(&path)
            .ok()
            .filter(|m| m.len() <= (MAX_BYTES + 28) as u64)
            .and_then(|_| std::fs::read(&path).ok())
            .and_then(|bytes| Self::decrypt(&key, &bytes).ok())
            .and_then(|bytes| serde_json::from_slice(&bytes).ok())
            .unwrap_or_default();
        tickets.retain(|ticket| {
            ticket.expires > now() && ticket.der.len() <= 16 * 1024 && ticket.scope.len() == 64
        });
        tickets.truncate(MAX_TICKETS);
        let store = Arc::new(Self {
            path,
            key,
            state: Mutex::new(TicketStoreState {
                tickets,
                generation: 0,
            }),
            dirty: AtomicBool::new(false),
            saving: AtomicBool::new(false),
            file_lock: Mutex::new(()),
        });
        stores.push(Arc::downgrade(&store));
        Ok(store)
    }
    fn decrypt(key: &[u8; 32], bytes: &[u8]) -> Result<Vec<u8>, BoxError> {
        if bytes.len() < 28 || bytes.len() > MAX_BYTES + 28 {
            return Err("invalid ticket cache length".into());
        }
        Ok(decrypt_aead(
            Cipher::aes_256_gcm(),
            key,
            Some(&bytes[..12]),
            AAD,
            &bytes[28..],
            &bytes[12..28],
        )?)
    }
    pub fn generation(&self) -> u64 {
        self.state.lock().generation
    }
    /// 仅当缓存代次仍与建连时一致才写入票据，防止清池前建立的在途连接事后回写旧票据。
    pub fn put_for_generation(
        self: &Arc<Self>,
        scope: &str,
        session: &SslSessionRef,
        expected_generation: u64,
    ) {
        let Ok(der) = session.to_der() else { return };
        let expires = session.time().saturating_add(session.timeout() as u64);
        self.put_bytes_for_generation(scope, der, expires, expected_generation);
    }
    /// 不同 TLS 后端共用加密容器，但调用方必须使用独立的后端/策略作用域。
    pub(crate) fn put_bytes_for_generation(
        self: &Arc<Self>,
        scope: &str,
        der: Vec<u8>,
        expires: u64,
        expected_generation: u64,
    ) {
        let expires = expires.min(now() + 86400);
        if der.len() > 16 * 1024 || scope.len() != 64 || expires <= now() {
            return;
        }
        let mut state = self.state.lock();
        if state.generation != expected_generation {
            return;
        }
        let tickets = &mut state.tickets;
        tickets.retain(|t| t.expires > now());
        while tickets.iter().filter(|t| t.scope == scope).count() >= 2 {
            if let Some(i) = tickets.iter().position(|t| t.scope == scope) {
                tickets.remove(i);
            }
        }
        tickets.push_back(Ticket {
            scope: scope.to_owned(),
            expires,
            der,
        });
        while tickets.len() > MAX_TICKETS
            || tickets.iter().map(|t| t.der.len()).sum::<usize>() > MAX_BYTES / 5
        {
            tickets.pop_front();
        }
        drop(state);
        self.schedule();
    }
    pub fn take(self: &Arc<Self>, scope: &str) -> Option<SslSession> {
        SslSession::from_der(&self.take_bytes(scope)?).ok()
    }
    pub(crate) fn take_bytes(self: &Arc<Self>, scope: &str) -> Option<Vec<u8>> {
        let mut state = self.state.lock();
        state.tickets.retain(|t| t.expires > now());
        let i = state.tickets.iter().position(|t| t.scope == scope)?;
        let ticket = state.tickets.remove(i)?;
        drop(state);
        self.schedule();
        Some(ticket.der)
    }
    /// 清空全部会话票据并推进代次，即使当前缓存为空也会递增代次以拦截在途连接的迟到票据。
    pub fn clear(self: &Arc<Self>) {
        let had_tickets = {
            let mut state = self.state.lock();
            state.generation = state.generation.wrapping_add(1);
            let had = !state.tickets.is_empty();
            state.tickets.clear();
            had
        };
        if had_tickets {
            self.schedule();
        }
    }
    fn schedule(self: &Arc<Self>) {
        self.dirty.store(true, Ordering::Release);
        if self.saving.swap(true, Ordering::AcqRel) {
            return;
        }
        let store = self.clone();
        let handle = tokio::runtime::Handle::try_current()
            .unwrap_or_else(|_| crate::ffi::runtime().handle().clone());
        handle.spawn(async move {
            loop {
                tokio::time::sleep(Duration::from_secs(1)).await;
                store.dirty.store(false, Ordering::Release);
                let writer = store.clone();
                let result = tokio::task::spawn_blocking(move || writer.flush()).await;
                if !matches!(result, Ok(Ok(()))) {
                    tracing::warn!("TLS session cache write failed; continuing with memory cache");
                }
                store.saving.store(false, Ordering::Release);
                if !store.dirty.load(Ordering::Acquire) || store.saving.swap(true, Ordering::AcqRel)
                {
                    break;
                }
            }
        });
    }
    pub(crate) fn flush(&self) -> Result<(), BoxError> {
        use std::io::Write;
        let _lock = self.file_lock.lock();
        let bytes = serde_json::to_vec(&self.state.lock().tickets)?;
        if bytes.len() > MAX_BYTES {
            return Err("ticket budget exceeded".into());
        }
        let mut nonce = [0u8; 12];
        rand_bytes(&mut nonce)?;
        let mut tag = [0u8; 16];
        let cipher = encrypt_aead(
            Cipher::aes_256_gcm(),
            &self.key,
            Some(&nonce),
            AAD,
            &bytes,
            &mut tag,
        )?;
        if let Some(parent) = self.path.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let temporary = self.path.with_extension("tmp");
        let mut options = std::fs::OpenOptions::new();
        options.create(true).truncate(true).write(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = options.open(&temporary)?;
        file.write_all(&nonce)?;
        file.write_all(&tag)?;
        file.write_all(&cipher)?;
        file.sync_all()?;
        drop(file);
        std::fs::rename(temporary, &self.path)?;
        Ok(())
    }
}

pub fn scope(
    namespace: &str,
    host: &str,
    port: u16,
    hello: Option<&rama::tls::client::ClientHello>,
    ech: Option<&[u8]>,
) -> String {
    let bytes = serde_json::to_vec(&("TCP-platform-v1", namespace, host, port, hello, ech))
        .unwrap_or_default();
    rama_crypto::dep::boring::sha::sha256(&bytes)
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn authenticated_cache_rejects_tampering_and_wrong_key() {
        let key = [7; 32];
        let nonce = [3; 12];
        let mut tag = [0; 16];
        let cipher = encrypt_aead(
            Cipher::aes_256_gcm(),
            &key,
            Some(&nonce),
            AAD,
            b"[]",
            &mut tag,
        )
        .unwrap();
        let mut bytes = [nonce.as_slice(), tag.as_slice(), cipher.as_slice()].concat();
        assert_eq!(TicketStore::decrypt(&key, &bytes).unwrap(), b"[]");
        assert!(TicketStore::decrypt(&[8; 32], &bytes).is_err());
        *bytes.last_mut().unwrap() ^= 1;
        assert!(TicketStore::decrypt(&key, &bytes).is_err());
    }
    #[test]
    fn ticket_scope_separates_policy_port_ech_and_origin() {
        let base = scope("doh-a", "a.test", 443, None, None);
        for other in [
            scope("doh-b", "a.test", 443, None, None),
            scope("doh-a", "b.test", 443, None, None),
            scope("doh-a", "a.test", 8443, None, None),
            scope("doh-a", "a.test", 443, None, Some(&[1])),
        ] {
            assert_ne!(base, other);
        }
    }

    #[tokio::test]
    async fn stale_generation_ticket_is_rejected_even_when_cleared_empty() {
        let root = std::env::temp_dir().join(format!(
            "fluxdo-ticket-gen-test-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let key = STANDARD.encode([11u8; 32]);
        let store = TicketStore::open(root.join("tickets.bin"), &key).unwrap();
        let scope_key = scope("ns", "linux.do", 443, None, None);

        let old_gen = store.generation();
        // 空缓存上调用 clear 也必须推进代次
        store.clear();
        let new_gen = store.generation();
        assert_ne!(old_gen, new_gen);

        store.put_bytes_for_generation(&scope_key, vec![1, 2, 3], now() + 3600, old_gen);
        assert!(
            store.take_bytes(&scope_key).is_none(),
            "旧代次迟到的票据不能写回已清空的缓存"
        );

        store.put_bytes_for_generation(&scope_key, vec![4, 5, 6], now() + 3600, new_gen);
        assert_eq!(store.take_bytes(&scope_key), Some(vec![4, 5, 6]));

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn clear_from_non_tokio_ffi_thread_does_not_panic_and_rejects_late_tickets() {
        let root = std::env::temp_dir().join(format!(
            "fluxdo-ticket-ffi-thread-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let key = STANDARD.encode([22u8; 32]);
        let store = TicketStore::open(root.join("tickets.bin"), &key).unwrap();
        let scope_key = scope("ns", "linux.do", 443, None, None);

        // 先放一张票据（通过裸线程写入也要使用应用 runtime handle，不依赖当前 tokio context）
        let old_gen = store.generation();
        let store_for_thread = store.clone();
        let scope_for_thread = scope_key.clone();
        std::thread::spawn(move || {
            store_for_thread.put_bytes_for_generation(
                &scope_for_thread,
                vec![9, 9, 9],
                now() + 3600,
                old_gen,
            );
            store_for_thread.clear();
        })
        .join()
        .expect("裸线程调用 clear 不得 panic");

        assert_ne!(store.generation(), old_gen);
        assert!(store.take_bytes(&scope_key).is_none());
        // 迟到的旧代次票据被同步代次拦截
        store.put_bytes_for_generation(&scope_key, vec![8, 8, 8], now() + 3600, old_gen);
        assert!(store.take_bytes(&scope_key).is_none());

        let _ = std::fs::remove_dir_all(&root);
    }
}
