'use strict';
// Runs beside the vendored upstream server.cjs, which stays unmodified (ADR-0014).
const http = require('http');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { serveAe } = require('./ae-static.cjs');
const { exec, execFile } = require('child_process');

const SESSION_DIR = process.env.BRAINSTORM_DIR || '/tmp/triage';
const STATE_DIR = path.join(SESSION_DIR, 'state');
const HOST = process.env.BRAINSTORM_HOST || '127.0.0.1';
const URL_HOST = process.env.BRAINSTORM_URL_HOST || (HOST === '127.0.0.1' ? 'localhost' : HOST);
const PORT_FILE = process.env.BRAINSTORM_PORT_FILE || null;
const TOKEN_FILE = process.env.BRAINSTORM_TOKEN_FILE || null;
const IDLE_MS = Number(process.env.BRAINSTORM_IDLE_TIMEOUT_MS) || 4 * 60 * 60 * 1000;
const MAX_BODY = 256 * 1024;
const FINDINGS_FILE = path.join(SESSION_DIR, 'findings.json');
const DECISIONS_FILE = path.join(SESSION_DIR, 'decisions.json');
const DONE_FILE = path.join(SESSION_DIR, 'done.json');
const PAGE = fs.readFileSync(path.join(__dirname, 'triage-page.html'), 'utf-8');

fs.mkdirSync(STATE_DIR, { recursive: true });

function readFile(file) {
  try { return fs.readFileSync(file, 'utf-8').trim(); } catch (e) { return ''; }
}
function readJson(file) {
  try { return JSON.parse(fs.readFileSync(file, 'utf-8')); } catch (e) { return null; }
}
function writePrivate(file, data) {
  fs.writeFileSync(file, data, { mode: 0o600 });
  try { fs.chmodSync(file, 0o600); } catch {}
}
function writeJsonAtomic(file, obj) {
  const tmp = file + '.' + process.pid + '.tmp';
  fs.writeFileSync(tmp, JSON.stringify(obj, null, 2) + '\n');
  fs.renameSync(tmp, file);
}

function loadToken() {
  if (process.env.BRAINSTORM_TOKEN) return process.env.BRAINSTORM_TOKEN;
  const saved = TOKEN_FILE && readFile(TOKEN_FILE);
  if (saved && /^[0-9a-f]{32,}$/i.test(saved)) return saved;
  return crypto.randomBytes(32).toString('hex');
}
const TOKEN = loadToken();
let cookieName = 'triage-key';

function safeEqual(a, b) {
  const x = Buffer.from(String(a)), y = Buffer.from(String(b));
  return x.length === y.length && crypto.timingSafeEqual(x, y);
}
function cookies(req) {
  const out = {};
  for (const part of (req.headers.cookie || '').split(';')) {
    const i = part.indexOf('=');
    if (i > 0) out[part.slice(0, i).trim()] = part.slice(i + 1).trim();
  }
  return out;
}
function authorized(req, params) {
  const key = params.get('key') || req.headers['x-triage-key'] || cookies(req)[cookieName];
  return Boolean(key) && safeEqual(key, TOKEN);
}

function loadFindings() {
  if (!fs.existsSync(FINDINGS_FILE)) return { findings: null, error: null };
  const data = readJson(FINDINGS_FILE);
  if (!data) return { findings: null, error: 'findings.json is not valid JSON' };
  const problem = validateFindings(data);
  return problem ? { findings: null, error: problem } : { findings: data, error: null };
}

function validateFindings(d) {
  if (typeof d.title !== 'string' || !d.title) return 'title is required';
  if (!Array.isArray(d.severities) || !d.severities.length) return 'severities must be a non-empty array';
  const sevIds = new Set(d.severities.map(s => s && s.id));
  if (!Array.isArray(d.findings) || !d.findings.length) return 'findings must be a non-empty array';
  const seen = new Set();
  for (const f of d.findings) {
    const id = f && String(f.id);
    if (!f || f.id == null || seen.has(id)) return `finding id missing or duplicated: ${id}`;
    seen.add(id);
    if (!sevIds.has(f.severity)) return `finding ${id}: unknown severity ${f.severity}`;
    if (typeof f.title !== 'string' || !f.title) return `finding ${id}: title is required`;
    if (!Array.isArray(f.options) || !f.options.length) return `finding ${id}: options must be a non-empty array`;
    const keys = new Set(f.options.map(o => o && o.key));
    if (keys.size !== f.options.length || keys.has(undefined)) return `finding ${id}: option keys missing or duplicated`;
  }
  return null;
}

