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
trap 'for p in "$W"/*/.triage/session-*/state/server.pid; do [ -f "$p" ] && kill "$(cat "$p")" 2>/dev/null; done; rm -rf "$W"' EXIT
P="$W/proj"; mkdir -p "$P"; git -C "$P" init -q

ok "triage requires a project dir" '{ bash "$SCRIPTS/start-server.sh" --triage || true; } | grep -q "requires --project-dir"'
ok "status before any session is null" '[ "$(bash "$SCRIPTS/start-server.sh" --project-dir "$P" --triage --status | jq -r .unfinished)" = null ]'

mkdir -p "$W/bin"; printf '#!/bin/sh\necho "$1" > "%s/opened"\n' "$W" > "$W/bin/opener"; chmod +x "$W/bin/opener"
OUT="$(BRAINSTORM_OPEN_CMD="$W/bin/opener" bash "$SCRIPTS/start-server.sh" --project-dir "$P" --triage --open)"
URL="$(jq -r .url <<<"$OUT")"; PORT="$(jq -r .port <<<"$OUT")"
SDIR="$(jq -r .session_dir <<<"$OUT")"
KEY="${URL##*key=}"
BASE="http://localhost:$PORT"
code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }
post() { code -X POST -H "x-triage-key: $KEY" -H 'Content-Type: application/json' -d "$2" "$BASE$1"; }

sleep 0.3
ok "--open opens the keyed URL"          '[ "$(cat "$W/opened")" = "$URL" ]'
ok "server reports triage mode"          '[ "$(jq -r .mode <<<"$OUT")" = triage ]'
ok "session lives under .triage"         '[[ "$SDIR" == "$P/.triage/session-"* ]]'
ok "start JSON names findings and decisions files" '[ "$(jq -r .findings_file <<<"$OUT")" = "$SDIR/findings.json" ] && [ "$(jq -r .decisions_file <<<"$OUT")" = "$SDIR/decisions.json" ]'
ok "serves the AE stylesheet"       '[ "$(code "$BASE/ae/css/applied-entropy.css")" = 200 ] && curl -sI "$BASE/ae/css/applied-entropy.css" | grep -qi "content-type: text/css"'
ok "serves the AE fonts"            '[ "$(code "$BASE/ae/fonts/RedHatText%5Bwght%5D.woff2")" = 200 ]'
ok "AE route refuses traversal"     '[ "$(code --path-as-is "$BASE/ae/../server.cjs")" != 200 ] && [ "$(code "$BASE/ae/nope.css")" = 404 ]'
ok "state before findings says waiting"  '[ "$(curl -s "$BASE/state?key=$KEY" | jq -r .status)" = waiting-for-findings ]'

cat > "$SDIR/findings.json" <<'JSON'
{"title":"Demo audit","severities":[{"id":"must","label":"Must fix"},{"id":"nice","label":"Nice to have"}],
 "findings":[
  {"id":"1","severity":"must","area":"Security","title":"Key leak","where":"app/x.php:1",
   "details":{"Problem":"Leaks `key`","Fix":"Hide it"},
   "options":[{"key":"a","label":"Hide it","recommended":true},{"key":"b","label":"Rotate it"}]},
  {"id":"2","severity":"nice","title":"Dead code","details":{"Problem":"Unused"},"options":[{"key":"a","label":"Delete"}]}]}
JSON

ok "page renders with the key"           '[ "$(code "$BASE/?key=$KEY")" = 200 ]'
ok "page rejected without the key"       '[ "$(code "$BASE/")" = 403 ]'
ok "page rejected with a wrong key"      '[ "$(code "$BASE/?key=nope")" = 403 ]'
ok "state rejected without the key"      '[ "$(code "$BASE/state")" = 403 ]'
ok "decision rejected without the key"   '[ "$(code -X POST -d "{}" "$BASE/decision")" = 403 ]'
ok "page script is valid JavaScript"     'curl -s "$BASE/?key=$KEY" | sed -n "/^<script>\$/,/^<\/script>/p" | sed "1d;\$d" > "$W/page.js" && node --check "$W/page.js"'
ok "page has no remote script dependency" '! curl -s "$BASE/?key=$KEY" | grep -q "<script src="'
ok "state carries findings, no decisions" '[ "$(curl -s "$BASE/state?key=$KEY" | jq -r "(.findings.findings|length|tostring) + .status + (.decisions|length|tostring)")" = "2open0" ]'

