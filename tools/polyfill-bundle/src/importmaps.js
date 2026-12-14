// 未知内核也可能原生支持模块映射。只有缺失时才准备加载器使用的 head。
if (!HTMLScriptElement.supports?.('importmap')) {
  const start = () => {
    if (!document.head) {
      document.documentElement.insertBefore(
        document.createElement('head'),
        document.documentElement.firstChild,
      );
    }
    require('es-module-shims');
  };
  if (document.documentElement) {
    start();
  } else {
    // 文档开始回调可能早于 html 根节点。等解析器插入根节点就启动，
    // 避免加载器在空 head 上创建探测 iframe，也不能等到 DOMContentLoaded。
    const observer = new MutationObserver(() => {
      if (!document.documentElement) return;
      observer.disconnect();
      start();
    });
    observer.observe(document, { childList: true });
  }
}
