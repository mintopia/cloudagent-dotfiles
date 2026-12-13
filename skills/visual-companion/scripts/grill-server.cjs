'use strict';
// Grill UI server: serves structured Rounds and records Submissions.
// Runs beside the vendored upstream server.cjs, which stays unmodified (ADR-0014).
const http = require('http');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { serveAe } = require('./ae-static.cjs');
const { exec, execFile } = require('child_process');

const SESSION_DIR = process.env.BRAINSTORM_DIR || '/tmp/grill';
const STATE_DIR = path.join(SESSION_DIR, 'state');
const HOST = process.env.BRAINSTORM_HOST || '127.0.0.1';
const URL_HOST = process.env.BRAINSTORM_URL_HOST || (HOST === '127.0.0.1' ? 'localhost' : HOST);
const PORT_FILE = process.env.BRAINSTORM_PORT_FILE || null;
const TOKEN_FILE = process.env.BRAINSTORM_TOKEN_FILE || null;
const IDLE_MS = Number(process.env.BRAINSTORM_IDLE_TIMEOUT_MS) || 4 * 60 * 60 * 1000;
const MAX_BODY = 1024 * 1024;
const PAGE = fs.readFileSync(path.join(__dirname, 'grill-page.html'), 'utf-8');

fs.mkdirSync(STATE_DIR, { recursive: true });

function readFile(file) {
  try { return fs.readFileSync(file, 'utf-8').trim(); } catch (e) { return ''; }
}

function writePrivate(file, data) {
  fs.writeFileSync(file, data, { mode: 0o600 });
  try { fs.chmodSync(file, 0o600); } catch (e) { /* best effort */ }
}

function loadToken() {
  if (process.env.BRAINSTORM_TOKEN) return process.env.BRAINSTORM_TOKEN;
  const saved = TOKEN_FILE && readFile(TOKEN_FILE);
  if (saved && /^[0-9a-f]{32,}$/i.test(saved)) return saved;
  return crypto.randomBytes(32).toString('hex');
}
const TOKEN = loadToken();
let cookieName = 'grill-key';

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
  const key = params.get('key') || req.headers['x-grill-key'] || cookies(req)[cookieName];
  return Boolean(key) && safeEqual(key, TOKEN);
}

const pad = n => String(n).padStart(3, '0');
const roundFile = n => path.join(SESSION_DIR, `round-${pad(n)}.json`);
const answersFile = n => path.join(SESSION_DIR, `answers-${pad(n)}.json`);

function roundNumbers() {
  return fs.readdirSync(SESSION_DIR)
    .map(f => /^round-(\d+)\.json$/.exec(f))
    .filter(Boolean)
    .map(m => Number(m[1]))
    .sort((a, b) => a - b);
}

function readJson(file) {
  try { return JSON.parse(fs.readFileSync(file, 'utf-8')); } catch (e) { return null; }
}

function snapshot() {
  const rounds = roundNumbers().map(n => ({ round: readJson(roundFile(n)), answers: readJson(answersFile(n)) }))
    .filter(r => r.round);
  const latest = rounds[rounds.length - 1];
  const status = !latest ? 'waiting-for-agent' : latest.answers ? 'agent-working' : 'round-ready';
  const finished = readJson(path.join(SESSION_DIR, 'finished.json'));
  const docs = readJson(path.join(SESSION_DIR, 'docs-changed.json'));
  return {
    status: finished ? 'finished' : status, rounds, decisions: readFile(path.join(SESSION_DIR, 'decisions.md')),
    docs: Array.isArray(docs) ? docs.filter(d => typeof d === 'string' && d) : [],
    done: readJson(path.join(SESSION_DIR, 'done.json'))
  };
}

const ANSWER_KINDS = ['accept', 'option', 'skip', 'text'];
const END_ACTIONS = ['to-spec', 'to-tickets', 'keep-grilling', 'end'];

function validateSharedUnderstanding(sub) {
  if (!END_ACTIONS.includes(sub.action)) return 'unknown end action';
  if (sub.note !== undefined && typeof sub.note !== 'string') return 'note must be a string';
  if (sub.action === 'keep-grilling' && !(sub.note || '').trim()) return 'keep-grilling needs a note';
  return null;
}

const TICKET_ACTIONS = ['approve', 'merge', 'split', 'note'];
const GRANULARITY = ['right', 'too-coarse', 'too-fine'];

