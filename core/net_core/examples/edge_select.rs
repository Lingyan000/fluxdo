//! 用生产 FFI 运行一次 Cloudflare 节点优选，参数见 docs/edge-select.md。

use std::{
    ffi::{CStr, CString},
    time::{Duration, Instant},
};

use fluxdo_net::{NetConfig, ffi::*};
use serde_json::{Value, json};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut args = std::env::args().skip(1);
    let Some(host) = args.next() else {
        return Err(
            "用法 edge_select <probeHost> [DoH URL 或 -] [atlas URL 或 -] [community]".into(),
        );
    };
    let doh = args.next().filter(|value| value != "-");
    let atlas = args.next().filter(|value| value != "-");
    let community = args.next().as_deref() == Some("community");
    fluxdo_net_init_logging();
    let init = NetConfig {
        enable_doh: doh.is_some(),
        doh_server: doh,
        fingerprint_preset: std::env::var("EDGE_SELECT_PRESET").ok(),
        ..Default::default()
    };
    let init = CString::new(serde_json::to_string(&init)?)?;
    let config = CString::new(
        json!({
            "enabled": true, "hosts": [&host], "probeHost": host,
            "atlasRoutesUrl": atlas, "communityDomains": community,
        })
        .to_string(),
    )?;
    // 字符串在调用期间有效，返回的状态字符串在复制后交还核心。
    let port = unsafe { fluxdo_net_init(init.as_ptr()) };
    if port <= 0 {
        return Err(format!("核心启动失败，返回值 {port}").into());
    }
    let started = Instant::now();
    let result = (|| {
        let code = unsafe { fluxdo_net_set_edge_select(config.as_ptr()) };
        if code != 0 {
            return Err(format!("优选配置下发失败，返回值 {code}").into());
        }
        loop {
            let ptr = fluxdo_net_edge_select_status_json();
            if ptr.is_null() {
                return Err("核心未返回优选状态".into());
            }
            let json = unsafe {
                let json = CStr::from_ptr(ptr).to_string_lossy().into_owned();
                fluxdo_net_free_string(ptr);
                json
            };
            let status: Value = serde_json::from_str(&json)?;
            if status["phase"] != "racing" || started.elapsed() >= Duration::from_secs(20) {
                println!(
                    "用时 {} ms\n{}",
                    started.elapsed().as_millis(),
                    serde_json::to_string_pretty(&status)?
                );
                return if status["phase"] == "ready" {
                    Ok(())
                } else {
                    Err("优选未选出节点".into())
                };
            }
            std::thread::sleep(Duration::from_millis(100));
        }
    })();
    fluxdo_net_shutdown();
    result
}
