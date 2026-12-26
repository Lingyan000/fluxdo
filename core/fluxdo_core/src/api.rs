//! 网络只读查询。桥接类型只在打包壳中定义，功能核心不依赖 Flutter。

/// 出口标识仅供本进程内判断切网，核心尚未启动也可以查询。
#[flutter_rust_bridge::frb(sync)]
pub fn read_network_route_key() -> Option<i64> {
    fluxdo_net::network_route_key()
}

pub enum NetworkStartStage {
    Configuration,
    Host,
    Fingerprint,
    Dns,
    Certificate,
    Probe,
    Listener,
    Runtime,
}

pub enum NetworkStartFailureKind {
    InvalidConfig,
    StaleHost,
    UnknownPreset,
    Resolver,
    IncompleteCa,
    InvalidCa,
    Probe,
    PortInUse,
    PermissionDenied,
    Listen,
    Internal,
}

pub struct NetworkStartFailure {
    pub code: i32,
    pub kind: NetworkStartFailureKind,
    pub stage: NetworkStartStage,
    /// 同一配置有可能在外部条件恢复后重试成功，不代表自动重放启动。
    pub retryable: bool,
}

/// 只解码本次 C 调用的返回值，不访问当前实例，不传输配置或底层错误文本。
#[flutter_rust_bridge::frb(sync)]
pub fn read_network_start_failure(code: i32) -> Option<NetworkStartFailure> {
    use NetworkStartFailureKind as Kind;
    use NetworkStartStage as Stage;
    use fluxdo_net::core::StartFailure as Failure;

    let (kind, stage, retryable) = match Failure::from_code(code)? {
        Failure::InvalidConfig => (Kind::InvalidConfig, Stage::Configuration, false),
        Failure::StaleHost => (Kind::StaleHost, Stage::Host, false),
        Failure::UnknownPreset => (Kind::UnknownPreset, Stage::Fingerprint, false),
        Failure::Resolver => (Kind::Resolver, Stage::Dns, false),
        Failure::IncompleteCa => (Kind::IncompleteCa, Stage::Certificate, false),
        Failure::InvalidCa => (Kind::InvalidCa, Stage::Certificate, false),
        Failure::Probe => (Kind::Probe, Stage::Probe, true),
        Failure::PortInUse => (Kind::PortInUse, Stage::Listener, true),
        Failure::PermissionDenied => (Kind::PermissionDenied, Stage::Listener, false),
        Failure::Listen => (Kind::Listen, Stage::Listener, true),
        Failure::Internal => (Kind::Internal, Stage::Runtime, false),
    };
    Some(NetworkStartFailure {
        code,
        kind,
        stage,
        retryable,
    })
}

pub struct NetworkStatus {
    pub host_generation: u64,
    /// 未启动时没有可用的连接池、系统代理或指纹模板信息。
    pub active: Option<ActiveNetworkStatus>,
}

pub struct ActiveNetworkStatus {
    pub port: Option<u16>,
    pub established_connections: u64,
    pub pooled_http2: u64,
    pub pooled_http3: u64,
    pub pooled_http1_idle: u64,
    pub active_webview_tunnels: u64,
    pub template_ready: bool,
    pub diagnostics: ActiveNetworkDiagnostics,
    /// 采样 UA 和业务实际使用的 UA 可能不同。两者都只随完整状态返回。
    pub sampled_user_agent: Option<String>,
    pub user_agent: Option<String>,
    pub webview_mitm: bool,
    pub allow_uncalibrated_http3: bool,
    pub doh: bool,
}

pub struct NetworkDiagnostics {
    pub host_generation: u64,
    pub active: Option<ActiveNetworkDiagnostics>,
}

pub struct ActiveNetworkDiagnostics {
    pub request_metrics: RequestMetrics,
    pub system_proxy: bool,
    pub template_source: Option<String>,
    pub template_preset: Option<String>,
    pub template_mode: String,
    pub template: TemplateDiagnostics,
}

