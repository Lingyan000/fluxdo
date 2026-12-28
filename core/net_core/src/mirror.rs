//! WebView 流量镜像：按已采集的握手与 HTTP/2 初始帧、伪头顺序配置上游。
//! 这不代表完整 HPACK、HEADERS 优先级或 QUIC/H3 已获逐字复现。
//!
//! 流程：窥探 WebView 的 ClientHello → [`browser_tls::build`] 生成上游配置 →
//! rama `TlsMitmRelay::handshake` 用传入的上游配置建立两侧 TLS（入站证书由应用 CA 签发）→
//! rama `HttpMitmRelay` 转发请求，并镜像 HTTP/2 初始 SETTINGS、早期帧与伪头顺序。
//! 同时把最近一次 WebView 握手存为模板，供网关（dio）回放。

use std::{
    collections::HashMap,
    hash::{Hash, Hasher},
    io::{self, Write},
    panic::{AssertUnwindSafe, catch_unwind},
    path::{Path, PathBuf},
    pin::Pin,
    sync::{
        Arc, OnceLock,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
    task::{Context, Poll},
    time::{Duration, Instant},
};

use parking_lot::{Condvar, Mutex, RwLock};
use rama::{
    Layer, Service, ServiceInput,
    extensions::ExtensionsRef,
    http::{
        HeaderMap, HeaderValue, Method, Request, Response, StatusCode, Version, header,
        headers::{Connection, HeaderMapExt, Upgrade},
        io::upgrade::Upgraded,
        layer::upgrade::mitm::HttpUpgradeMitmRelayLayer,
        matcher::UpgradeTokenMatcher,
        proto::ext::Protocol,
        proto::h2::{
            PseudoHeaderOrder,
            frame::{EarlyFrame, EarlyFrameCapture, StreamDependency},
        },
        proxy::mitm::{DefaultErrorResponse, HttpMitmRelay},
    },
    io::{BridgeIo, Io},
    layer::{ArcLayer, ConsumeErrLayer, MapOutputLayer},
    matcher::{Matcher, match_fn, service::MatcherServicePair},
    net::{
        address::{Host, HostWithPort},
        client::ConnectorTarget,
    },
    rt::Executor,
    service::service_fn,
    tls::{
        SecureTransport,
        boring::{
            proxy::{
                HandshakeRelayClassification, TlsMitmRelay, TlsMitmRelayErrorDirection,
                TlsMitmRelayErrorKind,
                cert_issuer::{CachedBoringMitmCertIssuer, InMemoryBoringMitmCertIssuer},
            },
        },
        client::{ClientHello, ClientHelloExtension, ECHClientHello},
        server::peek_client_hello_from_input,
    },
};
use serde::{Deserialize, Serialize};
use tokio::io::{AsyncRead, AsyncWrite, AsyncWriteExt, ReadBuf};
use tokio::sync::watch;
use tracing::{debug, info, warn};

use crate::BoxStream;
use crate::browser_tls;
use crate::diagnostics::{SnapshotDetails, SnapshotScope};
use crate::egress::{EGRESS_TLS_TIMEOUT, EgressConnector, HandshakeFailure};
use crate::error::{NetError, Result};

/// 等待 WebView 发出 ClientHello 的上限。
const PEEK_TIMEOUT: Duration = Duration::from_secs(10);
/// 模板写盘的最小间隔（首次齐全时立即写）。
const PERSIST_INTERVAL: Duration = Duration::from_secs(60);

static CACHE_REVISION: OnceLock<String> = OnceLock::new();
static NEXT_TMP_FILE_ID: AtomicU64 = AtomicU64::new(1);

/// 模板格式、回放策略或依赖变化时淘汰旧缓存；不把应用版本当网络后端版本。
pub fn cache_revision() -> String {
    cache_revision_str().to_owned()
}

pub(crate) fn cache_revision_str() -> &'static str {
    CACHE_REVISION.get_or_init(|| {
        let mut hash = 0xcbf29ce484222325u64;
        for byte in include_bytes!("../../Cargo.lock") {
            hash = (hash ^ u64::from(*byte)).wrapping_mul(0x100000001b3);
        }
        format!("6:{hash:016x}")
    })
}

/// 运行期来源不写入采样文件，避免把预置误标为用户的真实采样。
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum TemplateSource {
    #[default]
    Sampled,
    Cached,
    Builtin(&'static str),
}
impl TemplateSource {
    pub fn name(self) -> &'static str {
        match self {
            Self::Sampled => "sampled",
            Self::Cached => "cached",
            Self::Builtin(_) => "builtin",
        }
    }
    pub fn id(self) -> Option<&'static str> {
        match self {
            Self::Builtin(id) => Some(id),
            _ => None,
        }
    }
}

/// 一份可回放的 WebView 指纹模板。
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct H2FetchPriority {
    /// None 是实际观察到未设置 PRIORITY；外层 None 则表示尚未采集。
    pub dependency: Option<StreamDependency>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FingerprintTemplate {
    #[serde(skip)]
    pub source: TemplateSource,
    /// TLS ClientHello
    pub hello: ClientHello,
    /// HTTP/2 早期帧（初始 SETTINGS、WINDOW_UPDATE、PRIORITY 等，按发送顺序）
    pub early_frames: EarlyFrameCapture,
    /// HTTP/2 伪头顺序
    pub pseudo_order: PseudoHeaderOrder,
    /// 已确认用途的 fetch 请求头名顺序，小写；旧 WebKit 可以没有 Fetch Metadata。
    pub fetch_header_order: Vec<String>,
    /// fetch 类请求的 Accept-Encoding
    pub accept_encoding: Option<String>,
    /// fetch 类请求的 Accept-Language；旧缓存缺省为 None
    #[serde(default)]
    pub accept_language: Option<String>,
    /// 采样时 WebView 的 User-Agent（WebView 升级后 UA 变化，宿主据此决定重采）
    #[serde(default)]
    pub user_agent: Option<String>,
    /// 至少两次同能力握手观察到的扩展顺序策略；旧缓存缺省为未校准。
    #[serde(default)]
    pub tls_permute_extensions: Option<bool>,
    /// fetch 实际发送的低熵 Client Hints；Some([]) 表示浏览器没有发送。
    #[serde(default)]
    pub low_entropy_client_hints: Option<Vec<(String, String)>>,
    /// 宿主实际系统版本身份，不从 UA 推导；旧缓存缺失时由宿主身份校验淘汰。
    #[serde(default)]
    pub runtime_identity: Option<String>,
    #[serde(default)]
    pub cache_revision: Option<String>,
    #[serde(default)]
    pub fetch_h2_priority: Option<H2FetchPriority>,
    #[serde(default)]
    pub hpack_indexing: Option<std::collections::BTreeMap<String, bool>>,
    /// 模板版本：握手变化时递增，回放连接池据此淘汰旧指纹的连接
    #[serde(skip)]
    pub generation: u64,
}

/// 不可变的已准备模板快照：在发布时一次性计算连接身份与校准标记，
/// 请求热路径仅 `Arc::clone`，避免逐请求深拷贝模板与重复序列化计算连接身份。
#[derive(Debug)]
pub struct PreparedTemplate {
    pub template: FingerprintTemplate,
    pub connection_identity: u64,
    pub calibrated: bool,
}

impl PreparedTemplate {
    pub fn new(template: FingerprintTemplate) -> Self {
        let connection_identity = template.connection_identity();
        let calibrated = template.is_calibrated();
        Self {
            template,
            connection_identity,
            calibrated,
        }
    }

    pub(crate) fn connection_identity(&self) -> u64 {
        self.connection_identity
    }

    pub(crate) fn is_calibrated(&self) -> bool {
        self.calibrated
    }
}

impl std::ops::Deref for PreparedTemplate {
    type Target = FingerprintTemplate;

    fn deref(&self) -> &Self::Target {
        &self.template
    }
}

#[derive(Default)]
struct PublishedSnapshots {
    /// 实际用于业务回放的模板（手选预置 > 冷启动重新校准期缓存 > 采样模板 > 平台预置）。
    effective: Option<Arc<PreparedTemplate>>,
    /// 当前真实采样/缓存加载模板（不含预置回退），供状态诊断与持久化判定使用。
    captured: Option<Arc<PreparedTemplate>>,
}

struct TemplateMutableState {
    source: TemplateSource,
    hello: Option<ClientHello>,
    h2: Option<(EarlyFrameCapture, PseudoHeaderOrder)>,
    h2_signature: Option<Vec<u8>>,
    fetch: Option<(Vec<String>, Option<String>)>,
    accept_language: Option<String>,
    user_agent: Option<String>,
    tls_permute_extensions: Option<bool>,
    low_entropy_client_hints: Option<Vec<(String, String)>>,
    hello_hash: Option<u64>,
    generation: u64,
    /// 同一 TLS 能力下也可能有新旧 WebView 的并发连接。握手逐条编号，
    /// 只有身份变化才抬高下界，正常的同代并发请求仍然可以补齐采样。
    latest_hello_epoch: u64,
    first_valid_hello: u64,
    latest_ua_hello: u64,
    /// 在采样发布锁内单调分配的持久化序号，防止并发采样任务逆序入队覆盖新快照。
    persist_seq: u64,
    hello_observations: u64,
    cache_state: &'static str,
    fetch_h2_priority: Option<H2FetchPriority>,
    hpack_indexing: Option<std::collections::BTreeMap<String, bool>>,
    /// 每次发布更换缓存槽，旧读者即使较晚完成审计也不会写回新模板。
    audit: Option<Arc<OnceLock<SnapshotDetails>>>,
    /// 冷启动载入的缓存模板。本进程重新采样校准完成前，业务请求继续按它回放，
    /// 不用采样途中被清空的半成品——否则启动时的连接按半成品建立，校准完又得重连。
    revalidating: Option<Arc<PreparedTemplate>>,
}

impl TemplateMutableState {
    fn accepts_hello(&self, epoch: u64) -> bool {
        (self.first_valid_hello..=self.latest_hello_epoch).contains(&epoch)
    }

    /// 导航和 fetch 可能分属两个请求，旧 UA 的编码策略和提示不能补齐新导航。
    fn clear_request_sample(&mut self) {
        self.fetch = None;
        self.accept_language = None;
        self.low_entropy_client_hints = None;
        self.fetch_h2_priority = None;
        self.hpack_indexing = None;
    }
}

impl Default for TemplateMutableState {
    fn default() -> Self {
        Self {
            source: TemplateSource::Sampled,
            hello: None,
            h2: None,
            h2_signature: None,
            fetch: None,
            accept_language: None,
            user_agent: None,
            tls_permute_extensions: None,
            low_entropy_client_hints: None,
            hello_hash: None,
            generation: 0,
            latest_hello_epoch: 0,
            first_valid_hello: 0,
            latest_ua_hello: 0,
            persist_seq: 0,
            hello_observations: 0,
            cache_state: "missing",
            fetch_h2_priority: None,
            hpack_indexing: None,
            audit: None,
            revalidating: None,
        }
    }
}

#[derive(Default)]
struct PathWriterMeta {
    latest_instance_epoch: u64,
    last_written: (u64, u64),
}

/// 临时文件在提交前归写者所有，异常退出也不能留下半份模板。
struct UncommittedFile<'a>(Option<&'a Path>);

impl Drop for UncommittedFile<'_> {
    fn drop(&mut self) {
        if let Some(path) = self.0 {
            let _ = std::fs::remove_file(path);
        }
    }
}

enum PersistOutcome {
    Written,
    SkippedStale,
    Failed(io::Error),
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
enum PersistStatus {
    #[default]
    Idle,
    Written,
    SkippedStale,
    Failed(String),
}

#[derive(Clone, Debug)]
struct PersistCompletion {
    seq: u64,
    status: PersistStatus,
}

impl Default for PersistCompletion {
    fn default() -> Self {
        Self {
            seq: 0,
            status: PersistStatus::Idle,
        }
    }
}

#[cfg(test)]
type BeforeRenameHook = Arc<dyn Fn(&Path, &Path) -> io::Result<()> + Send + Sync>;
#[cfg(test)]
type BeforeCommitLockHook = Arc<dyn Fn() + Send + Sync>;

/// 每目标路径单写者：锁外序列化与写独占临时文件 → 持有 `commit_lock` 同一临界区内
/// 完成「最终 `(instance_epoch, write_seq)` 校验 + 原子 rename + 更新已写版本」，
/// 并与新实例 `for_path` 接管路径共用同一 `commit_lock`，彻底关闭检查与 rename 间竞态窗口。
struct PathWriter {
    path: PathBuf,
    commit_lock: Mutex<PathWriterMeta>,
    #[cfg(test)]
    before_commit_lock: Mutex<Option<BeforeCommitLockHook>>,
    #[cfg(test)]
    before_rename: Mutex<Option<BeforeRenameHook>>,
}

impl PathWriter {
    fn for_path(path: PathBuf) -> (Arc<Self>, u64) {
        static WRITERS: OnceLock<Mutex<HashMap<PathBuf, Arc<PathWriter>>>> = OnceLock::new();
        let writer = {
            let mut map = WRITERS.get_or_init(Default::default).lock();
            map.entry(path.clone())
                .or_insert_with(|| {
                    Arc::new(Self {
                        path,
                        commit_lock: Mutex::new(PathWriterMeta::default()),
                        #[cfg(test)]
                        before_commit_lock: Mutex::new(None),
                        #[cfg(test)]
                        before_rename: Mutex::new(None),
                    })
                })
                .clone()
        };
        let instance_epoch = {
            let mut meta = writer.commit_lock.lock();
            meta.latest_instance_epoch = meta.latest_instance_epoch.wrapping_add(1);
            meta.latest_instance_epoch
        };
        (writer, instance_epoch)
    }

    fn is_stale_locked(meta: &PathWriterMeta, instance_epoch: u64, write_seq: u64) -> bool {
        instance_epoch < meta.latest_instance_epoch
            || (instance_epoch, write_seq) <= meta.last_written
    }

