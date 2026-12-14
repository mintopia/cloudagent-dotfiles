#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPTS="$(cd "$HERE/../scripts" && pwd)"
PASS=0; FAIL=0
ok() {
  if eval "$2"; then PASS=$((PASS+1)); echo "  ✔ $1";
  else FAIL=$((FAIL+1)); echo "  ✘ $1  [$2]"; fi
}

W="$(mktemp -d)"
trap 'for p in "$W"/*/.review/session-*/state/server.pid; do [ -f "$p" ] && kill "$(cat "$p")" 2>/dev/null; done; [ -n "${UP_PID:-}" ] && kill "$UP_PID" 2>/dev/null; rm -rf "$W"' EXIT
P="$W/proj"; mkdir -p "$P/docs/mockups/keys" "$P/.secret"; git -C "$P" init -q
printf '<!DOCTYPE html><title>List</title><main><button id="add">Add key</button></main>\n' > "$P/docs/mockups/keys/list.html"
printf 'body{}\n' > "$P/docs/mockups/keys/style.css"
echo 'TOKEN=x' > "$P/.secret/env"

ok "review requires a project dir" '{ bash "$SCRIPTS/start-server.sh" --review || true; } | grep -q "requires --project-dir"'
ok "status before any review is null" '[ "$(bash "$SCRIPTS/start-server.sh" --project-dir "$P" --review --status | jq -r "[.type, .unfinished] | join(\" \")")" = "review-status " ]'

OUT="$(bash "$SCRIPTS/start-server.sh" --project-dir "$P" --review)"
URL="$(jq -r .url <<<"$OUT")"; PORT="$(jq -r .port <<<"$OUT")"
SDIR="$(jq -r .session_dir <<<"$OUT")"
KEY="${URL##*key=}"
BASE="http://localhost:$PORT"
R="$BASE/__review"
JAR="$W/jar"
code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }
post() { code -X POST -H 'Content-Type: application/json' -d "$2" "$R/$1?key=$KEY"; }
postj() { curl -s -X POST -H 'Content-Type: application/json' -d "$2" "$R/$1?key=$KEY"; }
state() { curl -s "$R/state?key=$KEY"; }

ok "server reports review mode"          '[ "$(jq -r .mode <<<"$OUT")" = review ]'
ok "page URL is under /__review/"        '[[ "$URL" == "$BASE/__review/?key="* ]]'
ok "session lives under .review"         '[[ "$SDIR" == "$P/.review/session-"* ]]'
ok "session files are git-excluded"      'grep -qxF ".review/" "$P/.git/info/exclude"'
ok "page rejected without the key"       '[ "$(code "$R/")" = 403 ]'
ok "page rejected with a wrong key"      '[ "$(code "$R/?key=nope")" = 403 ]'
ok "page renders with the key"           '[ "$(code -c "$JAR" "$R/?key=$KEY")" = 200 ]'
ok "cookie then authorises state"        '[ "$(code -b "$JAR" "$R/state")" = 200 ]'
ok "root with the key redirects to the page" '[ "$(curl -s -o /dev/null -w "%{http_code} %{redirect_url}" "$BASE/?key=$KEY")" = "302 $R/?key=$KEY" ]'
ok "page script is valid JavaScript"     'curl -s -b "$JAR" "$R/" | sed -n "/^<script>\$/,/^<\/script>/p" | sed "1d;\$d" > "$W/page.js" && node --check "$W/page.js"'
ok "page has no remote script dependency" '! curl -s -b "$JAR" "$R/" | grep -q "<script src="'
ok "serves the AE stylesheet"            '[ "$(code "$BASE/ae/css/applied-entropy.css")" = 200 ]'
ok "state before mockups says waiting"   '[ "$(state | jq -r .status)" = waiting-for-mockups ]'

ok "file route needs the key"            '[ "$(code "$R/files/docs/mockups/keys/list.html")" = 403 ]'
ok "serves a project file as HTML"       '[ "$(code "$R/files/docs/mockups/keys/list.html?key=$KEY")" = 200 ] && curl -sI "$R/files/docs/mockups/keys/list.html?key=$KEY" | grep -qi "content-type: text/html"'
ok "serves sibling assets"               'curl -sI "$R/files/docs/mockups/keys/style.css?key=$KEY" | grep -qi "content-type: text/css"'
ok "file route refuses traversal"        '[ "$(code --path-as-is "$R/files/../../etc/passwd?key=$KEY")" = 404 ] && [ "$(code "$R/files/%2e%2e/%2e%2e/etc/passwd?key=$KEY")" = 404 ]'
ok "file route refuses dot folders"      '[ "$(code "$R/files/.secret/env?key=$KEY")" = 404 ] && [ "$(code "$R/files/.git/config?key=$KEY")" = 404 ]'
ok "file route refuses symlinks out"     'ln -s /etc "$P/docs/etc" && [ "$(code "$R/files/docs/etc/hosts?key=$KEY")" = 404 ]'
ok "file route refuses symlinks into dot folders" 'ln -s ../.secret "$P/docs/sec" && [ "$(code "$R/files/docs/sec/env?key=$KEY")" = 404 ]'
ok "oversized bodies get 413"            '[ "$(head -c 300000 /dev/zero | tr "\0" a | curl -s -o /dev/null -w "%{http_code}" -X POST --data-binary @- "$R/comment?key=$KEY")" = 413 ]'

