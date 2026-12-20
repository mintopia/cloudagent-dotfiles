'use strict';
// Mockup review mode, ADR 0025.
const http = require('http');
const https = require('https');
const net = require('net');
const tls = require('tls');
const fs = require('fs');
const path = require('path');
const { companion, readJson, writeJsonAtomic, send, sendJson, readJsonBody, FORBIDDEN } = require('./companion-server.cjs');

const app = companion('review');
const SESSION_DIR = app.sessionDir;
const PROJECT_DIR = process.env.BRAINSTORM_PROJECT_DIR || process.cwd();
const MAX_BODY = 256 * 1024;
const PREFIX = '/__review/';
const MOCKUPS_FILE = path.join(SESSION_DIR, 'mockups.json');
const COMMENTS_FILE = path.join(SESSION_DIR, 'comments.json');
const FINISHED_FILE = path.join(SESSION_DIR, 'finished.json');
const PAGE_FILE = path.join(__dirname, 'review-page.html');

const PROJECT_REAL = fs.realpathSync(PROJECT_DIR);
const TYPES = {
  '.html': 'text/html; charset=utf-8', '.htm': 'text/html; charset=utf-8', '.css': 'text/css; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8', '.mjs': 'text/javascript; charset=utf-8', '.json': 'application/json',
  '.svg': 'image/svg+xml', '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.gif': 'image/gif',
  '.webp': 'image/webp', '.avif': 'image/avif', '.ico': 'image/x-icon', '.woff2': 'font/woff2', '.woff': 'font/woff',
  '.ttf': 'font/ttf', '.mp4': 'video/mp4', '.webm': 'video/webm', '.txt': 'text/plain; charset=utf-8'
};

// Dot segments are refused so .git and .env never leak.
function projectFile(rel) {
  const parts = String(rel).split('/');
  if (!parts.length || parts.some(p => !p || p.startsWith('.'))) return null;
  let real;
  try { real = fs.realpathSync(path.join(PROJECT_REAL, ...parts)); } catch (e) { return null; }
  if (!real.startsWith(PROJECT_REAL + path.sep)) return null;
  if (path.relative(PROJECT_REAL, real).split(path.sep).some(p => p.startsWith('.'))) return null;
  return fs.statSync(real).isFile() ? real : null;
}

function serveFile(req, res, rel) {
  let decoded;
  try { decoded = decodeURIComponent(rel); } catch (e) { return send(res, 404, 'text/plain', 'Not found'); }
  const file = projectFile(decoded);
  if (!file) return send(res, 404, 'text/plain', 'Not found');
  res.writeHead(200, { 'Content-Type': TYPES[path.extname(file).toLowerCase()] || 'application/octet-stream', 'Cache-Control': 'no-store' });
  if (req.method === 'HEAD') return res.end();
  fs.createReadStream(file).pipe(res);
}

function validateMockups(d) {
  if (!d || typeof d !== 'object' || Array.isArray(d)) return 'mockups.json must be an object';
  if (typeof d.title !== 'string' || !d.title) return 'title is required';
  if (d.site != null) {
    let u;
    try { u = new URL(d.site); } catch (e) { return 'site must be an absolute http(s) URL'; }
    if (!['http:', 'https:'].includes(u.protocol)) return 'site must be an absolute http(s) URL';
  }
  if (!Array.isArray(d.mockups) || !d.mockups.length) return 'mockups must be a non-empty array';
  const seen = new Set();
  for (const m of d.mockups) {
    const id = m && m.id;
    if (typeof id !== 'string' || !id || seen.has(id)) return `mockup id missing or duplicated: ${id}`;
    seen.add(id);
    if (typeof m.label !== 'string' || !m.label) return `mockup ${id}: label is required`;
    if (('file' in m) === ('path' in m)) return `mockup ${id}: give exactly one of file or path`;
    if ('file' in m && !projectFile(m.file)) return `mockup ${id}: file not found in the project: ${m.file}`;
    if ('path' in m) {
      if (!d.site) return `mockup ${id}: path needs a site`;
      if (typeof m.path !== 'string' || !m.path.startsWith('/') || m.path.startsWith(PREFIX)) return `mockup ${id}: path must start with / and not ${PREFIX}`;
    }
  }
  return null;
}

