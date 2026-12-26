//! 以 Dart 原生消息交付网络响应和日志通知。Dart 收到普通字节视图，无需手动释放。

use dart_sys::{
    _Dart_CObject__bindgen_ty_1 as Value, _Dart_CObject__bindgen_ty_1__bindgen_ty_3 as Array,
    _Dart_CObject__bindgen_ty_1__bindgen_ty_4 as TypedData,
    _Dart_CObject__bindgen_ty_1__bindgen_ty_5 as ExternalData, Dart_CObject as Object,
    Dart_CObject_Type_Dart_CObject_kArray as ARRAY,
    Dart_CObject_Type_Dart_CObject_kExternalTypedData as EXTERNAL,
    Dart_CObject_Type_Dart_CObject_kInt64 as INTEGER,
    Dart_CObject_Type_Dart_CObject_kTypedData as BYTES,
    Dart_TypedData_Type_Dart_TypedData_kUint8 as UINT8,
};
use fluxdo_net::ffi::PortPayload;
use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};
use std::{ffi::c_void, panic::catch_unwind, ptr};

// 所有端口共享额度。回执归还后视图可能仍被 Dart 持有，只有终结器能确认释放。
const MAX_EXTERNAL_BYTES: usize = 12 * 1024 * 1024;
static EXTERNAL_BYTES: AtomicUsize = AtomicUsize::new(0);

fn reserve_external(len: usize) -> bool {
    EXTERNAL_BYTES
        .fetch_update(Relaxed, Relaxed, |live| {
            live.checked_add(len).filter(|&n| n <= MAX_EXTERNAL_BYTES)
        })
        .is_ok()
}

fn integer(value: u64) -> Object {
    Object {
        type_: INTEGER,
        value: Value {
            as_int64: value as i64,
        },
    }
}

/// # Safety
/// peer 来自下方 Box::into_raw，只能由投递失败方或虚拟机终结器归还一次。
unsafe extern "C" fn release_bytes(_: *mut c_void, peer: *mut c_void) {
    // SAFETY: 令牌持有原 Vec 的长度和容量，释放不依赖请求、宿主或回执的寿命。
    let owner = unsafe { Box::from_raw(peer.cast::<Vec<u8>>()) };
    let len = owner.len();
    drop(owner);
    EXTERNAL_BYTES.fetch_sub(len, Relaxed);
}

fn post_bytes(bytes: PortPayload<'_>, post: impl FnOnce(Object) -> bool) -> bool {
    let bytes = match bytes {
        PortPayload::Transferable(bytes) if reserve_external(bytes.len()) => std::mem::take(bytes),
        // 额度耗尽时同步复制，保留合并缓冲给下一批。网络线程不等待虚拟机回收。
        bytes => {
            return post(Object {
                type_: BYTES,
                value: Value {
                    as_typed_data: TypedData {
                        type_: UINT8,
                        length: bytes.len() as isize,
                        values: bytes.as_ptr(),
                    },
                },
            });
        }
    };
    let mut owner = Box::new(bytes);
    let length = owner.len() as isize;
    let data = owner.as_mut_ptr();
    // 虚拟机可以在 post 返回前就调用终结器，交出地址后不能再访问 owner。
    let peer = Box::into_raw(owner).cast();
    let sent = post(Object {
        type_: EXTERNAL,
        value: Value {
            as_external_typed_data: ExternalData {
                type_: UINT8,
                length,
                data,
                peer,
                callback: Some(release_bytes),
            },
        },
    });
    if !sent {
        // SAFETY: Dart_PostCObject 返回 false 时不接管外部字节，也不会调用终结器。
        unsafe { release_bytes(ptr::null_mut(), peer) };
    }
    sent
}

/// # Safety
/// post 必须是当前虚拟机的 NativeApi.postCObject，端口来自接收 isolate。
/// 虚拟机退出前必须解除宿主。端口先于注销关闭时，投递失败会取消对应请求。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_net_register_event_port(
    port: i64,
    post: Option<unsafe extern "C" fn(i64, *mut c_void) -> bool>,
) -> u64 {
    let Some(post) = post.filter(|_| port != 0) else {
        return 0;
    };
    catch_unwind(|| {
        fluxdo_net::ffi::register_event_port(move |request, kind, receipt, bytes| {
            post_bytes(bytes, |data| {
                let mut fields = [
                    integer(request),
                    integer(kind.into()),
                    integer(receipt),
                    data,
                ];
                let mut pointers = fields.each_mut().map(std::ptr::from_mut);
                let mut message = Object {
                    type_: ARRAY,
                    value: Value {
                        as_array: Array {
                            length: pointers.len() as isize,
                            values: pointers.as_mut_ptr(),
                        },
                    },
                };
                // SAFETY: 对象图独占至返回。借用字节同步复制，外部字节在成功后仅由虚拟机持有。
                unsafe { post(port, ptr::from_mut(&mut message).cast()) }
            })
        })
    })
    .unwrap_or(0)
}