echo '{nope' > "$SDIR/mockups.json"
ok "invalid mockups JSON is reported"    '[ "$(state | jq -r "[.status, .mockups_error] | join(\" \")")" = "waiting-for-mockups mockups.json is not valid JSON" ]'
echo '{"title":"Keys","mockups":[{"id":"a","label":"A","path":"/x"}]}' > "$SDIR/mockups.json"
ok "a site path without a site is rejected" 'state | jq -e ".mockups_error | test(\"site\")" >/dev/null'
echo '{"title":"Keys","mockups":[{"id":"a","label":"A","file":"docs/missing.html"}]}' > "$SDIR/mockups.json"
ok "a missing file is rejected"          'state | jq -e ".mockups_error | test(\"docs/missing.html\")" >/dev/null'
echo '{"title":"Keys","mockups":[{"id":"a","label":"A","file":"docs/mockups/keys/list.html"},{"id":"a","label":"B","file":"docs/mockups/keys/list.html"}]}' > "$SDIR/mockups.json"
ok "duplicate mockup ids are rejected"   'state | jq -e ".mockups_error | test(\"duplicated\")" >/dev/null'
echo '{"title":"Keys","mockups":[{"id":"list","label":"List","file":"docs/mockups/keys/list.html"}]}' > "$SDIR/mockups.json"
ok "valid mockups open the review"       '[ "$(state | jq -r .status)" = open ]'
ok "file mockups get a same-origin src"  '[ "$(state | jq -r ".mockups.mockups[0] | .src + \" \" + .source")" = "/__review/files/docs/mockups/keys/list.html docs/mockups/keys/list.html" ]'

PIN='{"selector":"main > button#add","x":4,"y":6,"excerpt":"<button id=\"add\">Add key</button>"}'
LOC='/__review/files/docs/mockups/keys/list.html#edit'
ok "comment rejected without the key"    '[ "$(code -X POST -d "{}" "$R/comment")" = 403 ]'
ok "pinned comment is created open"      'postj comment "{\"mockup\":\"list\",\"loc\":\"$LOC\",\"width\":1440,\"pin\":$PIN,\"text\":\"Too tall\"}" | jq -e ".comment | .id==\"c1\" and .state==\"open\" and .pin.x==4 and .thread[0].from==\"user\" and .thread[0].text==\"Too tall\" and .batches==[]" >/dev/null'
ok "unpinned comment is allowed"         '[ "$(post comment "{\"mockup\":\"list\",\"loc\":\"$LOC\",\"width\":375,\"pin\":null,\"text\":\"Cramped\"}")" = 200 ]'
ok "unknown mockup is rejected"          '[ "$(post comment "{\"mockup\":\"zz\",\"loc\":\"$LOC\",\"width\":1440,\"pin\":null,\"text\":\"x\"}")" = 400 ]'
ok "unknown width is rejected"           '[ "$(post comment "{\"mockup\":\"list\",\"loc\":\"$LOC\",\"width\":1000,\"pin\":null,\"text\":\"x\"}")" = 400 ]'
ok "empty text is rejected"              '[ "$(post comment "{\"mockup\":\"list\",\"loc\":\"$LOC\",\"width\":1440,\"pin\":null,\"text\":\"  \"}")" = 400 ]'
ok "malformed pin is rejected"           '[ "$(post comment "{\"mockup\":\"list\",\"loc\":\"$LOC\",\"width\":1440,\"pin\":{\"x\":1},\"text\":\"x\"}")" = 400 ]'
ok "edit replaces the open text"         '[ "$(post edit "{\"id\":\"c1\",\"text\":\"Header too tall\"}")" = 200 ] && [ "$(state | jq -r ".comments[0].thread[0].text")" = "Header too tall" ]'
ok "unsent comment can be deleted"       '[ "$(post comment "{\"mockup\":\"list\",\"loc\":\"$LOC\",\"width\":768,\"pin\":null,\"text\":\"oops\"}")" = 200 ] && [ "$(post delete "{\"id\":\"c3\"}")" = 200 ] && [ "$(state | jq -r "[.comments[].id] | join(\",\")")" = "c1,c2" ]'
ok "ids are never reused after delete"   '[ "$(postj comment "{\"mockup\":\"list\",\"loc\":\"$LOC\",\"width\":768,\"pin\":null,\"text\":\"again\"}" | jq -r .comment.id)" = c4 ] && [ "$(post delete "{\"id\":\"c4\"}")" = 200 ]'

