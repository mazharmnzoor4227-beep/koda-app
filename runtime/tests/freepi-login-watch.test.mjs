// Free Pi device login: the CLI saves credentials then launches its TUI and
// never exits. The login job must complete from the saved sign-in instead of
// waiting forever (Mazhar: GitHub authorize succeeded, app stayed stuck).
import assert from 'node:assert/strict';
import { chmodSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

import { AgentLogin } from '../bridge/dsh-go-bridge/lib/agents/login.js';

test('Free Pi login completes when credentials are saved, even if the CLI never exits', async () => {
  const root = mkdtempSync(join(tmpdir(), 'koda-freepi-login-'));
  const bin = join(root, 'bin');
  const home = join(root, 'home');
  mkdirSync(bin, { recursive: true });
  mkdirSync(home, { recursive: true });
  writeFileSync(join(bin, 'free-pi-cli'), [
    '#!/usr/bin/env node',
    "process.stdout.write('Accept? [y/N] ');",
    'setTimeout(() => {',
    "  process.stdout.write('\\r\\nOpen https://github.com/login/device and enter code ABCD-1234\\r\\n');",
    '  setInterval(() => {}, 1000); // TUI launched: never exits',
    '}, 300);',
    '',
  ].join('\n'));
  chmodSync(join(bin, 'free-pi-cli'), 0o755);
  const oldPath = process.env.PATH;
  const oldHome = process.env.HOME;
  process.env.PATH = `${bin}:${oldPath}`;
  process.env.HOME = home;
  const login = new AgentLogin({});
  try {
    const started = await login.auth('acp:freepi', 'login');
    assert.equal(started.state, 'waiting');
    assert.equal(started.code, 'ABCD-1234');
    // GitHub authorize done: CLI saves its token, TUI keeps running.
    mkdirSync(join(home, '.free-pi', 'agent'), { recursive: true });
    writeFileSync(join(home, '.free-pi', 'agent', 'credentials.json'), JSON.stringify({ token: 'saved' }));
    let view;
    const deadline = Date.now() + 15_000;
    do {
      await new Promise(resolve => setTimeout(resolve, 500));
      view = await login.auth('acp:freepi', 'status', started.loginId);
    } while (view.state === 'waiting' && Date.now() < deadline);
    assert.equal(view.state, 'completed');
  } finally {
    await login.dispose();
    process.env.PATH = oldPath;
    process.env.HOME = oldHome;
    rmSync(root, { recursive: true, force: true });
  }
});