function validateTickets(sub, round) {
  if (!sub || typeof sub !== 'object' || !Array.isArray(sub.tickets)) return 'tickets must be an array';
  const ids = new Set((round.tickets || []).map(t => t.id));
  const seen = new Set();
  for (const t of sub.tickets) {
    if (!t || !ids.has(t.id)) return 'unknown ticket id';
    if (seen.has(t.id)) return `ticket ${t.id} decided twice`;
    seen.add(t.id);
    if (!TICKET_ACTIONS.includes(t.action)) return 'invalid ticket action';
    if (t.note !== undefined && typeof t.note !== 'string') return 'note must be a string';
    if (t.action === 'merge' && (!ids.has(t.with) || t.with === t.id)) return 'merge needs another ticket';
    if ((t.action === 'split' || t.action === 'note') && !(t.note || '').trim()) return `${t.action} needs a note`;
  }
  for (const id of ids) if (!seen.has(id)) return `ticket ${id} has no decision`;
  if (!GRANULARITY.includes(sub.granularity)) return 'invalid granularity';
  if (sub.granularity_note !== undefined && typeof sub.granularity_note !== 'string') return 'granularity_note must be a string';
  return null;
}

function validateSubmission(sub, round) {
  if (round.type === 'tickets') return validateTickets(sub, round);
  if (round.type === 'shared-understanding') return sub && typeof sub === 'object' ? validateSharedUnderstanding(sub) : 'invalid submission';
  if (!sub || typeof sub !== 'object' || !Array.isArray(sub.answers)) return 'answers must be an array';
  const ids = new Set((round.questions || []).map(q => q.id));
  for (const a of sub.answers) {
    if (!a || !ids.has(a.id)) return 'unknown question id';
    if (!ANSWER_KINDS.includes(a.kind)) return 'invalid answer kind';
    if (a.kind === 'option' && typeof a.option !== 'string') return 'option answers need an option';
    if (a.text !== undefined && typeof a.text !== 'string') return 'text must be a string';
  }
  const answered = new Set(sub.answers.map(a => a.id));
  for (const id of ids) if (!answered.has(id)) return `question ${id} has no answer`;
  return null;
}

function send(res, status, type, body, extra) {
  res.writeHead(status, Object.assign({ 'Content-Type': type, 'Cache-Control': 'no-store' }, extra));
  res.end(body);
}
const sendJson = (res, status, obj) => send(res, status, 'application/json', JSON.stringify(obj));

const FORBIDDEN = '<!DOCTYPE html><meta charset="utf-8"><title>Key required</title>' +
  '<h1>Session key required</h1><p>Open the full URL including <code>?key=…</code>.</p>';

const NOTIFIED_FILE = path.join(STATE_DIR, 'notified');

function notifiedRounds() {
  return new Set(readFile(NOTIFIED_FILE).split('\n').filter(Boolean).map(Number));
}

function notifyNewRounds() {
  const seen = notifiedRounds();
  for (const n of roundNumbers()) {
    if (seen.has(n)) continue;
    const round = readJson(roundFile(n));
    if (!round) continue;
    seen.add(n);
    fs.appendFileSync(NOTIFIED_FILE, n + '\n');
    const isTickets = round.type === 'tickets';
    const count = ((isTickets ? round.tickets : round.questions) || []).length;
    const noun = isTickets ? 'ticket' : 'question';
    execFile('cloudagent', ['notify', '--title', `Grill round ${n} ready`,
      '--body', `${count} ${noun}${count === 1 ? '' : 's'} waiting for you`], () => {});
  }
}

let lastActivity = Date.now();

const server = http.createServer((req, res) => {
  lastActivity = Date.now();
  const url = new URL(req.url, 'http://localhost');
  if (serveAe(url.pathname, res)) return;
  if (!authorized(req, url.searchParams)) return send(res, 403, 'text/html', FORBIDDEN);

  const cookie = `${cookieName}=${TOKEN}; Path=/; HttpOnly; SameSite=Strict; Max-Age=2592000`;
  if (req.method === 'GET' && url.pathname === '/') {
    return send(res, 200, 'text/html', PAGE, { 'Set-Cookie': cookie });
  }
  if (req.method === 'GET' && url.pathname === '/state') return sendJson(res, 200, snapshot());
  if (req.method === 'POST' && url.pathname === '/submit') return handleSubmit(req, res);
  send(res, 404, 'text/plain', 'Not found');
});