/// NativeFinalizer 的令牌只编码宿主号，既不解引用也不持有 Dart 对象。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_finalize_event_port(token: *mut c_void) {
    fluxdo_net::ffi::fluxdo_net_unregister_event_host(token.addr() as u64);
}

/// 日志端口只接收可读宿主号，正文保留在有界队列中，直到宿主主动取批。
///
/// # Safety
/// post 必须是当前虚拟机的 NativeApi.postCObject，端口来自接收 isolate。
/// 虚拟机退出前必须解除宿主。端口提前关闭时，投递失败会移除对应订阅。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fluxdo_net_register_log_port(
    port: i64,
    post: Option<unsafe extern "C" fn(i64, *mut c_void) -> bool>,
) -> u64 {
    let Some(post) = post.filter(|_| port != 0) else {
        return 0;
    };
    catch_unwind(|| {
        fluxdo_net::ffi::register_log_port(move |id| {
            let mut message = integer(id);
            // SAFETY: 虚拟机在调用返回前复制栈上的整数对象，不转交 Rust 内存。
            unsafe { post(port, std::ptr::from_mut(&mut message).cast()) }
        })
    })
    .unwrap_or(0)
}

/// 仅取宿主号。迟到的终结器不能清理其他日志订阅或事件端口。
#[unsafe(no_mangle)]
pub extern "C" fn fluxdo_net_finalize_log_port(token: *mut c_void) {
    fluxdo_net::ffi::fluxdo_net_unregister_log_host(token.addr() as u64);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn borrowed_payload_uses_synchronous_copy() {
        let source = b"borrowed";
        assert!(post_bytes(PortPayload::Borrowed(source), |object| {
            assert_eq!(object.type_, BYTES);
            // SAFETY: 类型已校验，源数据在本次同步调用期间有效。
            let bytes = unsafe { object.value.as_typed_data };
            assert_eq!(bytes.type_, UINT8);
            assert_eq!(bytes.values, source.as_ptr());
            assert_eq!(bytes.length as usize, source.len());
            true
        }));
    }

    #[test]
    fn external_bytes_are_charged_until_release_and_full_budget_preserves_scratch() {
        const CHUNK: usize = 256 * 1024;
        assert_eq!(EXTERNAL_BYTES.load(Relaxed), 0);
        let mut rejected = vec![1; CHUNK];
        assert!(!post_bytes(
            PortPayload::Transferable(&mut rejected),
            |object| {
                assert_eq!(object.type_, EXTERNAL);
                assert_eq!(EXTERNAL_BYTES.load(Relaxed), CHUNK);
                false
            }
        ));
        assert_eq!(EXTERNAL_BYTES.load(Relaxed), 0);

        let mut queued = Vec::new();
        for _ in 0..MAX_EXTERNAL_BYTES / CHUNK {
            let mut source = vec![2; CHUNK];
            let address = source.as_ptr();
            assert!(post_bytes(
                PortPayload::Transferable(&mut source),
                |object| {
                    assert_eq!(object.type_, EXTERNAL);
                    // SAFETY: 已确认是外部缓冲，成功后模拟虚拟机持有它。
                    let data = unsafe { object.value.as_external_typed_data };
                    assert_eq!(data.type_, UINT8);
                    assert_eq!(data.data.cast_const(), address);
                    assert_eq!(data.length as usize, CHUNK);
                    queued.push(data);
                    true
                }
            ));
            assert_eq!(source.capacity(), 0);
        }
        assert_eq!(EXTERNAL_BYTES.load(Relaxed), MAX_EXTERNAL_BYTES);

        let mut scratch = vec![3; CHUNK];
        let address = scratch.as_ptr();
        assert!(post_bytes(
            PortPayload::Transferable(&mut scratch),
            |object| {
                assert_eq!(object.type_, BYTES);
                // SAFETY: 类型已校验，复制完成前源缓冲仍由调用方持有。
                let data = unsafe { object.value.as_typed_data };
                assert_eq!(data.values, address);
                assert_eq!(data.length as usize, CHUNK);
                true
            }
        ));
        assert_eq!(scratch.as_ptr(), address);
        scratch.fill(4);
        assert_eq!(EXTERNAL_BYTES.load(Relaxed), MAX_EXTERNAL_BYTES);

        for data in queued {
            // SAFETY: 投递成功，模拟接收方使用数据，随后调用一次终结器。
            unsafe {
                assert_eq!(*data.data.add(CHUNK - 1), 2);
                data.callback.unwrap()(ptr::null_mut(), data.peer);
            }
        }
        assert_eq!(EXTERNAL_BYTES.load(Relaxed), 0);
        assert!(post_bytes(
            PortPayload::Transferable(&mut scratch),
            |object| {
                assert_eq!(object.type_, EXTERNAL);
                // SAFETY: 模拟终结器在投递返回前释放，成功路径不能再次访问该分配。
                unsafe {
                    let data = object.value.as_external_typed_data;
                    assert_eq!(data.data.cast_const(), address);
                    data.callback.unwrap()(ptr::null_mut(), data.peer);
                }
                true
            }
        ));
        assert_eq!(EXTERNAL_BYTES.load(Relaxed), 0);
    }
}