    fn write_template(
        &self,
        instance_epoch: u64,
        write_seq: u64,
        prepared: &PreparedTemplate,
    ) -> PersistOutcome {
        // 序列化在任何锁外完成，绝不持采样锁或路径提交锁做 JSON 编码。
        let bytes = match serde_json::to_vec(&prepared.template) {
            Ok(bytes) => bytes,
            Err(error) => return PersistOutcome::Failed(io::Error::other(error)),
        };

        if Self::is_stale_locked(&self.commit_lock.lock(), instance_epoch, write_seq) {
            return PersistOutcome::SkippedStale;
        }

        let parent = self
            .path
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
            .unwrap_or_else(|| Path::new("."));
        if let Err(error) = std::fs::create_dir_all(parent) {
            return PersistOutcome::Failed(error);
        }

        let file_name = self
            .path
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("fingerprint_template.json");

        // 同目录独占创建临时文件（create_new），避免并发写者或重启实例互相覆写同一 .tmp 文件。
        let mut created = None;
        let mut last_err = None;
        for _ in 0..8 {
            let unique = NEXT_TMP_FILE_ID.fetch_add(1, Ordering::Relaxed);
            let candidate = parent.join(format!(
                ".{file_name}.{}.{unique}.tmp",
                std::process::id()
            ));
            let mut options = std::fs::OpenOptions::new();
            options.write(true).create_new(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::OpenOptionsExt;
                options.mode(0o600);
            }
            match options.open(&candidate) {
                Ok(file) => {
                    created = Some((candidate, file));
                    break;
                }
                Err(err) if err.kind() == io::ErrorKind::AlreadyExists => {
                    last_err = Some(err);
                    continue;
                }
                Err(err) => return PersistOutcome::Failed(err),
            }
        }
        let Some((tmp_path, file)) = created else {
            return PersistOutcome::Failed(
                last_err.unwrap_or_else(|| io::Error::other("failed to allocate temp file")),
            );
        };

        let mut cleanup = UncommittedFile(Some(&tmp_path));
        // 展开栈时先关闭文件再清理路径，兼容 Windows。
        let mut file = file;
        if let Err(error) = file.write_all(&bytes).and_then(|_| file.flush()) {
            return PersistOutcome::Failed(error);
        }
        drop(file);

        #[cfg(test)]
        {
            let hook = self.before_commit_lock.lock().clone();
            if let Some(hook) = hook {
                hook();
            }
        }

        // 持有 commit_lock 同一临界区内完成：最终代际核对 -> 原子 rename -> 更新已写版本。
        // 新实例 for_path 接管同一路径也必须拿 commit_lock，彻底消除校验与 rename 间窗口。
        let mut meta = self.commit_lock.lock();
        if Self::is_stale_locked(&meta, instance_epoch, write_seq) {
            return PersistOutcome::SkippedStale;
        }

        #[cfg(test)]
        {
            let hook = self.before_rename.lock().clone();
            if let Some(hook) = hook
                && let Err(error) = hook(&tmp_path, &self.path)
            {
                return PersistOutcome::Failed(error);
            }
        }

        match std::fs::rename(&tmp_path, &self.path) {
            Ok(()) => {
                cleanup.0 = None;
                if (instance_epoch, write_seq) > meta.last_written {
                    meta.last_written = (instance_epoch, write_seq);
                }
                PersistOutcome::Written
            }
            Err(error) => PersistOutcome::Failed(error),
        }
    }
}

#[derive(Default)]
struct PersistQueueState {
    pending: Option<(u64, Arc<PreparedTemplate>)>,
    running: bool,
    highest_enqueued_seq: u64,
    latest_finished_seq: u64,
    last_written_seq: u64,
    last_status: PersistStatus,
}

struct PersistRuntime {
    writer: Arc<PathWriter>,
    instance_epoch: u64,
    queue: Mutex<PersistQueueState>,
    done_condvar: Condvar,
    done_tx: watch::Sender<PersistCompletion>,
    last_persist: Mutex<Option<Instant>>,
}

/// 在交给运行时前就接管 running。未执行的阻塞任务被丢弃时也要唤醒两类等待者。
struct PersistWorker {
    persist: Arc<PersistRuntime>,
    active: bool,
}

impl Drop for PersistWorker {
    fn drop(&mut self) {
        if !self.active {
            return;
        }
        let mut queue = self.persist.queue.lock();
        queue.running = false;
        queue.pending = None;
        queue.latest_finished_seq = queue.highest_enqueued_seq;
        queue.last_status = PersistStatus::Failed("persist worker stopped".into());
        self.persist.done_condvar.notify_all();
        // 锁内发布失败，避免下一个写者的更新被旧序号覆盖。
        self.persist.done_tx.send_replace(PersistCompletion {
            seq: queue.latest_finished_seq,
            status: queue.last_status.clone(),
        });
    }
}

/// 宿主、镜像探针与诊断导出共用的采样快照。协议审计详情保留可扩展的键。
#[derive(serde::Serialize)]
pub struct TemplateStatus {
    pub ready: bool,
    pub source: Option<&'static str>,
    pub preset: Option<&'static str>,
    pub user_agent: Option<String>,
    pub tls_permute_extensions: Option<bool>,
    pub fetch_headers_sampled: bool,
    pub tls_observations: u64,
    pub needs_revalidation: bool,
    pub cache_state: &'static str,
    pub cache_revision: &'static str,
    pub runtime_identity: Option<String>,
    pub fetch_h2_priority_sampled: bool,
    pub system_proxy: bool,
    pub h3: crate::h3_template::CalibrationStatus,
    #[serde(flatten)]
    pub details: SnapshotDetails,
}

/// 最近一次镜像的 WebView 握手与 HTTP 层特征，作为网关（dio）回放的模板。
///
/// 配置了缓存路径时落盘，冷启动即可回放，不必等 WebView 再经过一次镜像。
pub struct FingerprintTemplates {
    pub h3: crate::h3_template::Templates,
    preset: Option<Arc<PreparedTemplate>>,
    pinned: bool,
    runtime_identity: Option<String>,
    /// 单把短锁保护全部采样态，避免并发读取拼接出跨代混合字段。
    state: Mutex<TemplateMutableState>,
    /// 读侧不可变快照：请求热路径仅 `Arc::clone`，零深拷贝与零连接身份重算。
    published: RwLock<PublishedSnapshots>,
    cache_path: Option<PathBuf>,
    persist: OnceLock<Arc<PersistRuntime>>,
    #[cfg(test)]
    test_h3_revision: Mutex<Option<u64>>,
}

impl Default for FingerprintTemplates {
    fn default() -> Self {
        Self {
            h3: crate::h3_template::Templates::default(),
            preset: None,
            pinned: false,
            runtime_identity: None,
            state: Mutex::new(TemplateMutableState::default()),
            published: RwLock::new(PublishedSnapshots::default()),
            cache_path: None,
            persist: OnceLock::new(),
            #[cfg(test)]
            test_h3_revision: Mutex::new(None),
        }
    }
}

/// 连接身份只比较稳定的浏览器能力，原始模板仍完整保留供新连接回放。
/// SNI、ECH 密文、会话票据、key share 公钥和 GREASE 值不代表浏览器升级。
pub(crate) fn profile_hash(hello: &ClientHello) -> u64 {
    let mut extensions: Vec<_> = hello
        .extensions()
        .iter()
        .filter_map(|ext| {
            // padding 是否出现取决于本次 ClientHello 长度，同一内核也会变化。
            if ext.id().is_grease() || matches!(u16::from(ext.id()), 21 | 41 | 44) {
                return None;
            }
            let mut ext = ext.clone();
            match &mut ext {
                ClientHelloExtension::ServerName(name) => *name = None,
                ClientHelloExtension::EncryptedClientHello(ech) => *ech = ECHClientHello::Inner,
                ClientHelloExtension::SupportedGroups(values) => values.retain(|v| !v.is_grease()),
                ClientHelloExtension::SupportedVersions(values) => {
                    values.retain(|v| !v.is_grease())
                }
                ClientHelloExtension::SignatureAlgorithms(values) => {
                    values.retain(|v| !v.is_grease())
                }
                ClientHelloExtension::Opaque { id, data } => match u16::from(*id) {
                    51 => {
                        // key_share: 保留组别和公钥长度，不把随机公钥计入连接身份。
                        let mut groups = Vec::new();
                        let mut offset = 2;
                        while offset + 4 <= data.len() {
                            let group = u16::from_be_bytes([data[offset], data[offset + 1]]);
                            let len =
                                u16::from_be_bytes([data[offset + 2], data[offset + 3]]) as usize;
                            if offset + 4 + len > data.len() {
                                break;
                            }
                            if !rama::tls::is_grease_u16(group) {
                                groups.extend_from_slice(&data[offset..offset + 4]);
                            }
                            offset += 4 + len;
                        }
                        *data = groups;
                    }
                    21 | 35 | 41 | 44 => data.clear(),
                    _ => {}
                },
                _ => {}
            }
            Some(ext)
        })
        .collect();
    // 能力身份与扩展顺序分开：所有内核均由独立握手观察顺序策略。
    // 否则非 Chromium 的顺序变化会被当成升级，清空 HTTP 采样而无法校准。
    extensions.sort_by_key(|ext| u16::from(ext.id()));
    let profile = ClientHello::new(
        hello.protocol_version(),
        hello
            .cipher_suites()
            .iter()
            .filter(|v| !v.is_grease())
            .copied()
            .collect(),
        hello.compression_algorithms().to_vec(),
        extensions,
    );
    let mut hasher = std::collections::hash_map::DefaultHasher::new();
    profile.hash(&mut hasher);
    hasher.finish()
}

impl FingerprintTemplates {
    /// 创建模板仓库；`cache_path` 存在有效缓存时直接载入。
    pub fn new(cache_path: Option<PathBuf>) -> Self {
        Self::with_profile(cache_path, std::env::consts::OS, None)
    }

    /// 手选模板直接用于核心请求；不读取、采样或覆盖自动模式缓存。
    pub fn with_selection(
        cache_path: Option<PathBuf>,
        platform: &str,
        user_agent: Option<&str>,
        preset_id: Option<&str>,
    ) -> Result<Self> {
        Self::with_runtime_selection(cache_path, platform, user_agent, preset_id, None)
    }

    pub fn with_runtime_selection(
        cache_path: Option<PathBuf>,
        platform: &str,
        user_agent: Option<&str>,
        preset_id: Option<&str>,
        runtime_identity: Option<&str>,
    ) -> Result<Self> {
        let templates = Self::prepare_runtime_selection(
            cache_path,
            platform,
            user_agent,
            preset_id,
            runtime_identity,
        )
        .map_err(NetError::Parse)?;
        templates.activate_persistence();
        Ok(templates)
    }

    /// 准备期只读缓存。证书、解析器或监听端口可能仍会失败，此时旧实例仍有写入权。
    pub(crate) fn prepare_runtime_selection(
        cache_path: Option<PathBuf>,
        platform: &str,
        user_agent: Option<&str>,
        preset_id: Option<&str>,
        runtime_identity: Option<&str>,
    ) -> std::result::Result<Self, String> {
        if let Some(id) = preset_id {
            let preset = crate::presets::by_id(id)
                .ok_or_else(|| format!("Unknown fingerprint preset: {id}"))?;
            info!("Pinned fingerprint preset: {id}");
            let prepared = Arc::new(PreparedTemplate::new(preset));
            return Ok(Self {
                preset: Some(prepared.clone()),
                pinned: true,
                published: RwLock::new(PublishedSnapshots {
                    effective: Some(prepared),
                    captured: None,
                }),
                ..Self::default()
            });
        }
        Ok(Self::with_runtime_profile(
            cache_path,
            platform,
            user_agent,
            runtime_identity,
        ))
    }

    pub fn with_profile(
        cache_path: Option<PathBuf>,
        platform: &str,
        user_agent: Option<&str>,
    ) -> Self {
        let templates = Self::with_runtime_profile(cache_path, platform, user_agent, None);
        templates.activate_persistence();
        templates
    }

    /// 仅在配置生效时登记路径与领取写入代际，失败的准备过程不占用全局写入器。
    pub(crate) fn activate_persistence(&self) {
        let Some(path) = &self.cache_path else {
            return;
        };
        self.persist.get_or_init(|| {
            let (writer, instance_epoch) = PathWriter::for_path(path.clone());
            let (done_tx, _) = watch::channel(PersistCompletion::default());
            Arc::new(PersistRuntime {
                writer,
                instance_epoch,
                queue: Mutex::new(PersistQueueState::default()),
                done_condvar: Condvar::new(),
                done_tx,
                last_persist: Mutex::new(None),
            })
        });
    }

    fn with_runtime_profile(
        cache_path: Option<PathBuf>,
        platform: &str,
        user_agent: Option<&str>,
        runtime_identity: Option<&str>,
    ) -> Self {
        let preset = crate::presets::select(platform, user_agent)
            .map(|preset| Arc::new(PreparedTemplate::new(preset)));
        let templates = Self {
            preset,
            runtime_identity: runtime_identity.map(str::to_owned),
            cache_path,
            ..Self::default()
        };

        let mut loaded_reason = "missing";
        let cached = templates.cache_path.as_ref().and_then(|path| {
            if std::fs::metadata(path).ok()?.len() > 256 * 1024 {
                loaded_reason = "oversized";
                warn!("Ignore oversized fingerprint template cache");
                return None;
            }
            let text = std::fs::read_to_string(path).ok()?;
            match serde_json::from_str::<FingerprintTemplate>(&text) {
                Ok(template) => {
                    let reason = if template.cache_revision.as_deref() != Some(cache_revision_str()) {
                        "schema_or_backend_changed"
                    } else if user_agent.is_some() && template.user_agent.as_deref() != user_agent {
                        "user_agent_changed"
                    } else if runtime_identity.is_some()
                        && template.runtime_identity.as_deref() != runtime_identity
                    {
                        "runtime_changed"
                    } else if !template.is_calibrated() {
                        "incomplete"
                    } else {
                        "loaded_pending_revalidation"
                    };
                    loaded_reason = reason;
                    if reason == "loaded_pending_revalidation" {
                        Some(template)
                    } else {
                        info!("Fingerprint cache invalidated: {reason}");
                        None
                    }
                }
                Err(e) => {
                    loaded_reason = "invalid_json";
                    warn!(
                        "Ignore unreadable fingerprint template cache {}: {e}",
                        path.display()
                    );
                    None
                }
            }
        });

        {
            let mut state = templates.state.lock();
            state.cache_state = loaded_reason;
            if let Some(template) = cached {
                info!("Loaded fingerprint template from cache");
                let cached_prepared = Arc::new(PreparedTemplate::new(FingerprintTemplate {
                    source: TemplateSource::Cached,
                    generation: 1,
                    cache_revision: Some(cache_revision()),
                    runtime_identity: templates.runtime_identity.clone().or(template.runtime_identity.clone()),
                    ..template.clone()
                }));
                state.source = TemplateSource::Cached;
                state.generation = 1;
                state.revalidating = Some(cached_prepared);
                state.hello_hash = Some(profile_hash(&template.hello));
                state.h2_signature =
                    serde_json::to_vec(&(&template.early_frames, &template.pseudo_order)).ok();
                state.hello = Some(template.hello);
                state.h2 = Some((template.early_frames, template.pseudo_order));
                state.fetch = Some((template.fetch_header_order, template.accept_encoding));
                state.accept_language = template.accept_language;
                state.user_agent = template.user_agent;
                state.tls_permute_extensions = template.tls_permute_extensions;
                state.low_entropy_client_hints = template.low_entropy_client_hints;
                state.fetch_h2_priority = template.fetch_h2_priority;
                state.hpack_indexing = template.hpack_indexing;
            }
            templates.republish_locked(&mut state);
        }
        templates
    }

    fn build_captured_locked(&self, state: &TemplateMutableState) -> Option<Arc<PreparedTemplate>> {
        let hello = state.hello.clone()?;
        let (early_frames, pseudo_order) = state.h2.clone()?;
        let (fetch_header_order, accept_encoding) = state.fetch.clone().unwrap_or_default();
        Some(Arc::new(PreparedTemplate::new(FingerprintTemplate {
            source: state.source,
            hello,
            early_frames,
            pseudo_order,
            fetch_header_order,
            accept_encoding,
            accept_language: state.accept_language.clone(),
            user_agent: state.user_agent.clone(),
            tls_permute_extensions: state.tls_permute_extensions,
            low_entropy_client_hints: state.low_entropy_client_hints.clone(),
            runtime_identity: self.runtime_identity.clone(),
            cache_revision: Some(cache_revision()),
            fetch_h2_priority: state.fetch_h2_priority.clone(),
            hpack_indexing: state.hpack_indexing.clone(),
            generation: state.generation,
        })))
    }

    /// 在持有 `self.state` 短锁时原子重建并发布不可变快照，同时在同一把锁内分配单调持久化序号；
    /// 区分采样中模板、实际回放模板（含冷启动重新校准期保护）与持久化候选。
    fn republish_locked(
        &self,
        state: &mut TemplateMutableState,
    ) -> Option<(u64, Arc<PreparedTemplate>)> {
        self.republish_locked_with_h3_reset(state, false)
    }

    /// 在持有 `self.published` 写锁的同一临界区内同步完成新快照发布与 `h3.reset()`，
    /// 保证并发读侧通过 `current_pool_identity` / `prepared_with_h3_snapshot`
    /// 绝不会观察到 `(旧模板 A, 已清空的新 H3 None)` 的跨代撕裂混搭。
    fn republish_locked_with_h3_reset(
        &self,
        state: &mut TemplateMutableState,
        reset_h3: bool,
    ) -> Option<(u64, Arc<PreparedTemplate>)> {
        state.audit = None;
        let captured = self.build_captured_locked(state);
        let effective = if self.pinned {
            self.preset.clone()
        } else if let Some(cached) = state.revalidating.clone() {
            if captured
                .as_ref()
                .is_some_and(|t| t.source == TemplateSource::Sampled && t.is_calibrated())
            {
                state.revalidating = None;
                captured.clone()
            } else {
                Some(cached)
            }
        } else {
            captured.clone().or_else(|| self.preset.clone())
        };
        {
            let mut published = self.published.write();
            // 同 UA 的引擎也可能变更 H2 设置或 TLS 顺序策略。仅请求头变化
            // 不改变连接身份，仍可复用已有的 TCP 连接。
            let transport_changed = published
                .effective
                .as_ref()
                .zip(effective.as_ref())
                .is_some_and(|(old, new)| {
                    old.is_calibrated()
                        && new.is_calibrated()
                        && old.connection_identity() != new.connection_identity()
                });
            if reset_h3 || transport_changed {
                self.h3.reset();
                #[cfg(test)]
                {
                    *self.test_h3_revision.lock() = None;
                }
            }
            *published = PublishedSnapshots {
                effective,
                captured: captured.clone(),
            };
        }
        captured
            .filter(|t| !self.pinned && t.is_calibrated())
            .map(|candidate| {
                state.persist_seq = state.persist_seq.wrapping_add(1).max(1);
                (state.persist_seq, candidate)
            })
    }

    fn reset_persist_throttle(&self) {
        if let Some(persist) = self.persist.get() {
            *persist.last_persist.lock() = None;
        }
    }

    /// 记录一次真实完成的 TLS 握手，返回该连接专属的握手序号 `hello_epoch`。
    /// 同一连接后续的 HTTP 观察应携带该代际，防止已过期连接的迟到请求污染新握手状态。
    pub fn record_hello(&self, hello: &ClientHello) -> u64 {
        if self.pinned {
            return 0;
        }
        let hash = profile_hash(hello);
        let next_order = extension_order(hello);
        let (hello_epoch, reset_throttle, candidate) = {
            let mut state = self.state.lock();
            let first_in_process = state.hello_observations == 0;
            state.hello_observations += 1;
            state.latest_hello_epoch += 1;
            let hello_epoch = state.latest_hello_epoch;
            let mut reset_throttle = false;
            // 同 UA 的引擎更新/实验变化也要重新比较本次进程内的两次握手。
            // 不把旧缓存的一次握手算作本次校准，也允许过去的乱序策略恢复为固定顺序。
            if first_in_process && state.source == TemplateSource::Cached {
                state.tls_permute_extensions = None;
                state.h2 = None;
                state.h2_signature = None;
                state.clear_request_sample();
                state.generation += 1;
                state.first_valid_hello = hello_epoch;
                reset_throttle = true;
            }
            let old_hash = state.hello_hash.replace(hash);
            let mut need_h3_reset = false;
            if old_hash != Some(hash) {
                need_h3_reset = true;
                state.generation += 1;
                state.first_valid_hello = hello_epoch;
                // 不把新 TLS 与旧 H2/头模板拼成未采集过的组合。
                if old_hash.is_some() {
                    if state.revalidating.take().is_some() {
                        state.cache_state = "tls_profile_changed";
                    }
                    state.hello_observations = 1;
                    state.h2 = None;
                    state.h2_signature = None;
                    state.clear_request_sample();
                    state.user_agent = None;
                    state.tls_permute_extensions = None;
                    reset_throttle = true;
                }
            } else if !first_in_process
                && let Some(old_hello) = &state.hello
            {
                let changed = extension_order(old_hello) != next_order;
                let next = Some(state.tls_permute_extensions.unwrap_or(false) || changed);
                if state.tls_permute_extensions != next {
                    state.tls_permute_extensions = next;
                    state.generation += 1;
                    reset_throttle = true;
                }
            }
            state.source = TemplateSource::Sampled;
            state.hello = Some(hello.clone());
            let candidate = self.republish_locked_with_h3_reset(&mut state, need_h3_reset);
            (hello_epoch, reset_throttle, candidate)
        };

        if reset_throttle {
            self.reset_persist_throttle();
        }
        if let Some((seq, candidate)) = candidate {
            self.maybe_persist_candidate(seq, candidate);
        }
        hello_epoch
    }

    #[cfg(test)]
    fn maybe_persist(&self) {
        if self.pinned {
            return;
        }
        let candidate = {
            let mut state = self.state.lock();
            self.published
                .read()
                .captured
                .clone()
                .filter(|t| t.is_calibrated())
                .map(|c| {
                    state.persist_seq = state.persist_seq.wrapping_add(1).max(1);
                    (state.persist_seq, c)
                })
        };
        if let Some((seq, candidate)) = candidate {
            self.maybe_persist_candidate(seq, candidate);
        }
    }

