// Installs an Agent Skill directly from a GitHub repository URL into the local
// host's shared skill directories (~/.dsh/skills, ~/.agents/skills, ~/.claude/skills)
// and ensures ffmpeg is available on demand when a skill requires video rendering.
import { execFile } from 'node:child_process';
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { basename, join } from 'node:path';
import { promisify } from 'node:util';
import { AgentError } from '../agents/errors.js';

const execFileAsync = promisify(execFile);

/** Parses a GitHub repository or tree URL into owner, repo, branch, and subpath. */
export function parseGithubSkillUrl(raw) {
  if (typeof raw !== 'string') throw new AgentError('bad-request', 'GitHub URL is required');
  let trimmed = raw.trim().replace(/[),.;]+$/u, '');
  if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
    if (trimmed.startsWith('github.com/')) trimmed = `https://${trimmed}`;
  }
  let url;
  try {
    url = new URL(trimmed);
  } catch {
    throw new AgentError('bad-request', 'Invalid GitHub URL');
  }
  if (url.protocol !== 'https:' || url.hostname.toLowerCase() !== 'github.com') {
    throw new AgentError('bad-request', 'Only https://github.com skill repositories are supported');
  }
  const parts = url.pathname.split('/').filter(Boolean);
  if (parts.length < 2) {
    throw new AgentError('bad-request', 'GitHub URL must include owner and repository name');
  }
  const owner = parts[0];
  const repo = parts[1].replace(/\.git$/i, '');
  if (!/^[A-Za-z0-9._-]+$/.test(owner) || !/^[A-Za-z0-9._-]+$/.test(repo) || owner === '..' || repo === '..') {
    throw new AgentError('bad-request', 'Invalid GitHub owner or repository name');
  }
  let branch;
  let subpath = '';
  if (parts[2] === 'tree' && parts.length >= 4) {
    branch = parts[3];
    if (!/^[A-Za-z0-9._/-]+$/.test(branch) || branch.includes('..')) {
      throw new AgentError('bad-request', 'Invalid branch name');
    }
    subpath = parts.slice(4).join('/');
    if (subpath.includes('..')) throw new AgentError('bad-request', 'Invalid skill subpath');
  }
  return { owner, repo, branch, subpath };
}

