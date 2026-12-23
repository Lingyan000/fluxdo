import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_host_adapter.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_host_events.dart';

void main() {
  for (final lightweight in [false, true]) {
    test('两套宿主共用首屏等待、状态通知、串行导出与重绑取消 ($lightweight)', () async {
      final entry = Uri.parse('https://linux.do/apps/example?embed_mode=true');
      final signature = jsonEncode(['stale', '应用', '保存文件', '取消', '允许']);
      // 两次安装脚本加上测试文档会超出 Windows 命令行长度限制。
      final node = await Process.start('node', ['-']);
      final output = node.stdout.transform(utf8.decoder).join();
      final errors = node.stderr.transform(utf8.decoder).join();
      node.stdin.encoding = utf8;
      node.stdin.write(
        '''const script = ${jsonEncode(MiniAppHostEvents.install(entry, 'first'))};
      const reconnect = ${jsonEncode(MiniAppHostEvents.install(entry, 'second'))};
      const snapshot = ${jsonEncode(MiniAppHostAdapter.snapshot)};
      const takeFile = ${jsonEncode(MiniAppHostAdapter.takeFile('file-1'))};
      const readChunk = ${jsonEncode(MiniAppHostAdapter.readFileChunk)};
      const finish = ${jsonEncode(MiniAppHostAdapter.finishFile('file-1'))};
      const limit = ${MiniAppHostEvents.fileChunkBytes};
      const allow = ${jsonEncode(MiniAppHostAdapter.permissionOperation(signature, allow: true))};
      const clear = ${jsonEncode(MiniAppHostAdapter.clearPendingActions(signature))};
      const lightweight = $lightweight;
      $_fixture''',
      );
      await node.stdin.close();
      expect(
        await node.exitCode,
        0,
        reason: '${await output}\n${await errors}',
      );
    });
  }
}

