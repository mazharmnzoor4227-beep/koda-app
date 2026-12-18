// Signing an agent CLI in from DSH Go before any session exists. Codex has a
// device-code flow: the hub runs `codex login --device-auth` and hands the App
// the link and one-time code it prints; the code never enters a session log.
// agy (`agy login --no-browser`) and Claude Code (`claude auth login`) print a
// sign-in link and read a code back: the App opens the link, and the code the
// user brings back goes to the CLI's stdin. pi's CLI needs a terminal, so the
// hub drives pi's own SDK through pi-auth.js: one sign-in per provider, its
// prompts relayed to the App and answered from there.
import { spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { accessSync, constants, existsSync, readFileSync, realpathSync, rmSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { delimiter, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { stripVTControlCharacters } from 'node:util';
import { AgentError } from './errors.js';
import { cleanAgentDiagnostic } from './diagnostics.js';
import { checkFreebuffAuth, checkFreePiAuth } from './pty-agent.js';

const DEVICE_URL = 'https://auth.openai.com/codex/device';
const LOGIN_TIMEOUT_MS = 15 * 60_000; // how long Codex 0.177.4's device code lives
const MAX_OUTPUT = 64 * 1024;
const STOP_GRACE_MS = 1000;
const GROUPED = process.platform !== 'win32';
const CODEX = { backend: 'codex', method: 'device-code', command: 'codex login --device-auth', login: true };
const CLAUDE = { backend: 'claude', method: 'paste-code', command: 'claude auth login', login: true };
const AGY = { backend: 'acp:agy', method: 'paste-code', command: 'agy acp --login', login: true };
const PI = { backend: 'acp:pi', method: 'providers', command: 'pi auth login', login: true };
const FREEBUFF = { backend: 'acp:freebuff', method: 'device-code', command: 'freebuff login', login: true };
const FREEPI = { backend: 'acp:freepi', method: 'device-code', command: 'free-pi-cli --device-login', login: true };
const CLINE = { backend: 'acp:cline', method: 'device-code', command: 'cline auth', login: true };
const VIEWS = {
  codex: CODEX,
  claude: CLAUDE,
  'acp:agy': AGY,
  'acp:pi': PI,
  'acp:freebuff': FREEBUFF,
  'acp:freepi': FREEPI,
  'acp:cline': CLINE,
};
const PI_HELPER = fileURLToPath(new URL('./pi-auth.js', import.meta.url));
// Compatible endpoints api-keys.js keeps in pi's models.json; listed there, not here.
const PI_OWNED = 'dsh-go-';
const PI_LIST_TIMEOUT_MS = 30_000;
const PI_LINE_MAX = 1 << 20;
// Where a paste-code CLI may send the user: its vendor's own sign-in pages.
const SIGN_IN_HOSTS = { claude: ['claude.com', 'claude.ai', 'platform.claude.com'], 'acp:agy': ['accounts.google.com'] };
const LOGIN_PTY_SCRIPT = String.raw`
import os, pty, select, signal, struct, fcntl, termios, subprocess, sys
cmd = sys.argv[1:]
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack('HHHH', 30, 120, 0, 0))
proc = subprocess.Popen(cmd, stdin=slave, stdout=slave, stderr=slave, start_new_session=True, close_fds=True)
os.close(slave)
def shutdown(*_):
    try: os.killpg(proc.pid, signal.SIGTERM)
    except Exception: pass
signal.signal(signal.SIGTERM, shutdown)
signal.signal(signal.SIGINT, shutdown)
in_fd = sys.stdin.buffer.fileno()
out_fd = sys.stdout.buffer.fileno()
os.set_blocking(master, False)
os.set_blocking(in_fd, False)
eof_in = False
while True:
    rfds = [master] + ([] if eof_in else [in_fd])
    try: r, _, _ = select.select(rfds, [], [], 0.25)
    except InterruptedError: continue
    if master in r:
        try:
            d = os.read(master, 8192)
            if not d: break
            os.write(out_fd, d)
        except OSError: break
    if in_fd in r:
        try:
            d = os.read(in_fd, 4096)
            if not d: eof_in = True; shutdown()
            else: os.write(master, d)
        except OSError: eof_in = True
    if proc.poll() is not None and master not in r:
        try:
            t = os.read(master, 8192)
            if t: os.write(out_fd, t)
        except OSError: pass
        break
try: os.close(master)
except OSError: pass
sys.exit(proc.wait())
`.trim();
const outputTail = output => output.split(/\r?\n/).map(cleanAgentDiagnostic)
  .filter(line => line.trim()).slice(-20);

// npm's CLI wrapper and its native child share a group, including inherited pipes.
function stopOnAbort(child, signal, timeoutMs) {
  let killTimer, closed = false, stopped = false, finish;
  const done = new Promise(resolve => { finish = resolve; });
  const terminate = name => {
    if (!child.pid) return;
    try {
      if (GROUPED) process.kill(-child.pid, name);
      else child.kill(name);
    } catch (error) { if (error.code !== 'ESRCH') child.emit('error', error); }
  };
  const groupAlive = () => {
    try { process.kill(-child.pid, 0); return true; }
    catch (error) { return error.code !== 'ESRCH'; }
  };
  const stop = () => {
    if (stopped) return;
    stopped = true;
    terminate('SIGTERM');
    killTimer = setTimeout(() => {
      killTimer = undefined;
      terminate('SIGKILL');
      if (closed) finish();
    }, STOP_GRACE_MS);
    killTimer.unref?.();
  };
  const timeout = setTimeout(stop, timeoutMs);
  timeout.unref?.();
  child.once('close', () => {
    closed = true;
    clearTimeout(timeout);
    signal.removeEventListener('abort', stop);
    // A wrapper can close its pipes before the rest of its group has stopped.
    if (killTimer && GROUPED && child.pid && groupAlive()) { killTimer.ref?.(); return; }
    clearTimeout(killTimer);
    finish();
  });
  if (signal.aborted) stop();
  else signal.addEventListener('abort', stop, { once: true });
  return { stop, done, get stopped() { return stopped; } };
}

/** A CLI's executable; npm's Windows shim runs through its JS entry, never a shell. */
function hostCommand(name, label, shimEntry) {
  const names = process.platform === 'win32' ? [`${name}.exe`, ...(shimEntry ? [`${name}.cmd`] : [])] : [name];
  for (const directory of (process.env.PATH ?? '').split(delimiter).filter(Boolean)) {
    for (const file of names.map(each => join(directory, each))) {
      try {
        if (!statSync(file).isFile()) continue;
        accessSync(file, process.platform === 'win32' ? constants.F_OK : constants.X_OK);
        if (file.endsWith('.cmd')) {
          const entry = join(directory, ...shimEntry);
          if (existsSync(entry)) return [process.execPath, entry];
          continue;
        }
        const target = realpathSync(file);
        return /\.[cm]?js$/.test(target) ? [process.execPath, target] : [file];
      } catch { /* Another PATH entry may contain the executable. */ }
    }
  }
  throw new AgentError('not-installed', `install ${label} on this host before signing in`);
}

/** Checks Cline's saved credential store (~/.cline/data/secrets.json). */
export function checkClineAuth(home = homedir()) {
  const file = join(home, '.cline', 'data', 'secrets.json');
  if (!existsSync(file)) return 'missing';
  try {
    const parsed = JSON.parse(readFileSync(file, 'utf8'));
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) return 'missing';
    if (parsed['cline:clineAccountId'] || parsed.clineApiKey || parsed['openai-codex-oauth-credentials'] || Object.keys(parsed).length > 0) {
      return 'ok';
    }
    return 'missing';
  } catch {
    return 'unknown';
  }
}

/** `bundledClaude()`: the runtime an installed Claude SDK carries, for a host with no `claude` of its own. */
function commandOf(backend, bundledClaude) {
  if (backend === 'codex') return hostCommand('codex', 'Codex', ['node_modules', '@openai', 'codex', 'bin', 'codex.js']);
  if (backend === 'acp:agy') return hostCommand('agy', 'agy');
  if (backend === 'acp:pi') return hostCommand('pi', 'pi', ['node_modules', '@earendil-works', 'pi-coding-agent', 'dist', 'bundle', 'cli.js']);
  if (backend === 'acp:freebuff') return hostCommand('freebuff', 'Freebuff');
  if (backend === 'acp:freepi') return hostCommand('free-pi-cli', 'Free Pi', ['node_modules', 'free-pi-cli', 'dist', 'index.js']);
  if (backend === 'acp:cline') return hostCommand('cline', 'Cline');
  try {
    return hostCommand('claude', 'Claude Code', ['node_modules', '@anthropic-ai', 'claude-code', 'cli.js']);
  } catch (error) {
    const file = bundledClaude?.();
    if (file) return [file];
    throw error;
  }
}

/** Runs a sign-in check; `job` holds its process so a cancel can stop it. */
async function checkStatus(backend, [file, ...args], signal, job) {
  if (backend === 'acp:freebuff') return checkFreebuffAuth();
  if (backend === 'acp:freepi') return checkFreePiAuth();
  if (backend === 'acp:cline') return checkClineAuth();
  // `login status` leaves out keys in the environment, which Codex uses too.
  if (backend === 'codex' && ['OPENAI_API_KEY', 'CODEX_API_KEY'].some(name => process.env[name]?.trim())) return 'ok';
  const argv = backend === 'codex' ? ['login', 'status'] : backend === 'claude' ? ['auth', 'status'] : ['login', '--status'];
  return new Promise(resolve => {
    const child = spawn(file, [...args, ...argv], { detached: GROUPED, stdio: ['ignore', 'pipe', 'pipe'], windowsHide: true });
    const stopping = stopOnAbort(child, signal, 10_000);
    if (job) { job.child = child; job.stop = stopping.stop; }
    let stdout = '', stderr = '', failed = false;
    for (const [name, stream] of [['stdout', child.stdout], ['stderr', child.stderr]]) {
      let bytes = 0;
      stream.setEncoding('utf8').on('data', text => {
        bytes += Buffer.byteLength(text);
        if (bytes > MAX_OUTPUT) { stopping.stop(); return; }
        if (name === 'stdout') stdout += text; else stderr += text;
      });
    }
    child.on('error', () => { failed = true; });
    child.once('close', async code => {
      await stopping.done;
      if (job) { delete job.child; delete job.stop; }
      let auth = 'unknown';
      if (!failed && !stopping.stopped) {
        if (code === 0) auth = 'ok';
        // agy and Claude Code exit 1 when signed out; a kill or spawn failure tells nothing.
        else if (backend === 'codex'
          ? code === 1 && stripVTControlCharacters(`${stdout}${stderr}`).trim() === 'Not logged in'
          : Number.isInteger(code)) auth = 'missing';
      }
      resolve(auth);
    });
  });
}

/** The link and code from Codex's device prompt, once both lines are complete. */
function deviceChallenge(output) {
  const text = stripVTControlCharacters(output);
  const url = /Open this link in your browser[^\n]*\n[ \t]+(\S+)[ \t]*\r?\n/.exec(text)?.[1];
  const code = /Enter this one-time code[^\n]*\n[ \t]+(\S+)[ \t]*\r?\n/.exec(text)?.[1];
  if (url === undefined || code === undefined) return undefined;
  // Only the official device page is ever shown to the user.
  return url === DEVICE_URL && /^[A-Za-z0-9-]{1,128}$/.test(code) ? { url, code } : null;
}

/** A paste-code CLI's first complete link, which must be one of its vendor's own sign-in pages. */
const linkChallenge = hosts => output => {
  const url = /(https?:\/\/\S+)[ \t]*\r?\n/.exec(stripVTControlCharacters(output))?.[1];
  if (url === undefined) return undefined;
  return url.startsWith('https://') && URL.canParse(url) && hosts.includes(new URL(url).hostname) ? { url, input: 'code' } : null;
};

/** Freebuff CLI login prints https://freebuff.com/login?auth_code=...&cli_flow=... */
function freebuffChallenge(output) {
  const text = stripVTControlCharacters(output);
  const url = /(https:\/\/freebuff\.com\/login\S+)/.exec(text)?.[1];
  if (!url) return undefined;
  if (!URL.canParse(url)) return null;
  const code = new URL(url).searchParams.get('auth_code') ?? undefined;
  return { url, ...(code ? { code } : {}) };
}

/** Free Pi CLI prints GitHub device verification URL + XXXX-XXXX user code. */
function freePiChallenge(output) {
  const text = stripVTControlCharacters(output);
  const url = /(https:\/\/github\.com\/login\/device\S*)/.exec(text)?.[1];
  const code = /\b([A-Z0-9]{4}-[A-Z0-9]{4})\b/.exec(text)?.[1];
  if (!url || !code) return undefined;
  return { url, code };
}

/** Cline CLI prints https://authkit.cline.bot/device?user_code=XXXX-XXXX or code nearby. */
function clineChallenge(output) {
  const text = stripVTControlCharacters(output);
  const url = /(https:\/\/authkit\.cline\.bot\/device\S*)/.exec(text)?.[1];
  const code = url && URL.canParse(url)
    ? new URL(url).searchParams.get('user_code') ?? /\b([A-Z0-9]{4}-[A-Z0-9]{4})\b/.exec(text)?.[1]
    : undefined;
  if (!url || !code) return undefined;
  return { url, code };
}

const FLOWS = {
  codex: { args: ['login', '--device-auth'], stdin: 'ignore', challenge: deviceChallenge },
  claude: { args: ['auth', 'login'], stdin: 'pipe', challenge: linkChallenge(SIGN_IN_HOSTS.claude) },
  'acp:agy': { args: ['login', '--no-browser'], stdin: 'pipe', challenge: linkChallenge(SIGN_IN_HOSTS['acp:agy']) },
  'acp:freebuff': { args: ['login'], stdin: 'pipe', pty: true, env: { NO_COLOR: '1' }, challenge: freebuffChallenge },
  'acp:freepi': {
    args: ['--device-login'], stdin: 'pipe', pty: true, env: { NO_COLOR: '1', FREEPI_NO_AUTO_UPDATE: '1', FREEPI_HERDR: '0' },
    autoReply: [{ match: /Accept\?\s*\[y\/N\]/i, send: 'y\r' }],
    challenge: freePiChallenge,
  },
  'acp:cline': {
    args: ['auth'], stdin: 'pipe', pty: true, env: { NO_COLOR: '1' },
    autoReply: [{ match: /Sign in with Cline/i, send: '\r' }],
    challenge: clineChallenge,
  },
};

/** What the CLI reads back: the code (for agy also the whole callback URL), one printable line. */
function pastedCode(value) {
  const code = typeof value === 'string' ? value.trim() : '';
  if (!/^[\x20-\x7e]+$/.test(code) || code.length >= 4096) {
    throw new AgentError('bad-request', 'code must be one printable line under 4 KB');
  }
  return code;
}

/** Lines a pi-auth.js process writes, each to `read` as an object. */
function readLines(stream, read) {
  let rest = '';
  stream.setEncoding('utf8').on('data', text => {
    const lines = (rest + text).split('\n');
    rest = lines.pop().slice(-PI_LINE_MAX);
    for (const line of lines) {
      try { read(JSON.parse(line)); } catch { /* Not one of the helper's lines. */ }
    }
  });
}

/** pi's providers as the App lists them, from the helper's `list` line. */
function piProviders(line) {
  const rows = Array.isArray(line?.providers) && line.providers.every(row => typeof row?.id === 'string') ? line.providers : undefined;
  if (rows === undefined) return { auth: 'unknown', providers: [] };
  // A hub-owned endpoint makes pi usable, but the API key list shows it.
  return { auth: rows.some(row => row.state === 'ready') ? 'ready' : 'missing', providers: rows.filter(row => !row.id.startsWith(PI_OWNED)) };
}

const httpsUrl = url => (typeof url === 'string' && url.startsWith('https://') && URL.canParse(url) ? url : undefined);
const plain = text => (typeof text === 'string' ? stripVTControlCharacters(text) : undefined);

/** What the App shows for one of pi's prompts; `manual_code` asks for a pasted code or redirect URL. */
const piPrompt = ({ type, message, placeholder, options }) => ({
  type: type === 'manual_code' ? 'code' : type, message: plain(message),
  ...(placeholder ? { placeholder: plain(placeholder) } : {}),
  ...(type === 'select' ? { options: options.map(({ id, label, description }) => ({ id, label: plain(label), ...(description ? { description: plain(description) } : {}) })) } : {}),
});

/** A sign-in event: the page to open, a device code, or the provider's latest words. */
function piEvent(job, event) {
  if (event.type === 'auth_url' || event.type === 'device_code') {
    const url = httpsUrl(event.type === 'auth_url' ? event.url : event.verificationUri);
    job.challenge = { ...(url ? { url } : {}), ...(event.type === 'device_code' ? { code: plain(event.userCode) } : {}) };
    if (job.challenge.code) job.secrets.push(job.challenge.code);
    job.message = plain(event.instructions);
  } else job.message = plain(event.message);
}

const redact = (job, text) => job.secrets.reduce((result, secret) => result.replaceAll(secret, '[redacted]'), text);

const piView = (list, job) => ({
  ...PI, ...list,
  ...(job ? {
    loginId: job.id, provider: job.provider, state: job.state, ...job.challenge,
    ...(job.message ? { message: job.message } : {}),
    ...(job.prompt ? { prompt: piPrompt(job.prompt) } : {}),
    ...(job.error ? { error: job.error } : {}),
  } : {}),
});

const view = job => ({ ...VIEWS[job.backend], loginId: job.id, state: job.state, ...job.challenge,
  ...(job.error ? { error: job.error } : {}), ...(job.tail ? { tail: job.tail } : {}) });
const unfinished = job => job?.state === 'starting' || job?.state === 'waiting';

export class AgentLogin {
  #jobs = new Map(); // backend -> its latest login
  #checks = new Set();
  #piList; // pi's latest providers, for views between two listings
  #piAsksMore = new Set(); // providers whose key login asked for more than the key
  #onComplete;
  #bundledClaude;
  #stop = new AbortController();

  constructor({ onComplete, bundledClaude } = {}) {
    this.#onComplete = onComplete;
    this.#bundledClaude = bundledClaude;
  }

  /** Whether the CLI is on this host, found without running it. */
  installed(backend) {
    try { return Boolean(commandOf(backend, this.#bundledClaude)); } catch { return false; }
  }

  async auth(backend, action, loginId, force = false, code = undefined, provider = undefined, type = undefined) {
    if (!VIEWS[backend]) throw new AgentError('unsupported', 'this backend has no host login');
    if (backend === 'acp:pi') return this.#pi(action, loginId, code, provider, type);
    if (action === 'logout') throw new AgentError('unsupported', 'this backend signs out in its own CLI');
    if (loginId !== undefined || action === 'cancel' || action === 'submit') {
      const job = this.#jobs.get(backend);
      if (job === undefined || job.id !== loginId) {
        // A status poll for a job this Host no longer knows (it restarted
        // while the user authorized in the browser) answers with the saved
        // sign-in instead of an error, so the App can recover the login.
        if (action === 'status') {
          let auth = 'unknown';
          try { auth = await checkStatus(backend, commandOf(backend, this.#bundledClaude), this.#stop.signal); } catch { /* Not installed: nothing saved. */ }
          const active = this.#jobs.get(backend);
          return unfinished(active) ? { ...view(active), auth: 'unknown' } : { ...VIEWS[backend], auth };
        }
        throw new AgentError('auth-flow-not-found', 'this login is no longer current');
      }
      if (action === 'submit') return this.#submit(job, code);
      if (action === 'cancel' && unfinished(job)) {
        job.cancelled = true;
        job.stop?.();
        await job.checking;
        await job.done;
      }
      return view(job);
    }
    const current = this.#jobs.get(backend);
    if (action === 'status') {
      let auth = 'unknown';
      if (!unfinished(current)) {
        const check = checkStatus(backend, commandOf(backend, this.#bundledClaude), this.#stop.signal);
        this.#checks.add(check);
        auth = await check;
        this.#checks.delete(check);
      }
      // A login may start while a standalone status check is still running.
      const active = this.#jobs.get(backend);
      return unfinished(active) ? { ...view(active), auth: 'unknown' } : { ...VIEWS[backend], auth };
    }
    const command = commandOf(backend, this.#bundledClaude);
    if (unfinished(current)) throw new AgentError('auth-busy', `${backend} is already signing in`);
    const job = { id: randomUUID(), backend, state: 'starting' };
    this.#jobs.set(backend, job);
    if (FLOWS[backend].stdin === 'pipe' && FLOWS[backend].pty !== true) {
      // The link is printed at once: answer with it rather than have the App poll for it.
      this.#start(job, command);
      await Promise.race([job.prompted, job.done]);
      return view(job);
    }
    // A device login drops Codex's current sign-in first.
    job.checking = checkStatus(backend, command, this.#stop.signal, job);
    const auth = await job.checking;
    if (this.#stop.signal.aborted) throw new AgentError('disposed', 'agent login is closed');
    if (job.cancelled) { job.state = 'cancelled'; return view(job); }
    if (auth === 'ok') {
      if (!force) {
        this.#jobs.delete(backend);
        throw new AgentError('auth-already-signed-in', `${VIEWS[backend].command.split(' ')[0]} is already signed in on this host`);
      }
      job.checking = this.#logout(job, command);
      const result = await job.checking;
      if (this.#stop.signal.aborted) throw new AgentError('disposed', 'agent login is closed');
      if (job.cancelled) { job.state = 'cancelled'; return view(job); }
      if (result.code !== 0) {
        job.state = 'failed';
        job.error = 'auth-command-failed';
        job.tail = result.tail;
        return view(job);
      }
    }
    this.#start(job, command);
    if (FLOWS[backend].pty) {
      await Promise.race([job.prompted, job.done]);
    }
    return view(job);
  }

  /** Hands the CLI the pasted code once, then reports how its login ended. */
  async #submit(job, value) {
    if (FLOWS[job.backend].pty || FLOWS[job.backend].stdin !== 'pipe') throw new AgentError('unsupported', 'this login takes no code');
    const code = pastedCode(value);
    if (job.state !== 'waiting') return view(job);
    // A second submit waits for the first code's answer.
    if (!job.submitted) {
      job.submitted = true;
      // The CLI may repeat a rejected code in its error; the tail never carries it.
      let param = null;
      try { param = new URL(code).searchParams.get('code'); } catch { /* A bare code. */ }
      job.secrets = [code, param].filter(Boolean);
      job.child.stdin.end(`${code}\n`);
    }
    await job.done;
    return view(job);
  }

  #logout(job, [file, ...args]) {
    if (job.backend === 'acp:freebuff') {
      rmSync(join(homedir(), '.config', 'manicode', 'credentials.json'), { force: true });
      return Promise.resolve({ code: 0, tail: [] });
    }
    if (job.backend === 'acp:cline') {
      rmSync(join(homedir(), '.cline', 'data', 'secrets.json'), { force: true });
      return Promise.resolve({ code: 0, tail: [] });
    }
    const child = spawn(file, [...args, 'logout'], { detached: GROUPED, stdio: ['ignore', 'pipe', 'pipe'], windowsHide: true });
    job.child = child;
    const stopping = stopOnAbort(child, this.#stop.signal, 10_000);
    job.stop = stopping.stop;
    let output = '';
    const read = text => { output = (output + text).slice(-MAX_OUTPUT); };
    for (const stream of [child.stdout, child.stderr]) stream.setEncoding('utf8').on('data', read);
    return new Promise(resolve => {
      child.on('error', error => read(`\n${error.message}`));
      child.on('close', async code => {
        await stopping.done;
        delete job.child;
        delete job.stop;
        resolve({ code: stopping.stopped ? null : code, tail: outputTail(output) });
      });
    });
  }

  #start(job, [file, ...args]) {
    const flow = FLOWS[job.backend];
    const spawnFile = flow.pty ? 'python3' : file;
    const spawnArgs = flow.pty ? ['-u', '-c', LOGIN_PTY_SCRIPT, file, ...args, ...flow.args] : [...args, ...flow.args];
    const child = spawn(spawnFile, spawnArgs, {
      detached: GROUPED,
      stdio: [flow.stdin, 'pipe', 'pipe'],
      ...(flow.env ? { env: { ...process.env, ...flow.env } } : {}),
      windowsHide: true,
    });
    job.child = child;
    const stopping = stopOnAbort(child, this.#stop.signal, LOGIN_TIMEOUT_MS);
    job.stop = stopping.stop;
    // A code written after the CLI has exited fails here; its exit reports the login.
    child.stdin?.on('error', () => {});
    let output = '';
    const replied = new Set();
    let prompted;
    job.prompted = new Promise(resolve => { prompted = resolve; });
    const read = text => {
      output = (output + text).slice(-MAX_OUTPUT);
      const plainText = stripVTControlCharacters(output);
      if (flow.autoReply && child.stdin && !child.stdin.destroyed) {
        flow.autoReply.forEach((rule, index) => {
          if (!replied.has(index) && rule.match.test(plainText)) {
            replied.add(index);
            setTimeout(() => { try { child.stdin.write(rule.send); } catch {} }, 120).unref?.();
          }
        });
      }
      if (job.state !== 'starting') return;
      const found = flow.challenge(output);
      if (found === null) {
        job.error = 'auth-output-unsupported';
        job.stop();
      } else if (found) {
        job.challenge = found;
        if (found.code) job.secrets = [found.code];
        job.state = 'waiting';
        prompted();
      }
    };
    for (const stream of [child.stdout, child.stderr]) stream.setEncoding('utf8').on('data', read);
    job.done = new Promise(resolve => {
      child.on('error', error => { job.error ??= 'auth-command-failed'; output = `${output}\n${error.message}`.slice(-MAX_OUTPUT); });
      child.on('close', async (exitCode, signal) => {
        await stopping.done;
        delete job.child;
        delete job.stop;
        delete job.challenge;
        job.state = job.cancelled ? 'cancelled'
          : stopping.stopped ? (job.error ? 'failed' : 'timed-out')
          : exitCode === 0 ? 'completed'
          : signal && !job.error ? 'timed-out'
          : 'failed';
        // A device-code CLI can save its credentials and still exit badly
        // (its terminal UI failing to start, a network error as the phone
        // unfreezes the app). The saved sign-in is the truth.
        if ((job.state === 'failed' || job.state === 'timed-out') && !job.cancelled) {
          const saved = job.backend === 'acp:freepi' ? checkFreePiAuth()
            : job.backend === 'acp:freebuff' ? checkFreebuffAuth()
            : job.backend === 'acp:cline' ? checkClineAuth() : 'missing';
          if (saved === 'ok') { job.state = 'completed'; delete job.error; }
        }
        if (job.state === 'failed') {
          job.error ??= 'auth-command-failed';
          job.tail = outputTail(job.secrets?.reduce((text, secret) => text.replaceAll(secret, '[redacted]'), output) ?? output);
        }
        delete job.secrets;
        if (job.state === 'completed') this.#onComplete?.(job.backend);
        resolve();
      });
    });
  }

  /** pi's sign-in: every view carries its providers; a login also its current step. */
  async #pi(action, loginId, code, provider, type) {
    const entry = commandOf('acp:pi').at(-1);
    if (loginId !== undefined || action === 'submit' || action === 'cancel') {
      const job = this.#jobs.get('acp:pi');
      if (job === undefined || job.id !== loginId) throw new AgentError('auth-flow-not-found', 'this login is no longer current');
      if (action === 'submit') await this.#piAnswer(job, code);
      if (action === 'cancel' && job.state === 'waiting') await this.#piCancel(job);
      return piView(this.#piList ??= await this.#piListing(entry), job);
    }
    if (action === 'status') {
      this.#piList = await this.#piListing(entry);
      // A reopened panel finds the login still running.
      const running = this.#jobs.get('acp:pi');
      return piView(this.#piList, unfinished(running) ? running : undefined);
    }
    if (!provider) throw new AgentError('bad-request', 'provider is required');
    if (action === 'logout') {
      const line = await this.#piRun(entry, ['logout', provider]);
      this.#piList = await this.#piListing(entry);
      if (!line.done) throw new AgentError('auth-command-failed', cleanAgentDiagnostic(String(line.error ?? 'pi did not sign out')));
      this.#onComplete?.('acp:pi');
      return piView(this.#piList);
    }
    if (unfinished(this.#jobs.get('acp:pi'))) throw new AgentError('auth-busy', 'acp:pi is already signing in');
    this.#piList = await this.#piListing(entry);
    if (this.#piList.auth === 'unknown') throw new AgentError('auth-command-failed', 'pi\'s SDK could not be loaded on this host');
    const offered = this.#piList.providers.find(row => row.id === provider);
    if (offered === undefined) throw new AgentError('unknown-provider', `pi has no sign-in for ${provider}`);
    const method = type ?? (offered.signIn ? 'oauth' : 'api_key');
    if (!(method === 'oauth' ? offered.signIn : offered.apiKey)) throw new AgentError('bad-request', `${provider} has no ${method} login`);
    // Another request may have started a login while the list was read.
    if (unfinished(this.#jobs.get('acp:pi'))) throw new AgentError('auth-busy', 'acp:pi is already signing in');
    const job = this.#piStart(entry, provider, method);
    await Promise.race([job.step, job.done]);
    return piView(this.#piList, job);
  }

  async #piCancel(job) {
    job.cancelled = true;
    // The helper cancels pi's login when its input ends; a flow deaf to that is stopped.
    job.child.stdin.end();
    const deaf = setTimeout(job.stop, STOP_GRACE_MS * 5);
    await job.done;
    clearTimeout(deaf);
  }

  /** The providers pi signs in to with a key alone, as far as this host knows; undefined when it cannot tell. */
  async piKeyProviders() {
    let entry;
    try { entry = commandOf('acp:pi').at(-1); } catch { return undefined; }
    this.#piList ??= await this.#piListing(entry);
    if (this.#piList.auth === 'unknown') return undefined;
    return new Set(this.#piList.providers.filter(row => row.apiKey && !this.#piAsksMore.has(row.id)).map(row => row.id));
  }

  /**
   * pi's own API key login for `provider`, answered with `key`: false, and
   * nothing stored, when the provider asks for more than the key.
   */
  async piApiKey(provider, key) {
    const entry = commandOf('acp:pi').at(-1);
    if (unfinished(this.#jobs.get('acp:pi'))) throw new AgentError('auth-busy', 'acp:pi is already signing in');
    const job = this.#piStart(entry, provider, 'api_key');
    await Promise.race([job.step, job.done]);
    if (job.prompt?.type === 'secret') await this.#piAnswer(job, key);
    if (job.state === 'waiting') {
      await this.#piCancel(job);
      this.#piAsksMore.add(provider);
      return false;
    }
    if (job.state === 'failed') throw new AgentError('auth-command-failed', job.error);
    return true;
  }

  /** Answers the current prompt, then waits for the next step or the end. */
  async #piAnswer(job, value) {
    if (job.state !== 'waiting') return;
    if (typeof value !== 'string' || value.length > 16 * 1024) throw new AgentError('bad-request', 'code must be a string under 16 KB');
    const prompt = job.prompt;
    if (prompt === undefined) throw new AgentError('bad-request', 'this login is not asking for anything now');
    if (prompt.type === 'select') {
      if (!prompt.options.some(option => option.id === value)) throw new AgentError('bad-request', 'code must be one of the prompt\'s option ids');
    } else if (value) {
      // pi may repeat a rejected key or code in its error; a pasted redirect URL carries the code.
      let param = null;
      try { param = new URL(value).searchParams.get('code'); } catch { /* A bare code or key. */ }
      job.secrets.push(...[value, value.trim(), param].filter(Boolean));
    }
    delete job.prompt;
    job.next();
    job.child.stdin.write(`${JSON.stringify({ answer: prompt.id, value })}\n`);
    await Promise.race([job.step, job.done]);
  }

  #piStart(entry, provider, type) {
    const job = { id: randomUUID(), backend: 'acp:pi', provider, state: 'waiting', secrets: [] };
    this.#jobs.set('acp:pi', job);
    const child = spawn(process.execPath, [PI_HELPER, entry, 'login', provider, type],
      { detached: GROUPED, stdio: ['pipe', 'pipe', 'pipe'], windowsHide: true });
    job.child = child;
    const stopping = stopOnAbort(child, this.#stop.signal, LOGIN_TIMEOUT_MS);
    job.stop = stopping.stop;
    child.stdin.on('error', () => {});
    let stepped;
    job.next = () => { job.step = new Promise(resolve => { stepped = resolve; }); };
    job.next();
    let ended, stderr = '';
    readLines(child.stdout, line => {
      if (line.prompt) {
        job.prompt = line.prompt;
        stepped();
      } else if (line.step) stepped();
      else if (line.withdrawn !== undefined && line.withdrawn === job.prompt?.id) delete job.prompt;
      else if (line.event) piEvent(job, line.event);
      else if (line.done || line.error) ended = line;
    });
    child.stderr.setEncoding('utf8').on('data', text => { stderr = (stderr + text).slice(-MAX_OUTPUT); });
    child.on('error', error => { stderr += `\n${error.message}`; });
    job.done = new Promise(resolve => {
      child.once('close', async () => {
        await stopping.done;
        for (const key of ['child', 'stop', 'challenge', 'message', 'prompt']) delete job[key];
        job.state = job.cancelled ? 'cancelled' : ended?.done ? 'done' : 'failed';
        if (job.state === 'failed') {
          const reason = stopping.stopped ? 'the sign-in timed out' : String(ended?.error ?? outputTail(stderr).at(-1) ?? 'pi stopped signing in');
          job.error = cleanAgentDiagnostic(redact(job, reason));
        }
        delete job.secrets;
        if (job.state === 'done') {
          this.#piList = await this.#piListing(entry);
          this.#onComplete?.('acp:pi');
        }
        resolve();
      });
    });
    return job;
  }

  /** The helper's last line for a one-shot command. */
  #piRun(entry, args) {
    const run = new Promise(resolve => {
      const child = spawn(process.execPath, [PI_HELPER, entry, ...args],
        { detached: GROUPED, stdio: ['ignore', 'pipe', 'ignore'], windowsHide: true });
      const stopping = stopOnAbort(child, this.#stop.signal, PI_LIST_TIMEOUT_MS);
      let last = {};
      readLines(child.stdout, line => { last = line; });
      child.on('error', () => {});
      child.once('close', async () => {
        await stopping.done;
        resolve(last);
      });
    });
    this.#checks.add(run);
    return run.finally(() => this.#checks.delete(run));
  }

  async #piListing(entry) {
    return piProviders(await this.#piRun(entry, ['list']));
  }

  async dispose() {
    const jobs = [...this.#jobs.values()];
    for (const job of jobs) job.cancelled = true;
    this.#stop.abort();
    await Promise.all([
      ...this.#checks,
      ...jobs.map(async job => { await job.checking; await job.done; }),
    ]);
  }
}