/// 当前请求批次的桥接队列统计。只含汇总数值，不含地址、请求内容或宿主标识。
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

pub struct TemplateDiagnostics {
    pub ready: bool,
    pub source: Option<String>,
    pub preset: Option<String>,
    pub tls_permute_extensions: Option<bool>,
    pub fetch_headers_sampled: bool,
    pub tls_observations: u64,
    pub needs_revalidation: bool,
    pub cache_state: String,
    pub cache_revision: String,
    pub runtime_identity: Option<String>,
    pub fetch_h2_priority_sampled: bool,
    pub system_proxy: bool,
    pub h3: H3Diagnostics,
    /// TLS 后端差异、HPACK 记录和验证范围由核心维护。
    pub details_json: String,
}

pub struct H3Diagnostics {
    pub enabled_for_template: bool,
    pub epoch: u64,
    pub observations: u8,
    pub error: Option<String>,
    pub reason: String,
    /// 探针端口和活动统计的键随运行状态变化。
    pub details_json: String,
}

fn active_diagnostics(
    status: fluxdo_net::core::RunningDiagnostics,
    requests: fluxdo_net::ffi::RequestMetrics,
) -> ActiveNetworkDiagnostics {
    let template = status.template_diagnostics;
    let h3 = template.h3;
    ActiveNetworkDiagnostics {
        request_metrics: RequestMetrics {
            in_flight: requests.in_flight,
            cancelled: requests.cancelled,
            queued_upload_bytes: requests.queued_upload_bytes,
            peak_queued_upload_bytes: requests.peak_queued_upload_bytes,
            upload_would_block: requests.upload_would_block,
            pending_response_bytes: requests.pending_response_bytes,
            peak_pending_response_bytes: requests.peak_pending_response_bytes,
            pending_response_budget_bytes: requests.pending_response_budget_bytes,
            response_budget_waiters: requests.response_budget_waiters,
            response_budget_waits: requests.response_budget_waits,
            response_budget_wait_micros: requests.response_budget_wait_micros,
        },
        system_proxy: status.system_proxy,
        template_source: status.template_source.map(str::to_owned),
        template_preset: status.template_preset.map(str::to_owned),
        template_mode: status.template_mode.to_owned(),
        template: TemplateDiagnostics {
            ready: template.ready,
            source: template.source.map(str::to_owned),
            preset: template.preset.map(str::to_owned),
            tls_permute_extensions: template.tls_permute_extensions,
            fetch_headers_sampled: template.fetch_headers_sampled,
            tls_observations: template.tls_observations,
            needs_revalidation: template.needs_revalidation,
            cache_state: template.cache_state.to_owned(),
            cache_revision: template.cache_revision.to_owned(),
            runtime_identity: template.runtime_identity,
            fetch_h2_priority_sampled: template.fetch_h2_priority_sampled,
            system_proxy: template.system_proxy,
            h3: H3Diagnostics {
                enabled_for_template: h3.enabled_for_template,
                epoch: h3.epoch,
                observations: h3.observations,
                error: h3.error,
                reason: h3.reason.to_owned(),
                details_json: h3.details.json().to_owned(),
            },
            details_json: template.details.json().to_owned(),
        },
    }
}

/// 日志导出时重新采集，只返回诊断字段，不向日志传递原始 UA 或调试探针证书。
#[flutter_rust_bridge::frb(sync)]
pub fn read_network_diagnostics() -> NetworkDiagnostics {
    let (host_generation, status) = fluxdo_net::ffi::network_diagnostics_snapshot();
    NetworkDiagnostics {
        host_generation,
        active: status.map(|snapshot| active_diagnostics(snapshot.status, snapshot.requests)),
    }
}

