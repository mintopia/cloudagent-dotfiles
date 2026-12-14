'use strict';
const fs = require('fs');
const path = require('path');
const { companion, readJson, writeJsonAtomic, send, sendJson, readJsonBody, FORBIDDEN } = require('./companion-server.cjs');

const app = companion('triage');
const SESSION_DIR = app.sessionDir;
const MAX_BODY = 256 * 1024;
const FINDINGS_FILE = path.join(SESSION_DIR, 'findings.json');
const DECISIONS_FILE = path.join(SESSION_DIR, 'decisions.json');
const DONE_FILE = path.join(SESSION_DIR, 'done.json');
const PAGE = fs.readFileSync(path.join(__dirname, 'triage-page.html'), 'utf-8');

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

function handleDecision(req, res) {
  readJsonBody(req, res, MAX_BODY, sub => {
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
  readJsonBody(req, res, MAX_BODY, () => {
    const { findings } = loadFindings();
    if (!findings) return sendJson(res, 409, { error: 'no valid findings loaded' });
    const all = readJson(DECISIONS_FILE) || {};
    const decided = findings.findings.filter(f => (all[String(f.id)] || {}).decision).length;
    const record = { done_at: new Date().toISOString(), decided, total: findings.findings.length };
    try { writeJsonAtomic(DONE_FILE, record); } catch (e) { return sendJson(res, 500, { error: 'could not save' }); }
    sendJson(res, 200, Object.assign({ ok: true }, record));
  });
}

app.handle((req, res, url) => {
  if (url.pathname === '/favicon.ico') return send(res, 204, 'text/plain', '');
  if (!app.authorized(req, url.searchParams)) return send(res, 403, 'text/html', FORBIDDEN);
  if (req.method === 'GET' && url.pathname === '/') return send(res, 200, 'text/html; charset=utf-8', PAGE, { 'Set-Cookie': app.sessionCookie(req) });
  if (req.method === 'GET' && url.pathname === '/state') return sendJson(res, 200, snapshot());
  if (req.method === 'POST' && url.pathname === '/decision') return handleDecision(req, res);
  if (req.method === 'POST' && url.pathname === '/done') return handleDone(req, res);
  send(res, 404, 'text/plain', 'Not found');
});

app.start('/', () => ({ findings_file: FINDINGS_FILE, decisions_file: DECISIONS_FILE, done_file: DONE_FILE }));
