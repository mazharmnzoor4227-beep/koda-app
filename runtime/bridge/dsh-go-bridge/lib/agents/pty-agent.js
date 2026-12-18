// Interactive-terminal (PTY) agent driver for CLIs without ACP/headless mode
// (such as Freebuff and Free Pi). Spawns lazily per open session via Python's
// stdlib `pty` (0% CPU when idle, zero persistent background daemons) and maps
// stabilized VT100 screen output into standard AgentHub session events.
import { spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { accessSync, constants, existsSync, mkdirSync, readFileSync, realpathSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { delimiter, join } from 'node:path';
import { StringDecoder } from 'node:string_decoder';
import { AgentError } from './errors.js';
import { cleanAgentDiagnostic } from './diagnostics.js';

const PTY_COLS = 100;
const PTY_ROWS = 36;
const BOOT_TIMEOUT_MS = 18_000;
const FLUSH_DEBOUNCE_MS = 60;
const IDLE_SETTLE_MS = 900;
const PROMPT_RETURN_SETTLE_MS = 450;
const TURN_TIMEOUT_MS = 120_000;
const TEST_TIMEOUT_MS = 45_000;

const PYTHON_PTY_SCRIPT = String.raw`
import os, pty, select, signal, struct, fcntl, termios, subprocess, sys
cols = int(sys.argv[1])
rows = int(sys.argv[2])
cmd = sys.argv[3:]
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack('HHHH', rows, cols, 0, 0))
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
    try:
        r, _, _ = select.select(rfds, [], [], 0.25)
    except InterruptedError:
        continue
    if master in r:
        try:
            data = os.read(master, 8192)
            if not data:
                break
            os.write(out_fd, data)
        except OSError:
            break
    if in_fd in r:
        try:
            data = os.read(in_fd, 4096)
            if not data:
                eof_in = True
                shutdown()
            else:
                os.write(master, data)
        except OSError:
            eof_in = True
    if proc.poll() is not None and master not in r:
        try:
            tail = os.read(master, 8192)
            if tail:
                os.write(out_fd, tail)
        except OSError:
            pass
        break
try:
    os.close(master)
except OSError:
    pass
sys.exit(proc.wait())
`.trim();

/** Resolves an executable on PATH, unwrapping npm .js shims to Node. */
export function resolvePtyCommand(name, shimEntry) {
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
      } catch { /* Continue checking PATH. */ }
    }
  }
  return null;
}

/** Reads Freebuff's saved credential status without spawning a process. */
export function checkFreebuffAuth(home = homedir()) {
  const file = join(home, '.config', 'manicode', 'credentials.json');
  if (!existsSync(file)) return 'missing';
  try {
    const parsed = JSON.parse(readFileSync(file, 'utf8'));
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) return 'missing';
    for (const entry of Object.values(parsed)) {
      if (entry && typeof entry === 'object' && (typeof entry.authToken === 'string' && entry.authToken.length > 0 || entry.tokenStore === 'keychain')) {
        return 'ok';
      }
    }
    return 'missing';
  } catch {
    return 'unknown';
  }
}

/** Reads Free Pi's saved credential status without spawning a process. */
export function checkFreePiAuth(home = homedir()) {
  const agentDir = join(home, '.free-pi', 'agent');
  for (const name of ['credentials.json', 'auth.json']) {
    const file = join(agentDir, name);
    if (!existsSync(file)) continue;
    try {
      const parsed = JSON.parse(readFileSync(file, 'utf8'));
      if (parsed && typeof parsed === 'object' && Object.keys(parsed).length > 0) return 'ok';
    } catch {
      return 'unknown';
    }
  }
  return 'missing';
}

/** Reads Free Pi's configured default model from ~/.free-pi/agent/settings.json if set. */
export function readFreePiModel(home = homedir()) {
  const file = join(home, '.free-pi', 'agent', 'settings.json');
  if (!existsSync(file)) return null;
  try {
    const parsed = JSON.parse(readFileSync(file, 'utf8'));
    if (parsed && typeof parsed === 'object' && typeof parsed.defaultModel === 'string' && parsed.defaultModel.trim()) {
      return parsed.defaultModel.trim();
    }
  } catch { /* Ignore unreadable settings. */ }
  return null;
}

export const PTY_SPECS = {
  'acp:freebuff': {
    id: 'acp:freebuff',
    label: 'Freebuff',
    bin: 'freebuff',
    authCheck: () => checkFreebuffAuth(),
    initialModel: () => null,
    args: cwd => ['--cwd', cwd, '--trust-agents'],
    safeCwd: cwd => safeProjectCwd(cwd),
    env: { NO_COLOR: '1', CODEBUFF_DISABLE_ADS: '0' },
  },
  'acp:freepi': {
    id: 'acp:freepi',
    label: 'Free Pi',
    bin: 'free-pi-cli',
    shimEntry: ['node_modules', 'free-pi-cli', 'dist', 'index.js'],
    authCheck: () => checkFreePiAuth(),
    initialModel: () => readFreePiModel(),
    args: () => ['--new'],
    safeCwd: cwd => cwd || homedir(),
    env: { NO_COLOR: '1', FREEPI_NO_AUTO_UPDATE: '1', FREEPI_HERDR: '0' },
  },
};

function safeProjectCwd(cwd) {
  // Freebuff opens a project directory picker when started in bare /tmp or /.
  if (!cwd || cwd === '/' || cwd === '/tmp' || cwd === '/private/tmp') {
    const dir = join(homedir(), 'koda-workspace');
    mkdirSync(dir, { recursive: true });
    return dir;
  }
  return cwd;
}

/** Compact VT100 character-cell screen buffer for reading clean TUI text. */
export class TerminalScreen {
  #state;
  #params;
  #oscEsc = false;
  #decoder = new StringDecoder('utf8');

  constructor(cols = PTY_COLS, rows = PTY_ROWS) {
    this.cols = cols;
    this.rows = rows;
    this.grid = this.#emptyGrid();
    this.altGrid = null;
    this.row = 0;
    this.col = 0;
    this.savedRow = 0;
    this.savedCol = 0;
    this.#state = 'ground';
    this.#params = '';
  }

