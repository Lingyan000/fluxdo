// 由 mise r bridge 从 Rust 导出生成，请勿手动修改。
import 'fluxdo_ffi.g.dart';

enum FluxdoModule {
  graphviz,
  highlight,
  image,
  net,
  svg;

  void preflight(FluxdoFfi ffi, {required String platform}) {
    final addresses = ffi.addresses;
    switch (this) {
      case FluxdoModule.graphviz:
        addresses.fluxdo_graphviz_cancel;
        addresses.fluxdo_graphviz_free;
        addresses.fluxdo_graphviz_new;
        addresses.fluxdo_graphviz_render;
      case FluxdoModule.highlight:
        addresses.fluxdo_highlight_code;
        addresses.fluxdo_highlight_code_ex;
        addresses.fluxdo_highlight_free;
        addresses.fluxdo_highlight_warmup;
      case FluxdoModule.image:
        addresses.fluxdo_image_decode_region;
      case FluxdoModule.net:
        addresses.fluxdo_net_ack_event;
        if (platform == 'android') {
          addresses.fluxdo_net_android_ready;
        }
        addresses.fluxdo_net_buffer_free;
        addresses.fluxdo_net_clear_dns_cache;
        addresses.fluxdo_net_detach_host;
        addresses.fluxdo_net_edge_select_reselect;
        addresses.fluxdo_net_ensure_init;
        addresses.fluxdo_net_finalize_event_port;
        addresses.fluxdo_net_finalize_log_port;
        addresses.fluxdo_net_free_string;
        addresses.fluxdo_net_generate_ca;
        addresses.fluxdo_net_host_generation;
        addresses.fluxdo_net_init;
        addresses.fluxdo_net_init_logging;
        addresses.fluxdo_net_ipv6_available;
        addresses.fluxdo_net_pinned_request_start;
        addresses.fluxdo_net_plugin_request_start;
        addresses.fluxdo_net_register_event_host;
        addresses.fluxdo_net_register_event_port;
        addresses.fluxdo_net_register_log_batch_host;
        addresses.fluxdo_net_register_log_host;
        addresses.fluxdo_net_register_log_port;
        addresses.fluxdo_net_request_cancel;
        addresses.fluxdo_net_request_finish;
        addresses.fluxdo_net_request_pause;
        addresses.fluxdo_net_request_resume;
        addresses.fluxdo_net_request_start;
        addresses.fluxdo_net_request_watch_writable;
        addresses.fluxdo_net_request_write;
        addresses.fluxdo_net_request_write_from;
        addresses.fluxdo_net_reset_connections;
        addresses.fluxdo_net_reset_host_connections;
        addresses.fluxdo_net_reset_network_state;
        addresses.fluxdo_net_set_ech_dns_policy;
        addresses.fluxdo_net_set_edge_select;
        addresses.fluxdo_net_set_event_callback;
        addresses.fluxdo_net_set_log_callback;
        addresses.fluxdo_net_set_log_level;
        addresses.fluxdo_net_shutdown;
        addresses.fluxdo_net_shutdown_if_generation;
        addresses.fluxdo_net_take_log_batch;
        addresses.fluxdo_net_unregister_event_host;
        addresses.fluxdo_net_unregister_log_host;
        addresses.fluxdo_net_verify_webview_certificate;
      case FluxdoModule.svg:
        addresses.fluxdo_svg_buffer_free;
        addresses.fluxdo_svg_render_rgba;
    }
  }
}