function loadMockups() {
  if (!fs.existsSync(MOCKUPS_FILE)) return { mockups: null, error: null };
  const d = readJson(MOCKUPS_FILE);
  if (!d) return { mockups: null, error: 'mockups.json is not valid JSON' };
  const problem = validateMockups(d);
  if (problem) return { mockups: null, error: problem };
  const site = d.site ? new URL(d.site).origin : null;
  const mockups = d.mockups.map(m => m.file
    ? { id: m.id, label: m.label, src: PREFIX + 'files/' + m.file.split('/').map(encodeURIComponent).join('/'), source: m.file }
    : { id: m.id, label: m.label, src: m.path, source: site + m.path });
  return { mockups: { title: d.title, site, mockups }, error: null };
}

const WIDTHS = [1440, 768, 375];
const REPLY_KINDS = ['changed', 'question', 'declined'];
const pad = n => String(n).padStart(3, '0');
const batchFile = n => path.join(SESSION_DIR, `batch-${pad(n)}.json`);
const revisionFile = n => path.join(SESSION_DIR, `revision-${pad(n)}.json`);
const now = () => new Date().toISOString();

function loadComments() {
  return readJson(COMMENTS_FILE) || { next: 1, sent: 0, applied: [], comments: [] };
}
const inFlight = db => (db.sent && !db.applied.includes(db.sent) ? db.sent : null);

function checkRevision(rev, db, n) {
  if (!rev || typeof rev !== 'object') return `revision-${pad(n)}.json is not valid JSON`;
  if (rev.batch !== n) return `revision-${pad(n)}.json: batch must be ${n}`;
  if (!Array.isArray(rev.replies)) return `revision-${pad(n)}.json: replies must be an array`;
  const want = db.comments.filter(c => c.state === 'sent').map(c => c.id);
  const seen = new Set();
  for (const r of rev.replies) {
    if (!r || !want.includes(r.id) || seen.has(r.id)) return `revision-${pad(n)}.json: reply id not in the batch or duplicated: ${r && r.id}`;
    seen.add(r.id);
    if (!REPLY_KINDS.includes(r.kind)) return `revision-${pad(n)}.json: reply ${r.id}: kind must be ${REPLY_KINDS.join(', ')}`;
    if (typeof r.text !== 'string' || !r.text.trim()) return `revision-${pad(n)}.json: reply ${r.id}: text is required`;
  }
  const missing = want.filter(id => !seen.has(id));
  return missing.length ? `revision-${pad(n)}.json: no reply for ${missing.join(', ')}` : null;
}

function applyRevision(db) {
  const n = inFlight(db);
  if (!n || !fs.existsSync(revisionFile(n))) return { db, error: null };
  const rev = readJson(revisionFile(n));
  const error = checkRevision(rev, db, n);
  if (error) return { db, error };
  const at = now();
  for (const r of rev.replies) {
    const c = db.comments.find(x => x.id === r.id);
    c.thread.push({ from: 'agent', kind: r.kind, text: r.text, at });
    c.state = 'replied';
  }
  db.applied.push(n);
  writeJsonAtomic(COMMENTS_FILE, db);
  return { db, error: null };
}

function current() {
  return applyRevision(loadComments());
}

function snapshot() {
  const { mockups, error } = loadMockups();
  const { db, error: revisionError } = current();
  const finished = readJson(FINISHED_FILE);
  const n = inFlight(db);
  const status = finished ? 'finished' : !mockups ? 'waiting-for-mockups' : n ? 'agent-working' : 'open';
  const batch = n ? { number: n, sent_at: (readJson(batchFile(n)) || {}).sent_at || null, ids: db.comments.filter(c => c.state === 'sent').map(c => c.id) } : null;
  return { status, mockups, mockups_error: error, comments: db.comments, batch, revision: db.applied.length, revision_error: revisionError, finished };
}

