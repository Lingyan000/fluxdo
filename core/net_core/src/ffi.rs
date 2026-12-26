//! 宿主（Dart）调用的 C 接口。
//!
//! 请求不经本地 socket：宿主用 [`fluxdo_net_request_start`] 把请求交给核心，
//! 响应头与响应体分块经事件回调流式回传（见 [`EventKind`]）。
//!
//! Dart 消息端口在投递时复制或接管字节，消费后只需确认接收预算。原生 C 回调
//! 取得缓冲区的所有权，读完后必须调用 [`fluxdo_net_buffer_free`] 归还。
//!
//! 可失败的 C 入口以及提交给运行时的请求分别捕获 panic。

#![cfg_attr(not(test), deny(clippy::undocumented_unsafe_blocks))]

mod metrics;
mod response;
#[cfg(test)]
mod response_tests;
mod upload;

pub use metrics::RequestMetrics;
use metrics::{Counters, ResponsePermit};
pub use response::PortPayload;
use response::{EventPayload, ResponseBatch};
use std::collections::HashMap;
use std::ffi::{CStr, CString, c_char, c_int};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, OnceLock};
use std::time::Duration;
use tracing::Instrument as _;

use parking_lot::Mutex;
use rama::extensions::{ExtensionsMut as _, ExtensionsRef as _};
use rama::futures::{FutureExt as _, StreamExt as _};
use rama::http::{Body, HeaderName, HeaderValue, Request, StreamingBody as _};
use serde::{Deserialize, Serialize};
use tokio::runtime::Runtime;
#[cfg(test)]
use tokio::sync::mpsc;
use tokio::sync::{OwnedSemaphorePermit, Semaphore, watch};
use tokio_util::sync::CancellationToken;
use tokio_util::task::{TaskTracker, task_tracker::TaskTrackerToken};
use tracing::{debug, info, warn};

use crate::NetConfig;
use crate::client::{ExchangeInfo, HttpEgressClient};
use crate::core::{Core, StartFailure};
use crate::dns::DnsResolver;
use crate::error::{NetError, TransportError, TransportFailure};
use crate::host_callback::{self, HostCallback};

/// 事件类型，与 Dart 侧约定的取值。
#[repr(u8)]
enum EventKind {
    /// 响应头，载荷为 JSON：`{"status":200,"headers":[["name","value"],...]}`
    Head = 0,
    /// 响应体分块，载荷为原始字节
    Data = 1,
    /// 响应结束，无载荷
    Done = 2,
    /// 失败，载荷为 JSON：`{"kind":"timeout","message":"..."}`
    Error = 3,
    /// 请求体队列已腾出空间，无载荷，无下载回执
    Writable = 4,
}

/// 单个响应体事件的合并上限。
const MAX_EVENT_PAYLOAD: usize = 256 * 1024;
/// 中等响应仅在已有足量数据时等待合并，小批次沿用同步复制。
const MIN_RESPONSE_BATCH: usize = 64 * 1024;
/// 每个请求尚未由宿主归还的 DATA 载荷预算；不包含协议栈和解压器内部缓冲。
const MAX_PENDING_RESPONSE_BYTES: usize = 1024 * 1024;
/// 首块交付后，每次投递最多为后续帧留出一个短窗口。
const RESPONSE_BATCH_WINDOW: Duration = Duration::from_millis(1);
static RESPONSE_PERMITS: Mutex<Option<HashMap<usize, ResponsePermit>>> = Mutex::new(None);

/// 日志里的 URL 去掉查询串与片段：查询参数里可能有令牌。
fn redact_url(url: &str) -> &str {
    let end = url.find(['?', '#']).unwrap_or(url.len());
    &url[..end]
}

/// 写入时表示缓冲已满。登记可写通知时表示需等待事件。
pub const WRITE_WOULD_BLOCK: c_int = 1;
/// 填充失败时宿主须取消请求，不能把未写完的分块当作 EOF。
const WRITE_FILL_FAILED: c_int = -2;
const MAX_UPLOAD_CHUNK: usize = 64 * 1024;

/// 事件回调：`(请求 id, 事件类型, 载荷指针, 载荷长度)`。
type EventCallback = extern "C" fn(u64, u8, *mut u8, usize);

/// 回执只持有背压许可，不保存交给虚拟机的字节或地址。
type PostEvent = Box<dyn Fn(u64, u8, u64, PortPayload<'_>) -> bool + Send>;

enum EventTarget {
    Native(EventCallback),
    Port {
        host_id: u64,
        post: PostEvent,
        next_receipt: u64,
        pending: HashMap<u64, ResponsePermit>,
    },
}

type EventHost = Arc<HostCallback<EventTarget>>;

// 直接在 Option 内展开函数类型，确保 cbindgen 识别可空函数指针。
pub type NullableEventCallback = Option<extern "C" fn(u64, u8, *mut u8, usize)>;
pub type NullableLogCallback = Option<extern "C" fn(u8, *mut u8, usize)>;
pub type NullableLogReadyCallback = Option<extern "C" fn(u64)>;

static RUNTIME: OnceLock<Runtime> = OnceLock::new();
static CORE: Mutex<Option<Arc<Core>>> = Mutex::new(None);
/// 正在锁外释放监听 socket 的旧核心列表：在 `LIFECYCLE_LOCK` 内登记，
/// 新 `init`/`ensure_init` 绑端口前等待其监听 socket 完全释放，消除同端口 `AddrInUse` 竞态。
static PENDING_STOP_CORES: Mutex<Vec<Arc<Core>>> = Mutex::new(Vec::new());
/// 串行化核心启停与复用检查，避免同进程多 isolate 并发停监听/绑同一端口竞态。
static LIFECYCLE_LOCK: Mutex<()> = Mutex::new(());
/// 按宿主 id 隔离的事件回调表：同进程内多个 Dart isolate 互不覆盖回调。
static HOST_CALLBACKS: Mutex<Option<HashMap<u64, EventHost>>> = Mutex::new(None);
static REQUESTS: std::sync::LazyLock<Mutex<RequestBatch>> =
    std::sync::LazyLock::new(Default::default);
static NEXT_REQUEST_ID: AtomicU64 = AtomicU64::new(1);
// Dart 原生 int 为有符号 64 位。保留 0 表示无效代际。
const MAX_HOST_GENERATION: u64 = i64::MAX as u64;
static HOST_GENERATION: AtomicU64 = AtomicU64::new(1);

fn current_host_generation() -> u64 {
    HOST_GENERATION.load(Ordering::Acquire)
}

fn advance_host_generation() -> u64 {
    let mut current = HOST_GENERATION.load(Ordering::Acquire);
    loop {
        let next = if current >= MAX_HOST_GENERATION {
            1
        } else {
            current + 1
        };
        match HOST_GENERATION.compare_exchange_weak(
            current,
            next,
            Ordering::AcqRel,
            Ordering::Acquire,
        ) {
            Ok(_) => return next,
            Err(observed) => current = observed,
        }
    }
}

#[cfg(test)]
static TEST_BEFORE_CONDITIONAL_SHUTDOWN_LOCK: Mutex<Option<Arc<dyn Fn() + Send + Sync>>> =
    Mutex::new(None);
#[cfg(test)]
static TEST_BEFORE_STOP_LISTENER: Mutex<Option<Arc<dyn Fn() + Send + Sync>>> = Mutex::new(None);
#[cfg(test)]
static TEST_BEFORE_REQUEST_REGISTRATION: Mutex<Option<Box<dyn FnOnce() + Send>>> = Mutex::new(None);

/// 已在 `LIFECYCLE_LOCK` 内从 `CORE` 摘走并登记到 `PENDING_STOP_CORES` 的旧核心守卫：
/// 正常路径下 `stop_and_cancel()` 持引用完成 `stop_listener()` 后由 `Drop` 注销，绝不提前注销；
/// 异常/unwind 路径下 `Drop` 发停机信号并在 `catch_unwind` 安全边界内有界等待监听释放后注销，
/// 杜绝遗留永久挂死项并避免同端口重绑撞 `AddrInUse`。
struct StoppingCoreGuard {
    core: Option<Arc<Core>>,
    stopped: bool,
}

impl StoppingCoreGuard {
    fn register_locked(core: Option<Arc<Core>>) -> Self {
        if let Some(ref c) = core {
            PENDING_STOP_CORES.lock().push(c.clone());
        }
        Self {
            core,
            stopped: false,
        }
    }

    /// 关停时先在锁外发出取消信号。释放监听可能等待或展开栈，不能让它阻断取消。
    fn stop_and_cancel(mut self, drained: RequestBatch) {
        drained.tasks.close();
        for handle in drained.handles.into_values() {
            handle.cancel.cancel();
        }
        if self.core.is_none() && drained.tasks.is_empty() {
            return;
        }
        #[cfg(test)]
        if self.core.is_some() {
            let hook = TEST_BEFORE_STOP_LISTENER.lock().clone();
            if let Some(hook) = hook {
                hook();
            }
        }
        runtime().block_on(async {
            // 请求自己投递终态并释放守卫。并发新启动的宿主已使用另一批次，不参与等待。
            let stop_core = async {
                if let Some(core) = self.core.as_ref() {
                    core.stop_listener().await;
                }
            };
            tokio::join!(
                stop_core,
                crate::tasks::wait_for_tasks(&drained.tasks, "requests"),
            );
        });
        self.stopped = true;
    }
}

impl Drop for StoppingCoreGuard {
    fn drop(&mut self) {
        let Some(core) = self.core.take() else {
            return;
        };
        if !self.stopped {
            core.signal_stop_listener();
            // 必须将 tokio::time::timeout 放入 block_on(async { ... }) 内部求值，
            // 避免在裸 FFI 线程上因无当前 Tokio 定时器上下文提前 panic 跳过监听释放等待。
            let _ = catch_unwind(AssertUnwindSafe(|| {
                runtime().block_on(async {
                    let _ =
                        tokio::time::timeout(Duration::from_secs(2), core.wait_listener_released())
                            .await;
                });
            }));
        }
        PENDING_STOP_CORES
            .lock()
            .retain(|entry| !Arc::ptr_eq(entry, &core));
    }
}

/// 请求始终属于发起它的 isolate，普通网络核心 stop/start 不改变这个归属。
#[derive(Clone)]
struct RequestEvents {
    id: u64,
    host_generation: u64,
    host_callback: EventHost,
    counters: Arc<Counters>,
}

/// 配置重建允许旧请求继续。只有停机和宿主脱离才整体摘走请求表和相应的等待凭据。
#[derive(Default)]
struct RequestBatch {
    handles: HashMap<u64, RequestHandle>,
    tasks: TaskTracker,
    counters: Arc<Counters>,
}

impl RequestBatch {
    fn events(&self, id: u64, host_callback: EventHost) -> RequestEvents {
        RequestEvents {
            id,
            host_generation: current_host_generation(),
            host_callback,
            counters: self.counters.clone(),
        }
    }

    fn track(&self, id: u64, host_callback: EventHost) -> RequestGuard {
        RequestGuard {
            events: self.events(id, host_callback),
            _task: self.tasks.token(),
        }
    }

    fn metrics(&self) -> RequestMetrics {
        self.counters.snapshot(self.handles.len())
    }
}

/// 入表时就在同一把锁内登记，覆盖提交到运行时之前的窗口。退出时先清表，后归还凭据。
struct RequestGuard {
    events: RequestEvents,
    _task: TaskTrackerToken,
}

impl Drop for RequestGuard {
    fn drop(&mut self) {
        // 移出后再关闭通道，避免在请求表锁内唤醒等待者。
        let removed = requests().remove(&self.events.id);
        drop(removed);
    }
}

impl RequestGuard {
    async fn drive(self, request: impl AsyncFnOnce(&RequestEvents) -> Result<(), NetError>) {
        // 外层 C 入口只能捕获提交任务前的异常。终态统一在这里投递，避免重复结束。
        let events = &self.events;
        match AssertUnwindSafe(request(events)).catch_unwind().await {
            Ok(Ok(())) => emit(events, EventKind::Done, Vec::new()),
            Ok(Err(error)) => {
                // 按任务终态计数，重复取消和已经完成的请求不会多计。
                if matches!(error, NetError::Cancelled) {
                    events.counters.cancelled.fetch_add(1, Ordering::Relaxed);
                }
                emit_error(events, &error);
            }
            Err(_) => emit(
                events,
                EventKind::Error,
                br#"{"kind":"internal","message":"request task panicked"}"#.to_vec(),
            ),
        }
    }
}

/// 一个在途请求的控制面。
struct RequestHandle {
    /// 所属事件宿主 id。0 留给不运行 Dart 的原生诊断宿主。
    host_id: u64,
    /// 请求体分块的写入端；无请求体时为 None
    body: Option<Arc<upload::Sender>>,
    cancel: CancellationToken,
    /// 响应体背压：宿主的流被暂停时置位，核心停止往外推数据块。
    /// 停读后 HTTP/2 流控会把压力传回上游，下载大文件不会整份堆进内存。
    paused: watch::Sender<bool>,
}

pub(crate) fn runtime() -> &'static Runtime {
    RUNTIME.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .thread_name("fluxdo-net")
            .build()
            .expect("Failed to create Tokio runtime")
    })
}

fn requests() -> parking_lot::MappedMutexGuard<'static, HashMap<u64, RequestHandle>> {
    parking_lot::MutexGuard::map(REQUESTS.lock(), |batch| &mut batch.handles)
}

fn host_callbacks() -> parking_lot::MappedMutexGuard<'static, HashMap<u64, EventHost>> {
    parking_lot::MutexGuard::map(HOST_CALLBACKS.lock(), |slot| {
        slot.get_or_insert_with(HashMap::new)
    })
}

/// 终态与响应体走同一条有序投递路径。
fn emit(events: &RequestEvents, kind: EventKind, payload: Vec<u8>) {
    emit_with_permit(events, kind, payload, None);
}

fn emit_with_permit(
    events: &RequestEvents,
    kind: EventKind,
    mut payload: impl EventPayload,
    permit: Option<OwnedSemaphorePermit>,
) {
    let failed = events.host_callback.with_mut(|target| {
        // 旧任务即使稍后才退出，也不能投递给新 isolate。
        // 普通 shutdown 仍需向当前 isolate 投递取消错误，不能用请求表是否清空判断。
        if events.host_generation != HOST_GENERATION.load(Ordering::Acquire) {
            return None;
        }
        let id = events.id;
        let permit = permit.map(|permit| events.counters.pending(permit, payload.as_ref().len()));
        match target {
            EventTarget::Native(callback) => {
                // 只有直接调用 C 回调的宿主才需要可独立归还的缓冲区。
                let (ptr, len) = transfer_payload(payload.into(), permit);
                callback(id, kind as u8, ptr, len);
            }
            EventTarget::Port {
                host_id,
                post,
                next_receipt,
                pending,
            } => {
                let receipt = if let Some(permit) = permit {
                    let receipt = *next_receipt;
                    if receipt > i64::MAX as u64 {
                        return Some(*host_id);
                    }
                    *next_receipt += 1;
                    pending.insert(receipt, permit);
                    receipt
                } else {
                    0
                };
                if !catch_unwind(AssertUnwindSafe(|| {
                    post(id, kind as u8, receipt, payload.for_port())
                }))
                .unwrap_or(false)
                {
                    return Some(*host_id);
                }
            }
        }
        None
    });
    // 端口已关闭，锁外注销并取消其余请求。注销会归还所有未确认的预算。
    if let Some(host_id) = failed.flatten() {
        fluxdo_net_unregister_event_host(host_id);
    }
}

/// 事件和日志共用的所有权交接点，与 `fluxdo_net_buffer_free` 配对。
pub(crate) fn transfer_payload(
    payload: Vec<u8>,
    permit: Option<ResponsePermit>,
) -> (*mut u8, usize) {
    let len = payload.len();
    if len == 0 {
        // 空载荷不会收到释放回调，直接归还许可，避免登记空切片的悬垂地址。
        return (std::ptr::null_mut(), 0);
    }
    let payload = payload.into_boxed_slice();
    if let Some(permit) = permit {
        RESPONSE_PERMITS
            .lock()
            .get_or_insert_with(HashMap::new)
            .insert(payload.as_ptr() as usize, permit);
    }
    (Box::into_raw(payload).cast::<u8>(), len)
}

fn emit_error(events: &RequestEvents, error: &NetError) {
    let mut payload = serde_json::json!({
        "kind": error.kind(),
        "message": error.diagnostic_message(),
    });
    if let Some(details) = error.transport() {
        payload["transport"] = serde_json::json!(details);
    }
    emit(events, EventKind::Error, payload.to_string().into_bytes());
}