const _fixture = r'''
const assert = require('node:assert/strict');
const vm = require('node:vm');
const settle = async () => { for(let i=0;i<6;i++) await new Promise(setImmediate); };
const timers = new Map(), messages = [], observers = [], listeners = {};
const frames = new Map();
let nextTimer = 0, nextFrame = 0, response, frame = {};
const stage = {textContent:'下载'}, loading = {hidden:false,
  querySelector:selector=>selector==='[data-role="stage"]'?stage:null};
const loader = {querySelector:selector=>selector==='.mini-app-loader__loading'?loading:
  selector==='iframe'?frame:null};
const header = {hasAttribute:()=>false}, page = {hasAttribute:()=>lightweight};
const document = {documentElement:{},
  getElementById:()=>null,
  querySelector:selector=>({'.mini-app-page__header':header,'.mini-app-loader':loader,
    '.mini-app-page':page})[selector] || null,
  addEventListener:(name,callback)=>listeners[name]=callback,
};
class Observer {
  constructor(callback) { this.callback=callback; observers.push(this); }
  observe() {}
  disconnect() { this.disconnected=true; }
}
const context = vm.createContext({document,location:new URL('https://linux.do/apps/example'),
  AbortController, MutationObserver:Observer, PerformanceObserver:Observer,
  performance:{getEntriesByName:()=>[{startTime:10,detail:{status:'ready'}}]},
  setTimeout:callback=>{timers.set(++nextTimer,callback);return nextTimer;},
  clearTimeout:id=>timers.delete(id),
  requestAnimationFrame:callback=>{frames.set(++nextFrame,callback);return nextFrame;},
  cancelAnimationFrame:id=>frames.delete(id),
  addEventListener:(name,callback)=>listeners[name]=callback,
  flutter_inappwebview:{callHandler:(name,message)=>{
    assert.equal(name,'fluxdoMiniAppState'); messages.push(message);
    return new Promise(resolve=>response=resolve);
  }},
});
context.window=context; context.top=context;
function tick() { const callbacks=[...timers.values()];timers.clear();callbacks.forEach(fn=>fn()); }
function paint() { const callbacks=[...frames.values()];frames.clear();callbacks.forEach(fn=>fn()); }
(async()=>{
  assert.equal(vm.runInContext(script,context).loading,true);
  tick(); assert.equal(messages.length,1);
  assert.equal(messages[0].state.loading,true);
  assert.equal(messages[0].token,'first');
  loading.hidden=true;
  stage.textContent='准备首屏';
  for(let i=0;i<100;i++) observers[0].callback();
  tick();assert.equal(messages.length,1,'一个消息确认前只保留最新状态');
  response(true);await settle();tick();
  assert.equal(messages.length,2);
  assert.equal(messages[1].state.ready,false,'等待应用完成绘制');
  assert.equal(messages[1].state.performance,null,'首屏绘制完成前不报告启动结束');
  paint();assert.equal(context.fluxdoMiniAppEvents.renderedFrame,null);
  paint();assert.equal(context.fluxdoMiniAppEvents.renderedFrame,frame);
  response(true);await settle();tick();
  assert.equal(messages.length,3);
  assert.equal(messages[2].state.ready,true);
  assert.equal(messages[2].state.performance.status,'ready');
  response(true);await settle();
  context.fluxdoMiniAppEvents.notify();tick();assert.equal(messages.length,3,'相同状态不重复上报');
  const previous=observers.slice();
  assert.equal(vm.runInContext(reconnect,context).ready,true,'同一文档重新挂载保留已绘制首屏');
  assert.ok(previous.every(observer=>observer.disconnected));
  tick();assert.equal(messages.at(-1).token,'second');
  response(true);await settle();
  loading.hidden=false;context.fluxdoMiniAppEvents.notify();tick();
  assert.equal(messages.at(-1).state.ready,false);
  response(true);await settle();
  loading.hidden=true;frame={};context.fluxdoMiniAppEvents.notify();tick();
  assert.equal(messages.at(-1).state.ready,false,'重试产生的新 frame 重新等待绘制');
  paint();
  listeners.pagehide();response(true);await settle();
  paint();assert.equal(context.fluxdoMiniAppEvents.renderedFrame,null,'关闭取消迟到的绘制回调');
  const count=messages.length;
  observers.forEach(observer=>observer.callback());tick();
  assert.equal(messages.length,count,'页面关闭后的回调不继续发送');
  delete context.flutter_inappwebview;
  assert.equal(vm.runInContext(script,context).ready,false);
  paint();paint();tick();
  assert.equal(context.fluxdoMiniAppEvents.renderedFrame,frame,'桥接不可用时轮询仍能读取就绪状态');
  await checkFileSave();
  context.fluxdoMiniAppEvents.dispose();
  context.window={top:{}};
  assert.equal(vm.runInContext(script,context),false,'子 frame 不能安装通知桥');
})().catch(error=>{console.error(error);process.exitCode=1;});

async function checkFileSave() {
  let serial = 0, reads = 0, pulls = 0, cancelled = 0;
  const bytes = Buffer.from('<svg><title>头像</title><animate/>' + '中'.repeat(limit) + '</svg>');
  context.crypto = {randomUUID: () => 'file-' + (++serial)};
  context.HTMLAnchorElement = class {};
  context.Blob = Blob;
  context.FileReader = class {
    async readAsDataURL(blob) {
      assert.ok(blob.size <= limit);
      this.result = 'data:application/octet-stream;base64,' +
        Buffer.from(await blob.arrayBuffer()).toString('base64');
      this.onload();
    }
  };
  context.fetch = async url => {
    reads++;
    assert.ok(url.startsWith('blob:https://linux.do/'));
    const parts = [bytes.subarray(0, 13), bytes.subarray(13)];
    const reader = {
      async read() {
        pulls++;
        return parts.length ? {done:false, value:parts.shift()} : {done:true};
      },
      async cancel() { cancelled++; },
    };
    return {ok:true, headers:{get:() => String(bytes.length)},
      body:{getReader:() => reader, cancel:reader.cancel}};
  };
  // 与官方 files.save 一致，确认后才生成并点击主文档里的隐藏下载链接。
  function click(overrides = {}) {
    const target = Object.assign(new context.HTMLAnchorElement(), {
      hidden:true, download:'动态头像.svg', protocol:'blob:',
      href:'blob:https://linux.do/one', origin:'https://linux.do',
    }, overrides);
    let prevented = false;
    const done = listeners.click({target, preventDefault:() => prevented = true});
    return {prevented, done};
  }
  for (const other of [{protocol:'https:'}, {origin:'https://other.test'},
                       {download:''}, {hidden:false}]) {
    assert.equal(click(other).prevented, false);
  }
  assert.equal(reads, 0);
  const first = click();
  assert.equal(first.prevented, true);
  await click().done;
  await first.done;
  assert.equal(reads, 1);
  const state = vm.runInContext(snapshot, context);
  assert.equal(state.fileSaveId, 'file-1');
  assert.ok(JSON.stringify(state).length < 65536, '文件数据不能进入状态快照');
  const events = context.fluxdoMiniAppEvents;
  assert.equal(events.fileSaveId, 'file-1');
  assert.equal(events.takeFile('stale'), null);
  const file = vm.runInContext(takeFile, context);
  assert.equal(file.name, '动态头像.svg');
  assert.equal(file.size, bytes.length);
  assert.equal(pulls, 0, '领取文件只传元数据');
  assert.equal(vm.runInContext(takeFile, context), null, '同一文件只能领取一次');
  const read = vm.runInContext('(async (id, offset) => {' + readChunk + '})', context);
  assert.equal(await read('stale', 0), null);
  assert.equal(await read('file-1', 1), null);
  let offset = 0;
  for (;;) {
    const part = await read('file-1', offset);
    assert.equal(part.offset, offset);
    if (part.done) break;
    const actual = Buffer.from(part.base64, 'base64');
    assert.ok(actual.length > 0 && actual.length <= limit);
    assert.deepEqual(actual, bytes.subarray(offset, offset + actual.length));
    offset += actual.length;
  }
  assert.equal(offset, bytes.length);
  assert.equal(pulls, 3, '大块按需切分，尾部读至流结束');
  vm.runInContext(finish, context);
  assert.equal(cancelled, 1);
  // 官方按钮已同步触发下载，但原生未能确认授权结果，必须能单独撤回这次请求。
  let stale;
  const query = document.querySelector;
  const dialog = {
    querySelector: () => ({id:'stale', textContent:'应用'}),
    querySelectorAll: selector => selector === 'p' ? [{textContent:'保存文件'}] :
      ['取消','允许'].map((textContent, index) => ({textContent,
        classList:{contains: name => name === '--primary' && index === 1},
        click: () => { if (index === 1) stale = click(); },
      })),
    removeAttribute() {},
  };
  document.querySelector = selector =>
    selector === 'dialog.mini-app-permission-dialog[open]' ? dialog : query(selector);
  const stalePermission = vm.runInContext(snapshot, context).permission.signature;
  assert.equal(vm.runInContext(allow, context), true);
  document.querySelector = query;
  assert.equal(events.answering, undefined);
  vm.runInContext(clear, context);
  await stale.done;
  assert.equal(events.fileSaveId, undefined, '授权失败后丢弃异步读取结果');
  assert.equal(cancelled, 2);
  await click().done;
  vm.runInContext(finish, context);
  assert.equal(events.fileSaveId, 'file-2', '过期清理不影响下一份文件');
  events.takeFile('file-2');
  await read('file-2', 0);
  events.clearFile('file-2');
  assert.equal(await read('file-2', 13), null);
  assert.equal(cancelled, 3);
  // 同一下载链接的重复点击已在前面去重；不同链接即使同名也必须保留。
  function download(permission, key, name = '动态头像.svg') {
    let result;
    events.answerPermission(permission, () => {
      result = click({href:'blob:https://linux.do/' + key, download:name});
    });
    assert.equal(result.prevented, true);
    return result.done;
  }
  const fetch = context.fetch;
  let resume;
  context.fetch = url => new Promise(resolve => resume = () => resolve(fetch(url)));
  const slow = download('first', 'slow');
  context.fetch = fetch;
  await download('second', 'fast');
  assert.equal(events.fileSaveId, undefined, '后发请求先准备好时不能抢先导出');
  resume();
  await slow;
  const firstId = events.fileSaveId;
  assert.equal(events.takeFile(firstId).name, '动态头像.svg');
  const pullsBefore = pulls;
  assert.equal((await read(firstId, 0)).offset, 0);
  await download(stalePermission, 'third', '不应导出.svg');
  vm.runInContext(clear, context);
  assert.equal((await read(firstId, 13)).offset, 13, '其他授权失败不能打断当前导出');
  assert.equal(pulls, pullsBefore + 2, '排队文件未被预读');
  assert.equal(events.clearFile(firstId), true, '第一份完成或取消后继续下一份');
  const nextId = events.fileSaveId;
  assert.ok(nextId && nextId !== firstId);
  assert.equal(events.clearFile(firstId), false);
  assert.equal(events.takeFile(nextId).name, '动态头像.svg');
  assert.equal((await read(nextId, 0)).offset, 0);
  assert.equal(events.clearFile(nextId), false, '已撤销的第三份不应再出现');
  assert.equal(events.fileSaveId, undefined);
  context.fetch = async () => { throw Error('已撤销的 URL'); };
  await click().done;
  assert.equal(events.takeFile(events.fileSaveId).size, 0, '读取失败交由原生提示');
  context.fetch = fetch;
  await download('queued1', 'one-more');
  await download('queued2', 'two-more');
  const beforeDispose = cancelled;
  events.dispose();
  assert.equal(cancelled, beforeDispose + 2, '销毁时释放所有排队的读取流');
  assert.equal(events.fileSaveId, undefined);
}
''';