function snapshot() {
  const { findings, error } = loadFindings();
  const version = fs.statSync(FINDINGS_FILE, { throwIfNoEntry: false })?.mtimeMs ?? 0;
  const done = readJson(DONE_FILE);
  const status = !findings ? 'waiting-for-findings' : done ? 'agent-working' : 'open';
  return { status, findings, findings_error: error, version, decisions: readJson(DECISIONS_FILE) || {}, done };
}

function send(res, status, type, body, extra) {
  res.writeHead(status, Object.assign({ 'Content-Type': type, 'Cache-Control': 'no-store' }, extra));
  res.end(body);
}
const sendJson = (res, status, obj) => send(res, status, 'application/json', JSON.stringify(obj));

const FORBIDDEN = '<!DOCTYPE html><meta charset="utf-8"><title>Key required</title>' +
  '<h1>Session key required</h1><p>Open the full URL including <code>?key=…</code>.</p>';

function readBody(req, res, cb) {
  let body = '';
  let tooBig = false;
  req.on('data', c => {
    body += c;
    if (body.length > MAX_BODY) { tooBig = true; req.destroy(); }
  });
  req.on('end', () => {
    if (tooBig) return;
    let parsed;
    try { parsed = JSON.parse(body || '{}'); } catch (e) { return sendJson(res, 400, { error: 'invalid JSON' }); }
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) return sendJson(res, 400, { error: 'body must be an object' });
    cb(parsed);
  });
}

function handleDecision(req, res) {
  readBody(req, res, sub => {
    const { findings } = loadFindings();
    if (!findings) return sendJson(res, 409, { error: 'no valid findings loaded' });
    const f = findings.findings.find(x => String(x.id) === String(sub.finding));
    if (!f) return sendJson(res, 400, { error: 'unknown finding' });
    const keys = f.options.map(o => o.key);
    if ('decision' in sub && ![null, 'resolve', 'allow'].includes(sub.decision)) return sendJson(res, 400, { error: 'decision must be resolve, allow or null' });
    if (sub.approach != null && !keys.includes(sub.approach)) return sendJson(res, 400, { error: 'unknown approach' });
    if ('note' in sub && typeof sub.note !== 'string') return sendJson(res, 400, { error: 'note must be a string' });

    const all = readJson(DECISIONS_FILE) || {};
    const id = String(f.id);
    const rec = Object.assign({}, all[id]);
    const decision = 'decision' in sub ? sub.decision : (sub.approach != null ? 'resolve' : rec.decision);
    if (decision === 'resolve') {
      rec.decision = 'resolve';
      const recommended = (f.options.find(o => o.recommended) || f.options[0]).key;
      rec.approach = sub.approach || (keys.includes(rec.approach) ? rec.approach : recommended);
    } else if (decision === 'allow') {
      rec.decision = 'allow';
      delete rec.approach;
    } else {
      delete rec.decision;
      delete rec.approach;
    }
    if ('note' in sub) {
      if (sub.note.trim()) rec.note = sub.note; else delete rec.note;
    }
    rec.updated_at = new Date().toISOString();
    all[id] = rec;
    try {
      writeJsonAtomic(DECISIONS_FILE, all);
      reopenSession();
    } catch (e) {
      return sendJson(res, 500, { error: 'could not save decision' });
    }
    sendJson(res, 200, { ok: true, finding: id, record: rec });
  });
}

function reopenSession() {
  fs.rmSync(DONE_FILE, { force: true });
}

