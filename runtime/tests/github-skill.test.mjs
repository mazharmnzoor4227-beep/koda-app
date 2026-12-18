import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { existsSync, mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

import { installGithubSkill, parseGithubSkillUrl } from '../bridge/dsh-go-bridge/lib/skills/github-skill.js';

test('parseGithubSkillUrl validates repo URLs and rejects unsafe inputs', () => {
  assert.deepEqual(parseGithubSkillUrl('https://github.com/yuzhang-zhong/roblox-style-video'), {
    owner: 'yuzhang-zhong',
    repo: 'roblox-style-video',
    branch: undefined,
    subpath: '',
  });
  assert.deepEqual(parseGithubSkillUrl('github.com/org/repo/tree/main/skills/my-skill'), {
    owner: 'org',
    repo: 'repo',
    branch: 'main',
    subpath: 'skills/my-skill',
  });
  assert.throws(() => parseGithubSkillUrl('https://evil.com/org/repo'), /Only https:\/\/github\.com/);
  assert.throws(() => parseGithubSkillUrl('https://github.com/org/../bad'), /owner and repository/);
  assert.throws(() => parseGithubSkillUrl('https://github.com/org/repo/tree/main/..%2Fbad'), /Invalid/);
});

test('installGithubSkill extracts SKILL.md and scripts into all shared skill folders', async () => {
  const scratch = mkdtempSync(join(tmpdir(), 'koda-skill-test-'));
  try {
    const repoRoot = join(scratch, 'roblox-style-video-main');
    mkdirSync(join(repoRoot, 'scripts'), { recursive: true });
    writeFileSync(
      join(repoRoot, 'SKILL.md'),
      '---\nname: roblox-style-video\ndescription: Render Roblox style motion graphics to MP4 with ffmpeg.\n---\n# Roblox Video\nUse ffmpeg.\n',
    );
    writeFileSync(join(repoRoot, 'scripts', 'edit_pipeline.mjs'), 'console.log("ffmpeg");\n');
    const tgz = join(scratch, 'archive.tar.gz');
    execFileSync('tar', ['-czf', tgz, '-C', scratch, 'roblox-style-video-main']);
    const tgzBytes = readFileSync(tgz);

    const home = join(scratch, 'home');
    const cwd = join(scratch, 'workspace');
    mkdirSync(home, { recursive: true });
    mkdirSync(cwd, { recursive: true });

    const res = await installGithubSkill('https://github.com/yuzhang-zhong/roblox-style-video', {
      home,
      dshHome: join(home, '.dsh'),
      cwd,
      fetchImpl: async () => new Response(tgzBytes, { status: 200 }),
      runExec: async (cmd, args, opts) => {
        if (cmd === 'ffmpeg') return { stdout: 'ffmpeg version 6.0', stderr: '' };
        return new Promise((resolve, reject) => {
          try {
            const out = execFileSync(cmd, args, opts);
            resolve({ stdout: out, stderr: '' });
          } catch (e) {
            reject(e);
          }
        });
      },
    });

    assert.equal(res.ok, true);
    assert.equal(res.name, 'roblox-style-video');
    assert.equal(res.ffmpeg, 'present');
    assert.ok(existsSync(join(home, '.dsh', 'skills', 'roblox-style-video', 'SKILL.md')));
    assert.ok(existsSync(join(home, '.agents', 'skills', 'roblox-style-video', 'scripts', 'edit_pipeline.mjs')));
    assert.ok(existsSync(join(home, '.claude', 'skills', 'roblox-style-video', 'SKILL.md')));
    assert.ok(existsSync(join(cwd, '.dsh', 'skills', 'roblox-style-video', 'SKILL.md')));
  } finally {
    rmSync(scratch, { recursive: true, force: true });
  }
});