/// 宿主发起请求时给出的元信息。
#[derive(Debug, Deserialize)]
struct RequestMeta {
    #[serde(default)]
    pinned_addresses: Vec<std::net::IpAddr>,
    /// Dart 必须提供注册时获得的 id。原生诊断宿主使用显式注册的 0 号槽。
    #[serde(default)]
    host_id: u64,
    method: String,
    url: String,
    #[serde(default)]
    headers: Vec<(String, String)>,
    /// 是否随后用 [`fluxdo_net_request_write`] 写入请求体
    #[serde(default)]
    has_body: bool,
    /// 新宿主订阅响应流后才恢复读取；旧宿主未传此项时保持原协议。
    #[serde(default)]
    defer_response_body: bool,
    /// 建连时限（dio 的 connectTimeout）
    #[serde(default)]
    connect_timeout_ms: Option<u64>,
    /// 连接就绪后整个上传阶段的时限（dio 的 sendTimeout）。
    #[serde(default)]
    send_timeout_ms: Option<u64>,
    /// 等响应的时限（dio 的 receiveTimeout）：无请求体时管等响应头，
    /// 之后管相邻两个数据块的间隔。有请求体时不管等头——那段含上传耗时。
    #[serde(default)]
    receive_timeout_ms: Option<u64>,
    /// 绕过当前池里的旧连接新建连接并平滑接管连接池（等头超时/连接故障后的重放用）。
    #[serde(default)]
    fresh_connection: bool,
    /// 需要避开的失败连接 ID：若连接池已被其他请求替换成新连接则直接复用，不再重复建连。
    #[serde(default)]
    avoid_connection_id: Option<u64>,
}

impl RequestMeta {
    fn connect_timeout(&self) -> Option<Duration> {
        self.connect_timeout_ms
            .filter(|ms| *ms > 0)
            .map(Duration::from_millis)
    }

    fn receive_timeout(&self) -> Option<Duration> {
        self.receive_timeout_ms
            .filter(|ms| *ms > 0)
            .map(Duration::from_millis)
    }
}

/// 响应头事件的载荷。
#[derive(Debug, Serialize)]
struct ResponseHead {
    connection_id: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    request_trace: Option<crate::request_trace::PreparedRequestTrace>,
    status: u16,
    headers: Vec<(String, String)>,
    /// 协商出的协议：`"1.1"` / `"2.0"`，与 dio 的 `httpVersion` 约定一致
    http_version: &'static str,
    /// 连接是复用的（不是为这次请求新建的）
    reused: bool,
    /// 连接的 TLS 握手恢复了之前的会话
    tls_resumed: bool,
    ech_applied: bool,
    ech_accepted: bool,
    /// 取得连接的耗时
    connect_ms: u64,
    /// 请求开始到收到响应头的耗时
    ttfb_ms: u64,
    #[serde(flatten)]
    peer: crate::error::PeerEndpoint,
}

/// # Safety
/// 非空指针必须指向本次读取期间有效且不被修改的 NUL 结尾字符串。
unsafe fn c_str(ptr: *const c_char) -> Option<String> {
    if ptr.is_null() {
        return None;
    }
    // SAFETY: 已排除空指针，按调用方保证读取到 NUL，返回前复制到 Rust 所有的字符串。
    unsafe { CStr::from_ptr(ptr) }
        .to_str()
        .ok()
        .map(str::to_owned)
}

fn into_c_string(value: impl Into<Vec<u8>>) -> *mut c_char {
    CString::new(value)
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

fn json_error(message: &str) -> *mut c_char {
    into_c_string(serde_json::json!({ "ok": false, "error": message }).to_string())
}

/// 初始化日志。重复调用无副作用。
///
/// 系统日志（logcat / stderr）只收 info 及以上；交给宿主应用日志的部分另有级别，
/// 由 [`fluxdo_net_set_log_level`] 跟随宿主的详细日志开关调整。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_init_logging() {
    let _ = catch_unwind(|| {
        use tracing_subscriber::{Layer as _, filter::LevelFilter, prelude::*};
        // 全局放到 debug，各层再按自己的级别过滤：宿主开详细日志时不用重建订阅者
        let filter = crate::log::logging_filter();
        #[cfg(target_os = "android")]
        let system = tracing_android::layer("FluxdoNet")
            .ok()
            .map(|layer| layer.with_filter(LevelFilter::INFO));
        #[cfg(not(target_os = "android"))]
        let system = Some(
            tracing_subscriber::fmt::layer()
                .with_ansi(false)
                .with_filter(LevelFilter::INFO),
        );
        let _ = tracing_subscriber::registry()
            .with(filter)
            .with(system)
            .with(crate::log::HostLayer)
            .try_init();
    });
}

/// 注册日志回调，见 [`crate::log::LogCallback`]。传空指针注销。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_set_log_callback(callback: NullableLogCallback) {
    crate::log::set_callback(callback);
}

/// 为原生调用方注册独立的逐条日志回调，传空指针返回 0。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_register_log_host(callback: NullableLogCallback) -> u64 {
    catch_unwind(AssertUnwindSafe(|| match callback {
        Some(callback) => crate::log::register_callback(callback),
        None => 0,
    }))
    .unwrap_or(0)
}

/// 原生调用方的日志可读通知。须异步取批，不得在回调内同步重入。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_register_log_batch_host(callback: NullableLogReadyCallback) -> u64 {
    catch_unwind(AssertUnwindSafe(|| {
        let Some(callback) = callback else {
            return 0;
        };
        register_log_port(move |id| {
            callback(id);
            true
        })
    }))
    .unwrap_or(0)
}

/// 打包壳向虚拟机投递宿主号。返回 false 时只回收投递失败的订阅。
pub fn register_log_port(post: impl Fn(u64) -> bool + Send + 'static) -> u64 {
    crate::log::register_batch(post)
}

/// flush 为 0 时响应一次通知，有剩余时再通知。非零时主动取走当前快照，保留在途通知。
/// 空队列或失效宿主返回空指针。非空 JSON 由宿主经 fluxdo_net_free_string 释放。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_take_log_batch(host_id: u64, flush: u8) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        crate::log::take_batch(host_id, flush != 0)
            .map(into_c_string)
            .unwrap_or(std::ptr::null_mut())
    }))
    .unwrap_or(std::ptr::null_mut())
}

/// 注销指定宿主的日志回调，不影响同进程其他 isolate。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_unregister_log_host(host_id: u64) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        crate::log::unregister_callback(host_id);
    }));
}

/// 交给宿主的最低日志级别：0 关闭、1 error、2 warn、3 info、4 debug。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_set_log_level(level: u8) {
    crate::log::set_host_level(level);
}

// Application.onCreate 初始化；发布就绪标记后 Dart 才允许启动核心。
#[cfg(target_os = "android")]
static ANDROID_READY: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// Kotlin 交入的 Context 是局部引用，必须升级为进程生命周期的全局引用。
///
/// # Safety
/// 参数必须来自 JVM 对 NetCoreBridge.nativeInit 的调用。
#[cfg(target_os = "android")]
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_com_github_lingyan000_fluxdo_NetCoreBridge_nativeInit(
    env: *mut jni_sys::JNIEnv,
    _class: jni_sys::jclass,
    context: jni_sys::jobject,
) {
    static INIT: std::sync::Once = std::sync::Once::new();
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if env.is_null() || context.is_null() {
            return;
        }
        // SAFETY: JVM 提供当前线程的有效 JNIEnv 和局部引用，已排除空指针。
        INIT.call_once_force(|_| unsafe {
            let functions = &(**env).v1_1;
            let mut vm = std::ptr::null_mut();
            if (functions.GetJavaVM)(env, &mut vm) != jni_sys::JNI_OK || vm.is_null() {
                return;
            }
            let global = (functions.NewGlobalRef)(env, context);
            if global.is_null() {
                return;
            }
            // 全局引用由核心终身持有，避免 Activity 重建或局部引用失效。
            ndk_context::initialize_android_context(vm.cast(), global.cast());
            ANDROID_READY.store(true, std::sync::atomic::Ordering::Release);
        });
    }));
}

// JNI 不经过 Dart 绑定生成器，单独在 Android 编译时核对静态 nativeInit(Context) 的签名。
#[cfg(target_os = "android")]
const _: unsafe extern "system" fn(*mut jni_sys::JNIEnv, jni_sys::jclass, jni_sys::jobject) =
    Java_com_github_lingyan000_fluxdo_NetCoreBridge_nativeInit;

/// Dart 只检查就绪状态，不再依赖 libdartjni 的私有导出符号。
#[cfg(target_os = "android")]
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_android_ready() -> c_int {
    i32::from(ANDROID_READY.load(std::sync::atomic::Ordering::Acquire))
}

/// iOS 原生指纹探针使用固定的 0 号宿主，与 Dart 共用注册表和投递规则。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_set_event_callback(callback: NullableEventCallback) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        host_callback::set_fixed(callback, |value| {
            replace_event_host(0, value.map(EventTarget::Native));
        });
    }));
}

/// 为原生调用方注册独立的 C 事件回调，返回宿主 id（>= 1）；传空指针返回 0。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_register_event_host(callback: NullableEventCallback) -> u64 {
    catch_unwind(AssertUnwindSafe(|| {
        let Some(callback) = callback else {
            return 0;
        };
        register_target(|_| EventTarget::Native(callback))
    }))
    .unwrap_or(0)
}

fn register_target(create: impl FnOnce(u64) -> EventTarget) -> u64 {
    host_callback::register(|host_id| {
        replace_event_host(host_id, Some(create(host_id)));
    })
}

/// 打包壳提供虚拟机投递函数，网络栈不依赖 Dart 类型。返回 false 表示端口已关闭。
pub fn register_event_port(
    post: impl Fn(u64, u8, u64, PortPayload<'_>) -> bool + Send + 'static,
) -> u64 {
    register_target(|host_id| EventTarget::Port {
        host_id,
        post: Box::new(post),
        next_receipt: 1,
        pending: HashMap::new(),
    })
}

/// 只归还当前宿主的指定许可。重复、迟到和未知回执均无副作用。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_ack_event(host_id: u64, receipt: u64) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        let host = host_callbacks().get(&host_id).cloned();
        if let Some(host) = host {
            let permit = host.with_mut(|target| match target {
                EventTarget::Port { pending, .. } => pending.remove(&receipt),
                EventTarget::Native(_) => None,
            });
            drop(permit);
        }
    }));
}

/// 注销指定宿主的事件回调并取消该宿主名下的在途请求，不影响同进程其他 isolate。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_unregister_event_host(host_id: u64) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if host_id != 0 {
            host_callback::unregister(|| replace_event_host(host_id, None));
        }
    }));
}

fn replace_event_host(host_id: u64, callback: Option<EventTarget>) {
    let (removed, cancelled) = {
        // 与请求入表保持相同锁序。替换 0 号宿主时只能取消已绑定旧回调的请求。
        let mut hosts = host_callbacks();
        let previous = match callback {
            Some(callback) => hosts.insert(host_id, Arc::new(HostCallback::with_value(callback))),
            None => hosts.remove(&host_id),
        };
        let Some(previous) = previous else {
            return;
        };
        let cancelled: Vec<_> = requests()
            .values()
            .filter(|handle| handle.host_id == host_id)
            .map(|handle| handle.cancel.clone())
            .collect();
        (previous, cancelled)
    };
    // 不持有表锁等待正在投递的回调结束，也不在表锁内唤醒请求。
    removed.set(None);
    for cancel in cancelled {
        cancel.cancel();
    }
}

/// 条件关停因宿主代际已过期被跳过时的专用返回码（未触碰新宿主的核心）。
const CONTROL_STALE_HOST_GENERATION: c_int = StartFailure::StaleHost as c_int;

/// 无锁读取当前宿主代际。核心尚未启动时也可查询，不创建运行时或监听端口。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_host_generation() -> u64 {
    current_host_generation()
}

/// # Safety
/// `config_json` 必须满足 [`c_str`] 的读取约定。
unsafe fn init_core(config_json: *const c_char, reuse_if_matching: bool) -> c_int {
    catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: 在初始化入口返回前读完配置，不保留宿主指针。
        let Some(json) = (unsafe { c_str(config_json) }) else {
            warn!("init: missing config");
            return StartFailure::InvalidConfig as c_int;
        };
        let raw_value: serde_json::Value = match serde_json::from_str(&json) {
            Ok(value) => value,
            Err(_) => {
                warn!("init: invalid config JSON");
                return StartFailure::InvalidConfig as c_int;
            }
        };
        // 拒绝把误传的控制指令当成默认配置启动，启动入口不再执行控制命令。
        if raw_value.get("_control_op").is_some() {
            warn!("init: unexpected control command");
            return StartFailure::InvalidConfig as c_int;
        }
        let expected_host_generation = match raw_value.get("_host_generation") {
            None => None,
            Some(value) => match value.as_u64() {
                Some(generation @ 1..=MAX_HOST_GENERATION) => Some(generation),
                _ => {
                    warn!("init: invalid host generation");
                    return StartFailure::InvalidConfig as c_int;
                }
            },
        };
        let config: NetConfig = match serde_json::from_value(raw_value) {
            Ok(config) => config,
            Err(_) => {
                // 反序列化错误可能包含代理凭据、证书或配置中的原始字段。
                warn!("init: invalid config fields");
                return StartFailure::InvalidConfig as c_int;
            }
        };
        let _lifecycle = LIFECYCLE_LOCK.lock();
        if let Some(expected) = expected_host_generation
            && expected != current_host_generation()
        {
            warn!("init: rejected stale host_generation={expected}");
            return CONTROL_STALE_HOST_GENERATION;
        }
        let previous = CORE.lock().clone();
        if reuse_if_matching
            && let Some(existing) = &previous
            && existing.matches_config(&config)
        {
            let port = existing.port().unwrap_or(0);
            debug!("Network core reused with matching config (listener port {port})");
            return c_int::from(port);
        }
        // 收集所有已摘槽但正在锁外释放监听的旧核心：新实例绑定端口前必须等它们
        // 真正 `drop(listener)`，消除关停/detach 与同端口重启之间的 `AddrInUse` 竞态窗口。
        let pending_stops: Vec<Arc<Core>> = PENDING_STOP_CORES.lock().clone();
        // 旧实例留在 CORE 里继续承接请求，新实例就位后才原子替换。
        // 同地址重配置可接管 WebView2 固定的端口，准备失败不改变当前实例。
        let started = runtime().block_on(async {
            for stopping in pending_stops {
                stopping.wait_listener_released().await;
            }
            match &previous {
                Some(previous) => previous.restart(config, reuse_if_matching).await,
                None => Core::start(config).await,
            }
        });
        match started {
            Ok(core) => {
                if let Some(expected) = expected_host_generation
                    && expected != current_host_generation()
                {
                    warn!("init: discarding core started for stale host_generation={expected}");
                    runtime().block_on(core.stop_listener());
                    *CORE.lock() = None;
                    return CONTROL_STALE_HOST_GENERATION;
                }
                let port = core.port().unwrap_or(0);
                *CORE.lock() = Some(core);
                info!("Network core started (listener port {port})");
                c_int::from(port)
            }
            Err(e) => {
                warn!("init: {e:?}");
                // 拒绝本次配置，保留仍在服务的实例。已退出的监听不能伪报运行中。
                if previous.as_ref().is_some_and(|core| !core.is_serving()) {
                    *CORE.lock() = None;
                }
                e as c_int
            }
        }
    }))
    .unwrap_or(StartFailure::Internal as c_int)
}

/// 启动（或按新配置强制重启）核心。成功返回本地端口，失败返回负的启动错误码。
///
/// # Safety
/// `config_json` 必须是有效的 NUL 结尾字符串，或空指针。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_net_init(config_json: *const c_char) -> c_int {
    // SAFETY: 入口与 init_core 对配置指针的要求相同。
    unsafe { init_core(config_json, false) }
}

/// 确保核心按给定配置运行：同进程已有等价配置的核心在运行时直接复用，
/// 避免后台 isolate 与主 isolate 并发启动时误拆本地监听或清空连接池。返回值同强制启动。
///
/// # Safety
/// `config_json` 必须是有效的 NUL 结尾字符串，或空指针。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_net_ensure_init(config_json: *const c_char) -> c_int {
    // SAFETY: 入口与 init_core 对配置指针的要求相同。
    unsafe { init_core(config_json, true) }
}

fn shutdown_core(expected: Option<u64>) -> c_int {
    catch_unwind(AssertUnwindSafe(|| {
        #[cfg(test)]
        if expected.is_some() {
            let hook = TEST_BEFORE_CONDITIONAL_SHUTDOWN_LOCK.lock().clone();
            if let Some(hook) = hook {
                hook();
            }
        }
        let (stopping_core, drained) = {
            let _lifecycle = LIFECYCLE_LOCK.lock();
            // 与 detach 推进代际、启动新核心互斥，不能先在锁外核对再关停。
            if expected.is_some_and(|generation| generation != current_host_generation()) {
                return CONTROL_STALE_HOST_GENERATION;
            }
            let core = StoppingCoreGuard::register_locked(CORE.lock().take());
            let drained = std::mem::take(&mut *REQUESTS.lock());
            (core, drained)
        };
        stopping_core.stop_and_cancel(drained);
        0
    }))
    .unwrap_or(-1)
}

/// 仅关停同代核心。返回 0 表示成功，-2 表示代际过期，-1 表示参数无效或内部异常。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_shutdown_if_generation(expected: u64) -> c_int {
    if !(1..=MAX_HOST_GENERATION).contains(&expected) {
        return -1;
    }
    shutdown_core(Some(expected))
}

/// 停止核心并断开所有连接。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_shutdown() {
    shutdown_core(None);
}

