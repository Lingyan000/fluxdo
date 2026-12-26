import {spawnSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';

const root = fileURLToPath(new URL('../../', import.meta.url));

// 手动运行和首次推送没有比较基线，用 null 表示需要完整检查。
export function changedPaths({event, base, head = 'HEAD', git = args => {
  const result = spawnSync('git', args, {cwd: root, encoding: 'utf8'});
  if (result.status !== 0) throw new Error(result.stderr || '读取 Git 变更失败');
  return result.stdout;
}}) {
  if (event === 'workflow_dispatch' || !base || /^0+$/.test(base)) return null;
  // PR 比较共同祖先，push 比较前后快照。保留删除和重命名两端的路径。
  return git(['diff', '--no-renames', '--name-only', '-z',
    event === 'pull_request' ? `${base}...${head}` : base,
    ...(event === 'pull_request' ? [] : [head]), '--']).split('\0').filter(Boolean);
}
