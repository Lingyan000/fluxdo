//! 单次 DOT 任务。工作线程读写结果，调用线程只发送取消信号。
//! 任务及其返回的 UTF-8 数据在工作线程返回且 Dart 复制后一起释放。

use fluxdo_graphviz::{CancelToken, MAX_INPUT_BYTES};
use std::{ffi::c_int, panic::catch_unwind, ptr, slice, str, sync::OnceLock};

pub struct GraphvizTask {
    cancel: CancelToken,
    output: OnceLock<String>,
}

#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_graphviz_new() -> *mut GraphvizTask {
    catch_unwind(|| {
        Box::into_raw(Box::new(GraphvizTask {
            cancel: CancelToken::new(),
            output: OnceLock::new(),
        }))
    })
    .unwrap_or(ptr::null_mut())
}

/// # Safety
/// task 是仍然存活的任务，允许与 render 并发。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_graphviz_cancel(task: *const GraphvizTask) {
    if let Some(task) = unsafe { task.as_ref() } {
        let _ = catch_unwind(|| task.cancel.cancel());
    }
}

/// 返回 0 表示 SVG，1 表示排版诊断，负数表示参数或内部错误。
///
/// # Safety
/// task 在整次调用及读取输出期间有效。输入缓冲可读，输出指针可写且互不重叠。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_graphviz_render(
    task: *const GraphvizTask,
    source: *const u8,
    source_len: usize,
    engine: *const u8,
    engine_len: usize,
    out: *mut *const u8,
    len: *mut usize,
) -> c_int {
    if out.is_null() || len.is_null() {
        return -1;
    }
    unsafe {
        *out = ptr::null();
        *len = 0;
    }
    let Some(task) = (unsafe { task.as_ref() }) else {
        return -1;
    };
    if source.is_null() || engine.is_null() || source_len > MAX_INPUT_BYTES || engine_len > 32 {
        return -1;
    }
    let Ok(source) = str::from_utf8(unsafe { slice::from_raw_parts(source, source_len) }) else {
        return -1;
    };
    let Ok(engine) = str::from_utf8(unsafe { slice::from_raw_parts(engine, engine_len) }) else {
        return -1;
    };
    let (status, result) =
        match catch_unwind(|| fluxdo_graphviz::render(source, engine, &task.cancel)) {
            Ok(Ok(svg)) => (0, svg),
            Ok(Err(error)) => (1, error),
            Err(_) => return -2,
        };
    if task.output.set(result).is_err() {
        return -1;
    }
    let Some(result) = task.output.get() else {
        return -2;
    };
    unsafe {
        *out = result.as_ptr();
        *len = result.len();
    }
    status
}

/// # Safety
/// 任务由 fluxdo_graphviz_new 创建，仅在排版和所有结果读取完成后调用一次。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_graphviz_free(task: *mut GraphvizTask) {
    if !task.is_null() {
        let _ = catch_unwind(|| drop(unsafe { Box::from_raw(task) }));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn graphviz_task_keeps_first_result_until_free_and_resets_failed_outputs() {
        let source = b"digraph { a -> b }";
        let engine = b"dot";
        let task = fluxdo_graphviz_new();
        assert!(!task.is_null());
        let render = |out: &mut *const u8, len: &mut usize| unsafe {
            fluxdo_graphviz_render(
                task,
                source.as_ptr(),
                source.len(),
                engine.as_ptr(),
                engine.len(),
                out,
                len,
            )
        };
        let mut out = ptr::null();
        let mut len = 0;
        assert_eq!(render(&mut out, &mut len), 0);
        assert!(!out.is_null() && len > 0);
        let first = unsafe { slice::from_raw_parts(out, len) };
        assert_eq!(render(&mut out, &mut len), -1);
        assert!(out.is_null() && len == 0);
        unsafe { fluxdo_graphviz_cancel(task) };
        assert!(str::from_utf8(first).unwrap().contains("<svg"));
        unsafe { fluxdo_graphviz_free(task) };
    }
}