/// 在旧 Dart isolate 销毁前由原生宿主同步调用，不能等新 main() 启动后再清理。
/// 在同一次启停操作内断开回调并等投递退出，再推进宿主代际、摘走旧核心与请求。
/// 监听关闭和请求收尾都在锁外执行。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_detach_host() {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        let (stopping_core, drained_requests) = {
            // 先排到启停操作，再封闭注册。初始化可能正在等 Tokio 释放监听，
            // 不能在等待启停锁时挡住因端口投递失败而执行注销的工作线程。
            let _lifecycle = LIFECYCLE_LOCK.lock();
            host_callback::detach(|| {
                let removed_hosts = std::mem::take(&mut *host_callbacks());
                for entry in removed_hosts.into_values() {
                    entry.set(None);
                }
                crate::log::clear_all_callbacks();
                let previous = {
                    let mut core = CORE.lock();
                    advance_host_generation();
                    core.take()
                };
                let core = StoppingCoreGuard::register_locked(previous);
                let drained = std::mem::take(&mut *REQUESTS.lock());
                (core, drained)
            })
        };
        // 旧任务投递失败时也会请求注销。交接结束后再等它们退出，避免互等。
        stopping_core.stop_and_cancel(drained_requests);
    }));
}

/// 运行状态和独立日志诊断共用同一批次的桥接队列统计。
pub struct ActiveSnapshot<T> {
    pub status: T,
    pub requests: RequestMetrics,
}

fn current_core_snapshot<T>(read: impl FnOnce(&Core) -> T) -> (u64, Option<ActiveSnapshot<T>>) {
    // 与请求入表保持相同锁序，只读表长和计数器。连接池和系统代理检测留在锁外。
    let (generation, core, requests) = {
        let current = CORE.lock();
        let generation = current_host_generation();
        let Some(core) = current.as_ref() else {
            return (generation, None);
        };
        (generation, core.clone(), REQUESTS.lock().metrics())
    };
    (
        generation,
        Some(ActiveSnapshot {
            status: read(&core),
            requests,
        }),
    )
}

/// 在同一个临界区取得宿主代际与核心引用。读取状态不会启动或重建核心。
pub fn network_status_snapshot() -> (u64, Option<ActiveSnapshot<crate::core::RunningStatus>>) {
    current_core_snapshot(Core::status_snapshot)
}

/// 与完整状态使用同一套采集逻辑，单独导出诊断时不读取连接统计。
pub fn network_diagnostics_snapshot()
-> (u64, Option<ActiveSnapshot<crate::core::RunningDiagnostics>>) {
    current_core_snapshot(Core::diagnostics_snapshot)
}

/// 只供调试宿主比对同一实例的 H3 模板；返回值用 fluxdo_net_free_string 释放。
#[cfg(debug_assertions)]
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_diagnostic_h3_profile_json() -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        let core = CORE.lock().clone();
        // 无 Dart 运行时的 iOS 测试宿主只需要校准证据，不导出完整业务状态。
        let report = match core {
            Some(core) => {
                let status = core.status_snapshot();
                serde_json::json!({
                    "state": {
                        "running": true,
                        "template_ready": status.template_ready,
                        "user_agent": status.user_agent,
                        "template_diagnostics": status.diagnostics.template_diagnostics,
                    },
                    "profile": core.diagnostic_h3_profile(),
                })
            }
            None => serde_json::json!({"state": {"running": false}}),
        };
        into_c_string(report.to_string())
    }))
    .unwrap_or_else(|_| json_error("diagnostic profile panicked"))
}

/// 丢弃所有池化连接并清空 TLS 票据（同一网络前后台恢复时保留已学路由偏好）。
/// 返回前同步完成全部逻辑失效，仅对已摘下的旧对象在后台异步关闭。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_reset_connections() {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        let core = CORE.lock().clone();
        if let Some(core) = core {
            core.reset_connections_sync(false);
        } else {
            // Core 停止期间仍同步失效共享注册表 LRU 中保留的 DoH 连接池与 PAC 缓存。
            DnsResolver::reset_shared_connections_sync(false, None);
            crate::system_proxy::clear_pac_cache();
        }
    }));
}

// 核心启动前的 Dart DoH 请求也共享两秒探测缓存。
static BOOTSTRAP_IPV6_ROUTE: std::sync::LazyLock<crate::ipv6_probe::Ipv6Route> =
    std::sync::LazyLock::new(Default::default);

/// Dart 备用 DoH 客户端也按当前核心的路由状态选址。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_ipv6_available() -> i32 {
    catch_unwind(AssertUnwindSafe(|| {
        let core = CORE.lock().clone();
        core.map_or_else(
            || BOOTSTRAP_IPV6_ROUTE.available(),
            |core| core.ipv6_available(),
        ) as i32
    }))
    .unwrap_or(-1)
}

/// 网络切换、断网重连或手动重置时调用：丢弃池化连接与 TLS 票据的同时，
/// 失效旧网络的系统 DNS 路由偏好与失败降权记录；返回前同步完成全部逻辑失效。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_reset_network_state() {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        BOOTSTRAP_IPV6_ROUTE.reset();
        let core = CORE.lock().clone();
        if let Some(core) = core {
            core.reset_connections_sync(true);
        } else {
            // Core 停止期间切网也必须清理 SHARED_RESOLVERS LRU 中缓存解析器的传输连接与路由记忆，
            // 同时按 TTL 保留有效 DNS 答案，防止重启同配置核心后复用旧网络 DoH 传输/路由。
            DnsResolver::reset_shared_connections_sync(true, None);
            crate::system_proxy::clear_pac_cache();
        }
    }));
}

/// 仅驱逐指定站点的池化连接（不关闭 QUIC 端点、不中断在途请求）。
///
/// # Safety
/// `host` 可以为空指针，否则必须指向调用期间有效且不被修改的 NUL 结尾字符串。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_net_reset_host_connections(host: *const c_char) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if host.is_null() {
            return;
        }
        // SAFETY: 已排除空指针，调用方保证字符串在本次同步调用期间可读。
        let Ok(host) = unsafe { CStr::from_ptr(host) }.to_str() else {
            return;
        };
        let core = CORE.lock().clone();
        if let Some(core) = core {
            core.reset_connections_for_host(host);
        }
    }));
}

/// 清空所有 DNS 缓存；返回前同步发布清理代数与缓存失效。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_clear_dns_cache() {
    let _ = catch_unwind(|| {
        DnsResolver::clear_shared_caches_sync();
    });
}

/// 设置公共 ECH 入口策略；返回成功前同步发布新策略并失效旧复用槽。返回 0 成功。
///
/// # Safety
/// `policy_json` 必须是有效的 NUL 结尾字符串。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_net_set_ech_dns_policy(policy_json: *const c_char) -> c_int {
    catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: 宿主保证策略字符串在调用期间可读。
        let Some(json) = (unsafe { c_str(policy_json) }) else {
            return -1;
        };
        match serde_json::from_str(&json) {
            Ok(policy) => {
                DnsResolver::set_shared_ech_dns_policy_sync(policy);
                0
            }
            Err(e) => {
                warn!("invalid ech dns policy: {e}");
                -1
            }
        }
    }))
    .unwrap_or(-1)
}

/// 设置运行时节点优选配置。返回 0 成功、-1 参数无效、-2 核心未初始化。
///
/// # Safety
/// `config_json` 必须是有效的 NUL 结尾字符串。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_net_set_edge_select(config_json: *const c_char) -> c_int {
    catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: 宿主保证配置字符串在调用期间可读。
        let json = unsafe { c_str(config_json) };
        set_edge_select_config(json.as_deref(), || {
            CORE.lock().as_ref().map(|core| core.edge_select.clone())
        })
    }))
    .unwrap_or(-1)
}

pub(crate) fn set_edge_select_config(
    json: Option<&str>,
    selector: impl FnOnce() -> Option<Arc<crate::edge_select::EdgeSelect>>,
) -> c_int {
    let Some(config) = json.and_then(crate::edge_select::Config::parse) else {
        return -1;
    };
    let Some(selector) = selector() else {
        return -2;
    };
    selector.configure(config);
    0
}

/// 释放全局核心锁后再读取实例状态。
pub fn edge_select_status_snapshot() -> crate::edge_select::EdgeSelectStatus {
    let core = CORE.lock().clone();
    core.map_or_else(crate::edge_select::disabled_status, |core| {
        core.edge_select.status_snapshot()
    })
}

/// 手动启动节点优选。返回 0 已开始、1 冷却、-1 参数或配置无效、-2 核心未初始化。
///
/// # Safety
/// `reason` 必须是有效的 NUL 结尾字符串。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_net_edge_select_reselect(reason: *const c_char) -> c_int {
    catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: 宿主保证原因字符串在调用期间可读。
        let Some(reason) = (unsafe { c_str(reason) }) else {
            return -1;
        };
        let Some(core) = CORE.lock().clone() else {
            return -2;
        };
        core.edge_select.reselect(&reason)
    }))
    .unwrap_or(-1)
}

/// 生成一份新的 CA，返回 `{"ok":true,"cert":"...","key":"..."}`。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_generate_ca() -> *mut c_char {
    catch_unwind(|| match crate::cert::generate_ca_pem() {
        Ok((cert, key)) => {
            into_c_string(serde_json::json!({ "ok": true, "cert": cert, "key": key }).to_string())
        }
        Err(e) => json_error(&e.to_string()),
    })
    .unwrap_or_else(|_| json_error("generate_ca panicked"))
}

/// 验证 WebView 提供的叶子证书。缺少核心、数据或证书不匹配均返回 0。
/// # Safety
/// 输入必须是有效 NUL 结尾 JSON 字符串。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_net_verify_webview_certificate(input: *const c_char) -> c_int {
    catch_unwind(AssertUnwindSafe(|| {
        use base64::Engine as _;
        // SAFETY: 宿主保证证书 JSON 在调用期间可读。
        let Some(json) = (unsafe { c_str(input) }) else {
            return 0;
        };
        if json.len() > 100_000 {
            return 0;
        }
        let Ok(value) = serde_json::from_str::<serde_json::Value>(&json) else {
            return 0;
        };
        let (Some(host), Some(encoded)) = (value["host"].as_str(), value["der"].as_str()) else {
            return 0;
        };
        let Ok(der) = base64::engine::general_purpose::STANDARD.decode(encoded) else {
            return 0;
        };
        let Some(core) = CORE.lock().clone() else {
            return 0;
        };
        i32::from(core.verify_webview_leaf(&der, host))
    }))
    .unwrap_or(0)
}

/// 归还 [`fluxdo_net_generate_ca`] 等返回的字符串。
///
/// # Safety
/// `ptr` 必须是本库返回且尚未归还的字符串指针。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_net_free_string(ptr: *mut c_char) {
    if ptr.is_null() {
        return;
    }
    let _ = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: 调用方交回的是本库通过 CString::into_raw 移交的唯一所有权。
        drop(unsafe { CString::from_raw(ptr) });
    }));
}

/// 归还事件回调里收到的缓冲区。
///
/// # Safety
/// `ptr` 与 `len` 必须原样来自一次事件回调，且只归还一次。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_net_buffer_free(ptr: *mut u8, len: usize) {
    if ptr.is_null() || len == 0 {
        return;
    }
    let _ = catch_unwind(AssertUnwindSafe(|| {
        // 先移走许可，再释放地址，避免另一线程复用同一地址时覆盖旧记录。
        let permit = RESPONSE_PERMITS
            .lock()
            .as_mut()
            .and_then(|permits| permits.remove(&(ptr as usize)));
        let slice = std::ptr::slice_from_raw_parts_mut(ptr, len);
        // SAFETY: 调用方按原长度交回 transfer_payload 移交的 Box<[u8]>，只归还一次。
        drop(unsafe { Box::from_raw(slice) });
        drop(permit);
    }));
}

/// 发起一个请求，返回请求 id；0 表示发起失败（核心未启动或元信息非法）。
///
/// # Safety
/// `meta_json` 必须是有效的 NUL 结尾字符串，或空指针。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_net_request_start(meta_json: *const c_char) -> u64 {
    // SAFETY: 入口与 start_request 对元信息指针的要求相同。
    unsafe { start_request(meta_json, false, false) }
}

/// 开启固定目标地址的请求。只供宿主传入已经校验的公网地址。
/// # Safety
/// `meta_json` 必须是有效的 NUL 结尾字符串，或空指针。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_net_pinned_request_start(meta_json: *const c_char) -> u64 {
    // SAFETY: 入口与 start_request 对元信息指针的要求相同。
    unsafe { start_request(meta_json, true, false) }
}

/// 插件出口：代理接收原域名，直连只使用宿主筛选的地址（可含 Fake-IP）。
/// 空地址列表表示只允许代理出站，不能回退到核心自行解析直连。
/// # Safety
/// `meta_json` 必须是有效的 NUL 结尾字符串，或空指针。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_net_plugin_request_start(meta_json: *const c_char) -> u64 {
    // SAFETY: 入口与 start_request 对元信息指针的要求相同。
    unsafe { start_request(meta_json, true, true) }
}

/// 入表与停机、宿主注销互斥。仅在取快照和入表期间按 CORE → HOST_CALLBACKS → REQUESTS
/// 取得锁，避免把客户端创建、日志投递或异步调度带入临界区。
fn register_request(
    generation: u64,
    id: u64,
    handle: RequestHandle,
) -> Result<(Arc<Core>, RequestGuard), &'static str> {
    let current = CORE.lock();
    let core = current.as_ref().ok_or("core not running")?;
    if current_host_generation() != generation {
        return Err("stale host generation");
    }
    let hosts = host_callbacks();
    let callback = hosts
        .get(&handle.host_id)
        .ok_or("unknown event host")?
        .clone();
    let mut batch = REQUESTS.lock();
    batch.handles.insert(id, handle);
    Ok((core.clone(), batch.track(id, callback)))
}

/// # Safety
/// `meta_json` 必须满足 [`c_str`] 的读取约定。
unsafe fn start_request(meta_json: *const c_char, pinned: bool, proxy_resolves_host: bool) -> u64 {
    catch_unwind(AssertUnwindSafe(|| {
        let generation = current_host_generation();
        // SAFETY: 启动异步请求前同步复制，后台任务不会再接触宿主指针。
        let Some(json) = (unsafe { c_str(meta_json) }) else {
            return 0;
        };
        let meta: RequestMeta = match serde_json::from_str(&json) {
            Ok(meta) => meta,
            Err(e) => {
                warn!("request: invalid meta: {e}");
                return 0;
            }
        };
        if pinned
            && ((meta.pinned_addresses.is_empty() && !proxy_resolves_host)
                || meta.pinned_addresses.len() > 16)
        {
            return 0;
        }
        let id = NEXT_REQUEST_ID.fetch_add(1, Ordering::Relaxed);
        let cancel = CancellationToken::new();
        // 请求体分块缓冲：宿主写得快时在这里排队，不会丢
        let (body_tx, body_rx) = if meta.has_body {
            let (tx, rx) = upload::channel(upload::MAX_CHUNKS);
            (Some(tx), Some(rx))
        } else {
            (None, None)
        };
        let (paused_tx, paused_rx) = watch::channel(meta.defer_response_body);
        #[cfg(test)]
        {
            let hook = TEST_BEFORE_REQUEST_REGISTRATION.lock().take();
            if let Some(hook) = hook {
                hook();
            }
        }
        let handle = RequestHandle {
            host_id: meta.host_id,
            body: body_tx,
            cancel: cancel.clone(),
            paused: paused_tx,
        };
        let (core, guard) = match register_request(generation, id, handle) {
            Ok(pair) => pair,
            Err(reason) => {
                warn!("request: {reason} (host {})", meta.host_id);
                return 0;
            }
        };
        let client = if pinned {
            core.pinned_client(meta.pinned_addresses.clone(), proxy_resolves_host)
        } else {
            core.client()
        };
        #[expect(
            clippy::disallowed_methods,
            reason = "RequestGuard 已在请求入表时登记，取消后仍须投递终态"
        )]
        runtime().spawn(
            guard
                .drive(async move |events| {
                    let started = std::time::Instant::now();
                    let label = format!("{} {}", meta.method, redact_url(&meta.url));
                    let outcome = tokio::select! {
                        biased;
                        () = cancel.cancelled() => Err(NetError::Cancelled),
                        outcome = run_request(events, client, meta, body_rx, paused_rx) => outcome,
                    };
                    match &outcome {
                        Ok(()) => {}
                        // 取消是宿主主动的（长轮询换页、页面关闭），不算故障
                        Err(NetError::Cancelled) => {
                            debug!(
                                "Request #{id} {label} cancelled after {}ms",
                                started.elapsed().as_millis()
                            );
                        }
                        Err(error) => warn!(
                            "Request #{id} {label} failed after {}ms [{}]: {}",
                            started.elapsed().as_millis(),
                            error.kind(),
                            error.diagnostic_message()
                        ),
                    }
                    outcome
                })
                .instrument(tracing::info_span!("request", coreRequestId = id)),
        );
        id
    }))
    .unwrap_or(0)
}

