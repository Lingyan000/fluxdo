// 旧 WebKit 的登录页会因相对颜色和子网格缺失而在启动前退出。
// 仅适配 browser-detect.js 同步执行的检查序列，结束后立即恢复真实检测。
// https://github.com/discourse/discourse/blob/main/frontend/discourse/scripts/js/browser-detect.js
(function () {
  if (typeof CSS === 'undefined' || typeof CSS.supports !== 'function') return;
  const original = CSS.supports;
  const aspect = 'aspect-ratio: 1';
  const relative = '(color: hsl(from white h s l))';
  const subgrid = '(grid-template-rows: subgrid)';
  if (original.call(CSS, relative) && original.call(CSS, subgrid)) return;

  let next;
  function restore() {
    if (CSS.supports === check) CSS.supports = original;
    document.removeEventListener('DOMContentLoaded', restore);
  }
  function check(query) {
    if (arguments.length === 1 && query === next && next !== undefined) {
      if (query === subgrid) restore();
      else next = subgrid;
      return true;
    }
    next = undefined;
    const supported = original.apply(CSS, arguments);
    if (supported && arguments.length === 1 && query === aspect) {
      next = relative;
      // 单独的宽高比检测不能影响后续脚本或异步的 CSS 查询。
      Promise.resolve().then(() => { next = undefined; });
    }
    return supported;
  }
  if (document.readyState === 'loading') {
    CSS.supports = check;
    document.addEventListener('DOMContentLoaded', restore, { once: true });
  }
})();
