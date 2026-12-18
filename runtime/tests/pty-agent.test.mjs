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
  parseScreenModel,
  readFreePiModel,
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

test('cleanScreenLines strips Freebuff ad blocks, session-start, thinking, timestamps, counters, prompts, and garbled glyphs', () => {
  const lines = cleanScreenLines([
    '[08:11 PM]',
    'Starting your model session... Your message is saved.',
    'Esc: back to draft',
    'Thinking',
    '⠋ thinking...',
    '22s',
    'Esc',
    '╭────────────────────────────────────────────────────────────────────╮',
    "│ Kraken's MCP server gives your agent a paper trading account...   │",
    '│ Ad · Star on GitHub github.com/krakenfx/mcp                       │',
    '╰────────────────────────────────────────────────────────────────────╯',
    "Kraken's MCP server gives your agent a paper trading account",
    'Ad',
    'Star on GitHub github.com/krakenfx/mcp',
    '● Hi! What would you like to work on?\uFFFD\uE001',
    '[08:11 PM]',
    '╭────────────────────────────────────────────────────────────────────╮',
    '│ ▍ Add to the current task (/ for commands)                        │',
    '╰────────────────────────────────────────────────────────────────────╯',
    'DeepSeek V4.1 Flash · /home/user/proj · /model to change · Chat: New chat',
  ]);
  assert.deepEqual(lines, ['Hi! What would you like to work on?']);
});

test('TerminalScreen avoids garbled output on split UTF-8, 3-byte ESC charset sequences, and PUA glyphs', () => {
  const screen = new TerminalScreen(60, 10);
  const euro = Buffer.from('Price: €50', 'utf8');
  screen.feed('\x1b(B\x1b)0');
  screen.feed(euro.subarray(0, 8));
  screen.feed(euro.subarray(8));
  screen.feed(' \uE0B0\uFFFD ok\x1b]8;;https://example.com\x1b\\ link\x1b]8;;\x07');
  assert.deepEqual(screen.lines(), ['Price: €50  ok link']);
});

test('PtyAgentSession streams only clean Freebuff reply across ad/thinking phases and surfaces model name', async () => {
  const batches = [];
  let written = '';
  const fakeChild = createFakePtyProcess();
  fakeChild.stdin.on('data', chunk => {
    written += chunk.toString('utf8');
    if (written.includes('\r')) {
      setTimeout(() => {
        fakeChild.stdout.write(
          '\x1b[2J\x1b[1;1H[08:11 PM] hello\r\n' +
          'Starting your model session... Your message is saved.\r\n' +
          'Esc: back to draft\r\n' +
          'Thinking\r\n' +
          '⠋ thinking... 4s\r\n' +
          "Kraken's MCP server gives your agent a paper trading account\r\n" +
          'Ad\r\n' +
          'Star on GitHub github.com/krakenfx/mcp\r\n',
        );
      }, 20);
      setTimeout(() => {
        fakeChild.stdout.write(
          '\x1b[2J\x1b[1;1H[08:11 PM] hello\r\n' +
          '● Hi! What would you like to work on?\r\n' +
          "Kraken's MCP server gives your agent a paper trading account\r\n" +
          'Ad\r\n' +
          'Star on GitHub github.com/krakenfx/mcp\r\n' +
          '22s\r\n' +
          'Add to the current task (/ for commands)\r\n' +
          'DeepSeek V4.1 Flash · /home/ubuntu/proj · /model to change · Chat: New chat\r\n',
        );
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
          fakeChild.stdout.write(
            'DeepSeek V4.1 Flash · /home/ubuntu/proj · /model to change · Chat: New chat\r\n' +
            '▍ Enter a coding task or / for commands\r\n',
          );
        }, 15);
        return fakeChild;
      },
    },
  );
  session.subscribe(batch => batches.push(batch));

  await session.ensureStarted();
  assert.equal(session.model, 'DeepSeek V4.1 Flash');
  assert.equal(session.capabilities.models.current().model, 'DeepSeek V4.1 Flash');

  const submitResult = await session.submit({ text: 'hello', clientMessageId: 'msg-fb-1' });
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
  const msg = flat.find(e => e.type === 'assistant.message');
  assert.ok(msg, 'assistant.message must be emitted');
  assert.equal(msg.blocks[0].text, 'Hi! What would you like to work on?');
  const streamedText = flat.filter(e => e.type === 'assistant.delta').map(e => e.delta.text).join('');
  assert.equal(streamedText, 'Hi! What would you like to work on?');
  assert.ok(!streamedText.includes('Kraken'));
  assert.ok(!streamedText.includes('Starting your model session'));
  assert.ok(!streamedText.includes('Thinking'));
  assert.ok(!streamedText.includes('08:11 PM'));

  await session.dispose();
});

