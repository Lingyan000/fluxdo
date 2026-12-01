import assert from 'node:assert/strict';
import {readFileSync, appendFileSync} from 'node:fs';
import {resolve} from 'node:path';
import {pathToFileURL} from 'node:url';

// 只接受项目约定的固定 Flutter 版本；配置形式改变时显式失败，不猜最新版本。
export function readFlutterVersion(text = readFileSync(new URL('../../mise.toml', import.meta.url), 'utf8')) {
  const versions = [];
  let inTools = false;
  for (const line of text.split(/\r?\n/)) {
    if (/^\s*\[/.test(line)) {
      inTools = /^\s*\[tools\]\s*(?:#.*)?$/.test(line);
    } else if (inTools && /^\s*flutter\s*=/.test(line)) {
      const match = /^\s*flutter\s*=\s*["'](\d+\.\d+\.\d+)["']\s*(?:#.*)?$/.exec(line);
      assert.ok(match, 'mise.toml 必须使用固定 Flutter 稳定版本');
      versions.push(match[1]);
    }
  }
  assert.equal(versions.length, 1, 'mise.toml 的 [tools] 必须声明唯一的 Flutter 版本');
  return versions[0];
}

export function readToolchain() {
  const value = JSON.parse(readFileSync(new URL('./toolchain.json', import.meta.url), 'utf8'));
  assert.match(value.repository, /^[\w.-]+\/[\w.-]+$/);
  assert.match(value.commit, /^[a-f0-9]{40}$/);
  assert.match(value.sdkVersion, /^\d+\.\d+\.\d+(?:-[\w.-]+)?$/);
  return value;
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  const value = readToolchain();
  if (process.env.GITHUB_OUTPUT) appendFileSync(process.env.GITHUB_OUTPUT,
    Object.entries(value).map(([key, text]) => `${key}=${text}\n`).join(''));
  console.log(JSON.stringify(value));
}