  #emptyGrid() {
    return Array.from({ length: this.rows }, () => new Array(this.cols).fill(' '));
  }

  feed(chunk) {
    const text = typeof chunk === 'string' ? chunk : this.#decoder.write(chunk);
    for (const ch of text) {
      const code = ch.codePointAt(0) ?? 0;
      if (this.#state === 'osc') {
        if (this.#oscEsc) {
          this.#oscEsc = false;
          if (ch === '\\') { this.#state = 'ground'; continue; }
        }
        if (code === 0x07) { this.#state = 'ground'; }
        else if (code === 0x1b) { this.#oscEsc = true; }
        continue;
      }
      if (this.#state === 'escIntermediate') {
        if (code >= 0x30 && code <= 0x7e) this.#state = 'ground';
        continue;
      }
      if (this.#state === 'esc') {
        if (ch === '[') { this.#state = 'csi'; this.#params = ''; }
        else if (ch === ']') { this.#state = 'osc'; this.#oscEsc = false; }
        else if (ch === 'P' || ch === '_' || ch === '^' || ch === 'X') { this.#state = 'osc'; this.#oscEsc = false; }
        else if (code >= 0x20 && code <= 0x2f) { this.#state = 'escIntermediate'; }
        else if (ch === '7') { this.savedRow = this.row; this.savedCol = this.col; this.#state = 'ground'; }
        else if (ch === '8') { this.row = this.savedRow; this.col = this.savedCol; this.#state = 'ground'; }
        else if (ch === 'c') { this.grid = this.#emptyGrid(); this.row = 0; this.col = 0; this.#state = 'ground'; }
        else { this.#state = 'ground'; }
        continue;
      }
      if (this.#state === 'csi') {
        if (code >= 0x40 && code <= 0x7e) {
          this.#applyCsi(this.#params, ch);
          this.#state = 'ground';
        } else if (this.#params.length < 64) {
          this.#params += ch;
        }
        continue;
      }
      if (code === 0x1b) { this.#state = 'esc'; continue; }
      if (ch === '\r') { this.col = 0; continue; }
      if (ch === '\n' || ch === '\v' || ch === '\f') { this.#newline(); continue; }
      if (ch === '\b') { if (this.col > 0) this.col--; continue; }
      if (ch === '\t') { this.col = Math.min(this.cols - 1, ((this.col >> 3) + 1) << 3); continue; }
      if (code < 0x20 || (code >= 0x7f && code <= 0x9f)) continue;
      // Drop replacement characters, private-use icon glyphs, zero-width & variation selectors.
      if (
        code === 0xfffd ||
        (code >= 0xe000 && code <= 0xf8ff) ||
        code >= 0xf0000 ||
        (code >= 0x200b && code <= 0x200f) ||
        (code >= 0xfe00 && code <= 0xfe0f) ||
        code === 0xfeff ||
        /\p{Mn}|\p{Me}/u.test(ch)
      ) {
        continue;
      }
      if (this.col >= this.cols) {
        this.col = 0;
        this.#newline();
      }
      this.grid[this.row][this.col] = ch;
      this.col++;
    }
  }

  #newline() {
    if (this.row < this.rows - 1) {
      this.row++;
    } else {
      this.grid.shift();
      this.grid.push(new Array(this.cols).fill(' '));
    }
  }

  #clampCursor() {
    this.row = Math.max(0, Math.min(this.rows - 1, this.row));
    this.col = Math.max(0, Math.min(this.cols - 1, this.col));
  }

  #applyCsi(rawParams, cmd) {
    const clean = rawParams.replace(/^[?>!=<]+/, '');
    const nums = clean.split(';').map(s => (s === '' ? 0 : Number.parseInt(s, 10) || 0));
    const n1 = nums[0] || 1;
    const n2 = nums[1] || 1;
    switch (cmd) {
      case 'A': this.row -= n1; this.#clampCursor(); break;
      case 'B': this.row += n1; this.#clampCursor(); break;
      case 'C': this.col += n1; this.#clampCursor(); break;
      case 'D': this.col -= n1; this.#clampCursor(); break;
      case 'E': this.row += n1; this.col = 0; this.#clampCursor(); break;
      case 'F': this.row -= n1; this.col = 0; this.#clampCursor(); break;
      case 'G': case '`': this.col = n1 - 1; this.#clampCursor(); break;
      case 'd': this.row = n1 - 1; this.#clampCursor(); break;
      case 'H': case 'f': this.row = n1 - 1; this.col = n2 - 1; this.#clampCursor(); break;
      case 'J': {
        const mode = nums[0] || 0;
        if (mode === 2 || mode === 3) {
          this.grid = this.#emptyGrid();
        } else if (mode === 0) {
          for (let c = this.col; c < this.cols; c++) this.grid[this.row][c] = ' ';
          for (let r = this.row + 1; r < this.rows; r++) this.grid[r].fill(' ');
        } else if (mode === 1) {
          for (let r = 0; r < this.row; r++) this.grid[r].fill(' ');
          for (let c = 0; c <= this.col; c++) this.grid[this.row][c] = ' ';
        }
        break;
      }
      case 'K': {
        const mode = nums[0] || 0;
        if (mode === 2) this.grid[this.row].fill(' ');
        else if (mode === 1) { for (let c = 0; c <= this.col; c++) this.grid[this.row][c] = ' '; }
        else { for (let c = this.col; c < this.cols; c++) this.grid[this.row][c] = ' '; }
        break;
      }
      case 'S': {
        const count = Math.min(this.rows, n1);
        for (let k = 0; k < count; k++) { this.grid.shift(); this.grid.push(new Array(this.cols).fill(' ')); }
        break;
      }
      case 'T': {
        const count = Math.min(this.rows, n1);
        for (let k = 0; k < count; k++) { this.grid.pop(); this.grid.unshift(new Array(this.cols).fill(' ')); }
        break;
      }
      case 'X': {
        const count = Math.min(this.cols - this.col, n1);
        for (let c = this.col; c < this.col + count; c++) this.grid[this.row][c] = ' ';
        break;
      }
      case 'P': {
        const line = this.grid[this.row];
        line.splice(this.col, n1);
        while (line.length < this.cols) line.push(' ');
        break;
      }
      case 'L': {
        const count = Math.min(this.rows - this.row, n1);
        for (let k = 0; k < count; k++) {
          this.grid.splice(this.row, 0, new Array(this.cols).fill(' '));
          this.grid.pop();
        }
        break;
      }
      case 'M': {
        const count = Math.min(this.rows - this.row, n1);
        this.grid.splice(this.row, count);
        for (let k = 0; k < count; k++) this.grid.push(new Array(this.cols).fill(' '));
        break;
      }
      case 's': this.savedRow = this.row; this.savedCol = this.col; break;
      case 'u': this.row = this.savedRow; this.col = this.savedCol; this.#clampCursor(); break;
      case 'h': case 'l': {
        if (rawParams.includes('1049') || rawParams.includes('47')) {
          if (cmd === 'h' && !this.altGrid) {
            this.altGrid = this.grid;
            this.grid = this.#emptyGrid();
            this.row = 0; this.col = 0;
          } else if (cmd === 'l' && this.altGrid) {
            this.grid = this.altGrid;
            this.altGrid = null;
          }
        }
        break;
      }
      default: break;
    }
  }

  lines() {
    return this.grid
      .map(cells => cells.join('').replace(/\s+$/u, ''))
      .filter(line => line.trim().length > 0);
  }
}

const BOX_TOP_RE = /^[╭┌][─━]+[╮┐]\s*$/u;
const BOX_BOTTOM_RE = /^[╰└][─━]+[╯┘]\s*$/u;
const BOX_SIDE_RE = /^[│┃].*[│┃]\s*$/u;

const AD_BADGE_RE = /^(?:\[?Ad\]?|AD|Sponsored|Promoted)$/i;
const AD_LINE_RE = [
  AD_BADGE_RE,
  /^(?:Ad|AD|Sponsored|Promoted)\s*[·•|:—-]/i,
  /[·•|]\s*(?:Ad|AD|Sponsored|Promoted)$/i,
  /^AD\s*[▚▀▄█░▒▓]/i,
  /\bAds keep (?:Freepi|Freebuff) Free\b/i,
  /\bAd(?:\.{3}|…|\s*[·•|:—-]|\s+)(?:Star on GitHub|Learn more|Get started|Try free|Visit)\b/i,
  /^(?:Upgrade|Subscribe|Sign in) to (?:hide|remove) ads\b/i,
  /^▸\s*(?:Star on GitHub|Learn more|Get started|Try free|Visit|Sign up)\b/i,
];
const AD_CTA_OR_URL_RE = /(?:https?:\/\/\S+|github\.com\/\S+|Star on GitHub|Learn more|Get started|Try free|Sign up)/i;

const CHROME_PATTERNS = [
  /^[╭╮╰╯┌┐└┘─━│┃▀▄█░▒▓▍▌▐▕▏▎▊▋▉▔▁▂▃▄▅▆▇●○◉◎◌◍◐◑◒◓◔◕⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏•·*✢✳✶✻✽✦✧▸▹▾▿◀◁\s]+$/u,
  /May use data for AI training/i,
  /Try one of these:/i,
  /^→\s+(Explain this codebase|Find opportunities to refactor|Improve my test coverage)/i,
  /Starting your model session/i,
  /Your message is saved\.?$/i,
  /^Esc:\s*back to draft$/i,
  /\bback to draft\b/i,
  /^\[?Esc\]?(?:\s*[·•|:—-].*)?$/i,
  /esc\s+to\s+(cancel|interrupt)/i,
  /ctrl\+[a-z]\s+to\s+(exit|cancel|show|expand|hide)/i,
  /shift\+tab/i,
  /Enter a coding task(?:\s+or\s+\/\s+for\s+commands)?/i,
  /Add to the current task(?:\s*\(\/\s*for\s+commands\))?/i,
  /^\(\/\s*for\s+commands\)$/i,
  /^Type a message(?:\.{0,3}|…)?$/i,
  /\/model\s+to\s+change/i,
  /←\s+for\s+history/i,
  /\?\s+for\s+help/i,
  /DeepSeek V[\d.]+\s+\w+.*·/i,
  /^.+?\s*·\s*(?:\/|~|[A-Za-z]:\\)\S*\s*·/i,
  /Chat:\s+New chat/i,
  /^(?:[⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏◐◓◑◒●○•·◌◍◎◉*✢✳✶✻✽✦✧]+\s*)?(?:Thinking|Working|Generating|Loading|Connecting|Reconnecting|Initializing|Streaming|Reasoning|Planning|Searching|Reading|Compacting)(?:\s*\([^)]*\))?(?:\s*\d+(?:\.\d+)?s)?(?:\.{0,3}|…)?$/i,
  /^(?:Thought for|Thinking for)\s+\d+/i,
  /Thinking is hidden/i,
  /^\[?\d{1,2}:\d{2}(?::\d{2})?(?:\s*[AP]M)?\]?$/i,
  /^(?:[⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏◐◓◑◒⏱]\s*)?(?:\d+h\s*)?(?:\d+m\s*)?\d+(?:\.\d+)?s(?:\s*[·•|]\s*.*)?$/i,
  /^\d+(?:\.\d+)?[kKmM]?\s*tokens?(?:\s*[·•|]\s*.*)?$/i,
  /^(?:↑|↓|tokens?:?)\s*\d+(?:\.\d+)?[kKmM]?(?:\s*[·•|/]\s*(?:↑|↓)?\s*\d+(?:\.\d+)?[kKmM]?)*$/i,
  /^\$\d+\.\d+(?:\s*[·•|].*)?$/,
  /\b\d+(?:\.\d+)?%\s*(?:context|of\s+\d+[kKmM])/i,
  /🔥\s*.*·\s*free/i,
  /^(freebuff|freepi|free-pi-cli)\s+v?[\d.]+/i,
  /^Session active$/i,
  /^\d+:\d{2}\/\d+:\d{2} hours remaining$/i,
  /^\d+ day streak$/i,
  /Every streak day earns XP/i,
  /^Step away while \w+ works$/i,
  /^Follow along from the mobile app\.?$/i,
  /^Get the mobile app\b/i,
  /^\d+h left\s*[·•|]/i,
  /^[×x]\s*End session$/i,
  /Accept\?\s*\[y\/N\]/i,
  /^OK, Freepi won't start/i,
  /^[\uFFFD\s]*[·•|]\s*\d+(?:\.\d+)?s\s*[·•|]/,
];

const BOX_NOISE_PATTERNS = [
  ...AD_LINE_RE,
  /Starting your model session/i,
  /Your message is saved/i,
  /Esc:\s*back to draft/i,
  /Enter a coding task/i,
  /Add to the current task/i,
  /\/model\s+to\s+change/i,
  /Type a message/i,
];

const AUTH_BLOCKER_PATTERNS = [
  /Press ENTER to login/i,
  /https:\/\/freebuff\.com\/login\S*/i,
  /https:\/\/github\.com\/login\/device\S*/i,
  /Sign in on freepi\.ai/i,
  /Authentication required/i,
  /guest trial.*ended/i,
];

const READY_PATTERNS = [
  /Enter a coding task/i,
  /Add to the current task/i,
  /Try one of these:/i,
  /Type a message/i,
  /free-pi-cli/i,
  /\/model\s+to\s+change/i,
  /DeepSeek V[\d.]+/i,
  /[▍›>]\s*$/,
];

const BUSY_PATTERNS = [
  /[⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏]/,
  /esc\s+to\s+(cancel|interrupt)/i,
  /Esc:\s*back to draft/i,
  /Starting your model session/i,
  /\b(Thinking|Working|Generating|Streaming)\b(?:\.{3}|…)?/i,
  /Step away while \w+ works/i,
  /[·•|]\s*\d+(?:\.\d+)?s\s*[·•|]/,
];

function stripBorders(line) {
  return line
    .replace(/^[│┃╭╮╰╯┌┐└┘▍▌▐▕▏\s]+/u, '')
    .replace(/[│┃╭╮╰╯┌┐└┘▍▌▐▕▏\s]+$/u, '')
    .trimEnd();
}

function sanitizeLineText(line) {
  const withoutGarbage = line
    // Strip replacement glyphs, PUA icon glyphs, zero-width chars, variation selectors, and braille spinners.
    .replace(/[\uFFFD\uE000-\uF8FF\u200B-\u200F\uFE00-\uFE0F\uFEFF\u2800-\u28FF]/gu, '')
    // Strip leading/trailing inline timestamp badges like "[08:11 PM]".
    .replace(/^\s*\[\d{1,2}:\d{2}(?::\d{2})?(?:\s*[AP]M)?\]\s*/i, '')
    .replace(/\s*\[\d{1,2}:\d{2}(?::\d{2})?(?:\s*[AP]M)?\]\s*$/i, '')
    .trimEnd();
  const hasAssistantDot = /^\s*[●◦◆]+\s+\S/u.test(withoutGarbage);
  const text = withoutGarbage.replace(/^\s*[●◦◆]+\s+/u, '').trimEnd();
  return { text, hasAssistantDot };
}

function findDroppedBoxLines(rawLines) {
  const drop = new Set();
  for (let i = 0; i < rawLines.length; i++) {
    const line = rawLines[i].trim();
    let end = -1;
    if (BOX_TOP_RE.test(line)) {
      for (let j = i + 1; j < rawLines.length && j <= i + 16; j++) {
        if (BOX_BOTTOM_RE.test(rawLines[j].trim())) {
          end = j;
          break;
        }
        if (BOX_TOP_RE.test(rawLines[j].trim())) break;
      }
    } else if (BOX_SIDE_RE.test(line)) {
      let j = i;
      while (j + 1 < rawLines.length && BOX_SIDE_RE.test(rawLines[j + 1].trim())) j++;
      if (j > i) end = j;
    }
    if (end === -1) continue;
    const inner = rawLines.slice(i, end + 1).map(l => sanitizeLineText(stripBorders(l)).text.trim()).filter(Boolean);
    if (inner.some(text => BOX_NOISE_PATTERNS.some(re => re.test(text)))) {
      for (let k = i; k <= end; k++) drop.add(k);
    }
    i = end;
  }
  return drop;
}

export function cleanScreenLines(rawLines) {
  const boxDropped = findDroppedBoxLines(rawLines);
  const entries = [];
  for (let i = 0; i < rawLines.length; i++) {
    if (boxDropped.has(i)) continue;
    const stripped = stripBorders(rawLines[i]);
    const { text, hasAssistantDot } = sanitizeLineText(stripped);
    const trimmed = text.trim();
    if (!trimmed) {
      entries.push({ blank: true });
      continue;
    }
    const isAd = AD_LINE_RE.some(re => re.test(trimmed));
    const isChrome = !isAd && CHROME_PATTERNS.some(re => re.test(trimmed));
    entries.push({ blank: false, text, trimmed, hasAssistantDot, isAd, isChrome, drop: isAd || isChrome });
  }

  // Drop contiguous unboxed ad-card copy/CTA lines adjacent to an explicit Ad badge.
  for (let i = 0; i < entries.length; i++) {
    if (!entries[i].isAd) continue;
    for (let j = i - 1; j >= 0 && j >= i - 3; j--) {
      const prev = entries[j];
      if (prev.blank || prev.isChrome || prev.hasAssistantDot) break;
      prev.drop = true;
    }
    for (let j = i + 1; j < entries.length && j <= i + 2; j++) {
      const next = entries[j];
      if (next.blank || next.isChrome || next.hasAssistantDot) break;
      if (next.isAd || AD_CTA_OR_URL_RE.test(next.trimmed)) next.drop = true;
      else break;
    }
  }

  return entries.filter(e => !e.blank && !e.drop).map(e => e.text);
}

const KNOWN_MODEL_NAME_RE =
  /\b(DeepSeek\s+V[\d.]+(?:\s+(?:Flash(?:\s+(?:Fast|Efficient|Ultrafast))?|Pro|Coder|Reasoner))?|Particle-\d+|Solar\s+(?:Pro|Mini)\s+[\d.]+|Beam\s+[\d.]+|Nemotron\s+[\d.]+\s+\w+|Glyph\s+Cluster|GLM\s+[\d.]+\s+\w+|GPT-[\d.]+\s+\w+|Claude\s+\w+\s+[\d.]+|Kimi\s+K[\d.]+\s+\w+|Qwen[\d.]+\s+[\d\w]+|Muse\s+\w+(?:\s+[\d.]+)?)\b/i;

/** Parses the active model name from Freebuff / Free Pi terminal screen lines when present. */
export function parseScreenModel(backendId, rawLines) {
  for (const raw of rawLines) {
    const trimmed = stripBorders(raw).trim();
    if (!trimmed) continue;
    if (backendId === 'acp:freebuff') {
      const statusMatch = /^(.+?)\s*·\s*(?:\/|~|[A-Za-z]:\\|\/model\s+to\s+change|Chat:)/i.exec(trimmed);
      if (statusMatch) {
        const candidate = sanitizeLineText(statusMatch[1]).text.trim();
        if (candidate.length >= 3 && candidate.length <= 48 && !/^(?:freebuff|esc|ad|chat)$/i.test(candidate)) {
          return candidate;
        }
      }
      if (trimmed.length <= 48 && !/[.?!,]$/.test(trimmed)) {
        const m = KNOWN_MODEL_NAME_RE.exec(trimmed);
        if (m && trimmed === m[0]) return m[0];
      }
    } else if (backendId === 'acp:freepi') {
      const tagMatch = /(?:🔥|🔒)\s*([^·\n]+?)\s*·\s*(?:free|private TEE)/i.exec(trimmed);
      if (tagMatch) {
        const candidate = tagMatch[1].trim();
        if (candidate.length >= 3 && candidate.length <= 48) return candidate;
      }
      if (trimmed.length <= 72 && (/[·|%]/.test(trimmed) || trimmed.length <= 36) && !/[.?!,]$/.test(trimmed)) {
        const m = KNOWN_MODEL_NAME_RE.exec(trimmed);
        if (m) return m[0];
      }
    }
  }
  return null;
}

export function detectAuthBlocker(lines) {
  const joined = lines.join('\n');
  for (const re of AUTH_BLOCKER_PATTERNS) {
    if (re.test(joined)) {
      const url = /https:\/\/\S+/.exec(joined)?.[0];
      return url ? `Sign in required (${url}). Open Agent settings -> Sign in first.` : 'Sign in required. Open Agent settings -> Sign in first.';
    }
  }
  return null;
}

function defaultSpawnPty({ command, cwd, env, cols, rows }) {
  return spawn('python3', ['-u', '-c', PYTHON_PTY_SCRIPT, String(cols), String(rows), ...command], {
    cwd,
    env: { ...process.env, ...env, TERM: 'xterm-256color', COLUMNS: String(cols), LINES: String(rows) },
    stdio: ['pipe', 'pipe', 'pipe'],
    windowsHide: true,
  });
}

export class PtyAgentSession {
  #spec;
  #command;
  #host;
  #spawnPty;
  #screen = new TerminalScreen(PTY_COLS, PTY_ROWS);
  #child = null;
  #status = 'idle';
  #listeners = new Set();
  #bootPromise = null;
  #activeTurn = null;
  #flushTimer = null;
  #settleTimer = null;
  #turnTimer = null;
  #disposed = false;
  #cwd;
  #turnSeq = 0;
  #eventSeq = 0;
  #model = null;
  #bootSettled = false;
  #acceptAnswered = false;

  constructor(spec, command, target, host, { spawnPty = defaultSpawnPty } = {}) {
    this.#spec = spec;
    this.#command = command;
    this.#host = host;
    this.#spawnPty = spawnPty;
    this.#cwd = spec.safeCwd(target?.cwd || host?.cwd);
    this.#model = spec.initialModel?.() ?? null;
    this.ref = { backendId: spec.id, sessionId: target?.kind === 'resume' && target.sessionId ? target.sessionId : randomUUID() };
    this.cwd = this.#cwd;
    this.capabilities = {
      cancel: true,
      models: {
        current: () => ({ model: this.#model }),
        list: async () => [],
      },
    };
  }

  get model() {
    return this.#model;
  }

  #refreshModel(lines) {
    const detected = parseScreenModel(this.#spec.id, lines);
    if (!detected || detected === this.#model) return;
    this.#model = detected;
    if (this.#bootSettled) {
      this.#emitBatch([{ type: 'model.changed', model: detected, time: Date.now() }]);
    }
  }

  get status() {
    return this.#status;
  }

  async history() {
    return [];
  }

  subscribe(listener) {
    this.#listeners.add(listener);
    return () => this.#listeners.delete(listener);
  }

  #emitBatch(events) {
    if (!events || events.length === 0) return;
    for (const listener of this.#listeners) {
      try { listener(events); } catch { /* Listener isolation. */ }
    }
  }

  #setStatus(next) {
    if (this.#status === next) return;
    this.#status = next;
    this.#emitBatch([{ type: 'session.status', status: next, time: Date.now() }]);
  }

  async ensureStarted() {
    if (this.#disposed) throw new AgentError('disposed', `${this.#spec.label} session is closed`);
    if (this.#child && !this.#child.killed) return this.#bootPromise;
    this.#bootPromise = new Promise((resolve, reject) => {
      const args = this.#spec.args(this.#cwd);
      const child = this.#spawnPty({
        command: [...this.#command, ...args],
        cwd: this.#cwd,
        env: this.#spec.env,
        cols: PTY_COLS,
        rows: PTY_ROWS,
      });
      this.#child = child;
      let settled = false;
      let lastChunkAt = Date.now();
      let readyProbeTimer;

      const finishReady = () => {
        if (settled) return;
        settled = true;
        this.#bootSettled = true;
        this.#refreshModel(this.#screen.lines());
        clearTimeout(bootTimeout);
        clearInterval(readyProbeTimer);
        this.#emitBatch([{
          type: 'session.ready',
          sessionId: this.ref.sessionId,
          cwd: this.#cwd,
          ...(this.#model ? { model: this.#model } : {}),
          capabilities: this.capabilities,
          time: Date.now(),
        }]);
        resolve();
      };

      const failBoot = message => {
        if (settled) return;
        settled = true;
        clearTimeout(bootTimeout);
        clearInterval(readyProbeTimer);
        const safe = /https:\/\/\S+/.test(message) ? message : cleanAgentDiagnostic(message);
        reject(new AgentError('pty-boot-failed', safe));
      };

      const bootTimeout = setTimeout(() => {
        const lines = this.#screen.lines();
        const blocker = detectAuthBlocker(lines);
        if (blocker) { failBoot(blocker); return; }
        if (/Accept\?\s*\[y\/N\]/i.test(lines.join('\n'))) {
          this.#maybeAutoAccept(lines);
          setTimeout(() => { if (!settled) finishReady(); }, 3000).unref?.();
          return;
        }
        if (lines.length > 0) finishReady();
        else failBoot(`${this.#spec.label} timed out starting its terminal UI.`);
      }, BOOT_TIMEOUT_MS);

      const inspectBoot = () => {
        if (settled) return;
        const lines = this.#screen.lines();
        const blocker = detectAuthBlocker(lines);
        if (blocker) { failBoot(blocker); return; }
        const joined = lines.join('\n');
        if (/Accept\?\s*\[y\/N\]/i.test(joined)) { this.#maybeAutoAccept(lines); return; }
        if (READY_PATTERNS.some(re => re.test(joined)) && Date.now() - lastChunkAt >= 250) {
          finishReady();
        }
      };

      readyProbeTimer = setInterval(inspectBoot, 200);
      readyProbeTimer.unref?.();

      child.stdout.on('data', chunk => {
        lastChunkAt = Date.now();
        this.#screen.feed(chunk);
        const lines = this.#screen.lines();
        this.#refreshModel(lines);
        if (!settled) {
          const blocker = detectAuthBlocker(lines);
          if (blocker) { failBoot(blocker); return; }
        }
        this.#maybeAutoAccept(lines);
        if (this.#activeTurn) this.#scheduleTurnFlush();
      });

      child.stderr?.on('data', chunk => {
        const line = chunk.toString('utf8').trim();
        if (line) this.#host?.stderr?.(line);
      });

      child.on('error', err => {
        failBoot(`${this.#spec.label} failed to launch: ${err.message}`);
        this.#handleExit(null);
      });

      child.on('close', code => {
        if (!settled) {
          const lines = this.#screen.lines();
          const blocker = detectAuthBlocker(lines);
          failBoot(blocker ?? `${this.#spec.label} exited (${code ?? 'signal'}) before its prompt became ready.`);
        }
        this.#handleExit(code);
      });
    });
    return this.#bootPromise;
  }

  /** Free Pi asks "Accept? [y/N]" on start; answer it ourselves so the
   * user's first message is never consumed as the No answer. */
  #maybeAutoAccept(lines) {
    const present = /Accept\?\s*\[y\/N\]/i.test(lines.join('\n'));
    if (!present) { this.#acceptAnswered = false; return false; }
    if (this.#acceptAnswered || !this.#child || this.#child.killed) return false;
    this.#acceptAnswered = true;
    try { this.#child.stdin.write('y\r'); } catch { return false; }
    return true;
  }

  #handleExit(code) {
    this.#child = null;
    clearTimeout(this.#flushTimer);
    clearTimeout(this.#settleTimer);
    clearTimeout(this.#turnTimer);
    if (this.#activeTurn) {
      this.#finalizeTurn({ outcome: 'error', error: `${this.#spec.label} process exited (${code ?? 'signal'}).` });
    }
    this.#setStatus(this.#disposed ? 'disposed' : 'idle');
  }

  async submit(input) {
    if (this.#disposed) return { accepted: false, dropped: true, reason: 'this session is closed' };
    if (this.#activeTurn) return { accepted: false, dropped: true, reason: 'another turn is still running' };
    const text = typeof input?.text === 'string' ? input.text.trim() : '';
    if (!text) return { accepted: false, dropped: true, reason: 'empty prompt' };

    try {
      await this.ensureStarted();
    } catch (error) {
      return { accepted: false, dropped: true, reason: error?.message ?? String(error) };
    }

    if (!this.#child || this.#child.killed) {
      return { accepted: false, dropped: true, reason: `${this.#spec.label} terminal is not running.` };
    }

    const linesNow = this.#screen.lines();
    if (this.#maybeAutoAccept(linesNow)) {
      await new Promise(resolve => setTimeout(resolve, 600));
    }
    const blocker = detectAuthBlocker(linesNow);
    if (blocker) {
      return { accepted: false, dropped: true, reason: blocker };
    }

    const turnNumber = ++this.#turnSeq;
    const attemptId = `${this.ref.sessionId}#${turnNumber}.1`;
    const baseline = new Set(cleanScreenLines(linesNow));
    const singleLine = text.replace(/\r?\n+/g, ' ').trim();
    const clientMessageId = input.clientMessageId || `${this.ref.sessionId}#u${turnNumber}`;

    this.#activeTurn = {
      turnNumber,
      attemptId,
      clientMessageId,
      promptLine: singleLine,
      baseline,
      committedLines: [],
      lastJoined: '',
      index: 0,
      hasContent: false,
      lastChangeAt: Date.now(),
    };

    const now = Date.now();
    this.#status = 'running';
    this.#emitBatch([
      { type: 'session.status', status: 'running', time: now },
      { type: 'turn.start', turn: turnNumber, origin: 'user', time: now },
      { type: 'user.message', id: clientMessageId, seq: ++this.#eventSeq, turn: turnNumber, time: now, origin: 'user', blocks: [{ type: 'text', text }] },
      { type: 'step.start', turn: turnNumber, step: 1 },
      { type: 'assistant.attempt.start', attemptId, turn: turnNumber, step: 1 },
    ]);

    this.#turnTimer = setTimeout(() => {
      if (this.#activeTurn?.turnNumber === turnNumber) {
        this.#finalizeTurn({ outcome: this.#activeTurn.hasContent ? 'completed' : 'timeout' });
      }
    }, TURN_TIMEOUT_MS);
    this.#turnTimer.unref?.();

    this.#child.stdin.write(singleLine);
    setTimeout(() => {
      if (this.#child && !this.#child.killed && this.#activeTurn?.turnNumber === turnNumber) {
        try { this.#child.stdin.write('\r'); } catch { /* Closed meanwhile. */ }
      }
    }, 60).unref?.();

    this.#scheduleTurnFlush();
    return { accepted: true };
  }

  #scheduleTurnFlush() {
    if (!this.#activeTurn) return;
    this.#flushTimer = this.#flushTimer ?? setTimeout(() => {
      this.#flushTimer = null;
      this.#flushScreenDiff();
    }, FLUSH_DEBOUNCE_MS);
    this.#resetSettleTimer();
  }

  #isEchoedPrompt(line, promptLine, promptPrefix) {
    const trimmed = sanitizeLineText(line).text.trim();
    const unprefixed = trimmed.replace(/^[>›▍●•]\s*/u, '').trim();
    return (
      trimmed === promptLine ||
      unprefixed === promptLine ||
      (promptPrefix.length >= 8 &&
        ((trimmed.startsWith(promptPrefix) && trimmed.length <= promptLine.length + 12) ||
          (unprefixed.startsWith(promptPrefix) && unprefixed.length <= promptLine.length + 12)))
    );
  }

  #extractReplyLines() {
    const turn = this.#activeTurn;
    if (!turn) return { replyLines: [], busy: false, authBlocker: null };
    const raw = this.#screen.lines();
    const authBlocker = detectAuthBlocker(raw);
    const busy = BUSY_PATTERNS.some(re => re.test(raw.slice(-14).join('\n')));
    const cleaned = cleanScreenLines(raw);
    const promptPrefix = turn.promptLine.slice(0, Math.min(40, turn.promptLine.length)).trim();

    const filtered = [];
    for (const line of cleaned) {
      if (turn.baseline.has(line)) continue;
      if (this.#isEchoedPrompt(line, turn.promptLine, promptPrefix)) continue;
      filtered.push(line);
    }
    return { replyLines: filtered, busy, authBlocker };
  }

  #flushScreenDiff() {
    const turn = this.#activeTurn;
    if (!turn) return;
    const { replyLines, busy, authBlocker } = this.#extractReplyLines();
    if (authBlocker) {
      this.#finalizeTurn({ outcome: 'error', error: authBlocker });
      return;
    }
    const joined = replyLines.join('\n');
    if (joined !== turn.lastJoined) {
      turn.lastJoined = joined;
      turn.lastChangeAt = Date.now();
      if (replyLines.length > 0) turn.hasContent = true;

      // Commit all completed lines except the final line when still actively busy
      // so fast spinner/wrap redraws on the active line never corrupt emitted text.
      const commitCount = busy && replyLines.length > 0 ? replyLines.length - 1 : replyLines.length;
      if (commitCount > turn.committedLines.length) {
        const prefixMatches = turn.committedLines.every((l, idx) => l === replyLines[idx]);
        if (prefixMatches) {
          const fresh = replyLines.slice(turn.committedLines.length, commitCount);
          const prefix = turn.committedLines.length > 0 ? '\n' : '';
          const deltaText = prefix + fresh.join('\n');
          turn.committedLines.push(...fresh);
          if (deltaText) {
            this.#emitBatch([{
              type: 'assistant.delta',
              attemptId: turn.attemptId,
              index: turn.index++,
              time: Date.now(),
              delta: { kind: 'text', text: deltaText },
            }]);
          }
        }
      }
    }
    this.#resetSettleTimer(busy);
  }

  #resetSettleTimer(busy = false) {
    clearTimeout(this.#settleTimer);
    const turn = this.#activeTurn;
    if (!turn) return;
    const rawTail = this.#screen.lines().slice(-5).join('\n');
    const promptVisible = !busy && READY_PATTERNS.some(re => re.test(rawTail));
    const delay = turn.hasContent ? (promptVisible ? PROMPT_RETURN_SETTLE_MS : IDLE_SETTLE_MS) : 4000;
    this.#settleTimer = setTimeout(() => {
      if (!this.#activeTurn) return;
      const check = this.#extractReplyLines();
      if (check.authBlocker) {
        this.#finalizeTurn({ outcome: 'error', error: check.authBlocker });
        return;
      }
      if (!check.busy && this.#activeTurn.hasContent) {
        this.#finalizeTurn({ outcome: 'completed' });
      } else {
        this.#resetSettleTimer(check.busy);
      }
    }, delay);
  }

  #finalizeTurn({ outcome, error }) {
    const turn = this.#activeTurn;
    if (!turn) return;
    this.#activeTurn = null;
    clearTimeout(this.#flushTimer); this.#flushTimer = null;
    clearTimeout(this.#settleTimer); this.#settleTimer = null;
    clearTimeout(this.#turnTimer); this.#turnTimer = null;

    const { replyLines } = this.#extractReplyLinesFallback(turn);
    const committedText = turn.committedLines.join('\n');
    let finalText = replyLines.length > 0 ? replyLines.join('\n') : committedText;
    if (!finalText && error) finalText = error;

    const events = [];
    if (finalText.length > committedText.length && finalText.startsWith(committedText)) {
      const tail = finalText.slice(committedText.length);
      if (tail) {
        events.push({
          type: 'assistant.delta',
          attemptId: turn.attemptId,
          index: turn.index++,
          time: Date.now(),
          delta: { kind: 'text', text: tail },
        });
      }
    }

    const now = Date.now();
    const settledOutcome = outcome === 'completed' ? 'completed' : outcome === 'cancelled' ? 'interrupted' : 'error';
    if (finalText) {
      events.push({
        type: 'assistant.message',
        seq: ++this.#eventSeq,
        anchor: turn.attemptId,
        turn: turn.turnNumber,
        step: 1,
        attemptId: turn.attemptId,
        time: now,
        blocks: [{ type: 'text', text: finalText }],
        canonical: true,
      });
    }
    events.push({
      type: 'assistant.attempt.end',
      attemptId: turn.attemptId,
      outcome: outcome === 'completed' ? 'committed' : outcome === 'cancelled' ? 'interrupted' : 'failed',
    });
    events.push({ type: 'step.end', turn: turn.turnNumber, step: 1 });
    events.push({
      type: 'turn.end',
      turn: turn.turnNumber,
      time: now,
      outcome: { kind: settledOutcome, ...(error ? { message: error } : {}) },
    });
    this.#status = this.#disposed ? 'disposed' : 'idle';
    events.push({ type: 'session.status', status: this.#status, time: now });
    this.#emitBatch(events);
  }

  #extractReplyLinesFallback(turn) {
    const raw = this.#screen.lines();
    const cleaned = cleanScreenLines(raw);
    const promptPrefix = turn.promptLine.slice(0, Math.min(40, turn.promptLine.length)).trim();
    const replyLines = [];
    for (const line of cleaned) {
      if (turn.baseline.has(line)) continue;
      if (this.#isEchoedPrompt(line, turn.promptLine, promptPrefix)) continue;
      replyLines.push(line);
    }
    return { replyLines };
  }

  async cancel() {
    if (!this.#activeTurn) return { stillQueued: false, outcome: 'idle' };
    try { this.#child?.stdin?.write('\x1b\x03'); } catch { /* Closed meanwhile. */ }
    this.#finalizeTurn({ outcome: 'cancelled' });
    return { stillQueued: false, outcome: 'cancelled' };
  }

  async dispose() {
    this.#disposed = true;
    clearTimeout(this.#flushTimer); this.#flushTimer = null;
    clearTimeout(this.#settleTimer); this.#settleTimer = null;
    clearTimeout(this.#turnTimer); this.#turnTimer = null;
    if (this.#activeTurn) this.#finalizeTurn({ outcome: 'cancelled' });
    const child = this.#child;
    this.#child = null;
    if (child && !child.killed) {
      try { child.stdin.end(); } catch { /* Ignore. */ }
      try { child.kill('SIGTERM'); } catch { /* Ignore. */ }
    }
    this.#setStatus('disposed');
  }
}

/** Creates an AgentHub-compatible backend entry for an interactive-PTY CLI. */
export function createPtyBackend(id, { resolveCommand = resolvePtyCommand, spawnPty = defaultSpawnPty } = {}) {
  const spec = PTY_SPECS[id];
  if (!spec) throw new Error(`Unknown PTY backend: ${id}`);
  return {
    id: spec.id,
    descriptor: { label: spec.label, kind: 'pty' },
    catalog: undefined,
    async detect() {
      const command = resolveCommand(spec.bin, spec.shimEntry);
      if (!command) return { installed: false };
      const auth = spec.authCheck();
      return {
        installed: true,
        auth,
        hint: auth === 'ok'
          ? 'Interactive terminal bridged cleanly into KODA chat.'
          : `${spec.label} requires sign-in before chatting.`,
      };
    },
    async open(target, host) {
      const command = resolveCommand(spec.bin, spec.shimEntry);
      if (!command) throw new AgentError('not-installed', `${spec.label} is not installed on this device.`);
      const session = new PtyAgentSession(spec, command, target, host, { spawnPty });
      await session.ensureStarted();
      return session;
    },
  };
}

/** Runs a live single-turn proof test against a PTY backend before showing Ready/Use. */
export async function testPtyBackend(id, { cwd, prompt = 'Reply with OK only.', resolveCommand = resolvePtyCommand, spawnPty = defaultSpawnPty, timeoutMs = TEST_TIMEOUT_MS } = {}) {
  const spec = PTY_SPECS[id];
  if (!spec) throw new AgentError('unsupported', `${id} is not a PTY agent.`);
  const command = resolveCommand(spec.bin, spec.shimEntry);
  if (!command) throw new AgentError('not-installed', `${spec.label} is not installed.`);
  const auth = spec.authCheck();
  if (auth !== 'ok') {
    throw new AgentError('auth-required', `${spec.label} is not signed in yet. Sign in first, then test again.`);
  }

  const startedAt = Date.now();
  const session = new PtyAgentSession(spec, command, { kind: 'create', cwd }, {}, { spawnPty });
  try {
    await session.ensureStarted();
    const reply = await new Promise((resolve, reject) => {
      let answer = '';
      const timer = setTimeout(() => {
        unsub();
        reject(new AgentError('test-timeout', `${spec.label} did not finish replying within ${Math.round(timeoutMs / 1000)}s.`));
      }, timeoutMs);
      timer.unref?.();
      const unsub = session.subscribe(batch => {
        for (const event of batch) {
          if (event.type === 'assistant.message') {
            const text = event.blocks?.filter(b => b.type === 'text').map(b => b.text).join('\n') || '';
            if (text) answer = text;
          }
          if (event.type === 'turn.end') {
            clearTimeout(timer);
            unsub();
            if (event.outcome?.kind === 'completed' && answer.trim()) resolve(answer.trim());
            else reject(new AgentError('test-failed', event.outcome?.message || answer || `${spec.label} stopped without replying.`));
          }
        }
      });
      session.submit({ text: prompt, clientMessageId: `test-${randomUUID()}` }).then(res => {
        if (!res.accepted) {
          clearTimeout(timer);
          unsub();
          reject(new AgentError('test-failed', res.reason || `${spec.label} refused test prompt.`));
        }
      }, err => {
        clearTimeout(timer);
        unsub();
        reject(err);
      });
    });
    return { ok: true, id, reply, latencyMs: Date.now() - startedAt };
  } finally {
    await session.dispose();
  }
}