function handleSubmit(req, res) {
  let body = '';
  let tooBig = false;
  req.on('data', c => {
    body += c;
    if (body.length > MAX_BODY) { tooBig = true; req.destroy(); }
  });
  req.on('end', () => {
    if (tooBig) return;
    let sub;
    try { sub = JSON.parse(body); } catch (e) { return sendJson(res, 400, { error: 'invalid JSON' }); }
    const n = Number(sub && sub.round);
    const round = Number.isInteger(n) && n > 0 && readJson(roundFile(n));
    if (!round) return sendJson(res, 404, { error: 'unknown round' });
    const problem = validateSubmission(sub, round);
    if (problem) return sendJson(res, 400, { error: problem });
    const shared = round.type === 'shared-understanding';
    const tickets = round.type === 'tickets';
    const record = {
      round: n,
      answers: shared || tickets ? [] : sub.answers.map(a => {
        const out = { id: a.id, kind: a.kind };
        if (a.kind === 'option') out.option = a.option;
        if (a.text) out.text = a.text;
        return out;
      }),
      comment: typeof sub.comment === 'string' ? sub.comment : '',
      source: 'browser',
      submitted_at: new Date().toISOString()
    };
    if (tickets) {
      record.tickets = sub.tickets.map(t => {
        const out = { id: t.id, action: t.action };
        if (t.action === 'merge') out.with = t.with;
        if ((t.note || '').trim()) out.note = t.note.trim();
        return out;
      });
      record.granularity = sub.granularity;
      record.granularity_note = (sub.granularity_note || '').trim();
      record.approved = record.tickets.every(t => t.action === 'approve') && sub.granularity === 'right';
    }
    if (shared) {
      record.action = sub.action;
      record.note = (sub.note || '').trim();
    }
    try {
      // 'wx' makes a double-submit a conflict instead of clobbering the first.
      fs.writeFileSync(answersFile(n), JSON.stringify(record, null, 2) + '\n', { flag: 'wx' });
    } catch (e) {
      if (e.code === 'EEXIST') return sendJson(res, 409, { error: 'round already submitted' });
      return sendJson(res, 500, { error: 'could not save submission' });
    }
    sendJson(res, 200, { ok: true, round: n });
  });
}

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
      else { console.error('grill server failed to bind: ' + err.message); process.exit(1); }
    };
    server.once('error', onError);
    server.listen(port, HOST, () => { server.removeListener('error', onError); cb(server.address().port); });
  };
  tryPort(preferred, true);
}

pickPort(port => {
  if (PORT_FILE) writePrivate(PORT_FILE, String(port));
  if (TOKEN_FILE) writePrivate(TOKEN_FILE, TOKEN);
  cookieName = 'grill-key-' + port;
  const info = {
    type: 'server-started',
    mode: 'grill',
    port,
    host: HOST,
    url: `http://${URL_HOST}:${port}/?key=${TOKEN}`,
    resumed: process.env.BRAINSTORM_RESUMED === 'true',
    session_dir: SESSION_DIR,
    decision_log: path.join(SESSION_DIR, 'decisions.md'),
    state_dir: STATE_DIR,
    round_pattern: path.join(SESSION_DIR, 'round-NNN.json'),
    answers_pattern: path.join(SESSION_DIR, 'answers-NNN.json')
  };
  notifyNewRounds();
  setInterval(notifyNewRounds, 1000).unref();
  writePrivate(path.join(STATE_DIR, 'server-info'), JSON.stringify(info) + '\n');
  try { fs.unlinkSync(path.join(STATE_DIR, 'server-stopped')); } catch (e) { /* none */ }
  console.log(JSON.stringify(info));
  openBrowser(info.url);
});

setInterval(() => {
  if (Date.now() - lastActivity > IDLE_MS) {
    writePrivate(path.join(STATE_DIR, 'server-stopped'), JSON.stringify({ reason: 'idle-timeout', timestamp: Date.now() }) + '\n');
    try { fs.unlinkSync(path.join(STATE_DIR, 'server-info')); } catch (e) { /* none */ }
    process.exit(0);
  }
}, 60000).unref();