async fn run_request(
    events: &RequestEvents,
    client: Arc<HttpEgressClient>,
    meta: RequestMeta,
    body_rx: Option<upload::Receiver>,
    mut paused: watch::Receiver<bool>,
) -> Result<(), NetError> {
    let id = events.id;
    let connect_timeout = meta.connect_timeout();
    let receive_timeout = meta.receive_timeout();
    let send_timeout = meta
        .send_timeout_ms
        .filter(|ms| *ms > 0)
        .map(Duration::from_millis);
    let head_timeout = receive_timeout.filter(|_| !meta.has_body);

    let (upload_done_tx, upload_done_rx) = tokio::sync::oneshot::channel();
    let body = match body_rx {
        Some(rx) => Body::from_stream(
            rx.into_stream(events.clone())
                .map(|chunk| Ok::<_, std::io::Error>(bytes::Bytes::from(chunk)))
                .chain(rama::futures::stream::once(async move {
                    let _ = upload_done_tx.send(());
                    Ok(bytes::Bytes::new())
                })),
        ),
        None => Body::empty(),
    };
    let mut builder = Request::builder()
        .method(meta.method.as_str())
        .uri(meta.url.as_str());
    for (name, value) in &meta.headers {
        match (
            HeaderName::from_bytes(name.as_bytes()),
            HeaderValue::from_str(value),
        ) {
            (Ok(name), Ok(value)) => builder = builder.header(name, value),
            _ => debug!("request {id}: dropping invalid header {name}"),
        }
    }
    let mut request = builder
        .body(body)
        .map_err(|e| NetError::InvalidUrl(format!("Invalid request: {e}")))?;

    // 图片 GET、未配置发送时限的请求不分配额外计时通道。
    let upload_watch = if meta.has_body && send_timeout.is_some() {
        let (upload_started, upload_watch) = watch::channel(None);
        request
            .extensions_mut()
            .insert(crate::upload_timeout::UploadStarted(upload_started));
        Some(upload_watch)
    } else {
        None
    };
    let send_deadline = async move {
        match upload_watch {
            Some(watch) => crate::upload_timeout::wait(watch, send_timeout).await,
            None => std::future::pending::<()>().await,
        }
    };
    let started = std::time::Instant::now();
    let exchange = client.send_with_options(
        request,
        connect_timeout,
        head_timeout,
        meta.fresh_connection,
        meta.avoid_connection_id,
    );
    tokio::pin!(exchange);
    let response = if meta.has_body {
        // 上传不计入 receiveTimeout；请求体送完后等待响应头仍必须有上限。
        tokio::select! {
            biased;
            result = &mut exchange => result,
            _ = upload_done_rx => match receive_timeout {
                Some(limit) => tokio::time::timeout(limit, &mut exchange)
                    .await
                    .map_err(|_| NetError::ReceiveTimeout)?,
                None => exchange.await,
            },
            _ = send_deadline => return Err(NetError::SendTimeout),
        }
    } else {
        exchange.await
    }
    .map_err(NetError::response_head)?;

    let info = response.extensions().get_ref::<ExchangeInfo>().cloned();
    let ttfb = started.elapsed();
    if let Some(info) = &info {
        debug!(
            "Request #{id} {} {} -> {} ({:?}, {}, connect {}ms, ttfb {}ms)",
            meta.method,
            redact_url(&meta.url),
            response.status().as_u16(),
            info.version,
            if info.reused {
                "reused"
            } else {
                "new connection"
            },
            info.connect.as_millis(),
            ttfb.as_millis()
        );
    }
    let head = ResponseHead {
        connection_id: info.as_ref().map(|info| info.connection_id),
        request_trace: response
            .extensions()
            .get_ref::<crate::request_trace::PreparedRequestTrace>()
            .cloned(),
        http_version: match info.as_ref().map(|info| info.version) {
            Some(rama::http::Version::HTTP_2) => "2.0",
            Some(rama::http::Version::HTTP_3) => "3.0",
            Some(rama::http::Version::HTTP_10) => "1.0",
            _ => "1.1",
        },
        reused: info.as_ref().is_some_and(|info| info.reused),
        tls_resumed: info.as_ref().is_some_and(|info| info.tls_resumed),
        ech_applied: info.as_ref().is_some_and(|info| info.ech_applied),
        ech_accepted: info.as_ref().is_some_and(|info| info.ech_accepted),
        connect_ms: info
            .as_ref()
            .map_or(0, |info| info.connect.as_millis() as u64),
        ttfb_ms: ttfb.as_millis() as u64,
        peer: info
            .as_ref()
            .map(|info| info.peer.clone())
            .unwrap_or_default(),
        status: response.status().as_u16(),
        headers: response
            .headers()
            .iter()
            // 非 ASCII 的头值（如 content-disposition 里的中文文件名）按 UTF-8 宽松解码，
            // 不能因为不是可见 ASCII 就整条丢掉
            .map(|(name, value)| {
                (
                    name.as_str().to_owned(),
                    String::from_utf8_lossy(value.as_bytes()).into_owned(),
                )
            })
            .collect(),
    };
    emit(
        events,
        EventKind::Head,
        serde_json::to_vec(&head).map_err(|e| NetError::Parse(e.to_string()))?,
    );

    let body = response.into_body();
    let size = body.size_hint().exact();
    stream_response_body(
        events,
        body.into_data_stream(),
        &mut paused,
        receive_timeout,
        size,
    )
    .await
    .map_err(|err| match (err, info.as_ref()) {
        (NetError::ReceiveTimeout, Some(info)) => NetError::from(TransportError::new(
            Box::new(NetError::ReceiveTimeout),
            TransportFailure {
                connection_id: info.connection_id,
                http_version: match info.version {
                    rama::http::Version::HTTP_2 => "2.0",
                    rama::http::Version::HTTP_3 => "3.0",
                    rama::http::Version::HTTP_10 => "1.0",
                    _ => "1.1",
                },
                reused: info.reused,
                connection_evicted: false,
                peer: info.peer.clone(),
                http2: None,
            },
            "receive_timeout",
        )),
        (err, _) => err,
    })
}

async fn stream_response_body<S>(
    events: &RequestEvents,
    mut stream: S,
    paused: &mut watch::Receiver<bool>,
    receive_timeout: Option<Duration>,
    size: Option<u64>,
) -> Result<(), NetError>
where
    S: rama::futures::Stream<Item = Result<bytes::Bytes, rama::error::BoxError>> + Unpin,
{
    let budget = Arc::new(Semaphore::new(MAX_PENDING_RESPONSE_BYTES));
    let mut remainder = bytes::Bytes::new();
    let mut scratch = Vec::new();
    let mut finished = false;
    // 未知长度的流可能是长轮询。单次投递就能装下的响应也不等额外帧。
    let batchable_size = size.filter(|&n| {
        n > MAX_EVENT_PAYLOAD as u64 && receive_timeout.is_none_or(|t| t > RESPONSE_BATCH_WINDOW)
    });
    // 超过一轮在途预算的下载延续原有窗口。中等响应只合并成批到达的数据。
    let min_ready = if batchable_size.is_some_and(|n| n > MAX_PENDING_RESPONSE_BYTES as u64) {
        1
    } else {
        MIN_RESPONSE_BATCH as u64
    };
    let mut delivered = 0_u64;
    let mut next_timeout = receive_timeout;
    while !finished || !remainder.is_empty() {
        wait_until_resumed(paused).await?;
        if remainder.is_empty() {
            let next = next_response_chunk(&mut stream, paused, next_timeout).await?;
            next_timeout = receive_timeout;
            let Some(chunk) = next else {
                break;
            };
            remainder = chunk;
        }
        // 所有响应都合并已就绪的帧。首个非空块绝不等网络，也不为尾块等待 EOF。
        let remaining = batchable_size
            .filter(|_| delivered > 0)
            .map_or(0, |n| n.saturating_sub(delivered));
        let mut payload = ResponseBatch::new(&mut scratch, remaining);
        let mut pending_error = None;
        let mut deadline = None;
        payload.append(&mut remainder);
        while payload.as_ref().len() < MAX_EVENT_PAYLOAD {
            let next = match stream.next().now_or_never() {
                Some(next) => next,
                None => {
                    let len = payload.as_ref().len() as u64;
                    if len < min_ready || len >= remaining || *paused.borrow() {
                        break;
                    }
                    // 整批共用截止点。逐帧重设计时器会让连续小块迟迟无法交付。
                    let start = tokio::time::Instant::now();
                    let end = *deadline.get_or_insert(start + RESPONSE_BATCH_WINDOW);
                    if start >= end {
                        break;
                    }
                    tokio::select! {
                        biased;
                        _ = paused.changed() => break,
                        _ = tokio::time::sleep_until(end) => {
                            // 已等待下一帧的时间计入接收时限，等待宿主回执的时间仍排除。
                            next_timeout = receive_timeout.map(|t| t.saturating_sub(start.elapsed()));
                            break;
                        }
                        next = stream.next() => next,
                    }
                }
            };
            match next {
                Some(Ok(more)) => {
                    remainder = more;
                    payload.append(&mut remainder);
                }
                Some(Err(error)) => {
                    // 先交付已读到的数据，再报告失败；长轮询可能已包含完整消息。
                    pending_error = Some(NetError::response_body(error));
                    break;
                }
                None => {
                    finished = true;
                    break;
                }
            }
        }
        let len = payload.as_ref().len();
        if len != 0 {
            // 字节预算覆盖异步回调尚未执行的窗口；小块至少占 4 KiB，限制回调数量。
            // 等宿主归还缓冲/恢复读取均不计接收超时，外层 cancellation 仍可中断。
            let permit = events
                .counters
                .acquire(&budget, len.max(4096) as u32)
                .await?;
            wait_until_resumed(paused).await?;
            emit_with_permit(events, EventKind::Data, payload, Some(permit));
            delivered += len as u64;
        }
        if let Some(error) = pending_error {
            return Err(error);
        }
    }
    Ok(())
}

async fn wait_until_resumed(paused: &mut watch::Receiver<bool>) -> Result<(), NetError> {
    while *paused.borrow_and_update() {
        paused.changed().await.map_err(|_| NetError::Cancelled)?;
    }
    Ok(())
}

async fn next_response_chunk<S>(
    stream: &mut S,
    paused: &mut watch::Receiver<bool>,
    timeout: Option<Duration>,
) -> Result<Option<bytes::Bytes>, NetError>
where
    S: rama::futures::Stream<Item = Result<bytes::Bytes, rama::error::BoxError>> + Unpin,
{
    loop {
        wait_until_resumed(paused).await?;
        tokio::select! {
            changed = paused.changed() => changed.map_err(|_| NetError::Cancelled)?,
            next = async {
                match timeout {
                    Some(limit) => tokio::time::timeout(limit, stream.next()).await
                        .map_err(|_| NetError::ReceiveTimeout),
                    None => Ok(stream.next().await),
                }
            } => return next?.transpose()
                .map_err(NetError::response_body),
        }
    }
}

/// 暂停响应体推送（宿主的流被暂停时调用）。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_request_pause(id: u64) {
    set_paused(id, true);
}

/// 恢复响应体推送。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_request_resume(id: u64) {
    set_paused(id, false);
}

fn set_paused(id: u64, paused: bool) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        let sender = requests().get(&id).map(|handle| handle.paused.clone());
        if let Some(sender) = sender {
            let _ = sender.send(paused);
        }
    }));
}

/// 写入一段请求体。
///
/// 返回 0 成功；[`WRITE_WOULD_BLOCK`] 表示缓冲已满，宿主应登记一次可写通知；
/// -1 表示请求已结束或没有请求体，-2 表示分块超过 64 KiB。调用线程不等待队列。
///
/// # Safety
/// `ptr` 必须指向至少 `len` 字节的可读内存，调用期间保持有效。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_net_request_write(id: u64, ptr: *const u8, len: usize) -> c_int {
    if ptr.is_null() && len != 0 {
        return -1;
    }
    write_request_body(id, len, || {
        // SAFETY: 已排除空指针和零长度，在宿主保证内存可读的同步调用内完成复制。
        Some(unsafe { std::slice::from_raw_parts(ptr, len) }.to_vec())
    })
}

/// 在调用线程上让宿主直接填充请求体分块。无空位时返回 1，不分配或调用宿主。
/// 返回 0 表示成功，-1 表示请求不可写，-2 表示参数错误或填充不完整。
///
/// # Safety
/// `fill` 只能在本次回调内写入给定区域，不得读取未初始化数据、保留指针或跨线程调用。
/// 返回值必须是实际写入的字节数。回调不能跨 FFI 边界抛出异常。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_net_request_write_from(
    id: u64,
    len: usize,
    fill: Option<unsafe extern "C" fn(*mut u8, usize) -> usize>,
) -> c_int {
    let Some(fill) = fill else {
        return WRITE_FILL_FAILED;
    };
    write_request_body(id, len, || {
        let mut bytes = Vec::with_capacity(len);
        // SAFETY: 分配容量覆盖 len。仅在当前调用栈内借出一次指针，回调结束前不移动或发布。
        if unsafe { fill(bytes.as_mut_ptr(), len) } != len {
            return None;
        }
        // SAFETY: 宿主已按约定初始化全部 len 字节，短写时不会执行到这里。
        unsafe { bytes.set_len(len) };
        Some(bytes)
    })
}

/// 两个宿主入口共用同一条入队路径。取出发送端后先释放请求表锁，再调用宿主。
fn write_request_body(id: u64, len: usize, copy: impl FnOnce() -> Option<Vec<u8>>) -> c_int {
    if len > MAX_UPLOAD_CHUNK {
        return WRITE_FILL_FAILED;
    }
    catch_unwind(AssertUnwindSafe(|| {
        let (sender, counters) = {
            let batch = REQUESTS.lock();
            let Some(sender) = batch
                .handles
                .get(&id)
                .filter(|handle| !handle.cancel.is_cancelled())
                .and_then(|handle| handle.body.as_ref())
            else {
                return -1;
            };
            (sender.clone(), batch.counters.clone())
        };
        // 空块无需排队，也不为 (null, 0) 构造切片。
        if len == 0 {
            return 0;
        }
        sender.enqueue(&counters, len, copy)
    }))
    .unwrap_or(-1)
}

/// 订阅一次请求体可写通知。每个请求只允许一个写入者。
/// 返回 0 表示已经可写，1 表示等待可写事件或请求终态，-1 表示写入端已关闭。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_request_watch_writable(id: u64) -> c_int {
    catch_unwind(AssertUnwindSafe(|| {
        requests()
            .get(&id)
            .filter(|handle| !handle.cancel.is_cancelled())
            .and_then(|handle| handle.body.as_deref())
            .map_or(-1, upload::Sender::watch_writable)
    }))
    .unwrap_or(-1)
}

/// 声明请求体写完。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_request_finish(id: u64) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        // 发送端析构会唤醒读取者，在请求表锁外通知 EOF。
        let body = requests()
            .get_mut(&id)
            .and_then(|handle| handle.body.take());
        drop(body);
    }));
}

/// 取消一个在途请求。取消会一路传到上游连接。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_request_cancel(id: u64) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        let token = requests().get(&id).map(|handle| handle.cancel.clone());
        if let Some(token) = token {
            token.cancel();
        }
    }));
}

#[cfg(test)]
mod tests {
    use super::*;

    static EVENT_COUNT: AtomicU64 = AtomicU64::new(0);

    extern "C" fn capture_event(_: u64, _: u8, ptr: *mut u8, len: usize) {
        EVENT_COUNT.fetch_add(1, Ordering::Relaxed);
        unsafe { fluxdo_net_buffer_free(ptr, len) };
    }

    /// 固定一条尚未返回的端口投递，在回调已从表中摘除时执行并发操作。
    fn during_event_removal<R>(detach_first: bool, check: impl FnOnce(u64) -> R) -> R {
        use std::sync::mpsc;
        use std::time::Instant;

        let (entered, ready) = mpsc::channel();
        let (release, resume) = mpsc::channel();
        let host = register_event_port(move |_, _, _, _| {
            entered.send(()).unwrap();
            resume.recv_timeout(Duration::from_secs(5)).is_ok()
        });
        let events = RequestBatch::default().events(1, host_callbacks()[&host].clone());
        let posting = std::thread::spawn(move || emit(&events, EventKind::Done, Vec::new()));
        ready.recv_timeout(Duration::from_secs(2)).unwrap();
        let cleanup = std::thread::spawn(move || {
            if detach_first {
                fluxdo_net_detach_host();
            } else {
                fluxdo_net_unregister_event_host(host);
            }
        });
        let start = Instant::now();
        while host_callbacks().contains_key(&host) {
            assert!(start.elapsed() < Duration::from_secs(2));
            std::thread::yield_now();
        }
        let result = check(host);
        release.send(()).unwrap();
        posting.join().unwrap();
        cleanup.join().unwrap();
        result
    }

