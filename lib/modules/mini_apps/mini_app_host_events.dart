import 'dart:convert';

import 'package:fluxdo_webview/fluxdo_webview.dart' show WebViewController;

import 'mini_app_host_adapter.dart';

/// 可信宿主主动上报状态，原生层按页面绑定校验，慢速轮询负责恢复遗漏。
abstract final class MiniAppHostEvents {
  static const handler = 'fluxdoMiniAppState';

  // 每次只传一块，编码后最多 256 KiB。
  static const fileChunkBytes = 192 * 1024;

  static String install(Uri entry, String token) =>
      '''(() => {
    if (window !== window.top || location.origin !== ${jsonEncode(entry.origin)} ||
        location.pathname !== ${jsonEncode(entry.path)}) return false;
    let renderedFrame = globalThis.fluxdoMiniAppEvents?.renderedFrame || null;
    globalThis.fluxdoMiniAppEvents?.dispose();
    const token = ${jsonEncode(token)};
    const lifetime = new AbortController();
    let timer, sending = false, dirty = false, previous, sequence = 0;
    let pendingFrame, renderRequest;
    function readyFrame() {
      const loader = document.querySelector('.mini-app-loader');
      const loading = loader?.querySelector('.mini-app-loader__loading');
      return loading?.hidden ? loader.querySelector('iframe') : null;
    }
    function read() {
      const frame = readyFrame();
      if (!frame || (frame !== renderedFrame && frame !== pendingFrame)) {
        cancelAnimationFrame(renderRequest);
        renderedFrame = null;
        pendingFrame = frame;
        if (frame) {
          // 两套宿主都在 app-rendered 后隐藏加载层，再等待两帧提交绘制。
          renderRequest = requestAnimationFrame(() => {
            renderRequest = requestAnimationFrame(() => {
              pendingFrame = null;
              if (lifetime.signal.aborted) return;
              if (readyFrame() === frame) renderedFrame = frame;
              notify();
            });
          });
        }
      }
      return ${MiniAppHostAdapter.snapshot};
    }
    function notify() {
      if (lifetime.signal.aborted) return;
      dirty = true;
      if (!timer && !sending) timer = setTimeout(flush, 16);
    }
    // 官方 files.save 获准后在主文档插入隐藏链接，点击后立即移除。
    // 在 URL 有效时就打开流，按点击顺序排队。只有队首可被领取和分块读取。
    const files = [];
    let answering;
    function removeFile(file) {
      const index = files.indexOf(file);
      if (index < 0) return;
      files.splice(index, 1);
      file.reader?.cancel().catch(() => {});
      if (index === 0) notify();
    }
    function clearFile(id) {
      if (!id || files[0]?.id !== id) return false;
      removeFile(files[0]);
      return files.length > 0;
    }
    document.addEventListener('click', async event => {
      const link = event.target;
      if (lifetime.signal.aborted || event.defaultPrevented ||
          location.pathname !== ${jsonEncode(entry.path)} || !(link instanceof HTMLAnchorElement) ||
          !link.hidden || !link.download || link.protocol !== 'blob:' ||
          link.origin !== location.origin) return;
      event.preventDefault();
      const url = link.href;
      if (files.some(file => file.url === url)) return;
      const pending = {url, name:link.download, permission:answering, offset:0, size:0};
      files.push(pending);
      try {
        const response = await fetch(url, {signal:lifetime.signal});
        if (!response.ok || !files.includes(pending)) {
          await response.body?.cancel();
          return;
        }
        const length = response.headers.get('Content-Length');
        pending.reader = response.body.getReader();
        pending.size = length == null ? null : Number(length);
      } catch { /* 保留大小 0，由原生层统一提示读取失败。 */ }
      finally {
        if (files.includes(pending)) {
          pending.id = crypto.randomUUID();
          if (files[0] === pending) notify();
        }
      }
    }, {capture:true, signal:lifetime.signal});
    async function readFileChunk(id, offset) {
      const current = files[0];
      if (!current?.claimed || current.id !== id || current.offset !== offset) return null;
      let bytes = current.rest;
      while (!bytes?.length) {
        const part = await current.reader.read();
        if (files[0] !== current) return null;
        if (part.done) return {done:true, offset};
        bytes = part.value;
      }
      // 浏览器给出的块长不固定，保留未传输部分的视图，不复制整块。
      const chunk = bytes.subarray(0, $fileChunkBytes);
      current.rest = bytes.length > chunk.length ? bytes.subarray(chunk.length) : null;
      const base64 = await new Promise((resolve, reject) => {
        const reader = new FileReader();
        reader.onload = () => resolve(reader.result.split(',')[1]);
        reader.onerror = reader.onabort = reject;
        reader.readAsDataURL(new Blob([chunk]));
      });
      if (files[0] !== current) return null;
      current.offset += chunk.length;
      return {done:false, offset, base64};
    }
    async function flush() {
      timer = undefined;
      if (lifetime.signal.aborted || sending) return;
      dirty = false;
      const state = read();
      const bridge = globalThis.flutter_inappwebview;
      if (typeof bridge?.callHandler !== 'function') return;
      const serialized = JSON.stringify(state);
      if (serialized === previous || serialized.length > 65536) return;
      sending = true;
      try {
        const accepted = await bridge.callHandler('$handler', {
          token, sequence: ++sequence, state,
        });
        if (accepted === true) previous = serialized;
      } catch { /* 原生层继续通过兜底读取恢复状态。 */ }
      finally {
        sending = false;
        if (dirty) notify();
      }
    }
    const observer = new MutationObserver(notify);
    observer.observe(document.documentElement, {
      subtree: true, childList: true, characterData: true, attributes: true,
      attributeFilter: ['class', 'hidden', 'value', 'max', 'aria-pressed',
        'open', 'disabled', 'data-fluxdo-mounted', 'data-fluxdo-muted'],
    });
    let performanceObserver;
    if (typeof PerformanceObserver === 'function') {
      performanceObserver = new PerformanceObserver(notify);
      performanceObserver.observe({entryTypes: ['measure']});
    }
    function dispose() {
      lifetime.abort();
      for (const file of files) file.reader?.cancel().catch(() => {});
      files.length = 0;
      clearTimeout(timer);
      cancelAnimationFrame(renderRequest);
      observer.disconnect();
      performanceObserver?.disconnect();
    }
    globalThis.fluxdoMiniAppEvents = Object.freeze({notify, dispose,
      // 官方按钮在 click 内同步发起下载或打开链接，授权结果可能稍后才返回原生。
      get answering() { return answering; },
      answerPermission(signature, click) {
        answering = signature;
        try { click(); } finally { answering = undefined; }
      },
      cancelPermission(signature) {
        if (!signature) return;
        for (const file of files.filter(f => f.permission === signature && !f.claimed)) {
          removeFile(file);
        }
      },
      get fileSaveId() { return files[0]?.claimed ? null : files[0]?.id; },
      takeFile(id) {
        const file = files[0];
        if (!id || file?.id !== id || file.claimed) return null;
        file.claimed = true;
        return {name:file.name, size:file.size};
      },
      readFileChunk, clearFile,
      get renderedFrame() { return renderedFrame; },
    });
    for (const name of ['fullscreenchange', 'visibilitychange']) {
      document.addEventListener(name, notify, {signal: lifetime.signal});
    }
    window.addEventListener('${WebViewController.bridgeReadyEvent}', notify, {signal: lifetime.signal});
    window.addEventListener('pagehide', dispose, {once: true, signal: lifetime.signal});
    const initial = read();
    notify();
    return initial;
  })()''';
}