    fn maybe_persist_candidate(&self, seq: u64, candidate: Arc<PreparedTemplate>) {
        if self.pinned || !candidate.is_calibrated() {
            return;
        }
        let Some(persist) = self.persist.get().cloned() else {
            return;
        };

        let is_async = tokio::runtime::Handle::try_current();
        let (should_drive, wait_target) = {
            let mut queue = persist.queue.lock();
            // 先判队列排队与同步等待，再判 60s 节流：
            // 当已有更新序号（>= seq）入队且尚未真正落盘（latest_finished_seq < seq）时，
            // 即使处于 60s 节流窗口内，同步调用也绝不可提前返回，必须先等待至实际落盘完成；
            // 仅当需要新发起落盘时才检查 60s 节流。
            if seq <= queue.highest_enqueued_seq {
                if is_async.is_ok() {
                    return;
                }
                if queue.latest_finished_seq < seq && (queue.running || queue.pending.is_some()) {
                    (false, Some(seq))
                } else {
                    return;
                }
            } else {
                if persist
                    .last_persist
                    .lock()
                    .is_some_and(|at| at.elapsed() < PERSIST_INTERVAL)
                {
                    return;
                }
                queue.highest_enqueued_seq = seq;
                queue.pending = Some((seq, candidate));
                if queue.running {
                    (false, Some(seq))
                } else {
                    queue.running = true;
                    (true, Some(seq))
                }
            }
        };

        if should_drive {
            let worker = PersistWorker {
                persist,
                active: true,
            };
            if let Ok(handle) = is_async {
                // 异步运行时内一律在锁外 spawn_blocking 串行落盘，绝不阻塞 worker 线程；
                // 首次完整采样与测试可通过 `flush_persist().await` 显式等待落盘确认。
                #[expect(
                    clippy::disallowed_methods,
                    reason = "PersistWorker 独立完成落盘并通知所有等待者"
                )]
                handle.spawn_blocking(move || Self::drain_persist_queue(worker));
            } else {
                Self::drain_persist_queue(worker);
            }
        } else if is_async.is_err()
            && let Some(target_seq) = wait_target
            && let PersistStatus::Failed(message) = Self::wait_persist_sync(&persist, target_seq)
        {
            warn!(
                "Synchronous wait for fingerprint template persist failed (seq={target_seq}): {message}"
            );
        }
    }

    fn wait_persist_sync(persist: &PersistRuntime, target_seq: u64) -> PersistStatus {
        let mut queue = persist.queue.lock();
        while queue.latest_finished_seq < target_seq
            && (queue.running || queue.pending.is_some())
        {
            persist.done_condvar.wait(&mut queue);
        }
        queue.last_status.clone()
    }

    fn drain_persist_queue(mut worker: PersistWorker) {
        let persist = &worker.persist;
        loop {
            let item = {
                let mut queue = persist.queue.lock();
                match queue.pending.take() {
                    Some(item) => item,
                    None => {
                        queue.running = false;
                        worker.active = false;
                        persist.done_condvar.notify_all();
                        return;
                    }
                }
            };
            let (seq, candidate) = item;
            // 单次写盘失败走正常的完成通知，后续已经排队的新快照仍可继续落盘。
            let outcome = catch_unwind(AssertUnwindSafe(|| {
                persist
                    .writer
                    .write_template(persist.instance_epoch, seq, &candidate)
            }))
            .unwrap_or_else(|_| PersistOutcome::Failed(io::Error::other("persist panicked")));
            let status = match outcome {
                PersistOutcome::Written => {
                    // 只有原子 rename 真正成功后才开启 60s 写盘节流。
                    *persist.last_persist.lock() = Some(Instant::now());
                    PersistStatus::Written
                }
                PersistOutcome::SkippedStale => {
                    debug!(
                        "Skipped stale fingerprint template write (epoch={}, seq={seq})",
                        persist.instance_epoch
                    );
                    PersistStatus::SkippedStale
                }
                PersistOutcome::Failed(error) => {
                    // rename 或写盘失败不开启 60s 节流，允许后续采样立即重试。
                    warn!("Persist fingerprint template failed: {error}");
                    PersistStatus::Failed(error.to_string())
                }
            };
            let completion = {
                let mut queue = persist.queue.lock();
                if seq > queue.latest_finished_seq {
                    queue.latest_finished_seq = seq;
                }
                if matches!(status, PersistStatus::Written) && seq > queue.last_written_seq {
                    queue.last_written_seq = seq;
                }
                queue.last_status = status.clone();
                let completion = PersistCompletion {
                    seq: queue.latest_finished_seq,
                    status,
                };
                persist.done_condvar.notify_all();
                completion
            };
            // 使用 send_replace 而非 send：即使当前尚无存活 receiver 也必然更新通道状态，
            // 先写完再调用 flush_persist() 订阅可立即观察到完成状态绝不卡死。
            persist.done_tx.send_replace(completion);
        }
    }

    /// 显式同步等待本实例当前已排队的写盘任务完成并传播真实写盘结果。
    /// 若写入失败绝不吞错，返回 `Err` 以便同步调用方感知并重试。
    pub fn flush_persist_sync(&self) -> io::Result<()> {
        let Some(persist) = self.persist.get() else {
            return Ok(());
        };
        let target = persist.queue.lock().highest_enqueued_seq;
        if target == 0 {
            return Ok(());
        }
        match Self::wait_persist_sync(persist, target) {
            PersistStatus::Written | PersistStatus::SkippedStale | PersistStatus::Idle => Ok(()),
            PersistStatus::Failed(message) => Err(io::Error::other(message)),
        }
    }

    /// 显式等待本实例当前已排队的异步模板写盘任务完成并返回真实写盘结果。
    /// 若写入失败绝不伪报成功，返回 `Err` 以便调用方感知并允许后续重试。
    pub async fn flush_persist(&self) -> io::Result<()> {
        let Some(persist) = self.persist.get() else {
            return Ok(());
        };
        let target = persist.queue.lock().highest_enqueued_seq;
        if target == 0 {
            return Ok(());
        }
        let mut rx = persist.done_tx.subscribe();
        let completion = rx
            .wait_for(|done| done.seq >= target)
            .await
            .map(|done| done.clone())
            .map_err(|_| io::Error::other("persist completion channel closed"))?;
        match completion.status {
            PersistStatus::Written | PersistStatus::SkippedStale | PersistStatus::Idle => Ok(()),
            PersistStatus::Failed(message) => Err(io::Error::other(message)),
        }
    }

    /// 从镜像经过的 WebView 请求中采集 HTTP 层特征（无连接来源约束的兼容入口）。
    pub fn observe_request<B>(&self, request: &Request<B>) {
        self.observe_request_kind(request, false, None);
    }

    /// 带握手来源代际的 HTTP 观察入口：拒绝已过期连接来源写入当前采样状态。
    pub fn observe_request_for_epoch<B>(&self, request: &Request<B>, expected_hello_epoch: u64) {
        self.observe_request_kind(request, false, Some(expected_hello_epoch));
    }

    /// 仅可信本地探针/诊断采集器可显式确认 fetch 用途；普通代理入口须用 observe_request。
    /// 不依赖内核提供 Fetch Metadata，也不向被观察的请求补造任何头。
    pub fn observe_probe_fetch<B>(&self, request: &Request<B>) {
        self.observe_request_kind(request, true, None);
    }

    pub fn observe_probe_fetch_for_epoch<B>(
        &self,
        request: &Request<B>,
        expected_hello_epoch: u64,
    ) {
        self.observe_request_kind(request, true, Some(expected_hello_epoch));
    }

    /// 编码探针单独采样，不能用带实验字段的请求覆盖普通 fetch 头顺序。
    pub fn observe_probe_hpack<B>(&self, request: &Request<B>) {
        self.observe_probe_hpack_inner(request, None);
    }

    pub fn observe_probe_hpack_for_epoch<B>(
        &self,
        request: &Request<B>,
        expected_hello_epoch: u64,
    ) {
        self.observe_probe_hpack_inner(request, Some(expected_hello_epoch));
    }

    fn observe_probe_hpack_inner<B>(
        &self,
        request: &Request<B>,
        expected_hello_epoch: Option<u64>,
    ) {
        if self.pinned || request.version() != rama::http::Version::HTTP_2 {
            return;
        }
        let req_ua = request
            .headers()
            .get("user-agent")
            .and_then(|v| v.to_str().ok())
            .map(str::to_owned);
        let candidates = hpack_probe_header_names();
        let policy = request
            .headers()
            .iter()
            .filter(|(name, _)| candidates.contains(name))
            .filter_map(|(name, value)| {
                value
                    .hpack_indexing()
                    .map(|index| (name.as_str().to_owned(), index))
            })
            .collect::<std::collections::BTreeMap<_, _>>();

        let candidate = {
            let mut state = self.state.lock();
            if let Some(expected) = expected_hello_epoch
                && !state.accepts_hello(expected)
            {
                return;
            }
            if state.user_agent != req_ua || state.hpack_indexing.as_ref() == Some(&policy) {
                return;
            }
            state.hpack_indexing = Some(policy);
            state.generation += 1;
            self.republish_locked(&mut state)
        };
        self.reset_persist_throttle();
        if let Some((seq, candidate)) = candidate {
            self.maybe_persist_candidate(seq, candidate);
        }
    }

    fn observe_request_kind<B>(
        &self,
        request: &Request<B>,
        known_probe_fetch: bool,
        expected_hello_epoch: Option<u64>,
    ) {
        if self.pinned {
            return;
        }
        // 在锁外完成请求扩展与头部提取及 H2 签名序列化，缩短临界区。
        let extensions = request.extensions();
        let next_h2 = match (
            extensions.get_ref::<EarlyFrameCapture>(),
            extensions.get_ref::<PseudoHeaderOrder>(),
        ) {
            (Some(frames), Some(order)) => {
                let sig = serde_json::to_vec(&(frames, order)).ok();
                Some(((frames.clone(), order.clone()), sig))
            }
            _ => None,
        };
        let headers = request.headers();
        let next_ua = headers
            .get("user-agent")
            .and_then(|value| value.to_str().ok())
            .map(str::to_owned);
        let is_fetch = known_probe_fetch
            || headers
                .get("sec-fetch-mode")
                .is_some_and(|mode| mode.as_bytes() == b"cors");
        let next_fetch_priority =
            if is_fetch && known_probe_fetch && request.version() == rama::http::Version::HTTP_2 {
                Some(H2FetchPriority {
                    dependency: extensions
                        .get_ref::<rama::http::proto::h2::frame::ReceivedStreamDependency>()
                        .map(|p| p.0.clone()),
                })
            } else {
                None
            };
        let next_fetch = if is_fetch {
            let order = headers
                .keys()
                .map(|name| name.as_str().to_owned())
                .collect();
            let accept_encoding = headers
                .get("accept-encoding")
                .and_then(|value| value.to_str().ok())
                .map(str::to_owned);
            Some((order, accept_encoding))
        } else {
            None
        };
        let next_lang = if is_fetch {
            headers
                .get("accept-language")
                .and_then(|value| value.to_str().ok())
                .map(str::to_owned)
        } else {
            None
        };
        let next_hints = if is_fetch {
            Some(
                headers
                    .iter()
                    .filter_map(|(name, value)| {
                        is_low_entropy_client_hint(name.as_str())
                            .then(|| {
                                value
                                    .to_str()
                                    .ok()
                                    .map(|value| (name.as_str().to_owned(), value.to_owned()))
                            })
                            .flatten()
                    })
                    .collect::<Vec<_>>(),
            )
        } else {
            None
        };

        let (candidate, ua_changed) = {
            let mut state = self.state.lock();
            if let Some(expected) = expected_hello_epoch
                && !state.accepts_hello(expected)
            {
                return;
            }
            let mut changed = false;
            let ua_changed = state
                .user_agent
                .as_ref()
                .zip(next_ua.as_ref())
                .is_some_and(|(old, new)| old != new);
            if next_ua.is_some() {
                let epoch = expected_hello_epoch.unwrap_or(state.latest_hello_epoch);
                if ua_changed && epoch < state.latest_ua_hello {
                    return;
                }
                state.latest_ua_hello = state.latest_ua_hello.max(epoch);
                if ua_changed {
                    state.first_valid_hello = epoch;
                }
            }
            if ua_changed {
                state.generation += 1;
                state.clear_request_sample();
                if state.revalidating.take().is_some() {
                    state.cache_state = "user_agent_changed";
                }
            }

            if let Some((h2, sig)) = next_h2 {
                let diff = state.h2_signature.as_ref() != sig.as_ref();
                if state.h2.is_some() && diff {
                    state.generation += 1;
                }
                if state.h2.is_none() || diff {
                    state.h2 = Some(h2);
                    state.h2_signature = sig;
                    changed = true;
                }
            }
            if let Some(ua) = next_ua
                && state.user_agent.as_deref() != Some(ua.as_str())
            {
                state.user_agent = Some(ua);
                changed = true;
            }
            if let Some(priority) = next_fetch_priority {
                if state.fetch_h2_priority.as_ref().is_some_and(|old| old != &priority) {
                    state.generation += 1;
                }
                if state.fetch_h2_priority.as_ref() != Some(&priority) {
                    state.fetch_h2_priority = Some(priority);
                    changed = true;
                }
            }
            if let Some(fetch) = next_fetch {
                if state.fetch.as_ref().is_some_and(|old| old != &fetch) {
                    state.generation += 1;
                }
                if state.fetch.as_ref() != Some(&fetch) {
                    state.fetch = Some(fetch);
                    changed = true;
                }
            }
            if let Some(lang) = next_lang {
                if state.accept_language.as_deref().is_some_and(|old| old != lang) {
                    state.generation += 1;
                }
                if state.accept_language.as_deref() != Some(lang.as_str()) {
                    state.accept_language = Some(lang);
                    changed = true;
                }
            }
            if let Some(hints) = next_hints {
                if state
                    .low_entropy_client_hints
                    .as_ref()
                    .is_some_and(|old| old != &hints)
                {
                    state.generation += 1;
                }
                if state.low_entropy_client_hints.as_ref() != Some(&hints) {
                    state.low_entropy_client_hints = Some(hints);
                    changed = true;
                }
            }

            let candidate = if changed {
                self.republish_locked_with_h3_reset(&mut state, ua_changed)
            } else {
                self.published
                    .read()
                    .captured
                    .clone()
                    .filter(|t| !self.pinned && t.is_calibrated())
                    .map(|candidate| {
                        state.persist_seq = state.persist_seq.wrapping_add(1).max(1);
                        (state.persist_seq, candidate)
                    })
            };
            (candidate, ua_changed)
        };

        if ua_changed {
            self.reset_persist_throttle();
        }
        if let Some((seq, candidate)) = candidate {
            self.maybe_persist_candidate(seq, candidate);
        }
    }

    /// 热路径只读快照：仅做 `Arc::clone`，附带预计算的连接身份与校准标记。
    pub fn prepared_snapshot(&self) -> Option<Arc<PreparedTemplate>> {
        self.published.read().effective.clone()
    }

    /// 在同一 `published` 读锁内原子读取当前有效模板快照与适用的 H3 模板，
    /// 与 `republish_locked_with_h3_reset` 共用同一把 `published` 锁，杜绝 `(旧模板, 新 H3)` 跨代混搭。
    pub(crate) fn prepared_with_h3_snapshot(
        &self,
        h3_ua: Option<&str>,
    ) -> (
        Option<Arc<PreparedTemplate>>,
        Option<(u64, Arc<crate::h3_template::Profile>)>,
    ) {
        let published = self.published.read();
        let effective = published.effective.clone();
        let h3_profile = effective
            .as_deref()
            .filter(|t| t.is_calibrated())
            .and_then(|_| self.h3.snapshot(h3_ua));
        (effective, h3_profile)
    }

    /// 在同一 `published` 读锁内原子读取当前连接池身份 `(template_identity, h3_revision)`，
    /// 供连接池最终持锁入池/升级校验使用（锁序 `PoolState.hosts -> published -> h3` 单向无环）。
    pub(crate) fn current_pool_identity(
        &self,
        h3_ua: Option<&str>,
        include_h3: bool,
    ) -> (Option<u64>, Option<u64>) {
        let published = self.published.read();
        let effective = published.effective.as_deref();
        let identity = effective.map(PreparedTemplate::connection_identity);
        let h3_rev = if include_h3 {
            effective.filter(|t| t.is_calibrated()).and_then(|_| {
                let real = self.h3.snapshot(h3_ua).map(|(rev, _)| rev);
                #[cfg(test)]
                {
                    real.or_else(|| *self.test_h3_revision.lock())
                }
                #[cfg(not(test))]
                {
                    real
                }
            })
        } else {
            None
        };
        (identity, h3_rev)
    }

    #[cfg(test)]
    pub(crate) fn test_set_h3_revision(&self, rev: Option<u64>) {
        let _published = self.published.write();
        *self.test_h3_revision.lock() = rev;
    }

    #[cfg(test)]
    pub(crate) fn test_set_before_rename(&self, hook: Option<BeforeRenameHook>) {
        if let Some(persist) = self.persist.get() {
            *persist.writer.before_rename.lock() = hook;
        }
    }

    /// 当前真实采样/缓存模板快照（不含预置回退），仅 `Arc::clone`。
    pub fn prepared_captured_snapshot(&self) -> Option<Arc<PreparedTemplate>> {
        self.published.read().captured.clone()
    }

    /// 返回可回放的 TLS/H2 模板；是否完成头部和顺序校准另查 is_calibrated。
    pub fn snapshot(&self) -> Option<FingerprintTemplate> {
        self.prepared_snapshot().map(|p| p.template.clone())
    }

    pub fn captured_snapshot(&self) -> Option<FingerprintTemplate> {
        self.prepared_captured_snapshot().map(|p| p.template.clone())
    }

    /// 供宿主查询的模板状态：是否可回放、采样时的 UA。
    pub fn status_json(&self) -> String {
        serde_json::to_string(&self.status_snapshot(SnapshotScope::Status))
            .expect("模板状态应可序列化")
    }

    pub(crate) fn status_snapshot(&self, scope: SnapshotScope) -> TemplateStatus {
        // 与发布时按相同顺序取锁，保证采样字段、审计槽和模板来自同一次发布。
        let mut state = self.state.lock();
        // 状态反映采样本身：重新校准期间不拿缓存模板冒充已就绪。
        let template = if self.pinned {
            self.preset.clone()
        } else {
            self.prepared_captured_snapshot()
                .or_else(|| self.preset.clone())
        };
        let audit = state.audit.get_or_insert_with(Default::default).clone();
        let hpack_indexing = if audit.get().is_none() {
            state.hpack_indexing.clone()
        } else {
            None
        };
        let user_agent = match scope {
            SnapshotScope::Status => state.user_agent.clone(),
            SnapshotScope::Diagnostics => None,
        };
        let tls_permute_extensions = state.tls_permute_extensions;
        let fetch_headers_sampled = state.low_entropy_client_hints.is_some();
        let hello_observations = state.hello_observations;
        let cache_state = state.cache_state;
        let fetch_h2_priority_sampled = state.fetch_h2_priority.is_some();
        let h3 = self.h3.status_snapshot(scope);
        drop(state);

        // 首次审计和其他读者等待审计完成时，都不占用采样锁。
        let details = audit.get_or_init(|| {
            let capabilities = template.as_ref().map(|template| {
                browser_tls::selected_capability_audit(
                    &template.hello,
                    template.tls_permute_extensions == Some(true),
                )
            });
            SnapshotDetails::new(serde_json::json!({
                "tls_capabilities": capabilities,
                "coverage": ["tls_client_hello", "h2_initial_frames", "h2_pseudo_order", "fetch_header_presence"],
                "hpack_indexing": hpack_indexing,
                // 本地校准不代表已验证业务请求协议、端到端一致性或站点放行。
                "verification_scope": {
                    "h3_template": "local_two_origin_calibration",
                    "business_request_protocol": "per_connection_logs",
                    "cf_acceptance": "not_verified",
                },
                "not_verified": ["hpack_encoding", "navigation_priority", "quic_h3_end_to_end", "cf_acceptance"],
            }))
        });
        TemplateStatus {
            // 预置回退不能代替真实采样，否则宿主会跳过后台探针。
            ready: template
                .as_ref()
                .is_some_and(|template| template.source.id().is_none() && template.is_calibrated()),
            source: template.as_ref().map(|template| template.source.name()),
            preset: template.as_ref().and_then(|template| template.source.id()),
            user_agent,
            tls_permute_extensions,
            fetch_headers_sampled,
            tls_observations: hello_observations,
            needs_revalidation: !self.pinned && hello_observations < 2,
            cache_state,
            cache_revision: cache_revision_str(),
            runtime_identity: self.runtime_identity.clone(),
            fetch_h2_priority_sampled,
            system_proxy: crate::system_proxy::configured(),
            h3,
            details: details.clone(),
        }
    }
}