    #[test]
    fn detach_rejects_registrations_until_the_generation_changes() {
        extern "C" fn ready(_: u64) {}
        extern "C" fn log(_: u8, ptr: *mut u8, len: usize) {
            unsafe { fluxdo_net_buffer_free(ptr, len) };
        }
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        fluxdo_net_detach_host();
        let generation = current_host_generation();
        let (ids, shutdown) = during_event_removal(true, |_| {
            // 交接期间到达的旧关停必须在交接后核对代际，不能抢先摘走旧请求。
            let shutdown =
                std::thread::spawn(move || fluxdo_net_shutdown_if_generation(generation));
            let event = register_event_port(|_, _, _, _| true);
            let native = fluxdo_net_register_event_host(Some(capture_event));
            let batch = fluxdo_net_register_log_batch_host(Some(ready));
            let port = register_log_port(|_| true);
            let direct = fluxdo_net_register_log_host(Some(log));
            fluxdo_net_set_event_callback(Some(capture_event));
            ((event, native, batch, port, direct), shutdown)
        });
        let result = shutdown.join().unwrap();
        let empty = host_callbacks().is_empty();
        let changed = generation != current_host_generation();
        let next_event = register_event_port(|_, _, _, _| true);
        let next_log = register_log_port(|_| true);
        fluxdo_net_detach_host();
        assert_eq!(ids, (0, 0, 0, 0, 0));
        assert_eq!(result, CONTROL_STALE_HOST_GENERATION);
        assert!(empty && changed);
        assert_ne!(next_event, 0);
        assert_ne!(next_log, 0);
        assert_ne!(next_event, next_log);
    }