function handleDone(req, res) {
  readBody(req, res, () => {
    const { findings } = loadFindings();
    if (!findings) return sendJson(res, 409, { error: 'no valid findings loaded' });
    const all = readJson(DECISIONS_FILE) || {};
    const decided = findings.findings.filter(f => (all[String(f.id)] || {}).decision).length;
    const record = { done_at: new Date().toISOString(), decided, total: findings.findings.length };
    try { writeJsonAtomic(DONE_FILE, record); } catch (e) { return sendJson(res, 500, { error: 'could not save' }); }
    sendJson(res, 200, Object.assign({ ok: true }, record));
  });
}

let lastActivity = Date.now();

const server = http.createServer((req, res) => {
  lastActivity = Date.now();
  const url = new URL(req.url, 'http://localhost');
  if (url.pathname === '/favicon.ico') return send(res, 204, 'text/plain', '');
  if (serveAe(url.pathname, res)) return;
  if (!authorized(req, url.searchParams)) return send(res, 403, 'text/html', FORBIDDEN);

  const cookie = `${cookieName}=${TOKEN}; Path=/; HttpOnly; SameSite=Strict; Max-Age=2592000`;
  if (req.method === 'GET' && url.pathname === '/') return send(res, 200, 'text/html; charset=utf-8', PAGE, { 'Set-Cookie': cookie });
  if (req.method === 'GET' && url.pathname === '/state') return sendJson(res, 200, snapshot());
  if (req.method === 'POST' && url.pathname === '/decision') return handleDecision(req, res);
  if (req.method === 'POST' && url.pathname === '/done') return handleDone(req, res);
  send(res, 404, 'text/plain', 'Not found');
});

function openBrowser(url) {
  if (!process.env.BRAINSTORM_OPEN || (HOST !== '127.0.0.1' && HOST !== 'localhost')) return;
  if (process.env.BRAINSTORM_OPEN_CMD) return exec(process.env.BRAINSTORM_OPEN_CMD + ' ' + JSON.stringify(url), () => {});
  const launcher = { darwin: ['open', [url]], win32: ['cmd', ['/c', 'start', '', url]] }[process.platform] || ['xdg-open', [url]];
  execFile(launcher[0], launcher[1], () => {});
}

function pickPort(cb) {
  const saved = Number(PORT_FILE && readFile(PORT_FILE));
  const preferred = saved || Number(process.env.BRAINSTORM_PORT) || 49152 + Math.floor(Math.random() * 16383);
  const tryPort = (port, retry) => {
    const onError = err => {
      if (err.code === 'EADDRINUSE' && retry) tryPort(0, false);
      else { console.error('triage server failed to bind: ' + err.message); process.exit(1); }
    };
    server.once('error', onError);
    server.listen(port, HOST, () => { server.removeListener('error', onError); cb(server.address().port); });
  };
  tryPort(preferred, true);
}

pickPort(port => {
  if (PORT_FILE) writePrivate(PORT_FILE, String(port));
  if (TOKEN_FILE) writePrivate(TOKEN_FILE, TOKEN);
  cookieName = 'triage-key-' + port;
  const info = {
    type: 'server-started',
    mode: 'triage',
    port,
    host: HOST,
    url: `http://${URL_HOST}:${port}/?key=${TOKEN}`,
    resumed: process.env.BRAINSTORM_RESUMED === 'true',
    session_dir: SESSION_DIR,
    findings_file: FINDINGS_FILE,
    decisions_file: DECISIONS_FILE,
    done_file: DONE_FILE,
    state_dir: STATE_DIR
  };
  writePrivate(path.join(STATE_DIR, 'server-info'), JSON.stringify(info) + '\n');
  fs.rmSync(path.join(STATE_DIR, 'server-stopped'), { force: true });
  console.log(JSON.stringify(info));
  openBrowser(info.url);
});

setInterval(() => {
  if (Date.now() - lastActivity > IDLE_MS) {
    writePrivate(path.join(STATE_DIR, 'server-stopped'), JSON.stringify({ reason: 'idle-timeout', timestamp: Date.now() }) + '\n');
    fs.rmSync(path.join(STATE_DIR, 'server-info'), { force: true });
    process.exit(0);
  }
}, 60000).unref();