const nonBlank = v => typeof v === 'string' && v.trim() ? v : null;

function checkPin(p) {
  if (p === null) return null;
  if (!p || typeof p !== 'object') return 'pin must be an object or null';
  if (typeof p.selector !== 'string' || !p.selector || p.selector.length > 1000) return 'pin.selector must be a string up to 1000 characters';
  if (!Number.isFinite(p.x) || !Number.isFinite(p.y)) return 'pin.x and pin.y must be numbers';
  if (typeof p.excerpt !== 'string') return 'pin.excerpt must be a string';
  return null;
}

const MUTATIONS = {
  comment(b, db, mockups) {
    if (!mockups) return [409, { error: 'no valid mockups loaded' }];
    if (!mockups.mockups.some(m => m.id === b.mockup)) return [400, { error: 'unknown mockup' }];
    if (typeof b.loc !== 'string' || !b.loc.startsWith('/') || b.loc.length > 2048) return [400, { error: 'loc must be a path starting with /' }];
    if (!WIDTHS.includes(b.width)) return [400, { error: `width must be one of ${WIDTHS.join(', ')}` }];
    const pinError = checkPin(b.pin === undefined ? null : b.pin);
    if (pinError) return [400, { error: pinError }];
    if (!nonBlank(b.text)) return [400, { error: 'text is required' }];
    const pin = b.pin ? { selector: b.pin.selector, x: b.pin.x, y: b.pin.y, excerpt: b.pin.excerpt.slice(0, 2000) } : null;
    const at = now();
    const c = { id: 'c' + db.next++, mockup: b.mockup, loc: b.loc, width: b.width, pin, state: 'open', batches: [], thread: [{ from: 'user', text: b.text, at }], created_at: at };
    db.comments.push(c);
    return [200, { comment: c }];
  },
  edit(b, db) {
    const c = db.comments.find(x => x.id === b.id);
    if (!c) return [400, { error: 'unknown comment' }];
    if (c.state !== 'open') return [409, { error: 'only open comments can be edited' }];
    if (!nonBlank(b.text)) return [400, { error: 'text is required' }];
    c.thread[c.thread.length - 1].text = b.text;
    return [200, { comment: c }];
  },
  delete(b, db) {
    const i = db.comments.findIndex(x => x.id === b.id);
    if (i < 0) return [400, { error: 'unknown comment' }];
    if (db.comments[i].state !== 'open' || db.comments[i].batches.length) return [409, { error: 'only unsent comments can be deleted' }];
    db.comments.splice(i, 1);
    return [200, { ok: true }];
  },
  respond(b, db) {
    const c = db.comments.find(x => x.id === b.id);
    if (!c) return [400, { error: 'unknown comment' }];
    if (c.state !== 'replied') return [409, { error: 'only comments with a reply can be resolved or answered' }];
    if (b.action === 'resolve') c.state = 'resolved';
    else if (b.action === 'reply') {
      if (!nonBlank(b.text)) return [400, { error: 'text is required' }];
      c.thread.push({ from: 'user', text: b.text, at: now() });
      c.state = 'open';
    } else return [400, { error: 'action must be resolve or reply' }];
    return [200, { comment: c }];
  },
  send(b, db, mockups) {
    if (inFlight(db)) return [409, { error: 'a batch is already with the agent' }];
    const open = db.comments.filter(c => c.state === 'open');
    if (!open.length) return [409, { error: 'no open comments to send' }];
    if (!mockups) return [409, { error: 'no valid mockups loaded' }];
    const n = db.sent + 1;
    const byId = new Map(mockups.mockups.map(m => [m.id, m]));
    const sentAt = now();
    const comments = open.map(c => {
      const m = byId.get(c.mockup);
      c.state = 'sent';
      c.batches.push(n);
      return {
        id: c.id, mockup: c.mockup, mockup_label: m ? m.label : c.mockup, source: m ? m.source : null,
        page: pageRef(c.loc, mockups.site), loc: c.loc, width: c.width, pin: c.pin, thread: c.thread
      };
    });
    writeJsonAtomic(batchFile(n), { batch: n, sent_at: sentAt, site: mockups.site, comments });
    db.sent = n;
    return [200, { batch: { number: n, sent_at: sentAt, ids: open.map(c => c.id) } }];
  }
};

