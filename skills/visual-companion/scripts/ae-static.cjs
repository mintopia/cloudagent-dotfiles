// Applied Entropy brand assets under /ae/, public so even the key-required page is branded.
const fs = require('fs');
const path = require('path');

const ROOT = path.join(__dirname, 'ae');
const TYPES = { '.css': 'text/css; charset=utf-8', '.woff2': 'font/woff2', '.svg': 'image/svg+xml', '.txt': 'text/plain; charset=utf-8' };
const FILES = new Map();
(function walk(dir) {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) walk(p);
    else if (TYPES[path.extname(p)]) FILES.set('/ae/' + path.relative(ROOT, p).split(path.sep).join('/'), p);
  }
})(ROOT);

function serveAe(pathname, res) {
  if (!pathname.startsWith('/ae/')) return false;
  let file;
  try { file = FILES.get(decodeURIComponent(pathname)); } catch (e) {}
  if (!file) { res.writeHead(404, { 'Content-Type': 'text/plain' }); res.end('Not found'); return true; }
  res.writeHead(200, { 'Content-Type': TYPES[path.extname(file)], 'Cache-Control': 'public, max-age=86400' });
  res.end(fs.readFileSync(file));
  return true;
}

module.exports = { serveAe };