impl FingerprintTemplate {
    pub(crate) fn is_calibrated(&self) -> bool {
        self.tls_permute_extensions.is_some()
            && self.low_entropy_client_hints.is_some()
            && self.user_agent.is_some()
    }

    /// 连接身份：只含建连时回放的特征（TLS 能力与扩展顺序策略、HTTP/2 早期帧与伪头顺序）。
    /// UA、fetch 头、优先级等请求层特征逐请求生效，变化时不必断开已有连接；
    /// 冷启动重新校准得出与缓存相同的结果时，启动期建立的连接也能继续复用。
    pub(crate) fn connection_identity(&self) -> u64 {
        let mut hasher = std::collections::hash_map::DefaultHasher::new();
        profile_hash(&self.hello).hash(&mut hasher);
        self.tls_permute_extensions.hash(&mut hasher);
        if self.tls_permute_extensions != Some(true) {
            extension_order(&self.hello).hash(&mut hasher);
        }
        // Linux 是否改走系统 TLS 取决于是否完成校准
        self.is_calibrated().hash(&mut hasher);
        // SETTINGS ACK 由对端帧到达时机决定，回放器也会跳过它。保留原始采样，
        // 仅在判定连接身份时忽略确认帧，避免同一浏览器反复淘汰连接和 H3 模板。
        let frames: Vec<_> = self
            .early_frames
            .iter()
            .filter(|frame| !matches!(frame, EarlyFrame::Settings(s) if s.flags.is_ack()))
            .collect();
        serde_json::to_vec(&(frames, &self.pseudo_order))
            .ok()
            .hash(&mut hasher);
        hasher.finish()
    }
}

/// 从编码器的默认特殊策略推导探针字段，不维护浏览器/字段白名单。
pub(crate) fn hpack_probe_header_names() -> Vec<rama::http::HeaderName> {
    use rama::http::{header::StandardHeader, HeaderName};
    StandardHeader::all().map(HeaderName::from).filter(hpack_probe_candidate).collect()
}

pub(crate) fn hpack_probe_candidate(name: &rama::http::HeaderName) -> bool {
    use rama::http::{HeaderValue, proto::h2::hpack::Header};
    !name.is_sensitive() && Header::Field { name: name.clone(), value: HeaderValue::from_static("probe") }.skip_value_index()
}

/// 标准定义的三个低熵字段；高熵字段必须由目标站点的 Accept-CH 决定。
pub(crate) fn is_low_entropy_client_hint(name: &str) -> bool {
    matches!(
        name,
        "sec-ch-ua" | "sec-ch-ua-mobile" | "sec-ch-ua-platform"
    )
}

pub(crate) fn extension_order(hello: &ClientHello) -> Vec<u16> {
    hello
        .extensions()
        .iter()
        .map(|ext| u16::from(ext.id()))
        .filter(|id| !rama::tls::is_grease_u16(*id) && !matches!(*id, 21 | 41 | 44))
        .collect()
}

/// 镜像 HTTP 层的采集中间件：请求原样转发，顺带按握手来源代际将特征记入模板。
#[derive(Clone)]
struct CaptureLayer {
    templates: Arc<FingerprintTemplates>,
    hello_epoch: u64,
}

impl<S> Layer<S> for CaptureLayer {
    type Service = CaptureService<S>;

    fn layer(&self, inner: S) -> Self::Service {
        CaptureService {
            inner,
            templates: self.templates.clone(),
            hello_epoch: self.hello_epoch,
        }
    }
}

#[derive(Clone)]
struct CaptureService<S> {
    inner: S,
    templates: Arc<FingerprintTemplates>,
    hello_epoch: u64,
}

impl<S, B> Service<Request<B>> for CaptureService<S>
where
    S: Service<Request<B>>,
    B: Send + 'static,
{
    type Output = S::Output;
    type Error = S::Error;

    async fn serve(&self, request: Request<B>) -> std::result::Result<Self::Output, Self::Error> {
        self.templates
            .observe_request_for_epoch(&request, self.hello_epoch);
        self.inner.serve(request).await
    }
}

type CertIssuer = CachedBoringMitmCertIssuer<InMemoryBoringMitmCertIssuer>;
type SendFuture<'a, T> = Pin<Box<dyn std::future::Future<Output = T> + Send + 'a>>;

fn has_websocket_upgrade(headers: &HeaderMap) -> bool {
    headers
        .typed_get::<Upgrade>()
        .is_some_and(|h| h.is_websocket())
        && headers
            .typed_get::<Connection>()
            .is_some_and(|h| h.contains_upgrade())
}

pub(crate) fn is_websocket_request<B>(request: &Request<B>) -> bool {
    match request.version() {
        Version::HTTP_11 => {
            request.method() == Method::GET && has_websocket_upgrade(request.headers())
        }
        Version::HTTP_2 => UpgradeTokenMatcher::new(Protocol::WEBSOCKET).matches(None, request),
        _ => false,
    }
}

fn is_websocket_response(response: &Response) -> bool {
    match response.version() {
        Version::HTTP_11 => {
            response.status() == StatusCode::SWITCHING_PROTOCOLS
                && has_websocket_upgrade(response.headers())
        }
        Version::HTTP_2 => response.status().is_success(),
        _ => false,
    }
}

enum HttpMode {
    Tls(Option<CaptureLayer>),
    PlainWebSocket,
}

pub(crate) fn relay_plain_websocket(
    client: BoxStream,
    upstream: BoxStream,
) -> SendFuture<'static, Result<()>> {
    Box::pin(async move {
        let bridge = BridgeIo(ServiceInput::new(client), ServiceInput::new(upstream));
        relay_http(bridge, HttpMode::PlainWebSocket)
            .await
            .map_err(|e| NetError::Proxy(format!("WebSocket relay: {e}")))
    })
}

/// WebSocket 不保留无限期的 TCP 半关闭。正常连接可以一直空闲，只有一端 EOF
/// 才限时等待反向的关闭帧和 TLS close_notify，避免页面退出后静默源站占用名额。
async fn forward_websocket(
    BridgeIo(client, server): BridgeIo<Upgraded, Upgraded>,
) -> io::Result<()> {
    const CLOSE_GRACE: Duration = Duration::from_millis(500);
    async fn pump(
        mut reader: impl AsyncRead + Unpin,
        mut writer: impl AsyncWrite + Unpin,
    ) -> io::Result<()> {
        tokio::io::copy(&mut reader, &mut writer).await?;
        let _ = tokio::time::timeout(CLOSE_GRACE, writer.shutdown()).await;
        Ok(())
    }

    let (client_read, client_write) = tokio::io::split(client);
    let (server_read, server_write) = tokio::io::split(server);
    let mut upload = std::pin::pin!(pump(client_read, server_write));
    let mut download = std::pin::pin!(pump(server_read, client_write));
    let remaining = tokio::select! {
        result = &mut upload => { result?; download },
        result = &mut download => { result?; upload },
    };
    tokio::time::timeout(CLOSE_GRACE, remaining)
        .await
        .unwrap_or(Ok(()))
}

async fn relay_http<I, E>(
    bridge: BridgeIo<I, E>,
    mode: HttpMode,
) -> std::result::Result<(), rama::error::BoxError>
where
    I: Io + Unpin + ExtensionsRef,
    E: Io + Unpin + ExtensionsRef,
{
    // Rama 在独立任务中接管两端升级流，HTTP/1 返回 101 后 serve 就可能结束。
    // 每个桥持有一个接收端，最后一个退出才释放 CONNECT 登记和并发名额；
    // 反过来，切网或停机丢弃本 future 时，发送端关闭，所有桥立即停止。
    let (owner, session) = watch::channel(());
    let forward = service_fn(move |streams: BridgeIo<Upgraded, Upgraded>| {
        let mut session = session.clone();
        async move {
            tokio::select! {
                biased;
                _ = session.changed() => Ok(()),
                result = forward_websocket(streams) => result,
            }
        }
    });
    let websocket = HttpUpgradeMitmRelayLayer::new(
        Executor::new(),
        MatcherServicePair::new(
            match_fn(is_websocket_request::<rama::http::Body>),
            MatcherServicePair::new(match_fn(is_websocket_response), forward),
        ),
    );
    // 明文入口只授权了一次握手。上游拒绝时保留原响应，禁止后续普通 HTTP 复用连接。
    let single_upgrade = matches!(mode, HttpMode::PlainWebSocket).then(|| {
        MapOutputLayer::new(|mut response: Response| {
            if !is_websocket_response(&response) {
                response
                    .headers_mut()
                    .insert(header::CONNECTION, HeaderValue::from_static("close"));
            }
            response
        })
    });
    let capture = match mode {
        HttpMode::Tls(capture) => capture,
        HttpMode::PlainWebSocket => None,
    };
    let http = HttpMitmRelay::new(Executor::new()).with_http_middleware((
        single_upgrade,
        ConsumeErrLayer::trace_as_debug().with_response(DefaultErrorResponse::new()),
        capture,
        websocket,
        ArcLayer::new(),
    ));
    // 在具体借用期内擦除 rama 的服务 future，供监听任务跨线程调度。
    let serve: SendFuture<'_, _> = Box::pin(http.serve(bridge));
    let result = serve.await;
    drop(http);
    owner.closed().await;
    result
}

/// WebView MITM 的镜像出口。
pub struct MirrorRelay {
    tls: TlsMitmRelay<CertIssuer>,
    templates: Arc<FingerprintTemplates>,
    #[cfg(test)]
    test_insecure_egress: bool,
}

enum MirrorOutbound<T> {
    Relayed(T, bool, Option<u64>),
    #[cfg(target_os = "linux")]
    Native(BoxStream),
}

impl MirrorRelay {
    /// 用应用 CA（WebView 已信任）签发入站证书。
    pub fn new(
        ca_cert_pem: &str,
        ca_key_pem: &str,
        templates: Arc<FingerprintTemplates>,
    ) -> Result<Self> {
        let (crt, key) = crate::cert::parse_mitm_ca(ca_cert_pem, ca_key_pem)?;
        Ok(Self {
            tls: TlsMitmRelay::new_cached_in_memory(crt, key),
            templates,
            #[cfg(test)]
            test_insecure_egress: false,
        })
    }

    #[cfg(test)]
    pub(crate) fn with_test_insecure_egress(mut self) -> Self {
        self.test_insecure_egress = true;
        self
    }

    /// 镜像一条已建立 CONNECT 隧道的连接：`ingress` 为 WebView 侧，上游由 `connector` 选址连接。
    ///
    /// 返回只持有自有数据的 `'static` future：rama 的服务 future 若借用参数，
    /// 外层 `tokio::spawn` 无法证明 Send 对所有生命周期成立。
    pub fn serve<I>(
        self: &Arc<Self>,
        ingress: I,
        connector: Arc<EgressConnector>,
        host: String,
        port: u16,
    ) -> impl std::future::Future<Output = Result<()>> + Send + 'static
    where
        I: AsyncRead + AsyncWrite + Send + Unpin + 'static,
    {
        self.serve_tracked(
            ingress, connector, host, port, tokio::time::Instant::now(), |_| {},
        )
    }

    pub(crate) fn serve_tracked<I>(
        self: &Arc<Self>,
        ingress: I,
        connector: Arc<EgressConnector>,
        host: String,
        port: u16,
        started: tokio::time::Instant,
        on_edge: impl FnOnce(crate::edge_select::SelectedEdge) + Send + 'static,
    ) -> SendFuture<'static, Result<()>>
    where
        I: AsyncRead + AsyncWrite + Send + Unpin + 'static,
    {
        let this = self.clone();
        // 擦除入站类型：重试循环与 relay 的 future 叠在泛型上时，编译器无法证明 Send
        let ingress: BoxStream = Box::new(ingress);
        Box::pin(async move {
            this.serve_owned(ingress, connector, host, port, started, on_edge)
                .await
        })
    }

    async fn serve_owned(
        self: Arc<Self>,
        ingress: BoxStream,
        connector: Arc<EgressConnector>,
        host: String,
        port: u16,
        started: tokio::time::Instant,
        on_edge: impl FnOnce(crate::edge_select::SelectedEdge) + Send,
    ) -> Result<()> {
        let server_host: Host = host
            .parse()
            .map_err(|e| NetError::Proxy(format!("Invalid host {host}: {e}")))?;

        // 首字节分流和 ClientHello 共用原有的握手时间预算。
        let remaining = PEEK_TIMEOUT
            .checked_sub(started.elapsed())
            .ok_or(NetError::Timeout)?;
        let peek: SendFuture<'_, _> = Box::pin(peek_client_hello_from_input(
            ServiceInput::new(ingress),
            Some(remaining),
        ));
        let (ingress, hello) = peek.await?;
        let hello = hello.ok_or_else(|| {
            NetError::Proxy(format!("No TLS ClientHello from WebView for {host}"))
        })?;
        let browser = browser_tls::is_browser_like(&hello);
        if !browser {
            debug!("Mirror {host}: non-browser client, not used as template");
        }

        #[cfg(target_os = "linux")]
        let preserve_native = self.templates.prepared_snapshot().is_some_and(|template| {
            template.is_calibrated()
                && crate::linux_tls::matches(&template.hello, template.tls_permute_extensions == Some(true))
        });

        // 出站逐个地址重试时，每次把入站句柄交给 relay；出站失败不会动到入站
        let ingress = SharedIngress::new(ingress);
        // 闭包只持有自有数据：借用局部变量会让闭包类型带上生命周期，外层 future 无法证明 Send
        let attempt = {
            let this = self.clone();
            let ingress = ingress.clone();
            let server_host = server_host.clone();
            move |egress: BoxStream, ech: Option<Vec<u8>>| {
                let this = this.clone();
                let ingress = ingress.clone();
                let hello = hello.clone();
                let server_host = server_host.clone();
                async move {
                    // 已匹配原生后端、无需注入 ECH 时保留浏览器端到端 TLS。
                    // 恢复握手可以合法省略字段，不应因此切回另一套 TLS。
                    // 仍经过同一个 DNS/代理出口；证书由浏览器校验，未经认证的
                    // 窥探握手不写入模板，完整采样仍来自受控探针。
                    #[cfg(target_os = "linux")]
                    if preserve_native && ech.is_none() {
                        return Ok(MirrorOutbound::Native(egress));
                    }
                    let built =
                        browser_tls::build(&hello, server_host.clone(), ech.as_deref(), None)
                            .map_err(|e| {
                                HandshakeFailure::abort(NetError::Proxy(format!(
                                    "Build egress: {e}"
                                )))
                            })?;
                    let ech_applied = built.ech_applied;
                    debug!(
                        "Mirror {server_host}:{port} cipher_mode={:?} ech={ech_applied}",
                        built.cipher_mode
                    );

                    let ingress_input = ServiceInput::new(ingress.clone());
                    ingress_input
                        .extensions()
                        .insert(SecureTransport::with_client_hello(hello.clone()));
                    #[cfg(test)]
                    let test_server_host = server_host.clone();
                    let egress = ServiceInput::new(egress);
                    egress
                        .extensions()
                        .insert(ConnectorTarget(HostWithPort::new(server_host, port)));
                    // 握手放进独立任务：rama 握手 future 内部跨 await 持有借用，
                    // 直接嵌进泛型的重试循环会让编译器无法证明外层 future 对所有生命周期 Send
                    let templates = this.templates.clone();
                    let connector_data = {
                        #[cfg(test)]
                        if this.test_insecure_egress {
                            let mut cfg = rama::tls::client::TlsClientConfig::default();
                            cfg.set_server_verify(rama::tls::client::ServerVerifyMode::Disable);
                            cfg.set_server_name(test_server_host);
                            rama::tls::boring::client::TlsConnectorContextBuilder::try_from(&cfg)
                                .and_then(|builder| builder.build().configure())
                                .map_err(|e| {
                                    HandshakeFailure::abort(NetError::Proxy(format!(
                                        "Build test egress: {e}"
                                    )))
                                })?
                        } else {
                            built.connector_data
                        }
                        #[cfg(not(test))]
                        {
                            built.connector_data
                        }
                    };
                    let handshake = crate::tasks::spawn_child(async move {
                        let handshake = this
                            .tls
                            .handshake(BridgeIo(ingress_input, egress), Some(connector_data));
                        tokio::time::timeout(EGRESS_TLS_TIMEOUT, handshake).await
                    });
                    let outcome = handshake.await.map_err(|e| {
                        HandshakeFailure::abort(NetError::Proxy(format!(
                            "Mirror handshake task: {e}"
                        )))
                    })?;
                    match outcome {
                        Ok(Ok(tls_bridge)) => {
                            // 证书拒绝或中途失败的握手不能污染可回放模板；记录成功握手代际供同连接 HTTP 核对。
                            let hello_epoch = browser.then(|| templates.record_hello(&hello));
                            Ok(MirrorOutbound::Relayed(tls_bridge, ech_applied, hello_epoch))
                        },
                        Ok(Err(error)) => match error.kind() {
                            TlsMitmRelayErrorKind::Handshake {
                                direction: TlsMitmRelayErrorDirection::Egress,
                                classification: HandshakeRelayClassification::CertTrust,
                            } => Err(HandshakeFailure::abort(NetError::Certificate(
                                error.to_string(),
                            ))),
                            TlsMitmRelayErrorKind::Handshake {
                                direction: TlsMitmRelayErrorDirection::Egress,
                                ..
                            } if !ingress.touched() => {
                                Err(HandshakeFailure::retry(NetError::Proxy(error.to_string())))
                            }
                            // WebView 握手中途断开：多为浏览器丢弃多余的并行连接，不算故障
                            TlsMitmRelayErrorKind::Handshake {
                                direction: TlsMitmRelayErrorDirection::Ingress,
                                classification: HandshakeRelayClassification::Transport,
                            } => Err(HandshakeFailure::abort(NetError::Io(io::Error::new(
                                io::ErrorKind::ConnectionAborted,
                                error.to_string(),
                            )))),
                            _ => Err(HandshakeFailure::abort(NetError::Proxy(error.to_string()))),
                        },
                        Err(_) if !ingress.touched() => {
                            Err(HandshakeFailure::retry(NetError::Timeout))
                        }
                        Err(_) => Err(HandshakeFailure::abort(NetError::Timeout)),
                    }
                }
            }
        };
        let (outbound, edge) = match connector
            .connect_with_handshake_edge(&host, port, attempt)
            .await
        {
            Ok(established) => established,
            Err(NetError::Io(e)) if e.kind() == io::ErrorKind::ConnectionAborted => {
                debug!("Mirror {host}: client left during handshake: {e}");
                return Ok(());
            }
            Err(e) => return Err(NetError::Proxy(format!("Mirror TLS for {host}: {e}"))),
        };
        if let Some(edge) = edge {
            on_edge(edge);
        }
        let (tls_bridge, ech_applied, hello_epoch) = match outbound {
            MirrorOutbound::Relayed(bridge, ech, hello_epoch) => (bridge, ech, hello_epoch),
            #[cfg(target_os = "linux")]
            MirrorOutbound::Native(mut egress) => {
                info!("WebView native TLS tunnel for {host}:{port} (ECH injection: false)");
                let mut ingress = ingress;
                tokio::io::copy_bidirectional(&mut ingress, &mut egress).await?;
                return Ok(());
            }
        };
        info!("Mirror TLS established for {host}:{port} (ECH: {ech_applied})");

        // TLS 建立后 HTTP 层的结束多为客户端主动关闭（预连接、页面离开），只记调试日志。
        // 装箱成 `dyn Future + Send`，在具体生命周期上检查 Send（同 connect_with_handshake）
        // 非浏览器连接（如经代理的 Dart IO）只转发，不污染指纹模板。
        let capture = hello_epoch.map(|hello_epoch| CaptureLayer {
            templates: self.templates.clone(),
            hello_epoch,
        });
        let relay: SendFuture<'_, _> = Box::pin(relay_http(tls_bridge, HttpMode::Tls(capture)));
        let relayed = relay.await;
        if let Err(e) = relayed {
            debug!("Mirror HTTP relay for {host} ended: {e}");
        }
        Ok(())
    }
}