ok "send writes the first batch"         '[ "$(post send "{}")" = 200 ] && jq -e ".batch==1 and (.comments|length)==2 and .comments[0].source==\"docs/mockups/keys/list.html\" and .comments[0].mockup_label==\"List\" and .comments[0].pin.selector==\"main > button#add\"" "$SDIR/batch-001.json" >/dev/null'
ok "sent comments are with Claude"       '[ "$(state | jq -r "[.status, .batch.number, (.comments|map(.state)|join(\",\"))] | join(\" \")")" = "agent-working 1 sent,sent" ]'
ok "a second send waits for the revision" '[ "$(post send "{}")" = 409 ]'
ok "sent comments cannot be edited or deleted" '[ "$(post edit "{\"id\":\"c1\",\"text\":\"x\"}")" = 409 ] && [ "$(post delete "{\"id\":\"c1\"}")" = 409 ]'
ok "new comments queue while Claude works" '[ "$(post comment "{\"mockup\":\"list\",\"loc\":\"$LOC\",\"width\":1440,\"pin\":null,\"text\":\"Icon button\"}")" = 200 ] && [ "$(state | jq -r ".comments[2] | .id + .state")" = c5open ]'

echo '{"batch":1,"replies":[{"id":"c1","kind":"changed","text":"Cut padding"}]}' > "$SDIR/revision-001.json"
ok "a revision missing a reply is reported" 'state | jq -e "(.revision_error|test(\"c2\")) and .revision==0 and .batch.number==1" >/dev/null'
echo '{"batch":1,"replies":[{"id":"c1","kind":"changed","text":"Cut padding"},{"id":"c2","kind":"maybe","text":"?"}]}' > "$SDIR/revision-001.json"
ok "an unknown reply kind is reported"   'state | jq -e ".revision_error|test(\"kind\")" >/dev/null'
echo '{"batch":1,"replies":[{"id":"c1","kind":"changed","text":"Cut padding"},{"id":"c2","kind":"question","text":"Which breakpoint?"}]}' > "$SDIR/revision-001.json"
ok "a valid revision is applied"         'state | jq -e ".revision==1 and .batch==null and .revision_error==null and .status==\"open\" and .comments[0].state==\"replied\" and .comments[0].thread[1].from==\"claude\" and .comments[0].thread[1].kind==\"changed\" and .comments[1].thread[1].text==\"Which breakpoint?\"" >/dev/null'
ok "applying is idempotent"              '[ "$(state | jq ".comments[0].thread|length")" = 2 ]'
ok "resolve only applies to replies"     '[ "$(post respond "{\"id\":\"c5\",\"action\":\"resolve\"}")" = 409 ]'
ok "resolve closes a replied comment"    '[ "$(post respond "{\"id\":\"c1\",\"action\":\"resolve\"}")" = 200 ] && [ "$(state | jq -r ".comments[0].state")" = resolved ]'
ok "reply needs text"                    '[ "$(post respond "{\"id\":\"c2\",\"action\":\"reply\",\"text\":\"\"}")" = 400 ]'
ok "reply reopens into the next batch"   '[ "$(post respond "{\"id\":\"c2\",\"action\":\"reply\",\"text\":\"768 and below\"}")" = 200 ] && [ "$(state | jq -r ".comments[1] | .state + \" \" + .thread[2].text")" = "open 768 and below" ]'
ok "reopened comment cannot be deleted"  '[ "$(post delete "{\"id\":\"c2\"}")" = 409 ]'
ok "second batch carries reopened and new" '[ "$(post send "{}")" = 200 ] && [ "$(jq -r "[.batch, (.comments|map(.id)|join(\",\"))] | join(\" \")" "$SDIR/batch-002.json")" = "2 c2,c5" ] && [ "$(state | jq -c ".comments[1].batches")" = "[1,2]" ]'
echo '{"batch":2,"replies":[{"id":"c2","kind":"changed","text":"Stacked under 768"},{"id":"c5","kind":"declined","text":"Text is clearer here"}]}' > "$SDIR/revision-002.json"
ok "second revision applies"             '[ "$(state | jq -r "[.revision, (.comments|map(.state)|join(\",\"))] | join(\" \")")" = "2 resolved,replied,replied" ]'
ok "nothing open means nothing to send"  '[ "$(post send "{}")" = 409 ]'
ok "finish waits for a batch with Claude" '[ "$(post comment "{\"mockup\":\"list\",\"loc\":\"$LOC\",\"width\":1440,\"pin\":null,\"text\":\"Spacing\"}")" = 200 ] && [ "$(post send "{}")" = 200 ] && [ "$(post finish "{}")" = 409 ] && [ ! -f "$SDIR/finished.json" ]'
echo '{"batch":3,"replies":[{"id":"c6","kind":"changed","text":"Done"}]}' > "$SDIR/revision-003.json"

