'use strict';
// The vendored server.cjs keeps its own copies so upstream re-syncs stay mechanical.
const http = require('http');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { exec, execFile } = require('child_process');
const { serveAe } = require('./ae-static.cjs');

function readFile(file) {
  try { return fs.readFileSync(file, 'utf-8').trim(); } catch (e) { return ''; }
}
function readJson(file) {
  try { return JSON.parse(fs.readFileSync(file, 'utf-8')); } catch (e) { return null; }
}
function writePrivate(file, data) {
  fs.writeFileSync(file, data, { mode: 0o600 });
  try { fs.chmodSync(file, 0o600); } catch (e) {}
}
function writeJsonAtomic(file, obj) {
  const tmp = file + '.' + process.pid + '.tmp';
  fs.writeFileSync(tmp, JSON.stringify(obj, null, 2) + '\n');
  fs.renameSync(tmp, file);
}

function send(res, status, type, body, extra) {
  res.writeHead(status, Object.assign({ 'Content-Type': type, 'Cache-Control': 'no-store' }, extra));
  res.end(body);
}
const sendJson = (res, status, obj) => send(res, status, 'application/json', JSON.stringify(obj));

const FORBIDDEN = '<!DOCTYPE html><meta charset="utf-8"><title>Key required</title>' +
  '<link rel="stylesheet" href="/ae/css/applied-entropy.css">' +
  '<main class="ae-container"><h1>Session key required</h1><p>Open the full URL including <code>?key=…</code>.</p></main>';

function readJsonBody(req, res, maxBody, cb) {
  let body = '';
  let tooBig = false;
  req.on('data', c => {
    if (tooBig) return;
    body += c;
    if (body.length > maxBody) { tooBig = true; sendJson(res, 413, { error: 'body too large' }); }
  });
  req.on('end', () => {
    if (tooBig) return;
    let parsed;
    try { parsed = JSON.parse(body || '{}'); } catch (e) { return sendJson(res, 400, { error: 'invalid JSON' }); }
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) return sendJson(res, 400, { error: 'body must be an object' });
    cb(parsed);
  });
}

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

function companion(mode) {
  const env = process.env;
  const sessionDir = env.BRAINSTORM_DIR || `/tmp/${mode}`;
  const stateDir = path.join(sessionDir, 'state');
  const host = env.BRAINSTORM_HOST || '127.0.0.1';
  const urlHost = env.BRAINSTORM_URL_HOST || (host === '127.0.0.1' ? 'localhost' : host);
  const portFile = env.BRAINSTORM_PORT_FILE || null;
  const tokenFile = env.BRAINSTORM_TOKEN_FILE || null;
  const idleMs = Number(env.BRAINSTORM_IDLE_TIMEOUT_MS) || 4 * 60 * 60 * 1000;
  fs.mkdirSync(stateDir, { recursive: true });

  const saved = tokenFile && readFile(tokenFile);
  const token = env.BRAINSTORM_TOKEN || (saved && /^[0-9a-f]{32,}$/i.test(saved) ? saved : crypto.randomBytes(32).toString('hex'));
  let cookieName = `${mode}-key`;
  let lastActivity = Date.now();

  const authorized = (req, params) => {
    const key = params.get('key') || req.headers[`x-${mode}-key`] || cookies(req)[cookieName];
    return Boolean(key) && safeEqual(key, token);
  };
  const sessionCookie = () => `${cookieName}=${token}; Path=/; HttpOnly; SameSite=Strict; Max-Age=2592000`;
  const touch = () => { lastActivity = Date.now(); };

  const server = http.createServer();
  function handle(handler) {
    server.on('request', (req, res) => {
      touch();
      const url = new URL(req.url, 'http://localhost');
      if (serveAe(url.pathname, res)) return;
      handler(req, res, url);
    });
  }

  function openBrowser(url) {
    if (!env.BRAINSTORM_OPEN || (host !== '127.0.0.1' && host !== 'localhost')) return;
    if (env.BRAINSTORM_OPEN_CMD) return exec(env.BRAINSTORM_OPEN_CMD + ' ' + JSON.stringify(url), () => {});
    const launcher = { darwin: ['open', [url]], win32: ['cmd', ['/c', 'start', '', url]] }[process.platform] || ['xdg-open', [url]];
    execFile(launcher[0], launcher[1], () => {});
  }

  function listen(cb) {
    const savedPort = Number(portFile && readFile(portFile));
    const preferred = savedPort || Number(env.BRAINSTORM_PORT) || 49152 + Math.floor(Math.random() * 16383);
    const tryPort = (port, retry) => {
      const onError = err => {
        if (err.code === 'EADDRINUSE' && retry) tryPort(0, false);
        else { console.error(`${mode} server failed to bind: ${err.message}`); process.exit(1); }
      };
      server.once('error', onError);
      server.listen(port, host, () => { server.removeListener('error', onError); cb(server.address().port); });
    };
    tryPort(preferred, true);
  }

  function start(pagePath, modeInfo, onStarted) {
    listen(port => {
      if (portFile) writePrivate(portFile, String(port));
      if (tokenFile) writePrivate(tokenFile, token);
      cookieName = `${mode}-key-${port}`;
      const info = Object.assign({
        type: 'server-started', mode, port, host,
        url: `http://${urlHost}:${port}${pagePath}?key=${token}`,
        resumed: env.BRAINSTORM_RESUMED === 'true',
        session_dir: sessionDir
      }, modeInfo(port), { state_dir: stateDir });
      if (onStarted) onStarted(info);
      writePrivate(path.join(stateDir, 'server-info'), JSON.stringify(info) + '\n');
      fs.rmSync(path.join(stateDir, 'server-stopped'), { force: true });
      console.log(JSON.stringify(info));
      openBrowser(info.url);
    });
    setInterval(() => {
      if (Date.now() - lastActivity <= idleMs) return;
      writePrivate(path.join(stateDir, 'server-stopped'), JSON.stringify({ reason: 'idle-timeout', timestamp: Date.now() }) + '\n');
      fs.rmSync(path.join(stateDir, 'server-info'), { force: true });
      process.exit(0);
    }, 60000).unref();
  }

  return { sessionDir, stateDir, server, authorized, sessionCookie, cookieName: () => cookieName, touch, handle, start };
}

module.exports = { companion, readFile, readJson, writePrivate, writeJsonAtomic, send, sendJson, readJsonBody, FORBIDDEN };