/// 可在多次出站尝试间共用的入站连接。
///
/// relay 在出站握手成功之前不会读写入站，所以出站失败时入站（含已窥探的 ClientHello）
/// 完好如初，可以交给下一次尝试；一旦被读写过（`touched`），入站握手已开始，不能再重试。
struct SharedIngress<I> {
    inner: Arc<Mutex<I>>,
    touched: Arc<AtomicBool>,
}

impl<I> SharedIngress<I> {
    fn new(inner: I) -> Self {
        Self {
            inner: Arc::new(Mutex::new(inner)),
            touched: Arc::new(AtomicBool::new(false)),
        }
    }

    fn touched(&self) -> bool {
        self.touched.load(Ordering::Acquire)
    }

    fn mark_touched(&self) {
        self.touched.store(true, Ordering::Release);
    }
}

impl<I> Clone for SharedIngress<I> {
    fn clone(&self) -> Self {
        Self {
            inner: self.inner.clone(),
            touched: self.touched.clone(),
        }
    }
}

impl<I: AsyncRead + Unpin> AsyncRead for SharedIngress<I> {
    fn poll_read(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        self.mark_touched();
        Pin::new(&mut *self.inner.lock()).poll_read(cx, buf)
    }
}

impl<I: AsyncWrite + Unpin> AsyncWrite for SharedIngress<I> {
    fn poll_write(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        self.mark_touched();
        Pin::new(&mut *self.inner.lock()).poll_write(cx, buf)
    }

    fn poll_write_vectored(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        bufs: &[io::IoSlice<'_>],
    ) -> Poll<io::Result<usize>> {
        self.mark_touched();
        Pin::new(&mut *self.inner.lock()).poll_write_vectored(cx, bufs)
    }

    fn is_write_vectored(&self) -> bool {
        self.inner.lock().is_write_vectored()
    }

    fn poll_flush(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut *self.inner.lock()).poll_flush(cx)
    }

    fn poll_shutdown(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        self.mark_touched();
        Pin::new(&mut *self.inner.lock()).poll_shutdown(cx)
    }
}

#[cfg(test)]
mod profile_tests {
    use super::*;
    use rama::extensions::ExtensionsMut;
    fn chrome() -> serde_json::Value {
        serde_json::from_str(include_str!(
            "../tests/fixtures/chrome156_linux_do_hello.json"
        ))
        .unwrap()
    }

    #[test]
    fn audit_is_shared_until_sample_or_hpack_changes() {
        // 从无预置模板的状态开始，避免平台预置和采样的审计恰好相同。
        let templates = FingerprintTemplates::default();
        let empty = templates.status_snapshot(SnapshotScope::Status);
        let reference = crate::presets::by_id("ios-safari18").unwrap();
        templates.record_hello(&reference.hello);
        let mut request = Request::builder()
            .version(rama::http::Version::HTTP_2)
            .header("user-agent", "Fixture-WebKit/1")
            .header("sec-fetch-mode", "cors")
            .body(())
            .unwrap();
        request.extensions_mut().insert(reference.early_frames);
        request.extensions_mut().insert(reference.pseudo_order);
        templates.observe_request(&request);
        let full = templates.status_snapshot(SnapshotScope::Status);
        templates
            .h3
            .activity(templates.h3.epoch(), 10001, "tcp_requests");
        let diagnostic = templates.status_snapshot(SnapshotScope::Diagnostics);
        assert_eq!(full.user_agent.as_deref(), Some("Fixture-WebKit/1"));
        assert!(diagnostic.user_agent.is_none());
        assert!(std::ptr::eq(full.details.json(), diagnostic.details.json()));
        assert_ne!(full.details.json(), empty.details.json());
        assert_eq!(
            serde_json::json!(diagnostic.h3)["activity"]["10001"]["tcp_requests"],
            1
        );
        let fields: serde_json::Value = serde_json::from_str(full.details.json()).unwrap();
        let native = serde_json::json!(full);
        assert!(fields["tls_capabilities"].is_object());
        assert_eq!(native["tls_capabilities"], fields["tls_capabilities"]);
        assert!(!native.as_object().unwrap().contains_key("details"));

        let header = hpack_probe_header_names()
            .into_iter()
            .find(|name| name.as_str() != "user-agent")
            .unwrap();
        let mut value = rama::http::HeaderValue::from_static("probe");
        value.set_hpack_indexing(Some(true));
        request.headers_mut().insert(header.clone(), value);
        templates.observe_probe_hpack(&request);
        let current = templates.status_snapshot(SnapshotScope::Diagnostics);
        let updated: serde_json::Value = serde_json::from_str(current.details.json()).unwrap();
        assert_eq!(updated["hpack_indexing"][header.as_str()], true);
        assert!(serde_json::json!(full)["hpack_indexing"].is_null());
        assert_eq!(
            full.user_agent,
            templates.status_snapshot(SnapshotScope::Status).user_agent
        );
    }

    #[test]
    fn status_distinguishes_local_h3_sampling_from_end_to_end_verification() {
        let templates = FingerprintTemplates::new(None);
        templates.h3.failure("UDP unavailable");
        let failed: serde_json::Value = serde_json::from_str(&templates.status_json()).unwrap();
        assert_eq!(failed["h3"]["enabled_for_template"], false);
        assert_eq!(failed["h3"]["error"], "UDP unavailable");
        assert_eq!(failed["verification_scope"]["h3_template"], "local_two_origin_calibration");
        assert_eq!(failed["verification_scope"]["business_request_protocol"], "per_connection_logs");
        assert_eq!(failed["verification_scope"]["cf_acceptance"], "not_verified");
        assert!(failed["not_verified"].as_array().unwrap().contains(&serde_json::json!("quic_h3_end_to_end")));
        assert!(!failed["not_verified"].as_array().unwrap().contains(&serde_json::json!("quic_h3")));
        templates.h3.reset();
        let reset: serde_json::Value = serde_json::from_str(&templates.status_json()).unwrap();
        assert_eq!(reset["h3"]["error"], serde_json::Value::Null);
        assert_eq!(reset["verification_scope"], failed["verification_scope"]);
    }

    #[test]
    fn non_chromium_order_change_is_calibrated_without_losing_http_sample() {
        // 合成顺序变化只验证算法，不声称 Safari 实际开启了乱序。
        let reference = crate::presets::by_id("ios-safari18").unwrap();
        assert!(!browser_tls::is_chromium(&reference.hello));
        let templates = FingerprintTemplates::new(None);
        templates.record_hello(&reference.hello);
        let mut request = Request::builder()
            .header("user-agent", "Fixture-WebKit/1")
            .header("sec-fetch-mode", "cors")
            .body(())
            .unwrap();
        request.extensions_mut().insert(reference.early_frames);
        request.extensions_mut().insert(reference.pseudo_order);
        templates.observe_request(&request);
        let mut next = serde_json::to_value(&reference.hello).unwrap();
        next["extensions"].as_array_mut().unwrap().swap(1, 2);
        templates.record_hello(&serde_json::from_value(next).unwrap());
        let status: serde_json::Value = serde_json::from_str(&templates.status_json()).unwrap();
        assert_eq!(status["tls_permute_extensions"], true);
        assert_eq!(status["ready"], true);
    }