ok "status names the unfinished review"  '[ "$(bash "$SCRIPTS/start-server.sh" --project-dir "$P" --review --status | jq -r .unfinished)" = "$SDIR" ]'
kill "$(cat "$SDIR/state/server.pid")"; sleep 1
OUT2="$(bash "$SCRIPTS/start-server.sh" --project-dir "$P" --review)"
ok "restart keeps port, key and session" '[ "$(jq -r .url <<<"$OUT2")" = "$URL" ] && [ "$(jq -r .session_dir <<<"$OUT2")" = "$SDIR" ] && [ "$(jq -r .resumed <<<"$OUT2")" = true ]'
ok "restart keeps the comments"          '[ "$(state | jq -r "[.revision, (.comments|length)] | join(\" \")")" = "3 4" ]'

ok "finish records the end"              'postj finish "{}" | jq -e ".ok and .total==4 and .resolved==1" >/dev/null && [ -f "$SDIR/finished.json" ] && [ "$(state | jq -r .status)" = finished ]'
ok "a finished review is read-only"      '[ "$(post comment "{\"mockup\":\"list\",\"loc\":\"$LOC\",\"width\":1440,\"pin\":null,\"text\":\"late\"}")" = 409 ] && [ "$(post respond "{\"id\":\"c2\",\"action\":\"resolve\"}")" = 409 ]'
ok "finishing twice keeps the first record" 'F1="$(cat "$SDIR/finished.json")" && [ "$(post finish "{}")" = 409 ] && [ "$(cat "$SDIR/finished.json")" = "$F1" ]'
ok "finished review is not offered"      '[ "$(bash "$SCRIPTS/start-server.sh" --project-dir "$P" --review --status | jq -r .unfinished)" = null ]'