function pageRef(loc, site) {
  const files = PREFIX + 'files/';
  if (loc.startsWith(files)) {
    try { return decodeURIComponent(loc.slice(files.length)); } catch (e) { return loc.slice(files.length); }
  }
  return site ? site + loc : loc;
}

function handleMutation(req, res, name) {
  readJsonBody(req, res, MAX_BODY, body => {
    if (fs.existsSync(FINISHED_FILE)) return sendJson(res, 409, { error: 'the review is finished' });
    const { mockups } = loadMockups();
    const { db } = current();
    const [status, payload] = MUTATIONS[name](body, db, mockups);
    if (status === 200) {
      try { writeJsonAtomic(COMMENTS_FILE, db); } catch (e) { return sendJson(res, 500, { error: 'could not save' }); }
    }
    sendJson(res, status, payload);
  });
}

function handleFinish(req, res) {
  readJsonBody(req, res, MAX_BODY, () => {
    if (fs.existsSync(FINISHED_FILE)) return sendJson(res, 409, { error: 'the review is finished' });
    const { db } = current();
    if (inFlight(db)) return sendJson(res, 409, { error: 'a batch is still with the agent' });
    const count = st => db.comments.filter(c => c.state === st).length;
    const record = { finished_at: now(), total: db.comments.length, resolved: count('resolved'), unresolved: db.comments.filter(c => c.state !== 'resolved').map(c => c.id) };
    try { writeJsonAtomic(FINISHED_FILE, record); } catch (e) { return sendJson(res, 500, { error: 'could not save' }); }
    sendJson(res, 200, Object.assign({ ok: true }, record));
  });
}


function handleReview(req, res, url) {
  const route = url.pathname.slice(PREFIX.length);
  if (req.method === 'GET' && route === '') {
    let page;
    try { page = fs.readFileSync(PAGE_FILE, 'utf-8'); } catch (e) { return send(res, 500, 'text/plain', 'review-page.html missing'); }
    return send(res, 200, 'text/html; charset=utf-8', page, { 'Set-Cookie': app.sessionCookie(req) });
  }
  if (req.method === 'GET' && route === 'state') return sendJson(res, 200, snapshot());
  if (req.method === 'POST' && Object.hasOwn(MUTATIONS, route)) return handleMutation(req, res, route);
  if (req.method === 'POST' && route === 'finish') return handleFinish(req, res);
  if ((req.method === 'GET' || req.method === 'HEAD') && route.startsWith('files/')) return serveFile(req, res, route.slice('files/'.length));
  send(res, 404, 'text/plain', 'Not found');
}

// The site sees its own host and origin, and never the review key.
function withoutKey(pathAndQuery) {
  const u = new URL(pathAndQuery, 'http://x');
  if (!u.searchParams.has('key')) return pathAndQuery;
  u.searchParams.delete('key');
  return u.pathname + u.search + u.hash;
}

function siteHeaders(req, target) {
  const h = Object.assign({}, req.headers);
  h.host = target.host;
  h['accept-encoding'] = 'identity';
  if (h.origin) h.origin = target.origin;
  if (h.referer) {
    try { const r = new URL(h.referer); h.referer = target.origin + withoutKey(r.pathname + r.search); } catch (e) { delete h.referer; }
  }
  const kept = (h.cookie || '').split(';').map(c => c.trim()).filter(c => c && !c.startsWith(app.cookieName() + '='));
  if (kept.length) h.cookie = kept.join('; '); else delete h.cookie;
  return h;
}

function localise(location, target) {
  try {
    const u = new URL(location, target);
    return u.origin === target.origin ? u.pathname + u.search + u.hash : location;
  } catch (e) { return location; }
}