    #[test]
    fn damaged_or_wrong_ua_cache_does_not_suppress_probe() {
        let path =
            std::env::temp_dir().join(format!("fluxdo-cache-scenarios-{}.json", uuid_for_test()));
        for contents in [b"{broken".to_vec(), vec![b'x'; 256 * 1024 + 1], {
            let mut template = crate::presets::by_id("ios-safari18").unwrap();
            template.user_agent = Some("old-runtime".into());
            template.tls_permute_extensions = Some(false);
            template.low_entropy_client_hints = Some(Vec::new());
            serde_json::to_vec(&template).unwrap()
        }] {
            std::fs::write(&path, contents).unwrap();
            let templates = FingerprintTemplates::with_profile(
                Some(path.clone()),
                "linux",
                Some("new-runtime"),
            );
            let status: serde_json::Value = serde_json::from_str(&templates.status_json()).unwrap();
            assert_eq!(status["ready"], false);
            assert!(templates.captured_snapshot().is_none());
        }
        std::fs::remove_file(path).unwrap();
    }
    #[test]
    fn explicit_preset_ignores_cache_and_capture_without_overwriting_auto_cache() {
        let path = std::env::temp_dir().join(format!("fluxdo-pinned-{}.json", uuid_for_test()));
        let mut cached = crate::presets::by_id("android-webview133").unwrap();
        cached.cache_revision = Some(cache_revision());
        cached.tls_permute_extensions = Some(true);
        cached.low_entropy_client_hints = Some(Vec::new());
        cached.user_agent = Some("cached-lab".into());
        let original = serde_json::to_vec(&cached).unwrap();
        std::fs::write(&path, &original).unwrap();
        let pinned = FingerprintTemplates::with_selection(
            Some(path.clone()),
            "android",
            Some("Chrome/156.0"),
            Some("ios-safari26"),
        )
        .unwrap();
        pinned.record_hello(&cached.hello);
        let mut request = Request::builder()
            .header("user-agent", "Chrome/156.0")
            .body(())
            .unwrap();
        request.extensions_mut().insert(cached.early_frames);
        request.extensions_mut().insert(cached.pseudo_order);
        pinned.observe_request(&request);
        pinned.maybe_persist();
        let selected = pinned.snapshot().unwrap();
        assert_eq!(selected.source, TemplateSource::Builtin("ios-safari26"));
        assert_eq!(selected.generation, 0);
        assert!(pinned.captured_snapshot().is_none());
        assert_eq!(std::fs::read(&path).unwrap(), original);
        let auto = FingerprintTemplates::with_selection(Some(path.clone()), "android", None, None)
            .unwrap();
        assert_eq!(auto.snapshot().unwrap().source, TemplateSource::Cached);
        assert!(
            FingerprintTemplates::with_selection(None, "android", None, Some("missing")).is_err()
        );
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn fallback_does_not_suppress_probe_or_persist_as_capture() {
        let path = std::env::temp_dir().join(format!("fluxdo-preset-{}.json", uuid_for_test()));
        let templates =
            FingerprintTemplates::with_profile(Some(path.clone()), "android", Some("Chrome/133.0"));
        let preset = templates.snapshot().unwrap();
        assert_eq!(preset.source, TemplateSource::Builtin("android-webview133"));
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&templates.status_json()).unwrap()["ready"],
            false
        );
        templates.maybe_persist();
        assert!(!path.exists());
        templates.record_hello(&preset.hello);
        assert_eq!(
            templates.snapshot().unwrap().source,
            preset.source,
            "TLS 未配齐 H2 时仍使用完整预置"
        );
        let mut request = Request::builder()
            .header("user-agent", "Chrome/133.0")
            .header("sec-fetch-mode", "cors")
            .header("accept-encoding", "gzip, br")
            .body(())
            .unwrap();
        request.extensions_mut().insert(preset.early_frames);
        request.extensions_mut().insert(preset.pseudo_order);
        templates.observe_request(&request);
        let sampled = templates.snapshot().unwrap();
        assert_eq!(sampled.source, TemplateSource::Sampled);
        assert!(sampled.generation > preset.generation);
        assert!(!path.exists(), "首个握手不能把未校准模板写入缓存");
        templates.record_hello(&sampled.hello);
        assert!(path.exists());
        let valid =
            FingerprintTemplates::with_profile(Some(path.clone()), "android", Some("Chrome/133.0"));
        assert_eq!(valid.snapshot().unwrap().source, TemplateSource::Cached);
        let changed =
            FingerprintTemplates::with_profile(Some(path.clone()), "android", Some("Chrome/149.0"));
        assert_eq!(
            changed.snapshot().unwrap().source,
            TemplateSource::Builtin("android-chrome149")
        );
        assert!(changed.captured_snapshot().is_none());
        std::fs::remove_file(path).unwrap();
    }
    fn uuid_for_test() -> u128 {
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    }
    #[test]
    fn corrupt_cache_uses_preset_and_missing_platform_uses_standard() {
        let path = std::env::temp_dir().join(format!("fluxdo-bad-preset-{}.json", uuid_for_test()));
        std::fs::write(&path, b"{broken").unwrap();
        let templates = FingerprintTemplates::with_profile(
            Some(path.clone()),
            "ios",
            Some("AppleWebKit/605 Version/26.0"),
        );
        assert_eq!(
            templates.snapshot().unwrap().source,
            TemplateSource::Builtin("ios-safari26")
        );
        let linux = FingerprintTemplates::with_profile(None, "linux", Some("WebKitGTK"));
        assert!(linux.snapshot().is_none());
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn connection_randomness_does_not_rotate_profile() {
        let original: ClientHello = serde_json::from_value(chrome()).unwrap();
        let mut next = chrome();
        for ext in next["extensions"].as_array_mut().unwrap() {
            if ext.get("ServerName").is_some() {
                ext["ServerName"] = "cdn.ldstatic.com".into();
            }
            if let Some(ech) = ext.pointer_mut("/EncryptedClientHello/Outer/payload") {
                *ech = serde_json::json!([1, 2, 3]);
            }
            if let Some(opaque) = ext.get_mut("Opaque") {
                if opaque["id"] == 51 {
                    // 改公钥，不改组别/长度
                    let data = opaque["data"].as_array_mut().unwrap();
                    let last = data.len() - 1;
                    data[last] = serde_json::json!(42);
                }
                if opaque["id"] == 56026 {
                    opaque["id"] = serde_json::json!(2570);
                }
            }
        }
        next["extensions"].as_array_mut().unwrap().reverse();
        let next: ClientHello = serde_json::from_value(next).unwrap();
        assert_eq!(profile_hash(&original), profile_hash(&next));
        let templates = FingerprintTemplates::default();
        templates.record_hello(&original);
        templates.record_hello(&next);
        // 首次确认乱序策略会淘汰未校准连接；之后的随机值/顺序变化不再换代。
        let calibrated = templates.state.lock().generation;
        templates.record_hello(&original);
        templates.record_hello(&next);
        assert_eq!(templates.state.lock().generation, calibrated);
    }
    #[test]
    fn hpack_uses_shorter_literals_and_preserves_sensitive_fields() {
        use rama::bytes::BytesMut;
        use rama::http::proto::h2::hpack::{Decoder, Encoder, Header};
        use std::{io::Cursor, ops::ControlFlow};
        for (value, huffman) in [("~~~~", false), ("PATCH", false), ("aaaaaaaa", true), ("", false)] {
            for sensitive in [false, true] {
                let mut value_header = rama::http::HeaderValue::from_str(value).unwrap();
                value_header.set_sensitive(sensitive);
                let name = rama::http::HeaderName::from_static("content-type");
                let mut wire = BytesMut::new();
                Encoder::default().encode([Header::Field { name: Some(name.clone()), value: value_header.clone() }], &mut wire);
                // content-type 的静态表索引为 31；敏感字段的 4-bit 索引需要两个字节。
                let value_offset = if sensitive { 2 } else { 1 };
                assert_eq!(wire[value_offset] & 0x80 != 0, huffman, "value={value:?}, sensitive={sensitive}");
                if !huffman { assert!(wire.ends_with(value.as_bytes())); }
                let mut decoded = Vec::new();
                Decoder::default().decode(&mut Cursor::new(&mut wire), |header| {
                    decoded.push(header); ControlFlow::Continue(())
                }).unwrap();
                assert_eq!(decoded, vec![Header::Field { name, value: value_header }]);
                if let Header::Field { value, .. } = &decoded[0] { assert_eq!(value.is_sensitive(), sensitive); }
            }
        }
    }

    #[test]
    fn explicit_hpack_indexing_respects_capacity_and_sensitive_markers() {
        use rama::http::{HeaderName, HeaderValue, proto::h2::hpack::{Encoder, Header}};
        for length in [3100, 5000] {
            for sensitive in [false, true] {
                let mut value = HeaderValue::from_str(&"e".repeat(length)).unwrap();
                value.set_hpack_indexing(Some(true));
                value.set_sensitive(sensitive);
                let mut encoder = Encoder::default();
                for repeated in [false, true] {
                    let mut bytes = rama::bytes::BytesMut::new();
                    encoder.encode([Header::Field { name: Some(HeaderName::from_static("if-none-match")), value: value.clone() }], &mut bytes);
                    if sensitive { assert_eq!(bytes[0] & 240, 16); }
                    else if length > 4096 { assert_eq!(bytes[0] & 240, 0); }
                    else { assert_eq!(bytes[0] & 128 != 0, repeated); }
                }
            }
        }
    }

    #[test]
    fn native_android_padding_presence_does_not_reset_calibration() {
        let samples: Vec<ClientHello> = serde_json::from_str(include_str!(
            "../tests/fixtures/android124_padding_presence.json"
        )).unwrap();
        let padding = |hello: &ClientHello| hello.extensions().iter().any(|e| u16::from(e.id()) == 21);
        assert!(padding(&samples[0]));
        assert!(!padding(&samples[1]));
        assert_eq!(profile_hash(&samples[0]), profile_hash(&samples[1]));
        let templates = FingerprintTemplates::new(None);
        templates.record_hello(&samples[0]);
        templates.record_hello(&samples[1]);
        assert_eq!(templates.state.lock().tls_permute_extensions, Some(true));
    }

    #[test]
    fn protocol_capability_change_rotates_profile() {
        let original: ClientHello = serde_json::from_value(chrome()).unwrap();
        let mut next = chrome();
        next["cipher_suites"].as_array_mut().unwrap().pop();
        let next: ClientHello = serde_json::from_value(next).unwrap();
        assert_ne!(profile_hash(&original), profile_hash(&next));
    }

    #[test]
    fn order_policy_comes_from_observed_connections_not_chromium_brand() {
        let reference: FingerprintTemplate = serde_json::from_str(include_str!(
            "../tests/fixtures/chromium99_linux_probe.json"
        ))
        .unwrap();
        let templates = FingerprintTemplates::new(None);
        templates.record_hello(&reference.hello);
        assert_eq!(templates.state.lock().tls_permute_extensions, None);
        templates.record_hello(&reference.hello);
        assert_eq!(templates.state.lock().tls_permute_extensions, Some(false));
        let mut shuffled = serde_json::to_value(&reference.hello).unwrap();
        shuffled["extensions"].as_array_mut().unwrap().swap(1, 2);
        let shuffled = serde_json::from_value(shuffled).unwrap();
        let generation = templates.state.lock().generation;
        templates.record_hello(&shuffled);
        assert_eq!(templates.state.lock().tls_permute_extensions, Some(true));
        assert!(templates.state.lock().generation > generation);
        templates.record_hello(&shuffled);
        assert_eq!(templates.state.lock().tls_permute_extensions, Some(true));
    }

    #[test]
    fn legacy_cache_requires_new_backend_calibration() {
        let path = std::env::temp_dir().join(format!("fluxdo-legacy-{}.json", uuid_for_test()));
        std::fs::write(
            &path,
            include_str!("../tests/fixtures/chromium99_linux_probe.json"),
        )
        .unwrap();
        let templates = FingerprintTemplates::new(Some(path.clone()));
        assert!(templates.captured_snapshot().is_none());
        let status: serde_json::Value = serde_json::from_str(&templates.status_json()).unwrap();
        assert_eq!(status["ready"], false);
        assert_eq!(status["cache_state"], "schema_or_backend_changed");
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn cached_random_order_is_recalibrated_with_two_current_handshakes() {
        let path = std::env::temp_dir().join(format!("fluxdo-revalidate-{}.json", uuid_for_test()));
        let mut reference: FingerprintTemplate = serde_json::from_str(include_str!(
            "../tests/fixtures/ios15_5_wkwebview_probe.json"
        )).unwrap();
        reference.cache_revision = Some(cache_revision());
        reference.tls_permute_extensions = Some(true);
        std::fs::write(&path, serde_json::to_vec(&reference).unwrap()).unwrap();
        let templates = FingerprintTemplates::new(Some(path.clone()));
        assert_eq!(templates.state.lock().source, TemplateSource::Cached);
        templates.record_hello(&reference.hello);
        assert_eq!(templates.state.lock().tls_permute_extensions, None);
        templates.record_hello(&reference.hello);
        assert_eq!(templates.state.lock().tls_permute_extensions, Some(false));
        let status: serde_json::Value = serde_json::from_str(&templates.status_json()).unwrap();
        assert_eq!(status["needs_revalidation"], false);
        reference.cache_revision = Some("future-or-other-backend".into());
        std::fs::write(&path, serde_json::to_vec(&reference).unwrap()).unwrap();
        assert!(FingerprintTemplates::new(Some(path.clone())).captured_snapshot().is_none());
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn cold_start_revalidation_keeps_cached_connection_identity() {
        let path = std::env::temp_dir().join(format!("fluxdo-cold-start-{}.json", uuid_for_test()));
        let mut reference = crate::presets::by_id("android-webview133").unwrap();
        reference.cache_revision = Some(cache_revision());
        reference.tls_permute_extensions = Some(true);
        reference.low_entropy_client_hints = Some(Vec::new());
        reference.user_agent = Some("cold-start-lab".into());
        std::fs::write(&path, serde_json::to_vec(&reference).unwrap()).unwrap();
        let templates = FingerprintTemplates::new(Some(path.clone()));
        let cached = templates.snapshot().unwrap().connection_identity();

        // 本进程第一次握手清空了顺序策略：业务请求仍按缓存回放，连接身份不变
        templates.record_hello(&reference.hello);
        let during = templates.snapshot().unwrap();
        assert_eq!(during.source, TemplateSource::Cached);
        assert_eq!(during.connection_identity(), cached);

        let mut permuted = serde_json::to_value(&reference.hello).unwrap();
        permuted["extensions"].as_array_mut().unwrap().swap(1, 2);
        templates.record_hello(&serde_json::from_value(permuted).unwrap());
        let mut request = Request::builder()
            .header("user-agent", "cold-start-lab")
            .header("sec-fetch-mode", "cors")
            .body(())
            .unwrap();
        request.extensions_mut().insert(reference.early_frames.clone());
        request.extensions_mut().insert(reference.pseudo_order.clone());
        templates.observe_request(&request);

        // 校准结果与缓存一致：改用新采样，但启动期建立的连接仍可复用
        let sampled = templates.snapshot().unwrap();
        assert_eq!(sampled.source, TemplateSource::Sampled);
        assert!(sampled.is_calibrated());
        assert_eq!(sampled.connection_identity(), cached);
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn headers_priority_is_encoded_before_hpack_without_polluting_continuation() {
        use rama::bytes::{BufMut, BytesMut};
        use rama::http::{HeaderMap, Method};
        use rama::http::proto::h2::{frame::{Headers, Pseudo, StreamId}, hpack};
        for priority in [None, Some(StreamDependency::new(StreamId::zero(), 219, true))] {
            let pseudo = Pseudo::request(Method::GET, &"https://localhost/test".parse().unwrap(), None);
            let mut fields = HeaderMap::new();
            fields.insert("x-test", "a".repeat(40_000).parse().unwrap());
            let frame = Headers::new(StreamId::from(1), pseudo, fields, priority.clone());
            let mut encoder = hpack::Encoder::default();
            let mut buf = BytesMut::new();
            let continuation = frame.encode(&mut encoder, &mut (&mut buf).limit(16_384 + 9)).unwrap();
            assert_eq!(buf[3], 1);
            assert_eq!(buf[4] & 0x20 != 0, priority.is_some());
            if priority.is_some() { assert_eq!(&buf[9..14], &[0x80, 0, 0, 0, 219]); }
            let mut tail = BytesMut::new();
            continuation.encode(&mut (&mut tail).limit(16_384 + 9));
            assert_eq!(tail[3], 9);
            assert_eq!(tail[4] & 0x20, 0);
        }
    }

    #[test]
    fn frozen_ua_does_not_reuse_cache_across_runtime_changes() {
        let path = std::env::temp_dir().join(format!("fluxdo-runtime-{}.json", uuid_for_test()));
        let mut reference: FingerprintTemplate = serde_json::from_str(include_str!(
            "../tests/fixtures/ios15_5_wkwebview_probe.json"
        ))
        .unwrap();
        // 模拟两个实际系统版本返回同一 UA；不把 UA 中的系统字段当真实版本。
        reference.user_agent = Some("frozen-apple-ua".into());
        reference.runtime_identity = Some("ios-runtime-A".into());
        reference.cache_revision = Some(cache_revision());
        std::fs::write(&path, serde_json::to_vec(&reference).unwrap()).unwrap();
        for (runtime, reuse) in [("ios-runtime-A", true), ("ios-runtime-B", false)] {
            let templates = FingerprintTemplates::with_runtime_selection(
                Some(path.clone()),
                "ios",
                Some("frozen-apple-ua"),
                None,
                Some(runtime),
            )
            .unwrap();
            assert_eq!(templates.captured_snapshot().is_some(), reuse);
            let status: serde_json::Value = serde_json::from_str(&templates.status_json()).unwrap();
            assert_eq!(status["ready"], reuse);
        }
        reference.runtime_identity = None;
        std::fs::write(&path, serde_json::to_vec(&reference).unwrap()).unwrap();
        let templates = FingerprintTemplates::with_runtime_selection(
            Some(path.clone()),
            "ios",
            Some("frozen-apple-ua"),
            None,
            Some("ios-runtime-B"),
        )
        .unwrap();
        assert!(
            templates.captured_snapshot().is_none(),
            "旧缓存没有宿主版本时必须重采"
        );
        templates.record_hello(&reference.hello);
        templates.record_hello(&reference.hello);
        let mut request = Request::builder()
            .header("user-agent", "frozen-apple-ua")
            .body(())
            .unwrap();
        request.extensions_mut().insert(reference.early_frames);
        request.extensions_mut().insert(reference.pseudo_order);
        templates.observe_probe_fetch(&request);
        let saved: FingerprintTemplate =
            serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
        assert_eq!(saved.runtime_identity.as_deref(), Some("ios-runtime-B"));
        let restored = FingerprintTemplates::with_runtime_selection(
            Some(path.clone()),
            "ios",
            Some("frozen-apple-ua"),
            None,
            Some("ios-runtime-B"),
        )
        .unwrap();
        assert!(restored.captured_snapshot().is_some());
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn navigation_cannot_persist_incomplete_fetch_and_client_hints() {
        let path = std::env::temp_dir().join(format!("fluxdo-fetch-{}.json", uuid_for_test()));
        let reference: FingerprintTemplate = serde_json::from_str(include_str!(
            "../tests/fixtures/chromium99_linux_probe.json"
        ))
        .unwrap();
        let templates = FingerprintTemplates::new(Some(path.clone()));
        templates.record_hello(&reference.hello);
        templates.record_hello(&reference.hello);
        let mut request = Request::builder()
            .header("user-agent", "Chrome/99.0")
            .header("sec-fetch-mode", "navigate")
            .body(())
            .unwrap();
        request.extensions_mut().insert(reference.early_frames);
        request.extensions_mut().insert(reference.pseudo_order);
        templates.observe_request(&request);
        assert!(!path.exists());
        request
            .headers_mut()
            .insert("sec-fetch-mode", "cors".parse().unwrap());
        request
            .headers_mut()
            .insert("sec-ch-ua", "\"Chromium\";v=\"99\"".parse().unwrap());
        request
            .headers_mut()
            .insert("sec-ch-ua-full-version", "99.0.0.0".parse().unwrap());
        templates.observe_request(&request);
        let saved: FingerprintTemplate =
            serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
        assert_eq!(
            saved.low_entropy_client_hints.unwrap(),
            vec![("sec-ch-ua".into(), "\"Chromium\";v=\"99\"".into())]
        );
        assert_eq!(saved.tls_permute_extensions, Some(false));
        assert!(
            serde_json::from_str::<serde_json::Value>(&templates.status_json()).unwrap()["ready"]
                .as_bool()
                .unwrap()
        );
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn ua_change_invalidates_h3_and_request_fields_before_the_next_fetch() {
        let reference = crate::presets::by_id("android-webview133").unwrap();
        let templates = FingerprintTemplates::new(None);
        let epoch = templates.record_hello(&reference.hello);
        templates.record_hello(&reference.hello);
        let mut request = Request::builder()
            .version(rama::http::Version::HTTP_2)
            .header("user-agent", "UA-A")
            .header("accept-language", "zh-CN")
            .header("accept-encoding", "br")
            .header("sec-ch-ua", "old")
            .body(())
            .unwrap();
        request.extensions_mut().insert(reference.early_frames);
        request.extensions_mut().insert(reference.pseudo_order);
        templates.observe_probe_fetch_for_epoch(&request, epoch);
        templates.observe_probe_hpack_for_epoch(&request, epoch);
        let before = templates.prepared_snapshot().unwrap();
        assert!(before.is_calibrated());
        assert!(before.hpack_indexing.is_some());
        assert!(before.fetch_h2_priority.is_some());
        let h3_epoch = templates.h3.epoch();
        templates.test_set_h3_revision(Some(7));
        templates.h3.connection_failure(h3_epoch, 10001, "旧轮次");
        templates.observe_request_for_epoch(&request, epoch);
        assert_eq!(templates.h3.epoch(), h3_epoch);
        assert_eq!(
            templates.current_pool_identity(Some("UA-A"), true).1,
            Some(7)
        );

        request.headers_mut().clear();
        request
            .headers_mut()
            .insert("user-agent", "UA-B".parse().unwrap());
        templates.observe_request_for_epoch(&request, epoch);
        let nav = templates.prepared_snapshot().unwrap();
        assert_eq!(templates.h3.epoch(), h3_epoch + 1);
        assert!(templates.h3.status()["error"].is_null());
        assert_eq!(templates.current_pool_identity(Some("UA-A"), true).1, None);
        assert_eq!(nav.user_agent.as_deref(), Some("UA-B"));
        assert!(!nav.is_calibrated());
        assert!(nav.accept_language.is_none());
        assert!(nav.accept_encoding.is_none());
        assert!(nav.low_entropy_client_hints.is_none());
        assert!(nav.fetch_header_order.is_empty());
        assert!(nav.fetch_h2_priority.is_none());
        assert!(nav.hpack_indexing.is_none());
        templates
            .h3
            .connection_failure(h3_epoch, 10001, "旧连接迟到");
        templates.observe_probe_fetch_for_epoch(&request, epoch);
        let after = templates.prepared_snapshot().unwrap();
        assert!(after.is_calibrated());
        assert!(after.accept_language.is_none());
        assert_eq!(after.connection_identity(), before.connection_identity());
        assert_eq!(templates.h3.epoch(), h3_epoch + 1);
        assert!(templates.h3.status()["error"].is_null());
    }

    #[test]
    fn older_connections_cannot_roll_back_ua_with_the_same_tls_profile() {
        let reference = crate::presets::by_id("android-webview133").unwrap();
        let templates = FingerprintTemplates::new(None);
        let first = templates.record_hello(&reference.hello);
        let latest = templates.record_hello(&reference.hello);
        let mut request = Request::builder()
            .version(rama::http::Version::HTTP_2)
            .header("user-agent", "UA-A")
            .body(())
            .unwrap();
        request.extensions_mut().insert(reference.early_frames);
        request.extensions_mut().insert(reference.pseudo_order);
        templates.observe_request_for_epoch(&request, latest);
        templates.observe_probe_fetch_for_epoch(&request, first);
        let original = templates.prepared_snapshot().unwrap();
        assert!(original.is_calibrated());

        let mut other = Request::builder()
            .header("user-agent", "UA-B")
            .body(())
            .unwrap();
        other.extensions_mut().insert(original.early_frames.clone());
        other.extensions_mut().insert(original.pseudo_order.clone());
        templates.observe_probe_fetch_for_epoch(&other, first);
        assert!(Arc::ptr_eq(
            &original,
            &templates.prepared_snapshot().unwrap()
        ));

        let next = templates.record_hello(&reference.hello);
        templates.observe_probe_fetch_for_epoch(&other, next);
        let current = templates.prepared_snapshot().unwrap();
        assert_eq!(current.user_agent.as_deref(), Some("UA-B"));
        let h3_epoch = templates.h3.epoch();
        templates.observe_probe_fetch_for_epoch(&request, latest);
        // 即使旧连接的请求碰巧也带了新 UA，仍不允许它发布迟到的 HPACK 观察。
        request
            .headers_mut()
            .insert("user-agent", "UA-B".parse().unwrap());
        templates.observe_probe_hpack_for_epoch(&request, first);
        assert!(Arc::ptr_eq(
            &current,
            &templates.prepared_snapshot().unwrap()
        ));
        assert_eq!(templates.h3.epoch(), h3_epoch);
    }

    #[test]
    fn settings_ack_timing_keeps_h2_connections_and_h3_calibration() {
        let reference: FingerprintTemplate = serde_json::from_str(include_str!(
            "../tests/fixtures/chromium99_linux_probe.json"
        ))
        .unwrap();
        let templates = FingerprintTemplates::new(None);
        templates.record_hello(&reference.hello);
        let epoch = templates.record_hello(&reference.hello);
        let mut request = Request::builder()
            .header("user-agent", "same-UA")
            .body(())
            .unwrap();
        let with_ack = reference.early_frames;
        let mut raw = serde_json::to_value(&with_ack).unwrap();
        let ack = raw.as_array_mut().unwrap().pop().unwrap();
        assert_eq!(ack["Settings"]["flags"], 1);
        let without_ack: EarlyFrameCapture = serde_json::from_value(raw).unwrap();
        request.extensions_mut().insert(reference.pseudo_order);
        request.extensions_mut().insert(without_ack.clone());
        templates.observe_probe_fetch_for_epoch(&request, epoch);
        templates.test_set_h3_revision(Some(9));
        let key = templates.current_pool_identity(Some("same-UA"), true);
        let h3_epoch = templates.h3.epoch();
        assert_eq!(key.1, Some(9));
        for frames in [with_ack, without_ack] {
            let count = frames.as_slice().len();
            request.extensions_mut().insert(frames);
            templates.observe_probe_fetch_for_epoch(&request, epoch);
            let current = templates.prepared_snapshot().unwrap();
            assert_eq!(current.early_frames.as_slice().len(), count);
            assert_eq!(templates.current_pool_identity(Some("same-UA"), true), key);
            assert_eq!(templates.h3.epoch(), h3_epoch);
        }
    }

    #[test]
    fn frozen_ua_with_changed_h2_rotates_pool_identity_and_h3() {
        let a = crate::presets::by_id("android-webview133").unwrap();
        let b = crate::presets::by_id("ios-safari18").unwrap();
        let templates = FingerprintTemplates::new(None);
        templates.record_hello(&a.hello);
        let epoch = templates.record_hello(&a.hello);
        let mut request = Request::builder()
            .header("user-agent", "frozen")
            .body(())
            .unwrap();
        request.extensions_mut().insert(a.early_frames);
        request.extensions_mut().insert(a.pseudo_order);
        templates.observe_probe_fetch_for_epoch(&request, epoch);
        let first = templates.current_pool_identity(Some("frozen"), false).0;
        let h3_epoch = templates.h3.epoch();
        templates.test_set_h3_revision(Some(3));
        request.extensions_mut().insert(b.early_frames);
        request.extensions_mut().insert(b.pseudo_order);
        templates.observe_probe_fetch_for_epoch(&request, epoch);
        let (second, h3) = templates.current_pool_identity(Some("frozen"), true);
        assert!(first.is_some() && second.is_some());
        assert_ne!(first, second);
        assert_eq!(h3, None);
        assert_eq!(templates.h3.epoch(), h3_epoch + 1);
        templates.observe_probe_fetch_for_epoch(&request, epoch);
        assert_eq!(templates.h3.epoch(), h3_epoch + 1);

        templates.record_hello(&b.hello);
        let status = templates.status_snapshot(SnapshotScope::Status);
        assert_eq!(status.tls_observations, 1);
        assert!(status.needs_revalidation);
        assert!(!status.ready);
    }

    #[test]
    fn observed_ua_mismatch_retires_unknown_startup_cache_before_second_hello() {
        let path = std::env::temp_dir().join(format!("fluxdo-ua-{}.json", uuid_for_test()));
        let mut cached = crate::presets::by_id("android-webview133").unwrap();
        cached.cache_revision = Some(cache_revision());
        cached.user_agent = Some("cached-A".into());
        cached.tls_permute_extensions = Some(true);
        cached.low_entropy_client_hints = Some(Vec::new());
        std::fs::write(&path, serde_json::to_vec(&cached).unwrap()).unwrap();
        let templates = FingerprintTemplates::new(Some(path.clone()));
        std::fs::remove_file(&path).unwrap();
        let epoch = templates.record_hello(&cached.hello);
        assert_eq!(templates.snapshot().unwrap().source, TemplateSource::Cached);
        let mut request = Request::builder()
            .header("user-agent", "runtime-B")
            .body(())
            .unwrap();
        request.extensions_mut().insert(cached.early_frames);
        request.extensions_mut().insert(cached.pseudo_order);
        templates.observe_request_for_epoch(&request, epoch);
        let now = templates.prepared_snapshot().unwrap();
        assert_eq!(now.user_agent.as_deref(), Some("runtime-B"));
        assert!(!now.is_calibrated());
        assert_eq!(
            templates.status_snapshot(SnapshotScope::Status).cache_state,
            "user_agent_changed"
        );
        assert!(!path.exists());
    }

    #[test]
    fn ua_change_persists_new_fetch_without_waiting_for_the_throttle() {
        let path = std::env::temp_dir().join(format!("fluxdo-ua-save-{}.json", uuid_for_test()));
        let reference = crate::presets::by_id("android-webview133").unwrap();
        let templates = FingerprintTemplates::new(Some(path.clone()));
        templates.record_hello(&reference.hello);
        let epoch = templates.record_hello(&reference.hello);
        let mut request = Request::builder()
            .header("user-agent", "UA-A")
            .body(())
            .unwrap();
        request.extensions_mut().insert(reference.early_frames);
        request.extensions_mut().insert(reference.pseudo_order);
        templates.observe_probe_fetch_for_epoch(&request, epoch);
        let saved = || -> FingerprintTemplate {
            serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap()
        };
        assert_eq!(saved().user_agent.as_deref(), Some("UA-A"));
        let h3_epoch = templates.h3.epoch();
        request
            .headers_mut()
            .insert("accept-language", "en-US".parse().unwrap());
        templates.observe_probe_fetch_for_epoch(&request, epoch);
        assert_eq!(templates.h3.epoch(), h3_epoch);
        request.headers_mut().remove("accept-language");
        request
            .headers_mut()
            .insert("user-agent", "UA-B".parse().unwrap());
        templates.observe_probe_fetch_for_epoch(&request, epoch);
        let fresh = saved();
        assert_eq!(fresh.user_agent.as_deref(), Some("UA-B"));
        assert!(fresh.accept_language.is_none());
        drop(templates);

        // 同 UA 也要在观察到不同 TLS 能力时立刻停止回放旧缓存。
        let templates = FingerprintTemplates::new(Some(path.clone()));
        assert_eq!(templates.snapshot().unwrap().source, TemplateSource::Cached);
        let updated = crate::presets::by_id("ios-safari18").unwrap();
        templates.record_hello(&updated.hello);
        assert!(templates.captured_snapshot().is_none());
        assert!(matches!(
            templates.snapshot().map(|t| t.source),
            None | Some(TemplateSource::Builtin(_))
        ));
        assert_eq!(
            templates.status_snapshot(SnapshotScope::Status).cache_state,
            "tls_profile_changed"
        );
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn first_field_none_to_some_publishes_new_snapshot_and_header_only_changes_keep_identity() {
        let reference = crate::presets::by_id("android-webview133").unwrap();
        let templates = FingerprintTemplates::new(None);

        // 两次握手完成 TLS 顺序校准
        templates.record_hello(&reference.hello);
        templates.record_hello(&reference.hello);

        // 首次采样 H2 + UA（不含 accept-language、不含 fetch）
        let mut nav = Request::builder()
            .header("user-agent", "UA-One")
            .header("sec-fetch-mode", "navigate")
            .body(())
            .unwrap();
        nav.extensions_mut().insert(reference.early_frames.clone());
        nav.extensions_mut().insert(reference.pseudo_order.clone());
        templates.observe_request(&nav);
        let first = templates.prepared_snapshot().expect("应发布首次快照");
        assert!(!first.is_calibrated());
        assert!(first.accept_language.is_none());

        // 首次从 None -> Some 补齐 fetch/client hints/accept-language：必须发布新快照并变为已校准
        let mut fetch1 = Request::builder()
            .header("user-agent", "UA-One")
            .header("sec-fetch-mode", "cors")
            .header("accept-language", "zh-CN,zh;q=0.9")
            .header("accept-encoding", "gzip, br")
            .header("sec-ch-ua", "\"Chromium\";v=\"133\"")
            .body(())
            .unwrap();
        fetch1.extensions_mut().insert(reference.early_frames.clone());
        fetch1.extensions_mut().insert(reference.pseudo_order.clone());
        templates.observe_request(&fetch1);
        let calibrated = templates.prepared_snapshot().expect("应发布校准快照");
        assert!(!Arc::ptr_eq(&first, &calibrated));
        assert!(calibrated.is_calibrated());
        assert_eq!(calibrated.accept_language.as_deref(), Some("zh-CN,zh;q=0.9"));
        let calibrated_identity = calibrated.connection_identity();

        // 仅请求头变化（UA / accept-language / fetch_header_order 变化）：发布新快照但连接身份不变，继续复用连接！
        let mut fetch2 = Request::builder()
            .header("user-agent", "UA-Two")
            .header("x-extra", "1")
            .header("sec-fetch-mode", "cors")
            .header("accept-language", "en-US,en;q=0.8")
            .header("accept-encoding", "gzip, br, zstd")
            .body(())
            .unwrap();
        fetch2.extensions_mut().insert(reference.early_frames.clone());
        fetch2.extensions_mut().insert(reference.pseudo_order.clone());
        templates.observe_request(&fetch2);
        let header_changed = templates.prepared_snapshot().unwrap();
        assert!(!Arc::ptr_eq(&calibrated, &header_changed));
        assert_eq!(header_changed.user_agent.as_deref(), Some("UA-Two"));
        assert_eq!(header_changed.accept_language.as_deref(), Some("en-US,en;q=0.8"));
        assert_eq!(
            header_changed.connection_identity(),
            calibrated_identity,
            "仅请求头变化时连接身份必须保持不变以复用已有连接"
        );
        // 连续两次读 prepared_snapshot 返回同一个 Arc 实例，零深拷贝
        let cloned = templates.prepared_snapshot().unwrap();
        assert!(Arc::ptr_eq(&header_changed, &cloned));
    }

    #[test]
    fn concurrent_sampling_and_reads_never_mix_cross_generation_fields() {
        let android = crate::presets::by_id("android-webview133").unwrap();
        let safari = crate::presets::by_id("ios-safari18").unwrap();
        let android_hash = profile_hash(&android.hello);
        let safari_hash = profile_hash(&safari.hello);
        assert_ne!(android_hash, safari_hash);

        let templates = Arc::new(FingerprintTemplates::new(None));
        let stop = Arc::new(AtomicBool::new(false));

        let writer = std::thread::spawn({
            let templates = templates.clone();
            let stop = stop.clone();
            let android = android.clone();
            let safari = safari.clone();
            move || {
                for i in 0..80 {
                    let (preset, ua) = if i % 2 == 0 {
                        (&android, "UA-Android")
                    } else {
                        (&safari, "UA-Safari")
                    };
                    templates.record_hello(&preset.hello);
                    let mut req = Request::builder()
                        .header("user-agent", ua)
                        .header("sec-fetch-mode", "cors")
                        .body(())
                        .unwrap();
                    req.extensions_mut().insert(preset.early_frames.clone());
                    req.extensions_mut().insert(preset.pseudo_order.clone());
                    templates.observe_request(&req);
                }
                stop.store(true, Ordering::Release);
            }
        });

        while !stop.load(Ordering::Acquire) {
            if let Some(snap) = templates.prepared_captured_snapshot() {
                // 预计算连接身份必须与快照内容 100% 一致（无跨代混合半成品）。
                assert_eq!(snap.connection_identity(), snap.template.connection_identity());
                assert_eq!(snap.is_calibrated(), snap.template.is_calibrated());
                let h = profile_hash(&snap.hello);
                assert!(h == android_hash || h == safari_hash);
            }
        }
        writer.join().unwrap();
    }

    #[tokio::test]
    async fn persist_panic_notifies_waiters_cleans_temp_and_allows_retry() {
        let dir = std::env::temp_dir().join(format!("fluxdo-persist-panic-{}", uuid_for_test()));
        let path = dir.join("template.json");
        let templates = FingerprintTemplates::new(Some(path.clone()));
        let mut template = crate::presets::by_id("android-webview133").unwrap();
        template.user_agent = Some("UA-Retry".into());
        template.tls_permute_extensions = Some(true);
        template.low_entropy_client_hints = Some(Vec::new());
        let candidate = Arc::new(PreparedTemplate::new(template));
        templates.test_set_before_rename(Some(Arc::new(|_, _| panic!("注入写盘异常"))));
        templates.maybe_persist_candidate(1, candidate.clone());
        let limit = Duration::from_secs(3);
        let error = tokio::time::timeout(limit, templates.flush_persist())
            .await
            .unwrap()
            .unwrap_err();
        assert!(error.to_string().contains("persist panicked"));
        assert!(templates.flush_persist_sync().is_err());
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 0);

        templates.test_set_before_rename(None);
        templates.maybe_persist_candidate(2, candidate);
        tokio::time::timeout(limit, templates.flush_persist())
            .await
            .unwrap()
            .unwrap();
        assert!(path.is_file());
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[tokio::test]
    async fn dropped_persist_worker_releases_pending_waiters() {
        let templates =
            FingerprintTemplates::new(Some(std::env::temp_dir().join(uuid_for_test().to_string())));
        let persist = templates.persist.get().unwrap().clone();
        {
            let mut queue = persist.queue.lock();
            queue.running = true;
            queue.highest_enqueued_seq = 2;
        }
        drop(PersistWorker {
            persist: persist.clone(),
            active: true,
        });
        assert!(!persist.queue.lock().running);
        assert!(templates.flush_persist_sync().is_err());
        assert!(
            tokio::time::timeout(Duration::from_secs(1), templates.flush_persist())
                .await
                .unwrap()
                .is_err()
        );
    }

    #[tokio::test]
    async fn stale_core_writer_cannot_overwrite_newer_core_and_rename_failure_retries_without_throttle() {
        let dir = std::env::temp_dir().join(format!(
            "fluxdo-mirror-persist-race-{}-{}",
            std::process::id(),
            uuid_for_test()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("fingerprint_template.json");
        let reference = crate::presets::by_id("android-webview133").unwrap();

        let make_fetch = |ua: &str| {
            let mut req = Request::builder()
                .header("user-agent", ua)
                .header("sec-fetch-mode", "cors")
                .body(())
                .unwrap();
            req.extensions_mut().insert(reference.early_frames.clone());
            req.extensions_mut().insert(reference.pseudo_order.clone());
            req
        };

        // 1. rename 失败时不开启 60s 节流，清理临时文件，并允许下一次采样立即重试落盘成功。
        let templates = FingerprintTemplates::new(Some(path.clone()));
        let fail_once = Arc::new(AtomicBool::new(true));
        *templates.persist.get().unwrap().writer.before_rename.lock() = Some(Arc::new({
            let fail_once = fail_once.clone();
            move |_, _| {
                if fail_once.swap(false, Ordering::AcqRel) {
                    Err(io::Error::new(io::ErrorKind::PermissionDenied, "injected rename failure"))
                } else {
                    Ok(())
                }
            }
        }));
        templates.record_hello(&reference.hello);
        templates.record_hello(&reference.hello);
        templates.observe_request(&make_fetch("UA-Retry-1"));
        let first_err = templates.flush_persist().await;
        assert!(
            first_err.is_err(),
            "首次 rename 失败必须向等待者返回 Err，绝不伪报成功"
        );
        assert!(!path.exists(), "首次 rename 失败后目标文件不应存在");
        // 同目录不能残留临时文件
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 0);
        // 失败未开启 60s 节流，立即再次采样必须立刻重试并原子落盘成功
        templates.observe_request(&make_fetch("UA-Retry-2"));
        templates.flush_persist().await.unwrap();
        let saved: FingerprintTemplate =
            serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
        assert_eq!(saved.user_agent.as_deref(), Some("UA-Retry-2"));

        // 2. 先写完再订阅 flush_persist()：基于 send_replace 必须立即返回绝不永久卡死。
        let quick_path = dir.join("already_finished.json");
        let quick = FingerprintTemplates::new(Some(quick_path.clone()));
        quick.record_hello(&reference.hello);
        quick.record_hello(&reference.hello);
        quick.observe_request(&make_fetch("UA-PreFinished"));
        // 故意先等待后台写盘完成后，再首次订阅调用 flush_persist()
        tokio::time::sleep(Duration::from_millis(80)).await;
        tokio::time::timeout(Duration::from_secs(1), quick.flush_persist())
            .await
            .expect("先写完再订阅 flush_persist() 必须立即返回而不卡死")
            .unwrap();
        let reloaded = FingerprintTemplates::new(Some(quick_path));
        assert_eq!(
            reloaded.captured_snapshot().unwrap().user_agent.as_deref(),
            Some("UA-PreFinished"),
            "异步写盘确认后新实例应立即可读盘成功"
        );

        // 3. 在旧写者写完临时文件、进入 commit_lock 之前由新 Core 接管路径并落盘：
        //    放行旧写者进入 commit_lock 后必因 instance_epoch 过期被拒，绝不覆盖新 Core！
        let race_path = dir.join("commit_lock_race.json");
        let old_core = Arc::new(FingerprintTemplates::new(Some(race_path.clone())));
        let entered_before_commit = Arc::new(std::sync::Barrier::new(2));
        let release_before_commit = Arc::new(std::sync::Barrier::new(2));
        *old_core
            .persist
            .get()
            .unwrap()
            .writer
            .before_commit_lock
            .lock() = Some(Arc::new({
            let entered = entered_before_commit.clone();
            let release = release_before_commit.clone();
            move || {
                entered.wait();
                release.wait();
            }
        }));
        old_core.record_hello(&reference.hello);
        old_core.record_hello(&reference.hello);
        old_core.observe_request(&make_fetch("UA-Old-Before-Commit"));
        tokio::task::spawn_blocking(move || entered_before_commit.wait())
            .await
            .unwrap();
        // 清理钩子，由新 Core 接管同一路径并完成落盘。
        *old_core
            .persist
            .get()
            .unwrap()
            .writer
            .before_commit_lock
            .lock() = None;
        let new_core = FingerprintTemplates::new(Some(race_path.clone()));
        new_core.record_hello(&reference.hello);
        new_core.record_hello(&reference.hello);
        new_core.observe_request(&make_fetch("UA-New-Core-Owner"));
        new_core.flush_persist().await.unwrap();

        // 放行旧写者进入 commit_lock：校验代际过期后删临时文件跳过，不得覆盖新 Core！
        tokio::task::spawn_blocking(move || release_before_commit.wait())
            .await
            .unwrap();
        old_core.flush_persist().await.unwrap();

        let final_saved: FingerprintTemplate =
            serde_json::from_slice(&std::fs::read(&race_path).unwrap()).unwrap();
        assert_eq!(
            final_saved.user_agent.as_deref(),
            Some("UA-New-Core-Owner"),
            "最后检查与 rename 之间新实例接管路径，旧写者绝不可覆写新实例缓存"
        );

        // 4. 同实例逆序入队：高版本 seq 先入队，迟到的低版本 seq 必须被队列丢弃，保留新快照！
        let order_path = dir.join("out_of_order.json");
        let ordered = FingerprintTemplates::new(Some(order_path.clone()));
        let mut t1 = reference.clone();
        t1.user_agent = Some("UA-Seq-1-Older".into());
        t1.tls_permute_extensions = Some(true);
        t1.low_entropy_client_hints = Some(Vec::new());
        let mut t2 = t1.clone();
        t2.user_agent = Some("UA-Seq-2-Newer".into());
        let p1 = Arc::new(PreparedTemplate::new(t1));
        let p2 = Arc::new(PreparedTemplate::new(t2));
        // 先投递 seq=2，再逆序投递 seq=1
        ordered.maybe_persist_candidate(2, p2);
        ordered.maybe_persist_candidate(1, p1);
        ordered.flush_persist().await.unwrap();
        let saved_ordered: FingerprintTemplate =
            serde_json::from_slice(&std::fs::read(&order_path).unwrap()).unwrap();
        assert_eq!(
            saved_ordered.user_agent.as_deref(),
            Some("UA-Seq-2-Newer"),
            "同实例逆序入队时队列必须丢弃低序号旧快照并保留高序号新快照"
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn dual_writer_reverse_delivery_rejects_stale_connection_http_observations() {
        let android = crate::presets::by_id("android-webview133").unwrap();
        let safari = crate::presets::by_id("ios-safari18").unwrap();
        assert_ne!(profile_hash(&android.hello), profile_hash(&safari.hello));

        let templates = FingerprintTemplates::new(None);

        // 连接 A 握手完成 -> 拿到 epoch_a
        let epoch_a = templates.record_hello(&android.hello);
        // 连接 B 握手完成（更换不同 TLS 指纹）-> 推进到 epoch_b
        let epoch_b = templates.record_hello(&safari.hello);
        let epoch_b_2 = templates.record_hello(&safari.hello);
        assert_ne!(epoch_a, epoch_b);
        assert!(epoch_b < epoch_b_2);
        // 两条同代连接都能继续补齐采样，代际边界前的连接 A 已失效。
        {
            let state = templates.state.lock();
            assert!(!state.accepts_hello(epoch_a));
            assert!(state.accepts_hello(epoch_b));
            assert!(state.accepts_hello(epoch_b_2));
        }

        // 连接 A 的 HTTP 观察迟到（反向交付：A hello -> B hello -> A HTTP -> B HTTP）
        let mut req_a = Request::builder()
            .header("user-agent", "UA-From-A-Stale")
            .header("sec-fetch-mode", "cors")
            .header("accept-language", "zh-CN")
            .body(())
            .unwrap();
        req_a.extensions_mut().insert(android.early_frames.clone());
        req_a.extensions_mut().insert(android.pseudo_order.clone());
        templates.observe_request_for_epoch(&req_a, epoch_a);
        assert!(
            templates.captured_snapshot().is_none(),
            "已过期连接 A 的迟到 HTTP 观察绝不能写入连接 B 的采样状态"
        );

        // 连接 B 的 HTTP 观察到达：最终快照精确配对 B 的 hello/H2/UA，绝不混入 A 的任何字段。
        let mut req_b = Request::builder()
            .header("user-agent", "UA-From-B-Fresh")
            .header("sec-fetch-mode", "cors")
            .header("accept-language", "en-US")
            .body(())
            .unwrap();
        req_b.extensions_mut().insert(safari.early_frames.clone());
        req_b.extensions_mut().insert(safari.pseudo_order.clone());
        templates.observe_request_for_epoch(&req_b, epoch_b);

        let snap = templates.prepared_captured_snapshot().expect("应发布连接 B 快照");
        assert_eq!(profile_hash(&snap.hello), profile_hash(&safari.hello));
        assert_eq!(snap.user_agent.as_deref(), Some("UA-From-B-Fresh"));
        assert_eq!(snap.accept_language.as_deref(), Some("en-US"));
        assert_eq!(
            serde_json::to_vec(&(&snap.early_frames, &snap.pseudo_order)).unwrap(),
            serde_json::to_vec(&(&safari.early_frames, &safari.pseudo_order)).unwrap(),
            "快照 H2 帧与伪头顺序必须严格匹配连接 B"
        );
    }

    #[test]
    fn sync_entry_first_complete_sample_is_immediately_readable_on_disk() {
        let dir = std::env::temp_dir().join(format!(
            "fluxdo-mirror-sync-read-{}-{}",
            std::process::id(),
            uuid_for_test()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("sync_template.json");
        let reference = crate::presets::by_id("android-webview133").unwrap();

        // 无 Tokio 运行时的同步入口完成后立即用新实例读盘成功。
        let templates = FingerprintTemplates::new(Some(path.clone()));
        let epoch = templates.record_hello(&reference.hello);
        templates.record_hello(&reference.hello);
        let mut req = Request::builder()
            .header("user-agent", "UA-Sync-Immediate")
            .header("sec-fetch-mode", "cors")
            .body(())
            .unwrap();
        req.extensions_mut().insert(reference.early_frames.clone());
        req.extensions_mut().insert(reference.pseudo_order.clone());
        templates.observe_request_for_epoch(&req, epoch);

        let reloaded = FingerprintTemplates::new(Some(path));
        assert_eq!(
            reloaded.captured_snapshot().unwrap().user_agent.as_deref(),
            Some("UA-Sync-Immediate")
        );
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn sync_persist_with_active_writer_waits_for_completion_before_returning() {
        let dir = std::env::temp_dir().join(format!(
            "fluxdo-mirror-sync-waiter-{}-{}",
            std::process::id(),
            uuid_for_test()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("sync_waiter.json");
        let reference = crate::presets::by_id("android-webview133").unwrap();
        let templates = Arc::new(FingerprintTemplates::new(Some(path.clone())));
        let epoch = templates.record_hello(&reference.hello);
        templates.record_hello(&reference.hello);

        let make_fetch = |ua: &str| {
            let mut req = Request::builder()
                .header("user-agent", ua)
                .header("sec-fetch-mode", "cors")
                .body(())
                .unwrap();
            req.extensions_mut().insert(reference.early_frames.clone());
            req.extensions_mut().insert(reference.pseudo_order.clone());
            req
        };

        // 暂停第 1 个写盘线程于写盘途中（queue.running == true）。
        let entered = Arc::new(std::sync::Barrier::new(2));
        let release = Arc::new(std::sync::Barrier::new(2));
        *templates
            .persist
            .get()
            .unwrap()
            .writer
            .before_commit_lock
            .lock() = Some(Arc::new({
            let entered = entered.clone();
            let release = release.clone();
            move || {
                entered.wait();
                release.wait();
            }
        }));

        let first_req = make_fetch("UA-Sync-First-Writer");
        let t1 = templates.clone();
        let first_writer = std::thread::spawn(move || {
            t1.observe_request_for_epoch(&first_req, epoch);
        });
        entered.wait();
        *templates
            .persist
            .get()
            .unwrap()
            .writer
            .before_commit_lock
            .lock() = None;

        // 清除节流标记（仅用于测试快速触发第 2 次落盘），在无 Tokio 运行时的同步线程中提交第 2 次采样：
        // 发现队列已有写者时必须阻塞等待至自己落盘完成再返回，不能带着 pending 提前返回！
        let second_done = Arc::new(AtomicBool::new(false));
        let second_req = make_fetch("UA-Sync-Second-Waiter");
        let t2 = templates.clone();
        let second_done_flag = second_done.clone();
        let second_writer = std::thread::spawn(move || {
            t2.observe_request_for_epoch(&second_req, epoch);
            second_done_flag.store(true, Ordering::Release);
        });

        // 在第 1 个写者尚未放行前，第 2 个同步调用绝不能提前返回。
        std::thread::sleep(Duration::from_millis(40));
        assert!(
            !second_done.load(Ordering::Acquire),
            "已有在途写者时同步路径不得提前返回，必须等待自己的 persist_seq 真正落盘完成"
        );

        // 放行第 1 个写者：它处理完第 1 份后继续排空队列中的第 2 份并唤醒同步等待者。
        release.wait();
        first_writer.join().unwrap();
        second_writer.join().unwrap();
        assert!(second_done.load(Ordering::Acquire));

        // 第 2 个同步线程返回当刻，磁盘上立即可读且必须已是第 2 份最新快照！
        let reloaded = FingerprintTemplates::new(Some(path));
        assert_eq!(
            reloaded.captured_snapshot().unwrap().user_agent.as_deref(),
            Some("UA-Sync-Second-Waiter")
        );
        templates.flush_persist_sync().unwrap();
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn older_sync_caller_waits_for_queued_newer_persist_and_sync_failure_propagates_error() {
        let dir = std::env::temp_dir().join(format!(
            "fluxdo-mirror-sync-order-fail-{}-{}",
            std::process::id(),
            uuid_for_test()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let reference = crate::presets::by_id("android-webview133").unwrap();

        // 1. 较新序号 seq=2 已入队但尚未落盘完成时，较旧同步调用 seq=1 到达：
        //    必须不覆写 seq=2，且不得提前返回，等待 seq=2 真正落盘完成后再返回！
        let order_path = dir.join("sync_older_waits_newer.json");
        let templates = Arc::new(FingerprintTemplates::new(Some(order_path.clone())));
        let mut t1 = reference.clone();
        t1.source = TemplateSource::Sampled;
        t1.cache_revision = Some(cache_revision());
        t1.user_agent = Some("UA-Sync-Seq-1-Older".into());
        t1.tls_permute_extensions = Some(true);
        t1.low_entropy_client_hints = Some(Vec::new());
        let mut t2 = t1.clone();
        t2.user_agent = Some("UA-Sync-Seq-2-Newer".into());
        let p1 = Arc::new(PreparedTemplate::new(t1));
        let p2 = Arc::new(PreparedTemplate::new(t2));

        let entered = Arc::new(std::sync::Barrier::new(2));
        let release = Arc::new(std::sync::Barrier::new(2));
        *templates
            .persist
            .get()
            .unwrap()
            .writer
            .before_commit_lock
            .lock() = Some(Arc::new({
            let entered = entered.clone();
            let release = release.clone();
            move || {
                entered.wait();
                release.wait();
            }
        }));

        let newer_thread = std::thread::spawn({
            let templates = templates.clone();
            let p2 = p2.clone();
            move || {
                templates.maybe_persist_candidate(2, p2);
            }
        });
        entered.wait();
        *templates
            .persist
            .get()
            .unwrap()
            .writer
            .before_commit_lock
            .lock() = None;

        // 此时 seq=2 已入队且正在写盘尚未落盘（磁盘还不存在 order_path）。
        assert!(!order_path.exists());
        let older_done = Arc::new(AtomicBool::new(false));
        let older_thread = std::thread::spawn({
            let templates = templates.clone();
            let p1 = p1.clone();
            let older_done = older_done.clone();
            move || {
                templates.maybe_persist_candidate(1, p1);
                older_done.store(true, Ordering::Release);
            }
        });

        std::thread::sleep(Duration::from_millis(40));
        assert!(
            !older_done.load(Ordering::Acquire),
            "较新序号 seq=2 尚未落盘时，较旧同步调用 seq=1 绝不可提前返回"
        );

        release.wait();
        newer_thread.join().unwrap();
        older_thread.join().unwrap();
        assert!(older_done.load(Ordering::Acquire));

        let reloaded = FingerprintTemplates::new(Some(order_path));
        assert_eq!(
            reloaded.captured_snapshot().unwrap().user_agent.as_deref(),
            Some("UA-Sync-Seq-2-Newer"),
            "同步等待完成后磁盘必须为最新 seq=2 快照且立即可读"
        );

        // 2. 同步路径写盘失败：正式公开方法 flush_persist_sync() 必须传播 Err 绝不吞错，
        //    且失败不开启 60s 节流，移除错误后重试可立即落盘成功。
        let fail_path = dir.join("sync_fail_propagate.json");
        let failing = FingerprintTemplates::new(Some(fail_path.clone()));
        failing.test_set_before_rename(Some(Arc::new(|_, _| {
            Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "injected sync rename failure",
            ))
        })));
        let epoch = failing.record_hello(&reference.hello);
        failing.record_hello(&reference.hello);
        let mut req1 = Request::builder()
            .header("user-agent", "UA-Sync-Fail-1")
            .header("sec-fetch-mode", "cors")
            .body(())
            .unwrap();
        req1.extensions_mut().insert(reference.early_frames.clone());
        req1.extensions_mut().insert(reference.pseudo_order.clone());
        failing.observe_request_for_epoch(&req1, epoch);
        assert!(
            failing.flush_persist_sync().is_err(),
            "同步路径写盘失败后 flush_persist_sync() 必须传播 Err"
        );
        assert!(!fail_path.exists());

        failing.test_set_before_rename(None);
        let mut req2 = Request::builder()
            .header("user-agent", "UA-Sync-Retry-Ok")
            .header("sec-fetch-mode", "cors")
            .body(())
            .unwrap();
        req2.extensions_mut().insert(reference.early_frames.clone());
        req2.extensions_mut().insert(reference.pseudo_order.clone());
        failing.observe_request_for_epoch(&req2, epoch);
        failing.flush_persist_sync().unwrap();
        let reloaded_retry = FingerprintTemplates::new(Some(fail_path));
        assert_eq!(
            reloaded_retry
                .captured_snapshot()
                .unwrap()
                .user_agent
                .as_deref(),
            Some("UA-Sync-Retry-Ok")
        );

        // 3. 三序号交错（处于 60s 节流窗口内）：
        //    seq=1 写盘成功开启 60s 节流 -> 挂起 seq=3 在写（latest_finished_seq == 1）->
        //    处于节流窗口内的同步 seq=2 绝不可因命中 60s 节流而提前返回，必须阻塞等待至 seq=3 落盘完成！
        let throttle_path = dir.join("sync_three_seq_throttle.json");
        let throttled = Arc::new(FingerprintTemplates::new(Some(throttle_path.clone())));
        let make_prepared = |ua: &str| {
            let mut t = reference.clone();
            t.source = TemplateSource::Sampled;
            t.cache_revision = Some(cache_revision());
            t.user_agent = Some(ua.into());
            t.tls_permute_extensions = Some(true);
            t.low_entropy_client_hints = Some(Vec::new());
            Arc::new(PreparedTemplate::new(t))
        };
        let p_seq1 = make_prepared("UA-Throttle-Seq-1");
        let p_seq2 = make_prepared("UA-Throttle-Seq-2");
        let p_seq3 = make_prepared("UA-Throttle-Seq-3");

        // seq=1 同步写盘成功：开启 60s 节流（last_persist = Some(now)，latest_finished_seq = 1）。
        throttled.maybe_persist_candidate(1, p_seq1);
        assert!(
            throttled
                .persist
                .get()
                .unwrap()
                .last_persist
                .lock()
                .is_some(),
            "seq=1 写盘成功后必须开启 60s 节流"
        );

        // 模拟允许 seq=3 启动写盘（如关键字段重置节流后入队）并挂起在写盘途中，同时恢复节流时间戳模拟处于 60s 窗口内。
        let entered3 = Arc::new(std::sync::Barrier::new(2));
        let release3 = Arc::new(std::sync::Barrier::new(2));
        *throttled
            .persist
            .get()
            .unwrap()
            .writer
            .before_commit_lock
            .lock() = Some(Arc::new({
            let entered3 = entered3.clone();
            let release3 = release3.clone();
            move || {
                entered3.wait();
                release3.wait();
            }
        }));
        throttled.reset_persist_throttle();
        let t_seq3 = std::thread::spawn({
            let throttled = throttled.clone();
            let p_seq3 = p_seq3.clone();
            move || {
                throttled.maybe_persist_candidate(3, p_seq3);
            }
        });
        entered3.wait();
        *throttled
            .persist
            .get()
            .unwrap()
            .writer
            .before_commit_lock
            .lock() = None;
        // 恢复处于 60s 节流窗口内的状态，此时 latest_finished_seq == 1 且 seq=3 在途！
        *throttled.persist.get().unwrap().last_persist.lock() = Some(Instant::now());

        let seq2_done = Arc::new(AtomicBool::new(false));
        let t_seq2 = std::thread::spawn({
            let throttled = throttled.clone();
            let p_seq2 = p_seq2.clone();
            let seq2_done = seq2_done.clone();
            move || {
                throttled.maybe_persist_candidate(2, p_seq2);
                seq2_done.store(true, Ordering::Release);
            }
        });

        std::thread::sleep(Duration::from_millis(45));
        assert!(
            !seq2_done.load(Ordering::Acquire),
            "处于 60s 节流窗口内但已有 seq=3 在途未落盘时，同步 seq=2 绝不可因节流提前返回"
        );

        release3.wait();
        t_seq3.join().unwrap();
        t_seq2.join().unwrap();
        assert!(seq2_done.load(Ordering::Acquire));

        let reloaded_three = FingerprintTemplates::new(Some(throttle_path));
        assert_eq!(
            reloaded_three
                .captured_snapshot()
                .unwrap()
                .user_agent
                .as_deref(),
            Some("UA-Throttle-Seq-3"),
            "同步 seq=2 阻塞等待完成后，磁盘内容必须为最新落盘的 seq=3"
        );

        let _ = std::fs::remove_dir_all(&dir);
    }
}
