part of '../fluxdo_webview.dart';

// 头部只有标识与方法名。大文本、端口分片直接拼在换行之后，接收者只解析头部。
// 每个文档独立生成回执前缀，迟到的异步回执不能匹配新文档的同序号调用。
const _installBridge = '''
(function(options){
  if(window.__fluxdo || (options.main && window!==top)) return;
  const android=window.fluxdoNative;
  const edge=window.chrome?.webview;
  const webkit=window.webkit?.messageHandlers?.fluxdo;
  const native=android || edge || webkit;
  if(!native) return;
  const send=native.postMessage.bind(native);
  const encode=JSON.stringify.bind(JSON);
  const prefix=crypto.getRandomValues(new Uint32Array(3)).join('-')+':';
  let sequence=0;
  const pending=new Map();
  function receive(raw) {
    if(typeof raw!=='string') return;
    let packet;
    try { packet=JSON.parse(raw); } catch (_) { return; }
    if(!Array.isArray(packet)) return;
    const [id,ok,data]=packet;
    const p=pending.get(id);
    if(!p) return;
    pending.delete(id);
    clearTimeout(p.timer);
    if(ok) p.resolve(data); else p.reject(new Error(data));
  }
  if(android) android.onmessage=e=>receive(e.data);
  else if(edge) edge.addEventListener('message',e=>receive(e.data));
  function post(type,name,body,key='') {
    const id=type==='call' ? prefix+(++sequence) : '';
    const wire=encode([options.token,type,id,name,key])+'\\n'+body;
    if(!id) {
      const response=send(wire);
      if(response?.catch) response.catch(()=>{});
      return;
    }
    return new Promise((resolve,reject)=>{
      const fail=error=>{
        const p=pending.get(id);
        if(p) clearTimeout(p.timer);
        pending.delete(id);
        reject(error);
      };
      pending.set(id,{resolve,reject,timer:setTimeout(()=>fail(new Error('WebView timeout')),60000)});
      try {
        const response=send(wire);
        if(response?.then) response.then(receive,fail);
      } catch(error) { fail(error); }
    });
  }
  const ports=new Map();
  const internal={
    result(id,value,error) {
      try { post('result',id,encode([value,error])); }
      catch(e) { post('result',id,encode([null,String(e)])); }
    },
    transfer(id,value,origin) {
      const {port1,port2}=new MessageChannel();
      port1.onmessage=e=>post('port',id,e.data);
      try {
        window.postMessage(value,origin,[port2]);
        ports.set(id,port1);
      } catch(e) { port1.close(); port2.close(); throw e; }
    },
    send(id,value) { ports.get(id)?.postMessage(value); },
    close(id) { ports.get(id)?.close(); ports.delete(id); }
  };
  Object.defineProperty(window,'__fluxdo',{value:Object.freeze(internal)});
  window.flutter_inappwebview={
    callHandler(name,...args) { return post('call',name,encode(args)); },
    postText(name,id,body) { post('text',name,body,String(id)); }
  };
  window.dispatchEvent(new Event('${WebViewController.bridgeReadyEvent}'));
  if(window!==top) return;
  if(options.resources && window.PerformanceObserver) {
    new PerformanceObserver(list=>{
      for(const r of list.getEntries()) post('event','resource',encode({url:r.name,type:r.initiatorType}));
    }).observe({entryTypes:['resource']});
  }
  if(options.scroll) {
    let waiting=false;
    addEventListener('scroll',()=>{
      if(waiting) return;
      waiting=true;
      requestAnimationFrame(()=>{
        waiting=false;
        post('event','scroll',encode({x:scrollX,y:scrollY}));
      });
    },{passive:true});
  }
  if(options.fullscreen) {
    const changed=()=>post('event','fullscreen',encode(!!(document.fullscreenElement||document.webkitFullscreenElement)));
    document.addEventListener('fullscreenchange',changed);
    document.addEventListener('webkitfullscreenchange',changed);
  }
  if(options.console) {
    for(const level of ['debug','log','info','warn','error']) {
      const log=console[level].bind(console);
      console[level]=(...args)=>{ log(...args); post('event','console',encode(args.join(' '))); };
    }
  }
  if(options.style) {
    const apply=()=>{
      const s=document.createElement('style');
      s.textContent=options.style;
      document.documentElement.appendChild(s);
    };
    if(document.documentElement) apply(); else addEventListener('DOMContentLoaded',apply,{once:true});
  }
})
''';
