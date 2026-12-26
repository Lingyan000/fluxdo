//! FluxDO 统一原生核心打包壳。
//!
//! 本 crate 不包含业务逻辑，只负责将 `core/` 下的独立 Rust 子核心（`fluxdo_net`、
//! `fluxdo_highlight`、`fluxdo_svg` 及后续原生模块）统一链接为单一五端动态/静态库
//! `libfluxdo_core`，共享 Rust 标准库与公共依赖以控制包体并支持跨 crate LTO。

/// cbindgen:ignore
pub mod api;
/// cbindgen:ignore
mod frb_generated;

pub mod event_ffi;
pub mod graphviz_ffi;
pub mod highlight_ffi;
pub mod image_region_ffi;
pub mod svg_ffi;

// 显式重导出并锚定 `fluxdo_net::ffi` 的全部 C / JNI 符号，防止 LTO / cdylib 链接期裁剪。
pub use fluxdo_net::ffi::*;

#[repr(transparent)]
struct SymbolPtr(*const ());

// SAFETY: 仅保存只读代码段函数指针，用于链接期保留导出符号，不会解引用。
unsafe impl Sync for SymbolPtr {}

#[used]
static _FLUXDO_NET_FFI_KEEP: &[SymbolPtr] = &[
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_init_logging as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_set_log_callback as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_register_log_host as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_register_log_batch_host as *const ()),
    SymbolPtr(event_ffi::fluxdo_net_register_log_port as *const ()),
    SymbolPtr(event_ffi::fluxdo_net_finalize_log_port as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_take_log_batch as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_unregister_log_host as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_set_log_level as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_set_event_callback as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_register_event_host as *const ()),
    SymbolPtr(event_ffi::fluxdo_net_register_event_port as *const ()),
    SymbolPtr(event_ffi::fluxdo_net_finalize_event_port as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_ack_event as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_unregister_event_host as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_init as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_ensure_init as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_host_generation as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_shutdown_if_generation as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_shutdown as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_detach_host as *const ()),
    #[cfg(debug_assertions)]
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_diagnostic_h3_profile_json as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_reset_connections as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_ipv6_available as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_reset_network_state as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_reset_host_connections as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_clear_dns_cache as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_set_ech_dns_policy as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_set_edge_select as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_edge_select_reselect as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_generate_ca as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_verify_webview_certificate as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_free_string as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_buffer_free as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_request_start as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_pinned_request_start as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_plugin_request_start as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_request_pause as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_request_resume as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_request_write as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_request_write_from as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_request_watch_writable as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_request_finish as *const ()),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_request_cancel as *const ()),
    // 显式锚定渲染相关的 FFI 符号，防止五端 LTO / cdylib 链接期裁剪。
    SymbolPtr(graphviz_ffi::fluxdo_graphviz_new as *const ()),
    SymbolPtr(graphviz_ffi::fluxdo_graphviz_render as *const ()),
    SymbolPtr(graphviz_ffi::fluxdo_graphviz_cancel as *const ()),
    SymbolPtr(graphviz_ffi::fluxdo_graphviz_free as *const ()),
    SymbolPtr(image_region_ffi::fluxdo_image_decode_region as *const ()),
    SymbolPtr(highlight_ffi::fluxdo_highlight_warmup as *const ()),
    SymbolPtr(highlight_ffi::fluxdo_highlight_code_ex as *const ()),
    SymbolPtr(highlight_ffi::fluxdo_highlight_code as *const ()),
    SymbolPtr(highlight_ffi::fluxdo_highlight_free as *const ()),
    SymbolPtr(svg_ffi::fluxdo_svg_render_rgba as *const ()),
    SymbolPtr(svg_ffi::fluxdo_svg_buffer_free as *const ()),
];

#[cfg(target_os = "android")]
#[used]
static _FLUXDO_NET_ANDROID_FFI_KEEP: &[SymbolPtr] = &[
    SymbolPtr(
        fluxdo_net::ffi::Java_com_github_lingyan000_fluxdo_NetCoreBridge_nativeInit as *const (),
    ),
    SymbolPtr(fluxdo_net::ffi::fluxdo_net_android_ready as *const ()),
];