const TEXT_TYPES = /text\/html|text\/css|javascript|json|svg|xml/i;

// Absolute links to the site itself would leave the proxy and lose same-origin pinning.
function relativiseOrigin(text, target) {
  return text.split(target.origin).join('').split('//' + target.host + '/').join('/');
}

function proxy(req, res, site) {
  const target = new URL(site);
  const up = (target.protocol === 'https:' ? https : http).request({
    protocol: target.protocol, hostname: target.hostname, port: target.port, method: req.method, path: withoutKey(req.url),
    headers: siteHeaders(req, target), servername: target.hostname
  }, upRes => {
    const h = Object.assign({}, upRes.headers);
    delete h['x-frame-options'];
    delete h['content-security-policy'];
    delete h['content-security-policy-report-only'];
    if (h.location) h.location = localise(h.location, target);
    if (h['set-cookie']) h['set-cookie'] = h['set-cookie'].map(c => c.replace(/;\s*domain=[^;]*/gi, ''));
    if (!TEXT_TYPES.test(h['content-type'] || '') || h['content-encoding']) {
      res.writeHead(upRes.statusCode, h);
      return upRes.pipe(res);
    }
    const chunks = [];
    upRes.on('data', c => chunks.push(c));
    upRes.on('end', () => {
      const body = Buffer.from(relativiseOrigin(Buffer.concat(chunks).toString('utf-8'), target));
      delete h['transfer-encoding'];
      h['content-length'] = body.length;
      res.writeHead(upRes.statusCode, h);
      res.end(body);
    });
  });
  up.on('error', err => {
    if (!res.headersSent) send(res, 502, 'text/plain', `Could not reach ${target.origin}: ${err.code || err.message}`);
    else res.destroy();
  });
  req.pipe(up);
}

function proxyUpgrade(req, sock, head, site) {
  const target = new URL(site);
  const port = Number(target.port) || (target.protocol === 'https:' ? 443 : 80);
  const up = target.protocol === 'https:'
    ? tls.connect({ host: target.hostname, port, servername: target.hostname })
    : net.connect(port, target.hostname);
  const lines = [`${req.method} ${withoutKey(req.url)} HTTP/1.1`];
  for (const [k, v] of Object.entries(siteHeaders(req, target))) for (const x of [].concat(v)) lines.push(`${k}: ${x}`);
  up.write(lines.join('\r\n') + '\r\n\r\n');
  if (head && head.length) up.write(head);
  up.pipe(sock);
  sock.pipe(up);
  up.on('error', () => sock.destroy());
  sock.on('error', () => up.destroy());
}

const currentSite = () => (loadMockups().mockups || {}).site || null;

app.handle((req, res, url) => {
  const ok = app.authorized(req, url.searchParams);
  if (url.pathname === '/' && url.searchParams.has('key') && ok) {
    return send(res, 302, 'text/plain', '', { Location: PREFIX + url.search });
  }
  if (!ok) return send(res, 403, 'text/html', FORBIDDEN);
  if (url.pathname.startsWith(PREFIX)) return handleReview(req, res, url);
  const site = currentSite();
  if (site) return proxy(req, res, site);
  send(res, 404, 'text/plain', 'Not found');
});

app.server.on('upgrade', (req, sock, head) => {
  app.touch();
  const url = new URL(req.url, 'http://localhost');
  const site = currentSite();
  if (!app.authorized(req, url.searchParams) || !site || url.pathname.startsWith(PREFIX)) {
    return sock.end('HTTP/1.1 403 Forbidden\r\nConnection: close\r\nContent-Length: 0\r\n\r\n');
  }
  proxyUpgrade(req, sock, head, site);
});

app.start(PREFIX, () => ({
  project_dir: PROJECT_DIR,
  mockups_file: MOCKUPS_FILE,
  comments_file: COMMENTS_FILE,
  batch_pattern: path.join(SESSION_DIR, 'batch-NNN.json'),
  revision_pattern: path.join(SESSION_DIR, 'revision-NNN.json'),
  finished_file: FINISHED_FILE
}));