test('parseScreenModel and readFreePiModel extract honest active model names', () => {
  assert.equal(
    parseScreenModel('acp:freebuff', ['  DeepSeek V4.1 Flash Fast · /proj · /model to change · Chat: New chat']),
    'DeepSeek V4.1 Flash Fast',
  );
  assert.equal(
    parseScreenModel('acp:freebuff', ['Here is how to fix the bug in your code.']),
    null,
  );
  assert.equal(
    parseScreenModel('acp:freepi', ['~/proj (main)   42% context   🔥 deepseek-v4.1-flash · free']),
    'deepseek-v4.1-flash',
  );

  const home = mkdtempSync(join(tmpdir(), 'koda-freepi-model-'));
  try {
    assert.equal(readFreePiModel(home), null);
    mkdirSync(join(home, '.free-pi', 'agent'), { recursive: true });
    writeFileSync(join(home, '.free-pi', 'agent', 'settings.json'), JSON.stringify({ defaultModel: 'deepseek/deepseek-v4-flash' }));
    assert.equal(readFreePiModel(home), 'deepseek/deepseek-v4-flash');
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
});

test('cleanScreenLines strips Freebuff session/streak/ad chrome from a real phone screenshot', () => {
  const lines = cleanScreenLines([
    'Session active',
    '5:00/5:00 hours remaining',
    '1 day streak',
    '🎁  Every streak day earns XP toward rewards',
    'Hi �',
    'Hi! What can I help you with today?',
    '� • 21s • △ ▽',
    'Step away while Freebuff works',
    'Ad',
    'Follow along from the mobile app.',
    'Get the mobile app  freebuff.com',
    '1h left · 6.4K (5%)',
    '× End session',
    'Accept? [y/N] Hi',
    "OK, Freepi won't start. Run it again if you change your mind.",
  ]);
  assert.deepEqual(lines, ['Hi', 'Hi! What can I help you with today?']);
});

test('PtyAgentSession auto-accepts Free Pi Accept prompt instead of eating the first message', async () => {
  const batches = [];
  let written = '';
  const fakeChild = createFakePtyProcess();
  fakeChild.stdin.on('data', chunk => {
    written += chunk.toString('utf8');
    if (written.includes('y\r') && !written.includes('hello')) {
      setTimeout(() => {
        fakeChild.stdout.write('\x1b[2J\x1b[1;1HFree Pi ready\r\n▍ Type a message\r\n');
      }, 20);
    }
    if (written.includes('hello\r')) {
      setTimeout(() => {
        fakeChild.stdout.write('\x1b[2J\x1b[1;1HHello from Free Pi!\r\n▍ Type a message\r\n');
      }, 20);
    }
  });
  const session = new PtyAgentSession(
    PTY_SPECS['acp:freepi'],
    ['/usr/bin/free-pi-cli'],
    { kind: 'create', cwd: '/home/ubuntu/proj' },
    {},
    {
      spawnPty: () => {
        setTimeout(() => {
          fakeChild.stdout.write('Terms of use...\r\nAccept? [y/N] ');
        }, 15);
        return fakeChild;
      },
    },
  );
  session.subscribe(batch => batches.push(batch));
  await session.ensureStarted();
  assert.ok(written.includes('y\r'), 'app must answer y itself');
  const res = await session.submit({ text: 'hello', clientMessageId: 'msg-fp-1' });
  assert.equal(res.accepted, true);
  await new Promise((resolve, reject) => {
    const deadline = setTimeout(() => reject(new Error('Timed out waiting for turn.end')), 4000);
    const unsub = session.subscribe(batch => {
      if (batch.some(e => e.type === 'turn.end')) { clearTimeout(deadline); unsub(); resolve(); }
    });
  });
  const msg = batches.flat().find(e => e.type === 'assistant.message');
  assert.equal(msg.blocks[0].text, 'Hello from Free Pi!');
  await session.dispose();
});
