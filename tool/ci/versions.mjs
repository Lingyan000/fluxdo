import assert from 'node:assert/strict';
import {appendFileSync, readFileSync} from 'node:fs';
import {pathToFileURL} from 'node:url';

// 仅接受 mise 的固定版本；重复、缺少或改成浮动版本时直接报错。
export function versions(text = readFileSync(new URL('../../mise.toml', import.meta.url), 'utf8')) {
  const tools = {};
  let inTools = false;
  for (const line of text.split(/\r?\n/)) {
    if (/^\s*\[/.test(line)) {
      inTools = /^\s*\[tools\]\s*(?:#.*)?$/.test(line);
    } else if (inTools && /^\s*(?:flutter|rust|java)\s*=/.test(line)) {
      const entry = /^\s*(\w+)\s*=\s*(["'])([^"']+)\2\s*(?:#.*)?$/.exec(line);
      assert.ok(entry && !(entry[1] in tools), 'mise.toml 需要唯一、固定的工具版本');
      tools[entry[1]] = entry[3];
    }
  }
  for (const name of ['flutter', 'rust']) {
    assert.match(tools[name], /^\d+\.\d+\.\d+$/, `mise.toml 未指定固定的 ${name} 版本`);
  }
  const java = /^([\w-]+)-(\d+)$/.exec(tools.java);
  assert.ok(java, 'mise.toml 未指定 Java 发行版和主版本');
  return {flutter: tools.flutter, rust: tools.rust, distribution: java[1], java: java[2]};
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const data = Object.entries(versions()).map(([k, v]) => `${k}=${v}\n`).join('');
  if (process.env.GITHUB_OUTPUT) appendFileSync(process.env.GITHUB_OUTPUT, data);
  process.stdout.write(data);
}