# Proxy: a stub site that echoes what it receives.
cat > "$W/up.cjs" <<'JS'
const http = require('http');
const s = http.createServer((req, res) => {
  let body = '';
  req.on('data', c => body += c).on('end', () => {
    if (req.url === '/') {
      res.writeHead(200, { 'Content-Type': 'text/html', 'X-Frame-Options': 'DENY', 'Content-Security-Policy': "frame-ancestors 'none'; script-src 'self'", 'Set-Cookie': 'sid=1; Domain=127.0.0.1; Path=/; HttpOnly' });
      return res.end('<!DOCTYPE html><title>Site</title><h1>Home</h1>');
    }
    if (req.url === '/abs') { res.writeHead(200, { 'Content-Type': 'text/html' }); return res.end(`<script src="http://127.0.0.1:${s.address().port}/app.js"></script><a href="//127.0.0.1:${s.address().port}/x">x</a><a href="https://other.example/">o</a>`); }
    if (req.url === '/redir') { res.writeHead(302, { Location: `http://127.0.0.1:${s.address().port}/target?a=1` }); return res.end(); }
    res.writeHead(200, { 'Content-Type': 'application/octet-stream' });
    res.end(JSON.stringify({ method: req.method, url: req.url, host: req.headers.host, origin: req.headers.origin || null, cookie: req.headers.cookie || '', referer: req.headers.referer || null, body }));
  });
});
s.on('upgrade', (req, sock) => {
  sock.write('HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n');
  sock.write('hello ' + req.url + ' ' + req.headers.host);
  sock.end();
});
s.listen(0, '127.0.0.1', () => console.log(s.address().port));
JS
node "$W/up.cjs" > "$W/up.port" & UP_PID=$!
for _ in $(seq 1 50); do [ -s "$W/up.port" ] && break; sleep 0.1; done
UP="$(cat "$W/up.port")"
kill "$(cat "$SDIR/state/server.pid")"; sleep 0.5
OUT4="$(bash "$SCRIPTS/start-server.sh" --project-dir "$P" --review --new)"
S2="$(jq -r .session_dir <<<"$OUT4")"
echo "{\"title\":\"Site\",\"site\":\"http://127.0.0.1:$UP/\",\"mockups\":[{\"id\":\"home\",\"label\":\"Home\",\"path\":\"/\"},{\"id\":\"list\",\"label\":\"List\",\"file\":\"docs/mockups/keys/list.html\"}]}" > "$S2/mockups.json"
ok "site mockups get a proxied src"      '[ "$(state | jq -r "[.status, .mockups.site, .mockups.mockups[0].src, .mockups.mockups[0].source] | join(\" \")")" = "open http://127.0.0.1:$UP / http://127.0.0.1:$UP/" ]'
ok "proxy needs the key"                 '[ "$(code "$BASE/echo")" = 403 ]'
ok "proxy forwards with the cookie"      'curl -s -b "$JAR" "$BASE/echo?x=1" | jq -e ".url==\"/echo?x=1\" and .host==\"127.0.0.1:$UP\"" >/dev/null'
ok "proxy keeps the review key from the site" 'curl -s -b "$JAR" -b "theirs=2" "$BASE/echo" | jq -e "(.cookie|test(\"review-key\")|not) and (.cookie|test(\"theirs=2\"))" >/dev/null'
ok "proxy strips the key from the URL"   'curl -s -b "$JAR" "$BASE/echo?key=$KEY&x=1" | jq -e ".url==\"/echo?x=1\"" >/dev/null'
ok "proxy strips the key from the referer" 'curl -s -b "$JAR" -H "Referer: $R/?key=$KEY" "$BASE/echo" | jq -e "(.referer|test(\"key\")|not) and .referer==\"http://127.0.0.1:$UP/__review/\"" >/dev/null'
ok "proxy rewrites the origin header"    'curl -s -b "$JAR" -H "Origin: $BASE" "$BASE/echo" | jq -e ".origin==\"http://127.0.0.1:$UP\"" >/dev/null'
ok "proxy forwards POST bodies"          'curl -s -b "$JAR" -X POST -d "a=b" "$BASE/form" | jq -e ".method==\"POST\" and .body==\"a=b\"" >/dev/null'
curl -s -D "$W/h" -o "$W/b" -b "$JAR" "$BASE/"
ok "site root is proxied, not the page"  'grep -q "<h1>Home</h1>" "$W/b"'
ok "frame-blocking headers are stripped" '! grep -qi "x-frame-options\|content-security-policy" "$W/h"'
ok "site cookies lose their domain"      'grep -i "^set-cookie: sid=1" "$W/h" | grep -vqi "domain="'
ok "site redirects stay on the proxy"    '[ "$(curl -s -o /dev/null -w "%{redirect_url}" -b "$JAR" "$BASE/redir")" = "$BASE/target?a=1" ]'
ok "own-origin links are made relative"  '[ "$(curl -s -b "$JAR" -H "Accept-Encoding: gzip" "$BASE/abs")" = "<script src=\"/app.js\"></script><a href=\"/x\">x</a><a href=\"https://other.example/\">o</a>" ]'
ok "websocket upgrades are proxied"      'node -e "
  const s=require(\"net\").connect($PORT,\"127.0.0.1\",()=>s.write(\"GET /hmr HTTP/1.1\r\nHost: localhost\r\nCookie: $(grep review-key "$JAR" | awk "{print \$6\"=\"\$7}")\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n\"));
  let d=\"\";s.on(\"data\",c=>d+=c);s.on(\"close\",()=>process.exit(/101/.test(d)&&d.includes(\"hello /hmr 127.0.0.1:$UP\")?0:1));setTimeout(()=>process.exit(2),3000)"'
ok "websocket upgrades need the key"     'node -e "
  const s=require(\"net\").connect($PORT,\"127.0.0.1\",()=>s.write(\"GET /hmr HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n\"));
  let d=\"\";s.on(\"data\",c=>d+=c);s.on(\"close\",()=>process.exit(/403/.test(d)&&!d.includes(\"hello\")?0:1));setTimeout(()=>process.exit(2),3000)"'
ok "review routes are not proxied"       '[ "$(curl -s -b "$JAR" "$R/state" | jq -r .status)" = open ]'
kill "$UP_PID"; wait "$UP_PID" 2>/dev/null; UP_PID=""
ok "a down site gives 502"               '[ "$(code -b "$JAR" "$BASE/echo")" = 502 ]'

echo; echo "review: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
