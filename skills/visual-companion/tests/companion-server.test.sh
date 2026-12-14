#!/usr/bin/env bash
# Shared behaviour of the mode servers (companion-server.cjs), exercised through triage mode.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPTS="$(cd "$HERE/../scripts" && pwd)"
PASS=0; FAIL=0
ok() {
  if eval "$2"; then PASS=$((PASS+1)); echo "  ✔ $1";
  else FAIL=$((FAIL+1)); echo "  ✘ $1  [$2]"; fi
}

W="$(mktemp -d)"
trap 'for p in "$W"/*/.triage/session-*/state/server.pid; do [ -f "$p" ] && kill "$(cat "$p")" 2>/dev/null; done; [ -n "${OWNER:-}" ] && kill "$OWNER" 2>/dev/null; rm -rf "$W"' EXIT
code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }
start() { local p="$W/$1"; shift; mkdir -p "$p"; git -C "$p" init -q 2>/dev/null; bash "$SCRIPTS/start-server.sh" --project-dir "$p" --triage "$@"; }
alive() { kill -0 "$(cat "$1/state/server.pid")" 2>/dev/null; }

OUT="$(start plain)"
URL="$(jq -r .url <<<"$OUT")"; SDIR="$(jq -r .session_dir <<<"$OUT")"
ok "pages send no referrer"              'curl -s -D - -o /dev/null "$URL" | grep -qi "^referrer-policy: no-referrer"'
ok "plain http keeps a strict cookie"    'curl -s -D - -o /dev/null "$URL" | grep -i "^set-cookie" | grep -q "SameSite=Strict" && ! curl -s -D - -o /dev/null "$URL" | grep -i "^set-cookie" | grep -qi "partitioned"'
ok "https forwards get an embeddable cookie" 'curl -s -D - -o /dev/null -H "X-Forwarded-Proto: https" "$URL" | grep -i "^set-cookie" | grep -i "SameSite=None" | grep -i "Secure" | grep -qi "Partitioned"'
kill "$(cat "$SDIR/state/server.pid")"

sleep 30 & OWNER=$!
OUT="$(BRAINSTORM_OWNER_PID_OVERRIDE="$OWNER" BRAINSTORM_LIFECYCLE_CHECK_MS=200 start owned)"
SDIR="$(jq -r .session_dir <<<"$OUT")"
sleep 0.5
ok "server stays up while its owner lives" 'alive "$SDIR"'
kill "$OWNER"; wait "$OWNER" 2>/dev/null; OWNER=""
sleep 1
ok "server exits when its owner exits"   '! alive "$SDIR" && jq -e ".reason==\"owner-exited\"" "$SDIR/state/server-stopped" >/dev/null'

OUT="$(BRAINSTORM_IDLE_TIMEOUT_MS=2500 BRAINSTORM_LIFECYCLE_CHECK_MS=200 start idle)"
SDIR="$(jq -r .session_dir <<<"$OUT")"; BASE="http://localhost:$(jq -r .port <<<"$OUT")"
for _ in $(seq 1 14); do code "$BASE/state" >/dev/null; sleep 0.25; done; sleep 0.5
ok "requests without the key do not keep it alive" '! alive "$SDIR" && jq -e ".reason==\"idle-timeout\"" "$SDIR/state/server-stopped" >/dev/null'

OUT="$(start bad --host 192.0.2.1 2>&1 || true)"
ok "a refused bind names the sandbox"    'grep -q "sandbox" <<<"$OUT$(cat "$W"/bad/.triage/session-*/state/server.log 2>/dev/null)"'

OUT="$(BRAINSTORM_OPEN_CMD=true start remote --host 0.0.0.0 --url-host localhost --open)"
ok "a skipped browser open says why"     'jq -e ".browser | test(\"not opened\")" <<<"$OUT" >/dev/null'
kill "$(cat "$(jq -r .state_dir <<<"$OUT")/server.pid")"

pick() { node -e 'const {browserCommand}=require(process.argv[1]); const r=browserCommand("http://x", JSON.parse(process.argv[2])); console.log(r ? r.bin : "none")' "$SCRIPTS/companion-server.cjs" "$1"; }
ok "macOS opens with open"               '[ "$(pick "{\"platform\":\"darwin\",\"osRelease\":\"\",\"env\":{}}")" = open ]'
ok "Linux with a display uses xdg-open"  '[ "$(pick "{\"platform\":\"linux\",\"osRelease\":\"6.1\",\"env\":{\"DISPLAY\":\":0\"}}")" = xdg-open ]'
ok "headless Linux opens nothing"        '[ "$(pick "{\"platform\":\"linux\",\"osRelease\":\"6.1\",\"env\":{}}")" = none ]'
ok "WSL hands off to Windows"            '[ "$(pick "{\"platform\":\"linux\",\"osRelease\":\"5.15-microsoft-standard\",\"env\":{}}")" = rundll32.exe ]'

for page in grill triage review; do
  ok "$page page fetches relative URLs"   '! grep -Eq "fetch\\((\x27|\")/" "$SCRIPTS/$page-page.html"'
  ok "$page page drops the key from the address bar" 'grep -q "history.replaceState" "$SCRIPTS/$page-page.html"'
  ok "$page page explains a rejected key" 'grep -q "Session key rejected" "$SCRIPTS/$page-page.html"'
done

echo; echo "companion-server: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
