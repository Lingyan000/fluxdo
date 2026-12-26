import {appendFileSync} from 'node:fs';
import {posix} from 'node:path';
import {pathToFileURL} from 'node:url';
import {changedPaths} from './changed_paths.mjs';
import config from './bridge_mobile.json' with {type: 'json'};

// Git 返回的路径统一用正斜线。按平台筛选，多个文件命中同一宿主也只运行一次。
export function mobileMatrix(paths) {
  const touches = patterns => paths.some(path => patterns.some(pattern => posix.matchesGlob(path, pattern)));
  const all = paths === null || touches(config.shared);
  const include = config.platforms
    .filter(({inputs}) => all || touches(inputs))
    .map(({platform, os, targets}) => ({platform, os, targets}));
  return {include};
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const {GITHUB_EVENT_NAME: event, GITHUB_REF_TYPE: refType, BASE_SHA: base, HEAD_SHA: head, GITHUB_OUTPUT: output} = process.env;
  // 发布标签始终验收两端，即使重推标签时有可供比较的旧提交。
  const matrix = mobileMatrix(refType === 'tag' ? null : changedPaths({event, base, head}));
  console.log(JSON.stringify(matrix));
  if (output) {
    appendFileSync(output, `matrix=${JSON.stringify(matrix)}\nhas_mobile=${matrix.include.length > 0}\n`);
  }
}
