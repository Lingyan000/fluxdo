//! 模板详情由原生探针按对象读取，宿主桥接则传递同一对象的 JSON 字符串。

use std::sync::{Arc, OnceLock};

use serde::{Serialize, Serializer};
use serde_json::Value;

/// 日志导出在采集时就排除原始 UA 和调试探针证书。
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum SnapshotScope {
    Status,
    Diagnostics,
}

/// 只共享不可变的扩展字段，连接、请求和校准状态仍按次读取。
#[derive(Clone)]
pub struct SnapshotDetails(Arc<Fields>);

struct Fields {
    value: Value,
    json: OnceLock<String>,
}

impl SnapshotDetails {
    pub(crate) fn new(value: Value) -> Self {
        Self(Arc::new(Fields {
            value,
            json: OnceLock::new(),
        }))
    }

    pub fn json(&self) -> &str {
        self.0.json.get_or_init(|| self.0.value.to_string())
    }
}

impl Serialize for SnapshotDetails {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        self.0.value.serialize(serializer)
    }
}
