//! 日志出口：核心日志除了进系统日志（logcat / stderr），还交给宿主写进应用日志。
//!
//! 用户在应用里导出日志排查网络问题时，建连、选址、DNS、探针这些核心内部过程
//! 必须在里面——只进 logcat 的话，桌面端和 iOS 上的用户根本拿不到。

mod batch;

use std::collections::HashMap;
use std::fmt::Write as _;
use std::sync::atomic::{AtomicU8, Ordering};
use std::sync::{Arc, LazyLock};

use crate::host_callback::{self, HostCallback};
use bytes::Bytes;
use parking_lot::Mutex;
use tracing::field::{Field, Visit};
use tracing::{Event, Level, Subscriber};
use tracing_subscriber::layer::Context;
use tracing_subscriber::{Layer, registry::LookupSpan};

/// 日志回调：`(级别, 载荷指针, 载荷长度)`。载荷是 JSON
/// `{"target":"fluxdo_net::client","message":"..."}`，缓冲区由宿主经
/// `fluxdo_net_buffer_free` 归还。级别：1 error、2 warn、3 info、4 debug。
pub type LogCallback = extern "C" fn(u8, *mut u8, usize);

// 锁定的 TLS 依赖在这个模块以 debug 记录平台/证书策略拒绝。
const CERTIFICATE_VERIFY_TARGET: &str = "rama_tls_boring::client::verify";

#[derive(Clone)]
enum LogHost {
    Direct(Arc<HostCallback<LogCallback>>),
    Batch(Arc<batch::BatchHost>),
}

impl LogHost {
    fn close(&self) {
        match self {
            Self::Direct(callback) => callback.set(None),
            Self::Batch(host) => host.close(),
        }
    }
}

static CALLBACK: HostCallback<LogCallback> = HostCallback::new();
// 投递远比订阅变更频繁。读者共享同一份宿主表，只有变更与在途投递重叠时才复制表。
static LOG_HOSTS: LazyLock<Mutex<Arc<HashMap<u64, LogHost>>>> = LazyLock::new(Mutex::default);
/// 交给宿主的最低级别，取值同回调级别；0 表示不交给宿主。
static HOST_LEVEL: AtomicU8 = AtomicU8::new(3);

pub fn set_callback(callback: Option<LogCallback>) {
    host_callback::set_fixed(callback, |value| CALLBACK.set(value));
}

fn register(create: impl FnOnce(u64) -> LogHost) -> u64 {
    host_callback::register(|id| {
        Arc::make_mut(&mut *LOG_HOSTS.lock()).insert(id, create(id));
    })
}

/// 同步消费指针的原生宿主沿用原有 ABI。
pub fn register_callback(callback: LogCallback) -> u64 {
    register(|_| LogHost::Direct(Arc::new(HostCallback::with_value(callback))))
}

/// Dart isolate 仅接收可读通知，异步等待期间不持有原生指针。
pub(crate) fn register_batch(post: impl Fn(u64) -> bool + Send + 'static) -> u64 {
    register(|id| LogHost::Batch(Arc::new(batch::BatchHost::new(id, post))))
}

pub(crate) fn take_batch(id: u64, flush: bool) -> Option<Vec<u8>> {
    let host = LOG_HOSTS.lock().get(&id).cloned()?;
    match host {
        LogHost::Batch(batch) => batch.take(flush),
        LogHost::Direct(_) => None,
    }
}

/// 先从表中摘除，再等待正在投递的通知退出。
pub fn unregister_callback(host_id: u64) {
    host_callback::unregister(|| remove_host(host_id));
}

fn remove_host(host_id: u64) {
    let removed = Arc::make_mut(&mut *LOG_HOSTS.lock()).remove(&host_id);
    if let Some(entry) = removed {
        entry.close();
    }
}

pub fn clear_all_callbacks() {
    CALLBACK.set(None);
    let removed = std::mem::take(&mut *LOG_HOSTS.lock());
    for entry in removed.values() {
        entry.close();
    }
}