function parseFrontmatter(content) {
  const match = /^---\r?\n([\s\S]*?)\r?\n---/.exec(content);
  if (!match) return {};
  const meta = {};
  for (const line of match[1].split(/\r?\n/)) {
    const kv = /^([A-Za-z0-9_-]+):\s*(.+)$/.exec(line.trim());
    if (kv) meta[kv[1]] = kv[2].replace(/^['"]|['"]$/g, '').trim();
  }
  return meta;
}

function findSkillDir(root, subpath) {
  if (subpath) {
    const target = join(root, subpath);
    if (existsSync(join(target, 'SKILL.md'))) return target;
  }
  if (existsSync(join(root, 'SKILL.md'))) return root;
  for (const parent of [root, join(root, 'skills')]) {
    if (!existsSync(parent)) continue;
    try {
      for (const entry of readdirSync(parent, { withFileTypes: true })) {
        if (!entry.isDirectory()) continue;
        const candidate = join(parent, entry.name);
        if (existsSync(join(candidate, 'SKILL.md'))) return candidate;
      }
    } catch { /* Ignore unreadable folders. */ }
  }
  return null;
}

function skillNeedsFfmpeg(skillDir) {
  const stack = [skillDir];
  while (stack.length > 0) {
    const dir = stack.pop();
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
      const full = join(dir, entry.name);
      if (entry.isDirectory()) {
        if (entry.name !== 'node_modules' && entry.name !== '.git') stack.push(full);
      } else if (/\.(md|mjs|js|ts|py|sh)$/i.test(entry.name)) {
        try {
          if (/\bffmpeg\b/i.test(readFileSync(full, 'utf8'))) return true;
        } catch { /* Skip binary/unreadable. */ }
      }
    }
  }
  return false;
}

async function defaultRunExec(cmd, args, opts) {
  return execFileAsync(cmd, args, opts);
}

/** Ensures ffmpeg is available on Linux/PRoot when a skill uses video rendering. */
export async function ensureFfmpegAvailable({ runExec = defaultRunExec } = {}) {
  try {
    await runExec('ffmpeg', ['-version'], { timeout: 5000 });
    return { status: 'present' };
  } catch { /* Install lazily on demand below. */ }

  try {
    await runExec('sh', [
      '-c',
      'command -v apt-get >/dev/null && DEBIAN_FRONTEND=noninteractive apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends ffmpeg',
    ], { timeout: 180_000 });
    await runExec('ffmpeg', ['-version'], { timeout: 5000 });
    return { status: 'installed' };
  } catch (error) {
    return { status: 'missing', error: error?.stderr?.toString?.() || error?.message || 'ffmpeg is not installed' };
  }
}

export async function installGithubSkill(rawUrl, {
  cwd,
  home = homedir(),
  dshHome = process.env.DSH_HOME,
  fetchImpl = fetch,
  runExec = defaultRunExec,
} = {}) {
  const { owner, repo, branch, subpath } = parseGithubSkillUrl(rawUrl);
  const refs = branch ? [branch] : ['HEAD', 'main', 'master'];

  const work = mkdtempSync(join(tmpdir(), 'koda-skill-'));
  try {
    let buffer = null;
    let lastStatus = 0;
    for (const ref of refs) {
      const archiveUrl = `https://codeload.github.com/${owner}/${repo}/tar.gz/${encodeURIComponent(ref)}`;
      const res = await fetchImpl(archiveUrl, { signal: AbortSignal.timeout(30_000) });
      lastStatus = res.status;
      if (res.ok) {
        buffer = Buffer.from(await res.arrayBuffer());
        break;
      }
    }
    if (!buffer) {
      throw new AgentError('skill-download-failed', `Could not download https://github.com/${owner}/${repo} (HTTP ${lastStatus || 404}).`);
    }

    const tgzPath = join(work, 'repo.tgz');
    const extractDir = join(work, 'src');
    mkdirSync(extractDir, { recursive: true });
    writeFileSync(tgzPath, buffer);
    await runExec('tar', ['-xzf', tgzPath, '-C', extractDir, '--strip-components=1'], { timeout: 30_000 });

    const skillDir = findSkillDir(extractDir, subpath);
    if (!skillDir) {
      throw new AgentError('skill-invalid', `No SKILL.md found in https://github.com/${owner}/${repo}.`);
    }

    const skillMd = readFileSync(join(skillDir, 'SKILL.md'), 'utf8');
    const meta = parseFrontmatter(skillMd);
    const rawName = (meta.name || basename(subpath || '') || repo).toLowerCase();
    const skillName = rawName.replace(/[^a-z0-9._-]+/g, '-').replace(/^-+|-+$/g, '') || repo.toLowerCase();
    const description = meta.description || '';

    const roots = [
      join(dshHome?.trim() || join(home, '.dsh'), 'skills', skillName),
      join(home, '.agents', 'skills', skillName),
      join(home, '.claude', 'skills', skillName),
    ];
    if (cwd && statSync(cwd, { throwIfNoEntry: false })?.isDirectory()) {
      roots.push(join(cwd, '.dsh', 'skills', skillName));
      roots.push(join(cwd, '.agents', 'skills', skillName));
    }

    const uniqueRoots = [...new Set(roots)];
    const installedPaths = [];
    for (const dest of uniqueRoots) {
      rmSync(dest, { recursive: true, force: true });
      mkdirSync(dest, { recursive: true });
      cpSync(skillDir, dest, { recursive: true });
      installedPaths.push(dest);
    }

    const needsFfmpeg = skillNeedsFfmpeg(skillDir);
    const ffmpeg = needsFfmpeg ? await ensureFfmpegAvailable({ runExec }) : { status: 'not-required' };

    return {
      ok: true,
      name: skillName,
      description,
      source: `https://github.com/${owner}/${repo}`,
      installedPaths,
      ffmpeg: ffmpeg.status,
      ...(ffmpeg.error ? { ffmpegError: ffmpeg.error } : {}),
    };
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
}