/// 由后台控制 isolate 串行调用，和启动、关停共用同一条命令队列。
#[flutter_rust_bridge::frb(sync)]
pub fn read_network_status() -> NetworkStatus {
    let (host_generation, status) = fluxdo_net::ffi::network_status_snapshot();
    NetworkStatus {
        host_generation,
        active: status.map(|snapshot| {
            let mut s = snapshot.status;
            ActiveNetworkStatus {
                port: s.port,
                established_connections: s.established_connections,
                pooled_http2: s.pooled_connections.http2 as u64,
                pooled_http3: s.pooled_connections.http3 as u64,
                pooled_http1_idle: s.pooled_connections.http1_idle as u64,
                active_webview_tunnels: s.active_webview_tunnels as u64,
                template_ready: s.template_ready,
                sampled_user_agent: s.diagnostics.template_diagnostics.user_agent.take(),
                diagnostics: active_diagnostics(s.diagnostics, snapshot.requests),
                user_agent: s.user_agent,
                webview_mitm: s.webview_mitm,
                allow_uncalibrated_http3: s.allow_uncalibrated_http3,
                doh: s.doh,
            }
        }),
    }
}

pub struct DnsCacheSnapshot {
    pub stats: DnsCacheStats,
    pub records: Vec<DnsCacheRecord>,
}

pub struct DnsCacheStats {
    pub resolver_count: u64,
    pub host_count: u64,
    pub ip_count: u64,
    pub ech_count: u64,
    pub ech_negative_count: u64,
    pub ip_rtt_count: u64,
    pub preferred_ip_count: u64,
}

pub struct DnsCacheRecord {
    pub host: String,
    pub kind: String,
    pub values: Vec<String>,
    pub ttl_ms: u64,
}

/// 统计页不需要构造、编码和跨 isolate 复制每条记录。
#[flutter_rust_bridge::frb(sync)]
pub fn read_dns_cache(include_records: bool) -> DnsCacheSnapshot {
    let cache = fluxdo_net::dns::DnsResolver::shared_cache_snapshot_sync(include_records);
    let stats = cache.stats;
    DnsCacheSnapshot {
        stats: DnsCacheStats {
            resolver_count: stats.resolver_count as u64,
            host_count: stats.host_count as u64,
            ip_count: stats.ip_count as u64,
            ech_count: stats.ech_count as u64,
            ech_negative_count: stats.ech_negative_count as u64,
            ip_rtt_count: stats.ip_rtt_count as u64,
            preferred_ip_count: stats.preferred_ip_count as u64,
        },
        records: cache
            .records
            .into_iter()
            .map(|record| DnsCacheRecord {
                host: record.host,
                kind: record.kind.to_owned(),
                values: record.values,
                ttl_ms: record.ttl_ms,
            })
            .collect(),
    }
}

pub struct EdgeSelectStatus {
    pub enabled: bool,
    pub phase: String,
    pub winner: Option<EdgeSelectWinner>,
    pub tested: u64,
    pub passed: u64,
    pub last_error: Option<String>,
    pub last_race_at: Option<String>,
    /// 核心未启动时为空，停用优选时返回空对象，宿主据此决定是否覆盖缓存。
    pub state_json: Option<String>,
}

pub struct EdgeSelectWinner {
    pub ip: String,
    pub family: String,
    pub rtt_ms: u64,
    pub selected_at: String,
}

#[flutter_rust_bridge::frb(sync)]
pub fn read_edge_select_status() -> EdgeSelectStatus {
    let status = fluxdo_net::ffi::edge_select_status_snapshot();
    EdgeSelectStatus {
        enabled: status.enabled,
        phase: status.phase.to_owned(),
        winner: status.winner.map(|winner| EdgeSelectWinner {
            ip: winner.ip.to_string(),
            family: winner.family.to_owned(),
            rtt_ms: winner.rtt_ms,
            selected_at: winner.selected_at,
        }),
        tested: status.tested as u64,
        passed: status.passed as u64,
        last_error: status.last_error.map(str::to_owned),
        last_race_at: status.last_race_at,
        state_json: status.state.map(|state| state.to_string()),
    }
}