/// 直接序列化一次记录，避免先创建 JSON 对象再复制字段。逐条回调从参数接收
/// 级别，批量记录另带级别和产生时间。两者沿用相同的消息和结构化字段。
#[derive(serde::Serialize)]
struct LogRecord<'a> {
    fields: serde_json::Map<String, serde_json::Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    level: Option<u8>,
    message: String,
    target: &'a str,
    #[serde(rename = "timestampMs", skip_serializing_if = "Option::is_none")]
    timestamp_ms: Option<i64>,
}

impl LogRecord<'_> {
    fn encode(&self) -> serde_json::Result<Vec<u8>> {
        // 预留字段名、级别和毫秒时间戳的空间，结构化字段与转义内容按需扩容。
        let mut payload = Vec::with_capacity(self.message.len() + self.target.len() + 80);
        serde_json::to_writer(&mut payload, self)?;
        Ok(payload)
    }
}

/// 同一格式仅在有订阅者时编码一次，最后一位接收原始分配。逐条回调各自
/// 归还独立的字节缓冲区，批量队列只复制不可变记录的引用。
fn distribute<T, P: Clone>(
    mut targets: impl Iterator<Item = T>,
    encode: impl FnOnce() -> serde_json::Result<P>,
    deliver: impl Fn(T, P),
) {
    let Some(mut target) = targets.next() else {
        return;
    };
    let Ok(payload) = encode() else {
        return;
    };
    for next in targets {
        deliver(target, payload.clone());
        target = next;
    }
    deliver(target, payload);
}

fn deliver_payload(target: &HostCallback<LogCallback>, code: u8, payload: Vec<u8>) {
    target.with(|callback| {
        let (ptr, len) = crate::ffi::transfer_payload(payload, None);
        callback(code, ptr, len);
    });
}

pub fn set_host_level(level: u8) {
    HOST_LEVEL.store(level.min(4), Ordering::Relaxed);
}

fn level_code(level: &Level) -> u8 {
    match *level {
        Level::ERROR => 1,
        Level::WARN => 2,
        Level::INFO => 3,
        _ => 4,
    }
}

/// 全局过滤配置与宿主导出共用；测试也必须经过这一层，避免只测回调漏掉上游过滤。
pub(crate) fn logging_filter() -> tracing_subscriber::EnvFilter {
    use tracing_subscriber::{EnvFilter, filter::LevelFilter};
    EnvFilter::builder()
        .with_default_directive(LevelFilter::WARN.into())
        .from_env_lossy()
        .add_directive("fluxdo_net=debug".parse().unwrap())
        .add_directive("rama=warn".parse().unwrap())
        .add_directive(
            format!("{CERTIFICATE_VERIFY_TARGET}=debug")
                .parse()
                .unwrap(),
        )
}

/// 把事件转交宿主的 tracing 层。
pub struct HostLayer;

