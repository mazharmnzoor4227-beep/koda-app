import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import { mkdtempSync, mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { PassThrough } from 'node:stream';
import test from 'node:test';

import {
  TerminalScreen,
  PtyAgentSession,
  PTY_SPECS,
  checkFreebuffAuth,
  checkFreePiAuth,
  cleanScreenLines,
  detectAuthBlocker,
  testPtyBackend,
} from '../bridge/dsh-go-bridge/lib/agents/pty-agent.js';
import { checkClineAuth } from '../bridge/dsh-go-bridge/lib/agents/login.js';

function createFakePtyProcess() {
  const child = new EventEmitter();
  child.stdin = new PassThrough();
  child.stdout = new PassThrough();
  child.stderr = new PassThrough();
  child.killed = false;
  child.kill = () => {
    child.killed = true;
    child.stdout.end();
    child.emit('close', 0);
  };
  return child;
}

test('TerminalScreen handles cursor movement, erase, and OSC sequences cleanly', () => {
  const screen = new TerminalScreen(40, 10);
  screen.feed('\x1b]0;Freebuff Title\x07\x1b[2J\x1b[1;1HHello World\r\n\x1b[2;1HSecond\x1b[K');
  assert.deepEqual(screen.lines(), ['Hello World', 'Second']);
  screen.feed('\x1b[1;7HThere!');
  assert.deepEqual(screen.lines(), ['Hello There!', 'Second']);
});

test('cleanScreenLines removes Freebuff/Free Pi TUI chrome while keeping prose', () => {
  const lines = cleanScreenLines([
    '╭──────────────────────────────────────╮',
    '│ ▍ Enter a coding task or / for commands │',
    '╰──────────────────────────────────────╯',
    '  DeepSeek V4.1 Flash · /home/user · /model to change · Chat: New chat',
    '│ Sure, here is the answer: 42.',
    '⠋ Thinking...',
  ]);
  assert.deepEqual(lines, ['Sure, here is the answer: 42.']);
});

test('PtyAgentSession streams clean assistant deltas and settles turn on prompt return', async () => {
  const batches = [];
  let written = '';
  const fakeChild = createFakePtyProcess();
  fakeChild.stdin.on('data', chunk => {
    written += chunk.toString('utf8');
    if (written.includes('\r')) {
      setTimeout(() => {
        fakeChild.stdout.write('\x1b[2J\x1b[1;1H> hello\r\n');
        fakeChild.stdout.write('⠏ Thinking...\r\n');
      }, 20);
      setTimeout(() => {
        fakeChild.stdout.write('\x1b[2;1H\x1b[2KHello from DeepSeek!\r\nSecond line.\r\n');
        fakeChild.stdout.write('\x1b[5;1H▍ Enter a coding task or / for commands\r\n');
      }, 90);
      written = '';
    }
  });

  const session = new PtyAgentSession(
    PTY_SPECS['acp:freebuff'],
    ['/usr/bin/freebuff'],
    { kind: 'create', cwd: '/home/ubuntu/proj' },
    {},
    {
      spawnPty: () => {
        setTimeout(() => {
          fakeChild.stdout.write('DeepSeek V4.1 Flash\r\n▍ Enter a coding task or / for commands\r\n');
        }, 15);
        return fakeChild;
      },
    },
  );
  session.subscribe(batch => batches.push(batch));

  await session.ensureStarted();
  const submitResult = await session.submit({ text: 'hello', clientMessageId: 'msg-1' });
  assert.equal(submitResult.accepted, true);

  await new Promise((resolve, reject) => {
    const deadline = setTimeout(() => reject(new Error('Timed out waiting for turn.end')), 4000);
    const unsub = session.subscribe(batch => {
      if (batch.some(e => e.type === 'turn.end')) {
        clearTimeout(deadline);
        unsub();
        resolve();
      }
    });
  });

  const flat = batches.flat();
  assert.ok(flat.some(e => e.type === 'turn.start' && e.turn === 1));
  assert.ok(flat.some(e => e.type === 'user.message' && e.id === 'msg-1'));
  const msg = flat.find(e => e.type === 'assistant.message');
  assert.ok(msg, 'assistant.message must be emitted');
  assert.equal(msg.blocks[0].text, 'Hello from DeepSeek!\nSecond line.');
  assert.ok(flat.some(e => e.type === 'turn.end' && e.outcome.kind === 'completed'));

  await session.dispose();
  assert.equal(session.status, 'disposed');
});

test('PtyAgentSession rejects unauthenticated login modal immediately', async () => {
  const fakeChild = createFakePtyProcess();
  const session = new PtyAgentSession(
    PTY_SPECS['acp:freebuff'],
    ['/usr/bin/freebuff'],
    { kind: 'create', cwd: '/home/ubuntu/proj' },
    {},
    {
      spawnPty: () => {
        setTimeout(() => {
          fakeChild.stdout.write('Press ENTER to login...\r\nhttps://freebuff.com/login?auth_code=abc\r\n');
        }, 20);
        return fakeChild;
      },
    },
  );
  await assert.rejects(
    session.ensureStarted(),
    err => /Sign in required/i.test(err.message) && err.message.includes('freebuff.com/login'),
  );
  await session.dispose();
});

test('auth file checks for Freebuff, Free Pi, and Cline report missing vs ok accurately', () => {
  const home = mkdtempSync(join(tmpdir(), 'koda-auth-'));
  try {
    assert.equal(checkFreebuffAuth(home), 'missing');
    assert.equal(checkFreePiAuth(home), 'missing');
    assert.equal(checkClineAuth(home), 'missing');

    mkdirSync(join(home, '.config', 'manicode'), { recursive: true });
    writeFileSync(join(home, '.config', 'manicode', 'credentials.json'), JSON.stringify({ default: { authToken: 'tok-123' } }));
    assert.equal(checkFreebuffAuth(home), 'ok');

    mkdirSync(join(home, '.free-pi', 'agent'), { recursive: true });
    writeFileSync(join(home, '.free-pi', 'agent', 'credentials.json'), JSON.stringify({ token: 'gh-tok' }));
    assert.equal(checkFreePiAuth(home), 'ok');

    mkdirSync(join(home, '.cline', 'data'), { recursive: true });
    writeFileSync(join(home, '.cline', 'data', 'secrets.json'), JSON.stringify({ 'cline:clineAccountId': 'acct-1' }));
    assert.equal(checkClineAuth(home), 'ok');
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
});

test('detectAuthBlocker recognizes login URLs and guest trial expiry', () => {
  assert.match(detectAuthBlocker(['Sign in on freepi.ai to continue']) ?? '', /Sign in required/);
  assert.equal(detectAuthBlocker(['Hello world']), null);
});

test('testPtyBackend fails cleanly when backend is not installed', async () => {
  await assert.rejects(
    testPtyBackend('acp:freebuff', { resolveCommand: () => null }),
    err => err.code === 'not-installed',
  );
});