    #[test]
    fn detach_and_unregister_both_wait_for_the_last_in_flight_post() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        fluxdo_net_detach_host();
        for detach_first in [false, true] {
            let (other, early) = during_event_removal(detach_first, |host| {
                let (started, ready) = std::sync::mpsc::channel();
                let (done, completion) = std::sync::mpsc::channel();
                let other = std::thread::spawn(move || {
                    started.send(()).unwrap();
                    if detach_first {
                        fluxdo_net_unregister_event_host(host);
                    } else {
                        fluxdo_net_detach_host();
                    }
                    let _ = done.send(());
                });
                ready.recv_timeout(Duration::from_secs(2)).unwrap();
                let early = completion.recv_timeout(Duration::from_millis(50)).is_ok();
                (other, early)
            });
            other.join().unwrap();
            assert!(
                !early,
                "回调仍在执行时提前返回，先全局清理 = {detach_first}"
            );
        }
    }

    fn insert_test_request(host_id: u64) -> (u64, CancellationToken) {
        let id = NEXT_REQUEST_ID.fetch_add(1, Ordering::Relaxed);
        let cancel = CancellationToken::new();
        let (paused, _) = watch::channel(false);
        requests().insert(
            id,
            RequestHandle {
                host_id,
                body: None,
                cancel: cancel.clone(),
                paused,
            },
        );
        (id, cancel)
    }

    #[test]
    fn request_guard_cleans_up_unpolled_and_panicking_tasks() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        let (id, _) = insert_test_request(0);
        let guard = REQUESTS.lock().track(id, Arc::new(HostCallback::new()));
        let task = guard.drive(async |_| Ok(()));
        drop(task);
        assert!(!requests().contains_key(&id));

        static TERMINALS: Mutex<Vec<(u8, Vec<u8>)>> = Mutex::new(Vec::new());
        extern "C" fn collect(_: u64, kind: u8, ptr: *mut u8, len: usize) {
            let bytes = if ptr.is_null() {
                Vec::new()
            } else {
                unsafe { std::slice::from_raw_parts(ptr, len) }.to_vec()
            };
            TERMINALS.lock().push((kind, bytes));
            unsafe { fluxdo_net_buffer_free(ptr, len) };
        }
        let callback = Arc::new(HostCallback::with_value(EventTarget::Native(collect)));
        let (id, _) = insert_test_request(0);
        let guard = REQUESTS.lock().track(id, callback.clone());
        runtime().block_on(guard.drive(async |_| {
            tokio::task::yield_now().await;
            panic!("注入异步请求异常");
        }));
        assert!(!requests().contains_key(&id));
        let terminals = std::mem::take(&mut *TERMINALS.lock());
        assert_eq!(terminals.len(), 1);
        assert_eq!(terminals[0].0, EventKind::Error as u8);
        let payload: serde_json::Value = serde_json::from_slice(&terminals[0].1).unwrap();
        assert_eq!(payload["kind"], "internal");

        let (id, _) = insert_test_request(0);
        callback.set(None);
        let guard = REQUESTS.lock().track(id, callback);
        runtime().block_on(guard.drive(async |_| panic!("宿主已注销")));
        assert!(TERMINALS.lock().is_empty());
        assert!(!requests().contains_key(&id));
    }

    #[test]
    fn host_detach_cancels_old_requests_and_new_host_can_receive_events() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        EVENT_COUNT.store(0, Ordering::Relaxed);
        fluxdo_net_set_event_callback(Some(capture_event));
        let (old_id, cancelled) = insert_test_request(0);
        let old_events = RequestBatch::default().events(old_id, host_callbacks()[&0].clone());
        emit(&old_events, EventKind::Data, vec![1]);
        assert_eq!(EVENT_COUNT.load(Ordering::Relaxed), 1);

        fluxdo_net_detach_host();
        assert!(cancelled.is_cancelled());
        assert!(!requests().contains_key(&old_id));
        assert!(host_callbacks().is_empty());
        // 清理可重复调用，且不会销毁进程级 runtime。
        fluxdo_net_detach_host();

        fluxdo_net_set_event_callback(Some(capture_event));
        // 旧任务晚到的数据必须直接丢弃，并归还尚未转移给宿主的字节预算。
        let budget = Arc::new(Semaphore::new(4096));
        let permit = budget.clone().try_acquire_many_owned(4096).unwrap();
        emit_with_permit(&old_events, EventKind::Data, vec![2], Some(permit));
        assert_eq!(budget.available_permits(), 4096);
        assert_eq!(EVENT_COUNT.load(Ordering::Relaxed), 1);

        let (new_id, _) = insert_test_request(0);
        let new_events = RequestBatch::default().events(new_id, host_callbacks()[&0].clone());
        emit(&new_events, EventKind::Data, vec![3]);
        emit(&new_events, EventKind::Done, Vec::new());
        assert_eq!(EVENT_COUNT.load(Ordering::Relaxed), 3);
        fluxdo_net_detach_host();
    }

    #[test]
    fn shutdown_waits_for_cancelled_request_cleanup_but_not_the_next_batch() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        fluxdo_net_detach_host();
        EVENT_COUNT.store(0, Ordering::Relaxed);
        fluxdo_net_set_event_callback(Some(capture_event));
        let (old_id, cancel) = insert_test_request(0);
        let callback = host_callbacks()[&0].clone();
        let guard = REQUESTS.lock().track(old_id, callback);
        let (ready, cancelled) = std::sync::mpsc::channel();
        let (release, resume) = tokio::sync::oneshot::channel();
        let old = runtime().spawn(guard.drive(async move |_| {
            cancel.cancelled().await;
            ready.send(()).unwrap();
            resume.await.unwrap();
            Err(NetError::Cancelled)
        }));
        let (done, stopped) = std::sync::mpsc::channel();
        let shutdown = std::thread::spawn(move || {
            fluxdo_net_shutdown();
            done.send(()).unwrap();
        });
        cancelled.recv_timeout(Duration::from_secs(2)).unwrap();
        assert!(!requests().contains_key(&old_id));
        assert!(stopped.try_recv().is_err());
        let (new_id, new_cancel) = insert_test_request(0);
        let callback = host_callbacks()[&0].clone();
        let next = REQUESTS.lock().track(new_id, callback);
        release.send(()).unwrap();
        stopped.recv_timeout(Duration::from_secs(1)).unwrap();
        assert_eq!(EVENT_COUNT.load(Ordering::Relaxed), 1);
        assert!(!new_cancel.is_cancelled());
        assert!(requests().contains_key(&new_id));
        runtime().block_on(old).unwrap();
        shutdown.join().unwrap();
        drop(next);
        fluxdo_net_detach_host();
    }

    #[test]
    fn ordinary_shutdown_still_delivers_cancellation_to_current_host() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        EVENT_COUNT.store(0, Ordering::Relaxed);
        fluxdo_net_set_event_callback(Some(capture_event));
        let (id, cancelled) = insert_test_request(0);
        let events = RequestBatch::default().events(id, host_callbacks()[&0].clone());
        fluxdo_net_shutdown();
        assert!(cancelled.is_cancelled());
        emit_error(&events, &NetError::Cancelled);
        assert_eq!(EVENT_COUNT.load(Ordering::Relaxed), 1);
        fluxdo_net_detach_host();
    }

    #[test]
    fn cancelled_requests_and_late_receipts_stay_with_their_batch() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        fluxdo_net_detach_host();
        let config = c"{\"enable_doh\":false,\"bind_port\":0}";
        assert!(unsafe { fluxdo_net_init(config.as_ptr()) } > 0);
        let host = register_event_port(|_, _, _, _| true);
        let (id, cancel) = insert_test_request(host);
        let callback = host_callbacks()[&host].clone();
        let guard = REQUESTS.lock().track(id, callback);
        let old = guard.events.counters.clone();
        assert_eq!(network_status_snapshot().1.unwrap().requests.in_flight, 1);

        let permit = Arc::new(Semaphore::new(4096))
            .try_acquire_many_owned(4096)
            .unwrap();
        emit_with_permit(&guard.events, EventKind::Data, vec![1], Some(permit));
        fluxdo_net_request_cancel(id);
        fluxdo_net_request_cancel(id);
        assert!(cancel.is_cancelled());
        runtime().block_on(guard.drive(async |_| Err(NetError::Cancelled)));
        fluxdo_net_request_cancel(id);
        let before = network_diagnostics_snapshot().1.unwrap().requests;
        assert_eq!(before.in_flight, 0);
        assert_eq!(before.cancelled, 1);
        assert_eq!(before.pending_response_bytes, 1);
        assert_eq!(before.pending_response_budget_bytes, 4096);

        // 配置重建保留旧请求，显式关停后才切换批次。
        assert!(unsafe { fluxdo_net_init(config.as_ptr()) } > 0);
        assert_eq!(network_status_snapshot().1.unwrap().requests, before);
        fluxdo_net_shutdown();
        assert!(unsafe { fluxdo_net_init(config.as_ptr()) } > 0);
        fluxdo_net_ack_event(host, 1);
        assert_eq!(old.snapshot(0).pending_response_bytes, 0);
        assert_eq!(
            network_diagnostics_snapshot().1.unwrap().requests,
            RequestMetrics::default()
        );
        fluxdo_net_detach_host();
    }

    #[tokio::test]
    async fn cancelling_a_budget_wait_settles_time_and_releases_the_waiter() {
        let batch = RequestBatch::default();
        let budget = Arc::new(Semaphore::new(1));
        let held = batch.counters.acquire(&budget, 1).await.unwrap();
        assert_eq!(batch.metrics().response_budget_waits, 0);
        {
            let wait = batch.counters.acquire(&budget, 1);
            tokio::pin!(wait);
            assert!(wait.as_mut().now_or_never().is_none());
            assert!(wait.as_mut().now_or_never().is_none());
            let waiting = batch.metrics();
            assert_eq!(waiting.response_budget_waiters, 1);
            assert_eq!(waiting.response_budget_waits, 1);
            tokio::time::sleep(Duration::from_millis(1)).await;
        }
        let metrics = batch.metrics();
        assert_eq!(metrics.response_budget_waiters, 0);
        assert_eq!(metrics.response_budget_waits, 1);
        assert!(metrics.response_budget_wait_micros > 0);
        drop(held);
        assert_eq!(budget.available_permits(), 1);
    }

    #[test]
    fn port_receipts_release_only_their_own_budget_even_after_request_completion() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        let (tx, rx) = std::sync::mpsc::channel();
        let host = register_event_port(move |request, kind, receipt, bytes| {
            tx.send((request, kind, receipt, bytes.to_vec())).is_ok()
        });
        let other = register_event_port(|_, _, _, _| true);
        let events = RequestBatch::default().events(7, host_callbacks()[&host].clone());
        let budget = Arc::new(Semaphore::new(2));
        for byte in [1, 2] {
            let permit = budget.clone().try_acquire_owned().unwrap();
            emit_with_permit(&events, EventKind::Data, vec![byte], Some(permit));
        }
        emit(&events, EventKind::Done, vec![]);
        assert_eq!(
            rx.try_recv().unwrap(),
            (7, EventKind::Data as u8, 1, vec![1])
        );
        assert_eq!(
            rx.try_recv().unwrap(),
            (7, EventKind::Data as u8, 2, vec![2])
        );
        assert_eq!(
            rx.try_recv().unwrap(),
            (7, EventKind::Done as u8, 0, vec![])
        );
        fluxdo_net_ack_event(other, 1);
        fluxdo_net_ack_event(host, 0);
        assert_eq!(events.counters.snapshot(0).pending_response_bytes, 2);
        assert_eq!(budget.available_permits(), 0);
        fluxdo_net_ack_event(host, 2);
        fluxdo_net_ack_event(host, 2);
        assert_eq!(budget.available_permits(), 1);
        assert_eq!(events.counters.snapshot(0).pending_response_bytes, 1);
        fluxdo_net_unregister_event_host(host);
        assert_eq!(budget.available_permits(), 2);
        fluxdo_net_ack_event(host, 1);
        assert_eq!(events.counters.snapshot(0).pending_response_bytes, 0);
        emit(&events, EventKind::Data, vec![3]);
        assert!(rx.try_recv().is_err());
        fluxdo_net_unregister_event_host(other);
    }

    #[test]
    fn failed_port_post_and_detach_reclaim_unacknowledged_events() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        for detach in [false, true] {
            let host = register_event_port(|_, _, receipt, _| receipt == 1);
            let (request, cancel) = insert_test_request(host);
            let events = RequestBatch::default().events(request, host_callbacks()[&host].clone());
            let budget = Arc::new(Semaphore::new(2));
            let send = || {
                let permit = budget.clone().try_acquire_owned().unwrap();
                emit_with_permit(&events, EventKind::Data, vec![1], Some(permit));
            };
            send();
            assert_eq!(budget.available_permits(), 1);
            if detach {
                fluxdo_net_detach_host();
            } else {
                send();
            }
            assert!(cancel.is_cancelled());
            assert_eq!(budget.available_permits(), 2);
            assert_eq!(events.counters.snapshot(0).pending_response_bytes, 0);
            assert_eq!(events.counters.snapshot(0).pending_response_budget_bytes, 0);
            assert!(!host_callbacks().contains_key(&host));
            send();
            assert_eq!(budget.available_permits(), 2);
            requests().remove(&request);
        }
    }

    #[test]
    fn independent_event_hosts_do_not_hijack_or_cancel_each_other() {
        static HOST_A_COUNT: AtomicU64 = AtomicU64::new(0);
        static HOST_B_COUNT: AtomicU64 = AtomicU64::new(0);

        extern "C" fn capture_a(_: u64, _: u8, ptr: *mut u8, len: usize) {
            HOST_A_COUNT.fetch_add(1, Ordering::Relaxed);
            unsafe { fluxdo_net_buffer_free(ptr, len) };
        }
        extern "C" fn capture_b(_: u64, _: u8, ptr: *mut u8, len: usize) {
            HOST_B_COUNT.fetch_add(1, Ordering::Relaxed);
            unsafe { fluxdo_net_buffer_free(ptr, len) };
        }

        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        HOST_A_COUNT.store(0, Ordering::Relaxed);
        HOST_B_COUNT.store(0, Ordering::Relaxed);

        let host_a = fluxdo_net_register_event_host(Some(capture_a));
        let host_b = fluxdo_net_register_event_host(Some(capture_b));
        assert_ne!(host_a, 0);
        assert_ne!(host_b, 0);
        assert_ne!(host_a, host_b);

        let cb_a = host_callbacks().get(&host_a).cloned().unwrap();
        let cb_b = host_callbacks().get(&host_b).cloned().unwrap();
        let (req_a, cancel_a) = insert_test_request(host_a);
        let (req_b, cancel_b) = insert_test_request(host_b);
        let events_a = RequestBatch::default().events(req_a, cb_a);
        let events_b = RequestBatch::default().events(req_b, cb_b);

        emit(&events_a, EventKind::Data, vec![1]);
        emit(&events_b, EventKind::Data, vec![2]);
        assert_eq!(HOST_A_COUNT.load(Ordering::Relaxed), 1);
        assert_eq!(HOST_B_COUNT.load(Ordering::Relaxed), 1);

        // 后台宿主退出并注销：只取消后台宿主的在途请求，主宿主不受影响。
        fluxdo_net_unregister_event_host(host_b);
        assert!(cancel_b.is_cancelled());
        assert!(!cancel_a.is_cancelled());

        // 后台宿主的迟到事件必须被丢弃且归还预算；主宿主继续正常收包。
        let budget = Arc::new(Semaphore::new(4096));
        let permit = budget.clone().try_acquire_many_owned(4096).unwrap();
        emit_with_permit(&events_b, EventKind::Data, vec![3], Some(permit));
        assert_eq!(budget.available_permits(), 4096);
        assert_eq!(HOST_B_COUNT.load(Ordering::Relaxed), 1);

        emit(&events_a, EventKind::Data, vec![4]);
        emit(&events_a, EventKind::Done, Vec::new());
        assert_eq!(HOST_A_COUNT.load(Ordering::Relaxed), 3);

        fluxdo_net_detach_host();
        assert!(cancel_a.is_cancelled());
    }

    #[test]
    fn request_registration_rechecks_host_and_core_after_preparation() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        let config = CString::new(r#"{"enable_doh":false,"bind_port":0}"#).unwrap();
        assert!(unsafe { fluxdo_net_init(config.as_ptr()) } > 0);
        let host = fluxdo_net_register_event_host(Some(capture_event));
        let meta = CString::new(format!(
            r#"{{"host_id":{host},"method":"GET","url":"http://127.0.0.1:1/"}}"#
        ))
        .unwrap();
        // 在准备好请求但尚未入表时完成注销或停机，不能漏掉一个永远等不到宿主的请求。
        *TEST_BEFORE_REQUEST_REGISTRATION.lock() = Some(Box::new(move || {
            fluxdo_net_unregister_event_host(host);
        }));
        let after_unregister = unsafe { fluxdo_net_request_start(meta.as_ptr()) };
        fluxdo_net_set_event_callback(Some(capture_event));
        let native = CString::new(r#"{"method":"GET","url":"http://127.0.0.1:1/"}"#).unwrap();
        *TEST_BEFORE_REQUEST_REGISTRATION.lock() = Some(Box::new(|| fluxdo_net_shutdown()));
        let after_shutdown = unsafe { fluxdo_net_request_start(native.as_ptr()) };
        // 旧宿主准备期间发生热重启，即使新实例已经就绪，也不能把旧请求交给它。
        assert!(unsafe { fluxdo_net_init(config.as_ptr()) } > 0);
        *TEST_BEFORE_REQUEST_REGISTRATION.lock() = Some(Box::new(move || {
            fluxdo_net_detach_host();
            fluxdo_net_set_event_callback(Some(capture_event));
            assert!(unsafe { fluxdo_net_init(config.as_ptr()) } > 0);
        }));
        let after_restart = unsafe { fluxdo_net_request_start(native.as_ptr()) };
        let running = CORE.lock().is_some();
        fluxdo_net_detach_host();
        assert!(running);
        assert_eq!((after_unregister, after_shutdown, after_restart), (0, 0, 0));
    }

    #[test]
    fn replacing_native_event_host_cannot_redirect_old_events() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        fluxdo_net_detach_host();
        EVENT_COUNT.store(0, Ordering::Relaxed);
        fluxdo_net_set_event_callback(Some(capture_event));
        let (old_id, old_cancel) = insert_test_request(0);
        let old_events = RequestBatch::default().events(old_id, host_callbacks()[&0].clone());
        let dart_host = fluxdo_net_register_event_host(Some(capture_event));
        let (_, dart_cancel) = insert_test_request(dart_host);

        fluxdo_net_set_event_callback(Some(capture_event));
        assert!(old_cancel.is_cancelled());
        emit(&old_events, EventKind::Done, Vec::new());
        assert_eq!(EVENT_COUNT.load(Ordering::Relaxed), 0);
        let (new_id, new_cancel) = insert_test_request(0);
        let new_events = RequestBatch::default().events(new_id, host_callbacks()[&0].clone());
        emit(&new_events, EventKind::Done, Vec::new());
        assert_eq!(EVENT_COUNT.load(Ordering::Relaxed), 1);
        fluxdo_net_set_event_callback(None);
        assert!(new_cancel.is_cancelled());
        assert!(!dart_cancel.is_cancelled());
        fluxdo_net_detach_host();
    }

    #[test]
    fn request_start_rejects_unregistered_event_host() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        let config = CString::new("{}").unwrap();
        let port = unsafe { fluxdo_net_init(config.as_ptr()) };
        assert!(port > 0);

        let missing = CString::new(r#"{"method":"GET","url":"http://127.0.0.1:1/"}"#).unwrap();
        assert_eq!(unsafe { fluxdo_net_request_start(missing.as_ptr()) }, 0);
        // 即使原生诊断宿主已注册，未知 id 也不能借用它。
        fluxdo_net_set_event_callback(Some(capture_event));
        let meta =
            CString::new(r#"{"host_id":999999,"method":"GET","url":"https://linux.do/"}"#).unwrap();
        let id = unsafe { fluxdo_net_request_start(meta.as_ptr()) };
        assert_eq!(id, 0);

        fluxdo_net_detach_host();
    }

    #[test]
    fn ffi_recovers_after_unwind_while_holding_lifecycle_and_core_locks() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        let config = CString::new(r#"{"bind_port":0,"enable_doh":false}"#).unwrap();
        let port = unsafe { fluxdo_net_init(config.as_ptr()) };
        assert!(port > 0);
        let original = CORE.lock().clone().unwrap();
        let generation = fluxdo_net_host_generation();

        // 复用测试钩子，在修改核心状态前持有两把真实锁，验证 FFI 捕获异常并释放锁。
        let reached = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let marker = reached.clone();
        *TEST_BEFORE_CONDITIONAL_SHUTDOWN_LOCK.lock() = Some(Arc::new(move || {
            let _lifecycle = LIFECYCLE_LOCK.lock();
            let _core = CORE.lock();
            marker.store(true, Ordering::Release);
            panic!("注入持锁异常");
        }));
        let result = fluxdo_net_shutdown_if_generation(generation);
        *TEST_BEFORE_CONDITIONAL_SHUTDOWN_LOCK.lock() = None;

        assert!(reached.load(Ordering::Acquire));
        assert_eq!(result, -1);
        assert!(LIFECYCLE_LOCK.try_lock().is_some());
        assert!(CORE.try_lock().is_some());
        assert_eq!(unsafe { fluxdo_net_ensure_init(config.as_ptr()) }, port);
        assert!(Arc::ptr_eq(&original, CORE.lock().as_ref().unwrap()));
        assert_eq!(current_host_generation(), generation);
        assert_eq!(fluxdo_net_shutdown_if_generation(generation), 0);
        assert!(CORE.lock().is_none());
        assert!(PENDING_STOP_CORES.lock().is_empty());
    }

    #[test]
    fn rejected_configuration_keeps_the_running_core_and_its_host() {
        use serde_json::json;

        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        let port = unsafe { fluxdo_net_init(c"{}".as_ptr()) };
        assert!(port > 0);
        let original = CORE.lock().clone().unwrap();
        let generation = current_host_generation();
        let busy = std::net::TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let busy_port = busy.local_addr().unwrap().port();
        for start in [fluxdo_net_init, fluxdo_net_ensure_init] {
            for (config, expected) in [
                (json!({"bind_port": busy_port}), StartFailure::PortInUse),
                (
                    json!({"fingerprint_preset": "missing"}),
                    StartFailure::UnknownPreset,
                ),
                (
                    json!({"webview_mitm": true, "ca_cert_pem": "missing-key"}),
                    StartFailure::IncompleteCa,
                ),
                (
                    json!({"webview_mitm": true, "ca_cert_pem": "bad", "ca_key_pem": "bad"}),
                    StartFailure::InvalidCa,
                ),
                (json!({"bind_port": "secret"}), StartFailure::InvalidConfig),
            ] {
                let invalid = CString::new(config.to_string()).unwrap();
                let code = unsafe { start(invalid.as_ptr()) };
                assert_eq!(StartFailure::from_code(code), Some(expected));
                assert_eq!(current_host_generation(), generation);
                assert!(Arc::ptr_eq(&original, CORE.lock().as_ref().unwrap()));
                assert!(original.is_serving());
            }
        }
        assert_eq!(unsafe { fluxdo_net_ensure_init(c"{}".as_ptr()) }, port);
        assert!(Arc::ptr_eq(&original, CORE.lock().as_ref().unwrap()));
        fluxdo_net_shutdown();
    }

    #[test]
    fn ensure_init_reuses_matching_core_and_restarts_on_config_change() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        let base_config = CString::new(r#"{"enable_doh":false}"#).unwrap();
        let port1 = unsafe { fluxdo_net_ensure_init(base_config.as_ptr()) };
        assert!(port1 > 0);
        let core1 = CORE.lock().clone().expect("core started");

        // 同进程另一 isolate 以等价配置调用 ensure_init（含 bind_port=0 或相同端口）：直接复用。
        let same_port =
            CString::new(format!(r#"{{"bind_port":{port1},"enable_doh":false}}"#)).unwrap();
        let port2 = unsafe { fluxdo_net_ensure_init(same_port.as_ptr()) };
        assert_eq!(port2, port1);
        let core2 = CORE.lock().clone().expect("core still running");
        assert!(Arc::ptr_eq(&core1, &core2));

        let zero_port = CString::new(r#"{"bind_port":0,"enable_doh":false}"#).unwrap();
        let port3 = unsafe { fluxdo_net_ensure_init(zero_port.as_ptr()) };
        assert_eq!(port3, port1);
        let core3 = CORE.lock().clone().expect("core still running");
        assert!(Arc::ptr_eq(&core1, &core3));

        // 显式调用 fluxdo_net_init 仍会强制重建。
        let port4 = unsafe { fluxdo_net_init(same_port.as_ptr()) };
        assert_eq!(port4, port1);
        let core4 = CORE.lock().clone().expect("core restarted");
        assert!(!Arc::ptr_eq(&core1, &core4));

        // 配置变化时 ensure_init 会按新配置重建。
        let changed = CString::new(format!(
            r#"{{"bind_port":{port1},"enable_doh":false,"prefer_ipv6":true}}"#
        ))
        .unwrap();
        let port5 = unsafe { fluxdo_net_ensure_init(changed.as_ptr()) };
        assert_eq!(port5, port1);
        let core5 = CORE
            .lock()
            .clone()
            .expect("core rebuilt for changed config");
        assert!(!Arc::ptr_eq(&core4, &core5));

        fluxdo_net_detach_host();
    }

    #[test]
    fn empty_callback_payload_releases_its_budget_without_a_host_free() {
        let budget = Arc::new(Semaphore::new(1));
        let permit = budget.clone().try_acquire_owned().unwrap();
        assert_eq!(budget.available_permits(), 0);
        assert_eq!(
            transfer_payload(
                Vec::new(),
                Some(Arc::new(Counters::default()).pending(permit, 0))
            ),
            (std::ptr::null_mut(), 0),
        );
        assert_eq!(budget.available_permits(), 1);
    }

    #[test]
    fn host_reset_accepts_null_and_ignores_invalid_utf8() {
        let invalid = c"\xff";
        // SAFETY: 接口允许空指针；invalid 虽非 UTF-8，仍为有效的 NUL 结尾字节串。
        unsafe {
            fluxdo_net_reset_host_connections(std::ptr::null());
            fluxdo_net_reset_host_connections(invalid.as_ptr());
        }
    }

    #[tokio::test]
    async fn callback_payload_budget_is_released_only_when_host_frees_buffer() {
        let budget = Arc::new(Semaphore::new(MAX_PENDING_RESPONSE_BYTES));
        let counters = Arc::new(Counters::default());
        let mut buffers = Vec::new();
        for _ in 0..4 {
            let permit = budget
                .clone()
                .acquire_many_owned(MAX_EVENT_PAYLOAD as u32)
                .await
                .unwrap();
            let tracked = counters.pending(permit, MAX_EVENT_PAYLOAD);
            buffers.push(transfer_payload(vec![7; MAX_EVENT_PAYLOAD], Some(tracked)));
        }
        assert_eq!(budget.available_permits(), 0);
        assert_eq!(
            counters.snapshot(0).pending_response_bytes,
            MAX_PENDING_RESPONSE_BYTES as u64
        );
        let next = counters.acquire(&budget, MAX_EVENT_PAYLOAD as u32);
        tokio::pin!(next);
        assert!(next.as_mut().now_or_never().is_none());
        assert_eq!(counters.snapshot(0).response_budget_waiters, 1);
        let (ptr, len) = buffers.pop().unwrap();
        unsafe {
            fluxdo_net_buffer_free(ptr, len);
        }
        let permit = next.await.unwrap();
        assert_eq!(budget.available_permits(), 0);
        drop(permit);
        for (ptr, len) in buffers {
            unsafe {
                fluxdo_net_buffer_free(ptr, len);
            }
        }
        assert_eq!(budget.available_permits(), MAX_PENDING_RESPONSE_BYTES);
        let metrics = counters.snapshot(0);
        assert_eq!(metrics.pending_response_bytes, 0);
        assert_eq!(metrics.pending_response_budget_bytes, 0);
        assert_eq!(
            metrics.peak_pending_response_bytes,
            MAX_PENDING_RESPONSE_BYTES as u64
        );
        assert_eq!(metrics.response_budget_waiters, 0);
        assert_eq!(metrics.response_budget_waits, 1);
    }

    #[test]
    fn oversized_response_chunk_is_split_without_losing_bytes() {
        let original: Vec<_> = (0..MAX_EVENT_PAYLOAD * 2 + 17)
            .map(|i| (i % 251) as u8)
            .collect();
        let mut chunk = bytes::Bytes::from(original.clone());
        let mut output = Vec::new();
        let mut lengths = Vec::new();
        let mut scratch = Vec::new();
        while !chunk.is_empty() {
            let mut payload = ResponseBatch::new(&mut scratch, 0);
            let ptr = chunk.as_ptr();
            payload.append(&mut chunk);
            assert_eq!(payload.as_ref().as_ptr(), ptr);
            lengths.push(payload.as_ref().len());
            output.extend_from_slice(payload.as_ref());
        }
        assert_eq!(scratch.capacity(), 0);
        assert_eq!(lengths, [MAX_EVENT_PAYLOAD, MAX_EVENT_PAYLOAD, 17]);
        assert_eq!(output, original);
        let mut payload = ResponseBatch::new(&mut scratch, 0);
        payload.append(&mut bytes::Bytes::from(vec![1; MAX_EVENT_PAYLOAD - 1]));
        let mut chunk = bytes::Bytes::from_static(&[2, 3]);
        payload.append(&mut chunk);
        assert_eq!(payload.as_ref().len(), MAX_EVENT_PAYLOAD);
        assert_eq!(payload.as_ref().last(), Some(&2));
        assert_eq!(&chunk[..], &[3]);
    }

    #[tokio::test]
    async fn port_posts_the_first_chunk_immediately_and_only_joins_ready_frames() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        let (tx, posted) = std::sync::mpsc::channel();
        let host = register_event_port(move |_, _, receipt, bytes| {
            tx.send((receipt, bytes.as_ptr() as usize, bytes.to_vec()))
                .is_ok()
        });
        let events = RequestBatch::default().events(7, host_callbacks()[&host].clone());
        let (pause, mut paused) = watch::channel(true);
        let (send, rx) = mpsc::channel(4);
        let stream = tokio_stream::wrappers::ReceiverStream::new(rx);
        let body = stream_response_body(&events, stream, &mut paused, None, None);
        tokio::pin!(body);

        let first = bytes::Bytes::from_static(b"first");
        send.try_send(Ok(first.clone())).unwrap();
        assert!(body.as_mut().now_or_never().is_none());
        assert!(posted.try_recv().is_err());
        pause.send(false).unwrap();
        assert!(body.as_mut().now_or_never().is_none());
        let (receipt, address, bytes) = posted.try_recv().unwrap();
        assert_eq!(address, first.as_ptr() as usize);
        assert_eq!(bytes, b"first");
        fluxdo_net_ack_event(host, receipt);

        // 后续两个事件都先不确认。复用合并缓冲不会改写前一条端口消息。
        for pair in [[b"one", b"two"], [b"abc", b"def"]] {
            for frame in pair {
                send.try_send(Ok(bytes::Bytes::from_static(frame))).unwrap();
            }
            assert!(body.as_mut().now_or_never().is_none());
        }
        let (a, ptr_a, first) = posted.try_recv().unwrap();
        let (b, ptr_b, second) = posted.try_recv().unwrap();
        assert!(posted.try_recv().is_err());
        assert_eq!(ptr_a, ptr_b);
        assert_eq!(first, b"onetwo");
        assert_eq!(second, b"abcdef");
        assert_eq!(events.counters.snapshot(0).pending_response_bytes, 12);
        drop(send);
        body.await.unwrap();
        fluxdo_net_ack_event(host, b);
        fluxdo_net_ack_event(host, a);
        assert_eq!(events.counters.snapshot(0).pending_response_budget_bytes, 0);
        fluxdo_net_unregister_event_host(host);
    }

    #[tokio::test]
    async fn response_body_delivers_buffered_data_before_error() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        static RECEIVED: Mutex<Vec<(u8, Vec<u8>)>> = Mutex::new(Vec::new());
        extern "C" fn capture(_: u64, kind: u8, ptr: *mut u8, len: usize) {
            let bytes = if len == 0 {
                Vec::new()
            } else {
                unsafe { std::slice::from_raw_parts(ptr, len).to_vec() }
            };
            RECEIVED.lock().push((kind, bytes));
            unsafe { fluxdo_net_buffer_free(ptr, len) };
        }
        let events = RequestBatch::default().events(
            1,
            Arc::new(HostCallback::with_value(EventTarget::Native(capture))),
        );
        for chunks in [
            vec![],
            vec![Vec::new()],
            vec![b"message\r\n|\r\n".to_vec(), b"next".to_vec()],
            vec![vec![7; MAX_EVENT_PAYLOAD + 17], b"tail".to_vec()],
        ] {
            RECEIVED.lock().clear();
            let expected = chunks.concat();
            let stream = rama::futures::stream::iter(
                chunks
                    .into_iter()
                    .map(|chunk| Ok(bytes::Bytes::from(chunk)))
                    .chain([Err(rama::error::BoxError::from(std::io::Error::new(
                        std::io::ErrorKind::ConnectionReset,
                        "测试连接被重置",
                    )))]),
            );
            let (_tx, mut paused) = watch::channel(false);
            let error = stream_response_body(&events, stream, &mut paused, None, None)
                .await
                .unwrap_err();
            emit_error(&events, &error);
            let received = std::mem::take(&mut *RECEIVED.lock());
            let (last, data) = received.split_last().unwrap();
            assert_eq!(last.0, EventKind::Error as u8);
            assert!(data.iter().all(|(kind, bytes)| {
                *kind == EventKind::Data as u8 && bytes.len() <= MAX_EVENT_PAYLOAD
            }));
            let actual: Vec<_> = data
                .iter()
                .flat_map(|(_, bytes)| bytes.iter().copied())
                .collect();
            assert_eq!(actual, expected, "错误前的数据必须先交付，不能报告正常完成");
            let payload: serde_json::Value = serde_json::from_slice(&last.1).unwrap();
            assert_eq!(payload["kind"], "io");
            assert!(
                payload["message"]
                    .as_str()
                    .unwrap()
                    .contains("测试连接被重置")
            );
        }
    }

    #[test]
    fn transport_error_event_preserves_protocol_and_connection_details() {
        use crate::error::{Http2Failure, Http2FailureKind, TransportError, TransportFailure};
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        static RECEIVED: Mutex<Vec<u8>> = Mutex::new(Vec::new());
        extern "C" fn capture(_: u64, kind: u8, ptr: *mut u8, len: usize) {
            if kind == EventKind::Error as u8 && len > 0 {
                *RECEIVED.lock() = unsafe { std::slice::from_raw_parts(ptr, len).to_vec() };
            }
            unsafe { fluxdo_net_buffer_free(ptr, len) };
        }
        RECEIVED.lock().clear();
        let events = RequestBatch::default().events(
            1,
            Arc::new(HostCallback::with_value(EventTarget::Native(capture))),
        );
        let error = NetError::from(TransportError::new(
            std::io::Error::from(std::io::ErrorKind::BrokenPipe).into(),
            TransportFailure {
                connection_id: 17,
                http_version: "2.0",
                reused: true,
                connection_evicted: true,
                peer: crate::error::PeerEndpoint::direct("192.0.2.17:443".parse().unwrap()),
                http2: Some(Http2Failure {
                    kind: Http2FailureKind::Goaway,
                    reason_code: Some(rama_http_core::h2::Reason::ENHANCE_YOUR_CALM.into()),
                    reason: Some("ENHANCE_YOUR_CALM".into()),
                    initiator: Some("remote"),
                    stream_id: None,
                    last_stream_id: Some(5),
                }),
            },
            "proxy",
        ));
        emit_error(&events, &error);
        let payload: serde_json::Value = serde_json::from_slice(&RECEIVED.lock()).unwrap();
        assert_eq!(payload["kind"], "h2_goaway");
        assert!(!payload["message"].as_str().unwrap().is_empty());
        assert_eq!(payload["transport"]["connection_id"], 17);
        assert_eq!(payload["transport"]["http_version"], "2.0");
        assert_eq!(payload["transport"]["reused"], true);
        assert_eq!(payload["transport"]["connection_evicted"], true);
        assert_eq!(payload["transport"]["http2"]["kind"], "goaway");
        assert_eq!(payload["transport"]["http2"]["reason_code"], 11);
        assert_eq!(payload["transport"]["http2"]["reason"], "ENHANCE_YOUR_CALM");
        assert_eq!(payload["transport"]["http2"]["initiator"], "remote");
        assert_eq!(payload["transport"]["http2"]["last_stream_id"], 5);
        assert!(payload["transport"]["http2"].get("stream_id").is_none());

        emit_error(&events, &NetError::Cancelled);
        let legacy: serde_json::Value = serde_json::from_slice(&RECEIVED.lock()).unwrap();
        assert_eq!(legacy["kind"], "cancelled");
        assert!(legacy.get("transport").is_none());
    }

    #[tokio::test]
    async fn paused_consumer_does_not_spend_receive_timeout() {
        let (tx, mut rx) = watch::channel(false);
        let (body_tx, body_rx) = mpsc::channel(1);
        let mut stream = tokio_stream::wrappers::ReceiverStream::new(body_rx);
        let next = next_response_chunk(&mut stream, &mut rx, Some(Duration::from_millis(30)));
        tokio::pin!(next);
        assert!(next.as_mut().now_or_never().is_none());
        tx.send(true).unwrap();
        assert!(next.as_mut().now_or_never().is_none());
        tokio::time::sleep(Duration::from_millis(60)).await;
        assert!(next.as_mut().now_or_never().is_none());
        body_tx
            .send(Ok(bytes::Bytes::from_static(b"ready")))
            .await
            .unwrap();
        tx.send(false).unwrap();
        assert_eq!(next.await.unwrap().unwrap(), "ready");
    }

    #[test]
    fn upload_writable_rechecks_capacity_and_sends_one_unbudgeted_event() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        let (tx, rx) = std::sync::mpsc::channel();
        let host = register_event_port(move |id, kind, receipt, bytes| {
            tx.send((id, kind, receipt, bytes.len())).is_ok()
        });
        let (id, _) = insert_test_request(host);
        let events = RequestBatch::default().events(id, host_callbacks()[&host].clone());
        let (writer, reader) = upload::channel(2);
        let mut stream = reader.into_stream(events);
        assert_eq!(fluxdo_net_request_watch_writable(id), -1);
        requests().get_mut(&id).unwrap().body = Some(writer);
        let write = |byte: u8| unsafe { fluxdo_net_request_write(id, &byte, 1) };
        let watch = || fluxdo_net_request_watch_writable(id);
        let read = |stream: &mut (dyn rama::futures::Stream<Item = Vec<u8>> + Unpin)| {
            stream.next().now_or_never().unwrap().unwrap()
        };

        assert_eq!(write(1), 0);
        assert_eq!(write(2), 0);
        assert_eq!(write(3), WRITE_WOULD_BLOCK);
        // 队列在写满与登记之间已经腾出空间，不能依赖下一次出队唤醒。
        assert_eq!(read(&mut stream), [1]);
        assert_eq!(watch(), 0);
        assert_eq!(write(3), 0);
        assert!(rx.try_recv().is_err());

        for byte in [4, 6] {
            assert_eq!(write(byte), WRITE_WOULD_BLOCK);
            assert_eq!(watch(), WRITE_WOULD_BLOCK);
            assert_eq!(watch(), WRITE_WOULD_BLOCK);
            assert_eq!(read(&mut stream), [byte - 2]);
            assert_eq!(read(&mut stream), [byte - 1]);
            assert_eq!(
                rx.try_recv().unwrap(),
                (id, EventKind::Writable as u8, 0, 0)
            );
            assert!(rx.try_recv().is_err());
            assert_eq!(write(byte), 0);
            assert_eq!(write(byte + 1), 0);
        }
        fluxdo_net_request_finish(id);
        assert_eq!(watch(), -1);
        assert_eq!(read(&mut stream), [6]);
        assert_eq!(read(&mut stream), [7]);
        assert!(stream.next().now_or_never().unwrap().is_none());
        assert!(rx.try_recv().is_err());
        requests().remove(&id);
        fluxdo_net_unregister_event_host(host);
    }

    #[test]
    fn upload_writable_waits_for_the_entire_retry_and_rechecks_on_registration() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        let (tx, rx) = std::sync::mpsc::channel();
        let host = register_event_port(move |_, kind, _, _| tx.send(kind).is_ok());
        let batch = RequestBatch::default();
        let events = batch.events(1, host_callbacks()[&host].clone());
        let (writer, reader) = upload::channel(upload::MAX_CHUNKS);
        let mut stream = reader.into_stream(events);
        let write = |len| writer.enqueue(&batch.counters, len, || Some(vec![7; len]));
        let mut read = || stream.next().now_or_never().unwrap().unwrap().len();
        // 条数远未用完，只有字节额度耗尽。
        assert_eq!(write(1024), 0);
        assert_eq!(write(MAX_UPLOAD_CHUNK - 1024), 0);
        for _ in 0..7 {
            assert_eq!(write(MAX_UPLOAD_CHUNK), 0);
        }
        assert_eq!(write(MAX_UPLOAD_CHUNK), WRITE_WOULD_BLOCK);
        assert_eq!(writer.watch_writable(), WRITE_WOULD_BLOCK);
        assert_eq!(read(), 1024);
        assert!(rx.try_recv().is_err());
        assert_eq!(writer.watch_writable(), WRITE_WOULD_BLOCK);
        assert_eq!(read(), MAX_UPLOAD_CHUNK - 1024);
        assert_eq!(rx.try_recv().unwrap(), EventKind::Writable as u8);
        assert_eq!(write(MAX_UPLOAD_CHUNK), 0);

        // 写满后先出队再登记，宿主可立即重试，不投递迟到的通知。
        assert_eq!(write(4096), WRITE_WOULD_BLOCK);
        assert_eq!(read(), MAX_UPLOAD_CHUNK);
        assert_eq!(writer.watch_writable(), 0);
        assert_eq!(write(4096), 0);
        assert_eq!(read(), MAX_UPLOAD_CHUNK);
        assert!(rx.try_recv().is_err());
        drop(stream);
        assert_eq!(batch.metrics().queued_upload_bytes, 0);
        fluxdo_net_unregister_event_host(host);
    }

    #[test]
    fn upload_watch_rejects_closed_cancelled_and_unknown_requests() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        let (id, _) = insert_test_request(0);
        let (writer, reader) = upload::channel(1);
        requests().get_mut(&id).unwrap().body = Some(writer);
        drop(reader);
        assert_eq!(fluxdo_net_request_watch_writable(id), -1);
        let (writer, _reader) = upload::channel(1);
        requests().get_mut(&id).unwrap().body = Some(writer);
        fluxdo_net_request_cancel(id);
        assert_eq!(fluxdo_net_request_watch_writable(id), -1);
        requests().remove(&id);
        assert_eq!(fluxdo_net_request_watch_writable(id), -1);
    }

    #[test]
    fn upload_fill_is_synchronous_and_only_publishes_complete_chunks() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        static CALLS: AtomicU64 = AtomicU64::new(0);
        static EXPECTED_THREAD: std::sync::OnceLock<std::thread::ThreadId> =
            std::sync::OnceLock::new();

        unsafe extern "C" fn fill(ptr: *mut u8, len: usize) -> usize {
            CALLS.fetch_add(1, Ordering::Relaxed);
            // 不在 C 回调里断言，失败通过短写返回给测试线程。
            if EXPECTED_THREAD.get() != Some(&std::thread::current().id())
                || REQUESTS.try_lock().is_none()
            {
                return 0;
            }
            unsafe { ptr.write_bytes(0xa5, len) };
            len
        }
        unsafe extern "C" fn partial(ptr: *mut u8, _: usize) -> usize {
            unsafe { ptr.write(0x99) };
            1
        }

        EXPECTED_THREAD.set(std::thread::current().id()).unwrap();
        let (id, _) = insert_test_request(0);
        let (writer, reader) = upload::channel(1);
        let events = REQUESTS.lock().events(id, Arc::new(HostCallback::new()));
        let counters = events.counters.clone();
        let mut stream = reader.into_stream(events);
        requests().get_mut(&id).unwrap().body = Some(writer);
        let write = |len| unsafe { fluxdo_net_request_write_from(id, len, Some(fill)) };

        assert_eq!(write(0), 0);
        assert_eq!(write(MAX_UPLOAD_CHUNK + 1), WRITE_FILL_FAILED);
        let oversized = vec![1; MAX_UPLOAD_CHUNK + 1];
        assert_eq!(
            unsafe { fluxdo_net_request_write(id, oversized.as_ptr(), oversized.len()) },
            WRITE_FILL_FAILED
        );
        assert_eq!(
            unsafe { fluxdo_net_request_write_from(id, 2, None) },
            WRITE_FILL_FAILED
        );
        assert_eq!(
            unsafe { fluxdo_net_request_write_from(id, 2, Some(partial)) },
            WRITE_FILL_FAILED
        );
        assert_eq!(counters.snapshot(0).queued_upload_bytes, 0);
        assert_eq!(CALLS.load(Ordering::Relaxed), 0);
        assert_eq!(write(MAX_UPLOAD_CHUNK), 0);
        assert_eq!(write(7), WRITE_WOULD_BLOCK);
        assert_eq!(CALLS.load(Ordering::Relaxed), 1);
        assert_eq!(
            counters.snapshot(0).queued_upload_bytes,
            MAX_UPLOAD_CHUNK as u64
        );
        assert_eq!(
            stream.next().now_or_never().unwrap().unwrap(),
            vec![0xa5; MAX_UPLOAD_CHUNK]
        );
        assert_eq!(counters.snapshot(0).queued_upload_bytes, 0);
        assert_eq!(write(7), 0);
        assert_eq!(stream.next().now_or_never().unwrap().unwrap(), [0xa5; 7]);
        fluxdo_net_request_cancel(id);
        assert_eq!(write(7), -1);
        requests().remove(&id);
        assert_eq!(write(7), -1);
        assert_eq!(CALLS.load(Ordering::Relaxed), 2);
    }

    #[test]
    fn upload_backpressure_does_not_copy_until_capacity_is_available() {
        let (tx, rx) = upload::channel(1);
        let events = RequestBatch::default().events(1, Arc::new(HostCallback::new()));
        let mut rx = rx.into_stream(events);
        let counters = Arc::new(Counters::default());
        assert_eq!(tx.enqueue(&counters, 1, || Some(vec![1])), 0);
        let copies = std::cell::Cell::new(0);
        for _ in 0..100 {
            assert_eq!(
                tx.enqueue(&counters, MAX_UPLOAD_CHUNK, || {
                    copies.set(copies.get() + 1);
                    Some(vec![2; MAX_UPLOAD_CHUNK])
                }),
                WRITE_WOULD_BLOCK
            );
        }
        assert_eq!(copies.get(), 0);
        let metrics = counters.snapshot(0);
        assert_eq!(metrics.upload_would_block, 100);
        assert_eq!(metrics.queued_upload_bytes, 1);
        assert_eq!(rx.next().now_or_never().unwrap().unwrap(), vec![1]);
        assert_eq!(counters.snapshot(0).queued_upload_bytes, 0);
        assert_eq!(
            tx.enqueue(&counters, 1, || {
                copies.set(copies.get() + 1);
                Some(vec![2])
            }),
            0
        );
        assert_eq!(copies.get(), 1);
        assert_eq!(rx.next().now_or_never().unwrap().unwrap(), vec![2]);
        assert_eq!(tx.enqueue(&counters, 8192, || Some(vec![3; 8192])), 0);
        assert_eq!(counters.snapshot(0).queued_upload_bytes, 8192);
        drop(rx);
        let metrics = counters.snapshot(0);
        assert_eq!(metrics.queued_upload_bytes, 0);
        assert_eq!(metrics.peak_queued_upload_bytes, 8192);
        assert_eq!(
            tx.enqueue(&counters, 1, || panic!("队列关闭后禁止填充")),
            -1
        );
    }

    #[test]
    fn request_meta_defaults_to_no_body_and_no_headers() {
        let meta: RequestMeta =
            serde_json::from_str(r#"{"method":"GET","url":"https://linux.do/"}"#).unwrap();
        assert_eq!(meta.method, "GET");
        assert!(meta.headers.is_empty());
        assert!(!meta.has_body);
    }

    #[test]
    fn error_payload_carries_stable_kind() {
        let payload = serde_json::json!({
            "kind": NetError::Timeout.kind(),
            "message": NetError::Timeout.to_string(),
        });
        assert_eq!(payload["kind"], "timeout");
    }

    #[test]
    fn host_generation_rejects_stale_init_after_detach_and_sync_dns_clear_reflects_immediately() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();

        let gen_before = network_status_snapshot().0;
        let cfg = CString::new(format!(
            r#"{{"_host_generation":{gen_before},"enable_doh":false}}"#
        ))
        .unwrap();
        let port = unsafe { fluxdo_net_ensure_init(cfg.as_ptr()) };
        assert!(port > 0);
        assert_eq!(network_status_snapshot().0, gen_before);

        // 同步调用重置连接与重置网络状态均在裸线程直接返回且无 panic。
        fluxdo_net_reset_connections();
        fluxdo_net_reset_network_state();

        // 写入 DNS 缓存后同步调用 fluxdo_net_clear_dns_cache，紧接着读取统计立即可见清零。
        let resolver = runtime()
            .block_on(DnsResolver::shared(
                "https://127.0.0.1/dns-query",
                None,
                false,
                None,
                None,
            ))
            .unwrap();
        resolver.record_host_success("ffi-sync-clear.test", "192.0.2.55".parse().unwrap());
        let before = DnsResolver::shared_cache_snapshot_sync(true);
        assert!(before.stats.preferred_ip_count >= 1);

        fluxdo_net_clear_dns_cache();
        let after = DnsResolver::shared_cache_snapshot_sync(true);
        assert_eq!(after.stats.preferred_ip_count, 0);
        assert!(after.records.is_empty());
        drop(resolver);

        // detach_host 推进 host_generation 后，携带旧代际的 init/ensure_init 绝不能复活旧核心。
        fluxdo_net_detach_host();
        let gen_after = network_status_snapshot().0;
        assert!(gen_after > gen_before);
        assert!(network_status_snapshot().1.is_none());

        let stale_port = unsafe { fluxdo_net_init(cfg.as_ptr()) };
        assert_eq!(stale_port, CONTROL_STALE_HOST_GENERATION);
        let stale_ensure = unsafe { fluxdo_net_ensure_init(cfg.as_ptr()) };
        assert_eq!(stale_ensure, CONTROL_STALE_HOST_GENERATION);
        assert!(network_status_snapshot().1.is_none());

        // 新宿主代际可以正常启动并关闭。
        let fresh_cfg = CString::new(format!(
            r#"{{"_host_generation":{gen_after},"enable_doh":false}}"#
        ))
        .unwrap();
        let fresh_port = unsafe { fluxdo_net_ensure_init(fresh_cfg.as_ptr()) };
        assert!(fresh_port > 0);
        fluxdo_net_detach_host();
    }

    #[test]
    fn stale_shutdown_if_generation_behind_barrier_never_closes_new_core_after_detach() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        let g1 = fluxdo_net_host_generation();
        assert!(g1 >= 1, "无锁轻量控制指令应直接返回正宿主代际");

        let cfg_g1 =
            CString::new(format!(r#"{{"_host_generation":{g1},"enable_doh":false}}"#)).unwrap();
        let port1 = unsafe { fluxdo_net_ensure_init(cfg_g1.as_ptr()) };
        assert!(port1 > 0);

        // 在旧 shutdown_if_generation(g1) 进入 LIFECYCLE_LOCK 前用屏障暂停它。
        let entered = Arc::new(std::sync::Barrier::new(2));
        let release = Arc::new(std::sync::Barrier::new(2));
        {
            let entered = entered.clone();
            let release = release.clone();
            *TEST_BEFORE_CONDITIONAL_SHUTDOWN_LOCK.lock() = Some(Arc::new(move || {
                entered.wait();
                release.wait();
            }));
        }

        let stale_shutdown = std::thread::spawn(move || fluxdo_net_shutdown_if_generation(g1));

        // 等旧关停刚好卡在进入 LIFECYCLE_LOCK 之前，随后清掉测试钩子。
        entered.wait();
        *TEST_BEFORE_CONDITIONAL_SHUTDOWN_LOCK.lock() = None;

        // 此时发生原生 detach_host（推进至 g2）并启动新宿主的核心。
        fluxdo_net_detach_host();
        let g2 = fluxdo_net_host_generation();
        assert_ne!(g2, g1);
        assert!(g2 >= 1);
        let cfg_g2 =
            CString::new(format!(r#"{{"_host_generation":{g2},"enable_doh":false}}"#)).unwrap();
        let port2 = unsafe { fluxdo_net_ensure_init(cfg_g2.as_ptr()) };
        assert!(port2 > 0);

        // 放行迟到的旧关停：必须返回 -2 且绝不伤及新宿主核心。
        release.wait();
        let stale_code = stale_shutdown.join().unwrap();
        assert_eq!(stale_code, CONTROL_STALE_HOST_GENERATION);

        // 校验新核心状态仍为运行中、原监听端口仍可 TCP 连接，且新请求正常走完 200 OK。
        let (generation, status) = network_status_snapshot();
        assert_eq!(
            status.expect("新核心应在运行").status.port,
            Some(port2 as u16)
        );
        assert_eq!(generation, g2);
        assert!(
            std::net::TcpStream::connect(("127.0.0.1", port2 as u16)).is_ok(),
            "旧代际关停后新宿主监听端口必须依然存活"
        );

        let core_after = CORE.lock().clone().expect("新核心必须仍在 CORE 槽中");
        let response_status = runtime().block_on(async move {
            use tokio::io::{AsyncReadExt, AsyncWriteExt};
            let upstream = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let upstream_port = upstream.local_addr().unwrap().port();
            let server = tokio::spawn(async move {
                let (mut socket, _) = upstream.accept().await.unwrap();
                let mut buf = [0u8; 512];
                let _ = socket.read(&mut buf).await;
                let _ = socket
                    .write_all(
                        b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok",
                    )
                    .await;
            });
            let req = rama::http::Request::builder()
                .method("GET")
                .uri(format!("http://127.0.0.1:{upstream_port}/ping"))
                .body(rama::http::Body::empty())
                .unwrap();
            let resp = core_after.client().send(req, None, None).await.unwrap();
            let status = resp.status().as_u16();
            let _ = server.await;
            status
        });
        assert_eq!(response_status, 200);

        assert_eq!(fluxdo_net_shutdown_if_generation(g2), 0);
        assert!(CORE.lock().is_none());
    }

    #[test]
    fn host_control_is_typed_and_invalid_commands_do_not_change_the_core() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        fluxdo_net_detach_host();
        let generation = fluxdo_net_host_generation();
        assert!(generation > 0);
        assert_eq!(network_status_snapshot().0, generation);
        assert!(CORE.lock().is_none());

        // 控制载荷不得作为默认配置启动。代际字段损坏时不能当作未指定代际。
        for invalid in [
            r#"{"_control_op":"host_generation"}"#,
            r#"{"_host_generation":null}"#,
            r#"{"_host_generation":"1"}"#,
            r#"{"_host_generation":0}"#,
            r#"{"_host_generation":-1}"#,
        ] {
            let config = CString::new(invalid).unwrap();
            assert_eq!(unsafe { fluxdo_net_init(config.as_ptr()) }, -1);
            assert_eq!(unsafe { fluxdo_net_ensure_init(config.as_ptr()) }, -1);
            assert!(CORE.lock().is_none());
        }

        let config = CString::new(r#"{"bind_port":0,"enable_doh":false}"#).unwrap();
        assert!(unsafe { fluxdo_net_init(config.as_ptr()) } > 0);
        let original = CORE.lock().clone().unwrap();
        let command = CString::new(format!(
            r#"{{"_control_op":"shutdown_if_generation","_host_generation":{generation}}}"#
        ))
        .unwrap();
        assert_eq!(unsafe { fluxdo_net_ensure_init(command.as_ptr()) }, -1);
        assert_eq!(fluxdo_net_shutdown_if_generation(0), -1);
        assert_eq!(fluxdo_net_shutdown_if_generation(u64::MAX), -1);
        assert_eq!(
            fluxdo_net_shutdown_if_generation(generation ^ (1 << 32)),
            CONTROL_STALE_HOST_GENERATION
        );
        assert!(Arc::ptr_eq(&original, CORE.lock().as_ref().unwrap()));
        assert_eq!(fluxdo_net_shutdown_if_generation(generation), 0);
        assert_eq!(fluxdo_net_shutdown_if_generation(generation), 0);
        assert_eq!(fluxdo_net_host_generation(), generation);
        assert!(CORE.lock().is_none());
    }

    #[test]
    fn shutdown_listener_release_barrier_prevents_same_port_addr_in_use_on_reinit() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        let host_gen = fluxdo_net_host_generation();
        assert!(host_gen >= 1);

        // 先启动第一个核心取得固定本地端口。
        let cfg1 = CString::new(format!(
            r#"{{"_host_generation":{host_gen},"enable_doh":false,"bind_port":0}}"#
        ))
        .unwrap();
        let fixed_port = unsafe { fluxdo_net_ensure_init(cfg1.as_ptr()) };
        assert!(fixed_port > 0);

        // 用屏障把合法关停暂停在「已摘走 CORE 并释放 LIFECYCLE_LOCK、尚未释放监听 socket」之前。
        let entered = Arc::new(std::sync::Barrier::new(2));
        let release = Arc::new(std::sync::Barrier::new(2));
        {
            let entered = entered.clone();
            let release = release.clone();
            *TEST_BEFORE_STOP_LISTENER.lock() = Some(Arc::new(move || {
                entered.wait();
                release.wait();
            }));
        }

        let shutdown_thread =
            std::thread::spawn(move || fluxdo_net_shutdown_if_generation(host_gen));

        // 确认旧合法关停已摘走 CORE 并停在释放监听 socket 之前，随后清掉钩子。
        entered.wait();
        *TEST_BEFORE_STOP_LISTENER.lock() = None;
        assert!(CORE.lock().is_none());

        // 并发以同一固定端口启动新核心：必须等待旧监听 socket 释放，绝不能撞 AddrInUse 失败！
        let reinit_done = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let reinit_thread = std::thread::spawn({
            let reinit_done = reinit_done.clone();
            move || {
                let cfg_same_port = CString::new(format!(
                    r#"{{"_host_generation":{host_gen},"enable_doh":false,"bind_port":{fixed_port}}}"#
                ))
                .unwrap();
                let port = unsafe { fluxdo_net_ensure_init(cfg_same_port.as_ptr()) };
                reinit_done.store(true, Ordering::Release);
                port
            }
        });

        // 放行旧关停前，新核心应处于等待监听释放屏障状态（而非立即报 -1）。
        std::thread::sleep(Duration::from_millis(50));
        assert!(
            !reinit_done.load(Ordering::Acquire),
            "旧监听未释放前新启动必须等待释放屏障，不能提前撞 AddrInUse 返回"
        );

        // 放行旧关停释放监听 socket -> 新核心立即同端口启动成功！
        release.wait();
        assert_eq!(shutdown_thread.join().unwrap(), 0);
        let rebound_port = reinit_thread.join().unwrap();
        assert_eq!(
            rebound_port, fixed_port,
            "新核心必须在等待旧监听释放后成功以同一固定端口启动"
        );
        assert!(
            std::net::TcpStream::connect(("127.0.0.1", rebound_port as u16)).is_ok(),
            "同端口重启后的新核心必须可正常建连"
        );

        fluxdo_net_shutdown();
        assert!(CORE.lock().is_none());
    }

    #[test]
    fn stopped_core_network_switch_resets_shared_lru_resolver_transport_and_routes_while_keeping_ttl_dns()
     {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        let doh_server = "https://127.0.0.1:9443/stopped-switch-test";
        let cfg = CString::new(format!(
            r#"{{"enable_doh":true,"doh_server":"{doh_server}"}}"#
        ))
        .unwrap();
        let port1 = unsafe { fluxdo_net_ensure_init(cfg.as_ptr()) };
        assert!(port1 > 0);

        // 取得与当前运行核心共享的 DnsResolver，写入有效 TTL DNS 答案与旧网络路由记忆，
        // 然后释放本测试持有的强引用，只保留 Weak 句柄以验证纯 LRU 存活场景。
        let (weak_resolver, route_gen_before) = runtime().block_on(async {
            let resolver = DnsResolver::shared_with_policy(
                doh_server,
                None,
                false,
                None,
                None,
                crate::ech_dns_policy::EchDnsPolicy::default(),
            )
            .await
            .unwrap();
            let ip: std::net::IpAddr = "192.0.2.88".parse().unwrap();
            resolver.test_seed_ip_answer(
                "stopped-switch.example",
                vec![ip],
                Duration::from_secs(120),
            );
            resolver.record_host_preference("stopped-switch.example", ip, Duration::from_secs(120));
            resolver.record_ip_rtt(ip, Duration::from_millis(12));
            let route_gen = resolver.route_generation();
            let weak = Arc::downgrade(&resolver);
            (weak, route_gen)
        });

        // 停机：CORE 置 None，此时该解析器仅被 SHARED_RESOLVERS 的强引用 LRU 持有！
        fluxdo_net_shutdown();
        assert!(CORE.lock().is_none());
        assert!(
            weak_resolver.upgrade().is_some(),
            "Core 停止后共享解析器仍应保留在 SHARED_RESOLVERS LRU 中"
        );

        // 停机期间发生切网重置：即使 CORE == None 也必须清理 LRU 中解析器的传输与路由，
        // 同时按 TTL 保留有效 DNS 答案！
        fluxdo_net_reset_network_state();

        // 同配置重启核心：应继续复用该共享解析器，但旧网络路由记忆已清且有效 DNS 答案仍在。
        let port2 = unsafe { fluxdo_net_ensure_init(cfg.as_ptr()) };
        assert!(port2 > 0);
        runtime().block_on(async {
            let reused = DnsResolver::shared_with_policy(
                doh_server,
                None,
                false,
                None,
                None,
                crate::ech_dns_policy::EchDnsPolicy::default(),
            )
            .await
            .unwrap();
            let original = weak_resolver.upgrade().expect("LRU 中共享解析器仍存活");
            assert!(
                Arc::ptr_eq(&reused, &original),
                "同配置重启应复用原共享解析器"
            );
            assert!(
                reused.route_generation() > route_gen_before,
                "停机期间切网重置必须推进共享 LRU 解析器的 route_generation"
            );
            assert!(
                reused.preferred_host_ip("stopped-switch.example").is_none(),
                "停机期间切网重置必须清空旧网络首选 IP"
            );
            assert_eq!(
                reused.cache_stats().ip_rtt_count,
                0,
                "停机期间切网重置必须清空旧网络 RTT 记录"
            );
            let addrs = reused.lookup_ip("stopped-switch.example").await.unwrap();
            assert_eq!(
                addrs,
                vec!["192.0.2.88".parse::<std::net::IpAddr>().unwrap()],
                "停机期间切网重置不得清空仍在 TTL 内的有效 DNS 答案"
            );
        });

        fluxdo_net_shutdown();
        assert!(CORE.lock().is_none());
    }

    #[test]
    fn stopping_core_guard_unwind_releases_listener_cleans_pending_and_allows_same_port_rebind() {
        let _host = crate::host_callback::TEST_HOST_LOCK.lock();
        let host_gen = fluxdo_net_host_generation();
        assert!(host_gen >= 1);

        // 启动核心取得固定端口。
        let cfg1 = CString::new(format!(
            r#"{{"_host_generation":{host_gen},"enable_doh":false,"bind_port":0}}"#
        ))
        .unwrap();
        let fixed_port = unsafe { fluxdo_net_ensure_init(cfg1.as_ptr()) };
        assert!(fixed_port > 0);

        let (_, cancelled) = insert_test_request(0);
        // 注入监听释放 150ms 延迟与停机前 panic，在独立裸 OS 线程（无 Tokio 上下文！）触发 unwind：
        // 验证 Drop 在 Tokio runtime 内真正构造定时器并完整等待监听释放（耗时 >= 120ms），
        // 绝不因在裸线程求值 tokio::time::timeout 而提前 panic 跳过等待！
        *crate::listener::TEST_DELAY_BEFORE_DROP_LISTENER.lock() = Some(Duration::from_millis(150));
        *TEST_BEFORE_STOP_LISTENER.lock() = Some(Arc::new(|| {
            panic!("injected stop_blocking unwind");
        }));

        let (code, elapsed) = std::thread::spawn(move || {
            assert!(
                tokio::runtime::Handle::try_current().is_err(),
                "必须在无 Tokio 上下文的裸 OS 线程执行 unwind 回归验证"
            );
            let started = std::time::Instant::now();
            let code = fluxdo_net_shutdown_if_generation(host_gen);
            (code, started.elapsed())
        })
        .join()
        .unwrap();

        *TEST_BEFORE_STOP_LISTENER.lock() = None;
        *crate::listener::TEST_DELAY_BEFORE_DROP_LISTENER.lock() = None;

        assert_eq!(code, -1, "FFI catch_unwind 应捕获内部 panic 返回 -1");
        assert!(
            cancelled.is_cancelled(),
            "停监听发生异常也必须取消已摘出的请求"
        );
        assert!(
            elapsed >= Duration::from_millis(120),
            "裸线程 unwind Drop 必须真正等待监听释放完成而非提前 panic 跳过，实际耗时: {elapsed:?}"
        );
        assert!(CORE.lock().is_none());
        assert!(
            PENDING_STOP_CORES.lock().is_empty(),
            "异常 unwind 后绝不可在 PENDING_STOP_CORES 中遗留悬挂登记项"
        );

        // 立即以同一固定端口重新启动核心：绝不能永久挂死或撞 AddrInUse！
        let cfg_rebind = CString::new(format!(
            r#"{{"_host_generation":{host_gen},"enable_doh":false,"bind_port":{fixed_port}}}"#
        ))
        .unwrap();
        let rebound = unsafe { fluxdo_net_ensure_init(cfg_rebind.as_ptr()) };
        assert_eq!(
            rebound, fixed_port,
            "unwind 清理后必须立即支持以同一固定端口重新启动核心"
        );
        assert!(
            std::net::TcpStream::connect(("127.0.0.1", rebound as u16)).is_ok(),
            "重绑后的新核心监听必须正常工作"
        );

        fluxdo_net_shutdown();
        assert!(CORE.lock().is_none());
    }
}