impl<S: Subscriber + for<'a> LookupSpan<'a>> Layer<S> for HostLayer {
    fn on_new_span(
        &self,
        attrs: &tracing::span::Attributes<'_>,
        id: &tracing::span::Id,
        ctx: Context<'_, S>,
    ) {
        let mut visitor = MessageVisitor::default();
        attrs.record(&mut visitor);
        if let Some(span) = ctx.span(id) {
            span.extensions_mut().insert(visitor.values);
        }
    }
    fn on_event(&self, event: &Event<'_>, ctx: Context<'_, S>) {
        let metadata = event.metadata();
        // 只提升带验证名称与错误的证书拒绝事件，其余依赖 debug 仍遵循详细日志开关。
        let certificate_rejection = metadata.target() == CERTIFICATE_VERIFY_TARGET
            && *metadata.level() == Level::DEBUG
            && metadata.fields().field("server_name").is_some()
            && metadata.fields().field("err").is_some();
        let code = if certificate_rejection {
            2
        } else {
            level_code(metadata.level())
        };
        if code > HOST_LEVEL.load(Ordering::Relaxed) {
            return;
        }
        let hosts = Arc::clone(&*LOG_HOSTS.lock());
        let has_legacy = CALLBACK.is_set();
        if !has_legacy && hosts.is_empty() {
            return;
        }
        let mut visitor = MessageVisitor::default();
        event.record(&mut visitor);
        let mut fields = serde_json::Map::new();
        if let Some(scope) = ctx.event_scope(event) {
            for span in scope.from_root() {
                if let Some(values) = span
                    .extensions()
                    .get::<serde_json::Map<String, serde_json::Value>>()
                {
                    fields.extend(values.clone());
                }
            }
        }
        // 日志自身的字段优先于外层 span。同名字段覆盖时仍保留事件中的值。
        if fields.is_empty() {
            fields = std::mem::take(&mut visitor.values);
        } else {
            fields.append(&mut visitor.values);
        }
        if certificate_rejection {
            fields.insert("event".into(), "tls_certificate_rejected".into());
        }
        let mut record = LogRecord {
            target: metadata.target(),
            fields,
            message: visitor.finish(),
            level: None,
            timestamp_ms: None,
        };
        let direct = has_legacy
            .then_some(&CALLBACK)
            .into_iter()
            .chain(hosts.values().filter_map(|host| match host {
                LogHost::Direct(target) => Some(target.as_ref()),
                LogHost::Batch(_) => None,
            }));
        distribute(
            direct,
            || record.encode(),
            |target, payload| deliver_payload(target, code, payload),
        );
        let batches = hosts.values().filter_map(|host| match host {
            LogHost::Batch(batch) => Some(batch),
            LogHost::Direct(_) => None,
        });
        distribute(
            batches,
            || {
                // 记录产生时间，避免异步消费把一批不同时间的事件写成同一个时间。
                record.level = Some(code);
                record.timestamp_ms = Some(jiff::Timestamp::now().as_millisecond());
                // 收紧容量后把编码缓冲区直接交给队列，只有多宿主才共享底层存储。
                Ok(Bytes::from(record.encode()?.into_boxed_slice()))
            },
            |batch, json| batch.push(code, json),
        );
    }
}

/// 拼出 `message key=value ...`，与 fmt 层的默认输出一致。
#[derive(Default)]
struct MessageVisitor {
    message: String,
    fields: String,
    values: serde_json::Map<String, serde_json::Value>,
}

impl MessageVisitor {
    fn finish(mut self) -> String {
        if self.message.is_empty() {
            return self.fields;
        }
        self.message.push_str(&self.fields);
        self.message
    }
}

impl Visit for MessageVisitor {
    fn record_bool(&mut self, field: &Field, value: bool) {
        self.values.insert(field.name().into(), value.into());
        let _ = write!(self.fields, " {}={value}", field.name());
    }

    fn record_u64(&mut self, field: &Field, value: u64) {
        self.values.insert(field.name().into(), value.into());
    }

    fn record_str(&mut self, field: &Field, value: &str) {
        if field.name() != "message" {
            self.values
                .insert(field.name().into(), value.to_string().into());
        }
        if field.name() == "message" {
            self.message.push_str(value);
        } else {
            let _ = write!(self.fields, " {}={value}", field.name());
        }
    }

