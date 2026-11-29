import assert from 'node:assert/strict';
import {readFileSync, appendFileSync} from 'node:fs';
import {resolve} from 'node:path';
import {pathToFileURL} from 'node:url';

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