ok "resolve with an approach saves"      '[ "$(post /decision "{\"finding\":\"1\",\"decision\":\"resolve\",\"approach\":\"b\",\"note\":\"rotate too\"}")" = 200 ]'
ok "decisions file has the expected shape" 'jq -e ".[\"1\"] | .decision==\"resolve\" and .approach==\"b\" and .note==\"rotate too\" and (.updated_at|type)==\"string\"" "$SDIR/decisions.json" >/dev/null'
ok "allow drops the approach"            '[ "$(post /decision "{\"finding\":\"2\",\"decision\":\"allow\",\"approach\":\"a\"}")" = 200 ] && jq -e ".[\"2\"].decision==\"allow\" and (.[\"2\"]|has(\"approach\")|not)" "$SDIR/decisions.json" >/dev/null'
ok "a note alone keeps the decision"     '[ "$(post /decision "{\"finding\":\"1\",\"note\":\"changed\"}")" = 200 ] && jq -e ".[\"1\"].decision==\"resolve\" and .[\"1\"].note==\"changed\"" "$SDIR/decisions.json" >/dev/null'
ok "clearing the decision keeps the note" '[ "$(post /decision "{\"finding\":\"1\",\"decision\":null}")" = 200 ] && jq -e "(.[\"1\"]|has(\"decision\")|not) and .[\"1\"].note==\"changed\"" "$SDIR/decisions.json" >/dev/null'
ok "unknown finding is rejected"         '[ "$(post /decision "{\"finding\":\"9\",\"decision\":\"allow\"}")" = 400 ]'
ok "unknown approach is rejected"        '[ "$(post /decision "{\"finding\":\"1\",\"decision\":\"resolve\",\"approach\":\"z\"}")" = 400 ]'
ok "unknown decision is rejected"        '[ "$(post /decision "{\"finding\":\"1\",\"decision\":\"maybe\"}")" = 400 ]'
ok "invalid JSON is rejected"            '[ "$(post /decision "nope")" = 400 ]'
ok "oversized decision gets 413"        '[ "$(head -c 300000 /dev/zero | tr "\0" a | curl -s -o /dev/null -w "%{http_code}" -X POST -H "x-triage-key: $KEY" --data-binary @- "$BASE/decision")" = 413 ]'
ok "resolve without approach picks the recommended one" '[ "$(post /decision "{\"finding\":\"1\",\"decision\":\"resolve\"}")" = 200 ] && [ "$(jq -r ".[\"1\"].approach" "$SDIR/decisions.json")" = a ]'
ok "state reflects saved decisions"      '[ "$(curl -s "$BASE/state?key=$KEY" | jq -r ".decisions[\"1\"].decision")" = resolve ]'

ok "done records the hand-back"          '[ "$(post /done "{}")" = 200 ] && jq -e "(.done_at|type)==\"string\" and .decided==2 and .total==2" "$SDIR/done.json" >/dev/null'
ok "state moves to agent-working"        '[ "$(curl -s "$BASE/state?key=$KEY" | jq -r .status)" = agent-working ]'
ok "editing after done reopens"          '[ "$(post /decision "{\"finding\":\"2\",\"note\":\"later\"}")" = 200 ] && [ ! -e "$SDIR/done.json" ] && [ "$(curl -s "$BASE/state?key=$KEY" | jq -r .status)" = open ]'

ok "session files are git-excluded"      'grep -qxF ".triage/" "$P/.git/info/exclude"'
ok "status names the unfinished session" '[ "$(bash "$SCRIPTS/start-server.sh" --project-dir "$P" --triage --status | jq -r .unfinished)" = "$SDIR" ]'

kill "$(cat "$SDIR/state/server.pid")"; sleep 1
OUT2="$(bash "$SCRIPTS/start-server.sh" --project-dir "$P" --triage)"
ok "restart keeps port and key"          '[ "$(jq -r .url <<<"$OUT2")" = "$URL" ]'
ok "restart resumes the session"         '[ "$(jq -r .session_dir <<<"$OUT2")" = "$SDIR" ] && [ "$(jq -r .resumed <<<"$OUT2")" = true ]'
ok "restart keeps the decisions"         '[ "$(curl -s "$BASE/state?key=$KEY" | jq -r ".decisions[\"2\"].note")" = later ]'

echo '{}' > "$SDIR/finished.json"
ok "finished session is not offered"     '[ "$(bash "$SCRIPTS/start-server.sh" --project-dir "$P" --triage --status | jq -r .unfinished)" = null ]'
kill "$(cat "$SDIR/state/server.pid")"; sleep 0.5
OUT3="$(bash "$SCRIPTS/start-server.sh" --project-dir "$P" --triage --new)"
ok "a new session gets its own folder"   '[ "$(jq -r .session_dir <<<"$OUT3")" != "$SDIR" ]'

echo; echo "triage: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