    fn record_debug(&mut self, field: &Field, value: &dyn std::fmt::Debug) {
        if field.name() == "message" {
            let _ = write!(self.message, "{value:?}");
        } else {
            // tracing 的 %Display 字段也走 record_debug；只拼消息会丢失结构化错误原因。
            let text = format!("{value:?}");
            let _ = write!(self.fields, " {}={text}", field.name());
            self.values.insert(field.name().into(), text.into());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tracing_subscriber::prelude::*;

    static SEEN: Mutex<Vec<(u8, String)>> = Mutex::new(Vec::new());

    #[test]
    fn closed_log_port_is_removed_without_dropping_peer_logs() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        clear_all_callbacks();
        let (tx, rx) = std::sync::mpsc::channel();
        let closed = crate::ffi::register_log_port(|_| false);
        let peer = crate::ffi::register_log_port(move |id| tx.send(id).is_ok());
        let subscriber = tracing_subscriber::registry().with(HostLayer);
        tracing::subscriber::with_default(subscriber, || {
            tracing::warn!("first");
            assert!(!LOG_HOSTS.lock().contains_key(&closed));
            assert!(take_batch(closed, true).is_none());
            assert_eq!(rx.try_recv().unwrap(), peer);
            let first = take_batch(peer, false).unwrap();
            assert!(std::str::from_utf8(&first).unwrap().contains("first"));
            // 终结器可能晚于投递失败才运行，此时不能影响其他端口。
            crate::ffi::fluxdo_net_unregister_log_host(closed);
            tracing::warn!("second");
            assert_eq!(rx.try_recv().unwrap(), peer);
            let second = take_batch(peer, false).unwrap();
            assert!(std::str::from_utf8(&second).unwrap().contains("second"));
        });
        unregister_callback(peer);
    }

    #[test]
    fn log_unregister_waits_for_a_callback_already_removed_by_detach() {
        use std::sync::mpsc;
        use std::time::{Duration, Instant};

        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        clear_all_callbacks();
        let id = register_callback(capture);
        let target = LOG_HOSTS.lock()[&id].clone();
        let (entered, ready) = mpsc::channel();
        let (release, resume) = mpsc::channel();
        let posting = std::thread::spawn(move || {
            let LogHost::Direct(slot) = target else {
                unreachable!();
            };
            slot.with(|_| {
                entered.send(()).unwrap();
                resume.recv_timeout(Duration::from_secs(5)).unwrap();
            });
        });
        ready.recv_timeout(Duration::from_secs(2)).unwrap();
        let detach = std::thread::spawn(|| crate::ffi::fluxdo_net_detach_host());
        let start = Instant::now();
        while LOG_HOSTS.lock().contains_key(&id) {
            assert!(start.elapsed() < Duration::from_secs(2));
            std::thread::yield_now();
        }
        // 固定槽已被清空，此时不能再放入即将失效的指针。
        set_callback(Some(capture));
        let installed = CALLBACK.is_set();
        let (started, ready) = mpsc::channel();
        let (done, closed) = mpsc::channel();
        let unregister = std::thread::spawn(move || {
            started.send(()).unwrap();
            crate::ffi::fluxdo_net_unregister_log_host(id);
            done.send(()).unwrap();
        });
        ready.recv_timeout(Duration::from_secs(2)).unwrap();
        let early = closed.recv_timeout(Duration::from_millis(50)).is_ok();
        release.send(()).unwrap();
        posting.join().unwrap();
        detach.join().unwrap();
        unregister.join().unwrap();
        clear_all_callbacks();
        assert!(!installed);
        assert!(!early, "日志回调仍在执行，Dart 此时不能关闭 NativeCallable");
    }

    #[test]
    fn batch_hosts_have_independent_wakeups_and_no_payload_after_detach() {
        use crate::ffi::{
            fluxdo_net_free_string, fluxdo_net_register_log_batch_host as register,
            fluxdo_net_take_log_batch as take, fluxdo_net_unregister_log_host as unregister,
        };
        static NOTICES: Mutex<Vec<u64>> = Mutex::new(Vec::new());
        extern "C" fn ready(id: u64) {
            NOTICES.lock().push(id);
        }
        fn read(id: u64, flush: u8) -> serde_json::Value {
            let ptr = take(id, flush);
            assert!(!ptr.is_null());
            // SAFETY: 取批返回拥有所有权的 C 字符串，只在释放前读取并原样归还一次。
            let text = unsafe { std::ffi::CStr::from_ptr(ptr) }.to_bytes().to_vec();
            unsafe { fluxdo_net_free_string(ptr) };
            serde_json::from_slice(&text).unwrap()
        }

        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        clear_all_callbacks();
        set_host_level(3);
        assert_eq!(register(None), 0);
        let a = register(Some(ready));
        let b = register(Some(ready));
        assert_ne!(a, b);
        let subscriber = tracing_subscriber::registry().with(HostLayer);
        tracing::subscriber::with_default(subscriber, || {
            let span = tracing::info_span!("request", coreRequestId = 42u64);
            let _entered = span.enter();
            tracing::info!(host = "example.test", "first");
            tracing::debug!("filtered");
            tracing::warn!("second");
            assert_eq!(NOTICES.lock().len(), 2);
            let first = read(a, 0);
            let rows = first["records"].as_array().unwrap();
            assert_eq!(rows.len(), 2);
            assert_eq!(rows[0]["fields"]["coreRequestId"], 42);
            assert_eq!(rows[0]["target"], module_path!());
            assert_eq!(rows[0]["message"], "first host=example.test");
            assert!(rows[0]["timestampMs"].is_i64());
            assert_eq!(rows[0]["level"], 3);
            assert_eq!(rows[1]["level"], 2);
            tracing::error!("third");
            assert_eq!(NOTICES.lock().len(), 3);
            assert_eq!(NOTICES.lock().last(), Some(&a));
            assert_eq!(read(b, 1)["records"].as_array().unwrap().len(), 3);
            unregister(a);
            assert!(take(a, 0).is_null());
            tracing::info!("fourth");
            assert_eq!(NOTICES.lock().len(), 3);
            assert_eq!(read(b, 0)["records"][0]["message"], "fourth");
            tracing::info!("pending");
            clear_all_callbacks();
            assert!(take(b, 1).is_null());
            tracing::info!("detached");
            assert_eq!(NOTICES.lock().len(), 4);
        });
    }

    extern "C" fn capture(level: u8, ptr: *mut u8, len: usize) {
        let payload = unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(ptr, len)) };
        SEEN.lock()
            .push((level, String::from_utf8(payload.into_vec()).unwrap()));
    }

    #[test]
    fn distribution_encodes_only_for_subscribers_and_transfers_the_last_buffer() {
        let buffers = std::cell::RefCell::new(Vec::new());
        let receive = |_, bytes: Vec<u8>| buffers.borrow_mut().push(bytes);
        distribute(0..0, || panic!("无订阅者时不应编码"), receive);
        let original = b"event".to_vec();
        let ptr = original.as_ptr();
        distribute(0..3, || Ok(original), receive);
        let mut buffers = buffers.into_inner();
        assert_eq!(buffers.len(), 3);
        assert_eq!(buffers[2].as_ptr(), ptr);
        buffers[0][0] = b'E';
        assert_eq!(buffers[1], b"event");
        assert_eq!(buffers[2], b"event");
    }

    #[test]
    fn direct_and_batch_share_one_formatted_event_and_keep_their_wire_fields() {
        struct Detail(std::cell::Cell<u32>);
        impl std::fmt::Debug for Detail {
            fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                self.0.set(self.0.get() + 1);
                f.write_str("字段\"\n\0")
            }
        }

        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        SEEN.lock().clear();
        let direct = register_callback(capture);
        let batch = register_batch(|_| true);
        let detail = Detail(std::cell::Cell::new(0));
        let subscriber = tracing_subscriber::registry().with(HostLayer);
        tracing::subscriber::with_default(subscriber, || {
            let span = tracing::info_span!("request", coreRequestId = 42u64, host = "outer");
            let _entered = span.enter();
            tracing::warn!(host = "inner", detail = ?detail, "failed");
        });
        let json = take_batch(batch, false).unwrap();
        unregister_callback(direct);
        unregister_callback(batch);
        let (level, text) = SEEN.lock().pop().unwrap();
        assert_eq!(level, 2);
        assert_eq!(detail.0.get(), 1);
        let direct: serde_json::Value = serde_json::from_str(&text).unwrap();
        let batch: serde_json::Value = serde_json::from_slice(&json).unwrap();
        let mut record = batch["records"][0].as_object().unwrap().clone();
        assert_eq!(record.remove("level"), Some(2.into()));
        assert!(record.remove("timestampMs").unwrap().is_i64());
        assert_eq!(Some(&record), direct.as_object());
        assert_eq!(direct["fields"]["coreRequestId"], 42);
        assert_eq!(direct["fields"]["host"], "inner");
        assert_eq!(direct["fields"]["detail"], "字段\"\n\0");
        assert_eq!(direct["message"], "failed host=inner detail=字段\"\n\0");
    }

    #[test]
    fn old_host_snapshot_cannot_notify_after_unregister_or_detach() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        for detach in [false, true] {
            let old = register_batch(|_| panic!("已失效的日志端口仍被通知"));
            let snapshot = Arc::clone(&*LOG_HOSTS.lock());
            if detach {
                clear_all_callbacks();
            } else {
                unregister_callback(old);
            }
            let next = register_batch(|_| true);
            let LogHost::Batch(previous) = &snapshot[&old] else {
                unreachable!();
            };
            previous.push(3, "1".into());
            assert!(!snapshot.contains_key(&next));
            assert!(take_batch(old, false).is_none());
            assert!(take_batch(next, false).is_none());
            unregister_callback(next);
        }
    }

    #[test]
    fn forwards_events_at_or_above_host_level() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        SEEN.lock().clear();
        let subscriber = tracing_subscriber::registry().with(HostLayer);
        set_callback(Some(capture));
        set_host_level(3);
        tracing::subscriber::with_default(subscriber, || {
            let span = tracing::info_span!("request", coreRequestId = 42u64);
            let _entered = span.enter();
            tracing::info!(host = "linux.do", "Connection established");
            tracing::debug!("noisy detail");
            tracing::warn!("ECH unusable");
        });
        set_callback(None);
        let seen = SEEN.lock();
        assert_eq!(seen.len(), 2);
        assert_eq!(seen[0].0, 3);
        assert!(
            seen[0]
                .1
                .contains(r#""message":"Connection established host=linux.do""#),
            "{}",
            seen[0].1
        );
        assert_eq!(seen[1].0, 2);
        let payload: serde_json::Value = serde_json::from_str(&seen[0].1).unwrap();
        assert_eq!(payload["fields"]["coreRequestId"], 42);
    }

    #[test]
    fn certificate_reason_survives_default_filter_without_verbose_dependency_logs() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        SEEN.lock().clear();
        let subscriber = tracing_subscriber::registry()
            .with(logging_filter())
            .with(HostLayer);
        set_callback(Some(capture));
        set_host_level(3);
        tracing::subscriber::with_default(subscriber, || {
            // 与锁定依赖的实际拒绝事件一致；检查全局过滤和宿主级别两道门槛。
            tracing::debug!(target: "rama_tls_boring::client::verify",
                server_name = %"linux.do",
                err = %"platform verifier: certificate issuer is not trusted: Trust anchor for certification path not found.",
                "boring connector: platform verifier rejected the server certificate");
            tracing::debug!(target: "rama_tls_boring::client::verify", server_name = %"linux.do", "unrelated detail");
            tracing::debug!(target: "rama_http", "unrelated dependency detail");
        });
        set_callback(None);
        let seen = SEEN.lock();
        assert_eq!(
            seen.len(),
            1,
            "普通日志应保留证书拒绝原因，不能放开依赖全量 debug"
        );
        assert_eq!(seen[0].0, 2);
        let payload: serde_json::Value = serde_json::from_str(&seen[0].1).unwrap();
        assert_eq!(payload["fields"]["server_name"], "linux.do");
        assert!(
            payload["fields"]["err"]
                .as_str()
                .unwrap()
                .contains("Trust anchor")
        );
    }

    #[tokio::test]
    async fn terminal_certificate_failure_reports_selected_endpoint_before_abort() {
        use crate::{
            egress::{EgressConnector, EgressTarget, HandshakeFailure},
            error::NetError,
        };
        use tracing::instrument::WithSubscriber;
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        SEEN.lock().clear();
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let connector = EgressConnector::new(
            None,
            None,
            None,
            Some("127.0.0.1"),
            std::time::Duration::from_secs(2),
        );
        let subscriber = tracing_subscriber::registry()
            .with(logging_filter())
            .with(HostLayer);
        set_callback(Some(capture));
        set_host_level(3);
        // 显式使用本地候选，避免测试环境的系统代理影响地址断言或访问外网。
        let result: crate::error::Result<()> = connector
            .connect_targets(
                "linux.do",
                port,
                vec![EgressTarget::Addr {
                    addr: listener.local_addr().unwrap(),
                    sticky: false,
                }],
                Some(vec![1]),
                |_, ech| async move {
                    assert_eq!(ech, Some(vec![1]));
                    Err(HandshakeFailure::retry(NetError::Certificate(
                        "untrusted test peer".into(),
                    )))
                },
            )
            .with_subscriber(subscriber)
            .await;
        set_callback(None);
        assert!(matches!(result, Err(NetError::Certificate(_))));
        let payloads: Vec<serde_json::Value> = SEEN
            .lock()
            .iter()
            .map(|(_, value)| serde_json::from_str(value).unwrap())
            .collect();
        let failure = payloads
            .iter()
            .find(|row| row["fields"]["event"] == "egress_tls_rejected")
            .expect("不可重试错误也必须记录选中地址与 ECH 状态");
        assert_eq!(failure["fields"]["host"], "linux.do");
        assert_eq!(failure["fields"]["peerAddr"], format!("127.0.0.1:{port}"));
        assert_eq!(failure["fields"]["addressFamily"], "ipv4");
        assert_eq!(failure["fields"]["echRequested"], true);
        assert!(
            failure["fields"]["error"]
                .as_str()
                .unwrap()
                .contains("untrusted test peer")
        );
    }

    #[test]
    fn multiple_log_hosts_receive_events_independently_and_survive_peer_unregister() {
        static SEEN_A: Mutex<Vec<String>> = Mutex::new(Vec::new());
        static SEEN_B: Mutex<Vec<String>> = Mutex::new(Vec::new());
        extern "C" fn capture_a(_: u8, ptr: *mut u8, len: usize) {
            let payload = unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(ptr, len)) };
            SEEN_A
                .lock()
                .push(String::from_utf8(payload.into_vec()).unwrap());
        }
        extern "C" fn capture_b(_: u8, ptr: *mut u8, len: usize) {
            let payload = unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(ptr, len)) };
            SEEN_B
                .lock()
                .push(String::from_utf8(payload.into_vec()).unwrap());
        }

        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        clear_all_callbacks();
        SEEN_A.lock().clear();
        SEEN_B.lock().clear();
        set_host_level(3);

        let host_a = register_callback(capture_a);
        let host_b = register_callback(capture_b);
        assert_ne!(host_a, 0);
        assert_ne!(host_b, 0);
        assert_ne!(host_a, host_b);

        let subscriber = tracing_subscriber::registry().with(HostLayer);
        tracing::subscriber::with_default(subscriber, || {
            tracing::info!("first event");
            unregister_callback(host_b);
            tracing::info!("second event");
        });
        clear_all_callbacks();

        assert_eq!(SEEN_A.lock().len(), 2);
        assert_eq!(SEEN_B.lock().len(), 1);
        assert!(SEEN_A.lock()[1].contains("second event"));
    }
}
