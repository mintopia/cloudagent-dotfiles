#!/usr/bin/env bash
# Tests for start-companion.sh / stop-companion.sh using a fake `cloudagent` CLI.
# Run: bash skills/visual-companion/tests/companion.test.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPTS="$(cd "$HERE/../scripts" && pwd)"
PASS=0; FAIL=0
ok() {
  if eval "$2"; then PASS=$((PASS+1)); echo "  ✔ $1";
  else FAIL=$((FAIL+1)); echo "  ✘ $1  [$2]"; fi
}

W="$(mktemp -d)"
trap 'for p in "$W"/*/.visual-companion/brainstorm/*/state/server.pid "$W"/*/.grill/*/state/server.pid; do [ -f "$p" ] && kill "$(cat "$p")" 2>/dev/null; done; rm -rf "$W"' EXIT
mkdir -p "$W/bin" "$W/My Proj_One" "$W/second"
STORE="$W/forwards.json"; echo '[]' > "$STORE"

# Fake CLI: `http-forwards list|add|remove` backed by a JSON file.
cat > "$W/bin/cloudagent" <<'FAKE'
#!/usr/bin/env bash
[[ "$1 $2" == "http-forwards list" ]] && { cat "$STORE"; exit 0; }
if [[ "$1 $2" == "http-forwards add" ]]; then
  shift 2; while [[ $# -gt 0 ]]; do case "$1" in --container) P="$2";; --hostname) H="$2";; esac; shift; done
  echo "add $H $P" >> "$STORE.log"
  F="{\"id\":\"f-$H\",\"hostname\":\"$H\",\"container_port\":$P,\"url\":\"https://$H.example.test\"}"
  jq ". + [$F]" "$STORE" > "$STORE.tmp" && mv "$STORE.tmp" "$STORE"; echo "$F"; exit 0
fi
[[ "$1 $2" == "http-forwards remove" ]] && { echo "remove $3" >> "$STORE.log"; exit 0; }
exit 1
FAKE
# tmux panes get the tmux server's environment, so the fake must carry its own STORE.
sed -i.bak "1a\\
STORE='$STORE'" "$W/bin/cloudagent" && rm -f "$W/bin/cloudagent.bak"
chmod +x "$W/bin/cloudagent"

ca() { env PATH="$W/bin:$PATH" STORE="$STORE" CLOUDAGENT_API_URL=https://x "$@"; }
adds() { grep -c '^add' "$STORE.log" 2>/dev/null || true; }
touch "$STORE.log"

P1="$W/My Proj_One"; P2="$W/second"
OUT1="$(ca bash "$SCRIPTS/start-companion.sh" --project-dir "$P1")"
URL1="$(jq -r .url <<<"$OUT1")"; PORT1="$(jq -r .port <<<"$OUT1")"
ok "creates forward grill-<cleaned dir name>" 'grep -q "^add grill-my-proj-one $PORT1\$" "$STORE.log"'
ok "url is the public forward url"             '[[ "$URL1" == https://grill-my-proj-one.example.test/?key=* ]]'

stopit() { ca bash "$SCRIPTS/stop-companion.sh" "$(dirname "$(jq -r .screen_dir <<<"$1")")"; sleep 1; }
stopit "$OUT1" >/dev/null
ok "stop does not remove the forward" '! grep -q "^remove" "$STORE.log"'

OUT1B="$(ca bash "$SCRIPTS/start-companion.sh" --project-dir "$P1")"
ok "restart reuses forward (no new add)" '[ "$(adds)" -eq 1 ]'
ok "restart keeps the same url"          '[ "$(jq -r .url <<<"$OUT1B")" = "$URL1" ]'

# Hostname fallback: forward exists on a stale port, same hostname.
jq '.[0].container_port = 1' "$STORE" > "$STORE.tmp" && mv "$STORE.tmp" "$STORE"
stopit "$OUT1B" >/dev/null
OUT1C="$(ca bash "$SCRIPTS/start-companion.sh" --project-dir "$P1")"
ok "a forward on a stale port is replaced" 'grep -q "^remove f-grill-my-proj-one\$" "$STORE.log" && [ "$(adds)" -eq 2 ] && [ "$(jq -r .url <<<"$OUT1C")" = "$URL1" ]'
jq "map(select(.container_port != 1))" "$STORE" > "$STORE.tmp" && mv "$STORE.tmp" "$STORE"

OUT2="$(ca bash "$SCRIPTS/start-companion.sh" --project-dir "$P2")"
ok "second project gets own hostname"  'grep -q "^add grill-second " "$STORE.log"'
ok "second project gets different port" '[ "$(jq -r .port <<<"$OUT2")" != "$(jq -r .port <<<"$OUT1B")" ]'
ok "both servers run independently"     'curl -fs -o /dev/null "http://localhost:$(jq -r .port <<<"$OUT2")/" || kill -0 "$(cat "$(jq -r .state_dir <<<"$OUT2")/server.pid")"'

LONG="$W/$(printf 'a%.0s' {1..80})"; mkdir -p "$LONG"
ca bash "$SCRIPTS/start-companion.sh" --project-dir "$LONG" >/dev/null
ok "long hostnames are shortened" 'grep "^add grill-a" "$STORE.log" | awk "{print length(\$2)}" | grep -qx "[0-9]\{1,50\}"'

# Grill mode goes through the same forward lifecycle.
mkdir -p "$W/gr"
OUTG="$(ca bash "$SCRIPTS/start-companion.sh" --project-dir "$W/gr" --grill)"
ok "grill mode gets its own grill-<dir> forward" 'grep -q "^add grill-gr " "$STORE.log"'
ok "grill mode returns the public url"           '[[ "$(jq -r .url <<<"$OUTG")" == https://grill-gr.example.test/?key=* ]]'
kill "$(cat "$(jq -r .state_dir <<<"$OUTG")/server.pid")" 2>/dev/null

# Outside Cloud Agent: no forward calls, plain localhost URL.
before="$(wc -l < "$STORE.log")"
mkdir -p "$W/plain"
OUTP="$(env -u CLOUDAGENT_API_URL PATH="$W/bin:$PATH" STORE="$STORE" bash "$SCRIPTS/start-companion.sh" --project-dir "$W/plain")"
ok "outside Cloud Agent: no cloudagent calls" '[ "$(wc -l < "$STORE.log")" -eq "$before" ]'
ok "outside Cloud Agent: localhost url"       '[[ "$(jq -r .url <<<"$OUTP")" == http://localhost:* ]]'
BASE="http://localhost:$(jq -r .port <<<"$OUTP")"
code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }
ok "serves the AE stylesheet"       '[ "$(code "$BASE/ae/css/applied-entropy.css")" = 200 ] && curl -sI "$BASE/ae/css/applied-entropy.css" | grep -qi "content-type: text/css"'
ok "serves the AE fonts"            '[ "$(code "$BASE/ae/fonts/RedHatText%5Bwght%5D.woff2")" = 200 ]'
ok "AE route refuses traversal"     '[ "$(code --path-as-is "$BASE/ae/../server.cjs")" != 200 ] && [ "$(code "$BASE/ae/nope.css")" = 404 ]'
ok "frame links the AE stylesheet"  'echo "<p>x</p>" > "$(jq -r .screen_dir <<<"$OUTP")/a.html" && curl -s "$BASE/?key=$(jq -r .url <<<"$OUTP" | sed "s/.*key=//")" >/dev/null; curl -s -b "brainstorm-key-$(jq -r .port <<<"$OUTP")=$(jq -r .url <<<"$OUTP" | sed "s/.*key=//")" "$BASE/" | grep -q "/ae/css/applied-entropy.css"'

# launch-persistent.sh outside Cloud Agent: no tmux, server outlives the launch.
mkdir -p "$W/laptop"
OUTL="$(env -u CLOUDAGENT_API_URL bash "$SCRIPTS/launch-persistent.sh" --project-dir "$W/laptop")"
ok "laptop launch prints server-started" '[ "$(jq -r .type <<<"$OUTL")" = server-started ]'
ok "laptop launch does not use tmux"     '! tmux has-session -t visual-companion-laptop 2>/dev/null'
sleep 1
ok "laptop server outlives the launch"   'kill -0 "$(cat "$(jq -r .state_dir <<<"$OUTL")/server.pid")"'
ok "harness detector recognises Claude and Antigravity" 'bash -c "
  source \"\$1\" --lib-only
  is_harness_cmd \"/usr/local/bin/claude --resume\" &&
  is_harness_cmd \"/Users/x/.local/bin/agy --mode auto\" &&
  is_harness_cmd \"/Applications/Antigravity.app/Contents/MacOS/Antigravity\" &&
  ! is_harness_cmd \"/bin/bash -c foo\"
" _ "$SCRIPTS/launch-persistent.sh"'

ok "WebSocket accepts an https origin"  'node -e "
  const s=require(\"net\").connect($(jq -r .port <<<"$OUTP"),\"127.0.0.1\",()=>s.write(\"GET /?key=$(jq -r .url <<<"$OUTP" | sed "s/.*key=//") HTTP/1.1\r\nHost: grill-x.example.test\r\nOrigin: https://grill-x.example.test\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n\"));
  s.on(\"data\",d=>process.exit(/^HTTP\/1.1 101/.test(String(d))?0:1));setTimeout(()=>process.exit(2),2000)"'
ok "WebSocket still refuses a foreign origin" 'node -e "
  const s=require(\"net\").connect($(jq -r .port <<<"$OUTP"),\"127.0.0.1\",()=>s.write(\"GET /?key=$(jq -r .url <<<"$OUTP" | sed "s/.*key=//") HTTP/1.1\r\nHost: grill-x.example.test\r\nOrigin: https://evil.example\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n\"));
  let d=\"\";s.on(\"data\",c=>d+=c);s.on(\"close\",()=>process.exit(/101/.test(d)?1:0));setTimeout(()=>process.exit(/101/.test(d)?1:0),1500)"'

if command -v tmux >/dev/null 2>&1; then
  mkdir -p "$W/tm"
  OUTT="$(ca bash "$SCRIPTS/launch-persistent.sh" --project-dir "$W/tm" --triage)"
  ok "cloud launch parks the server in tmux" 'tmux has-session -t triage-ui-tm 2>/dev/null'
  kill "$(cat "$(jq -r .state_dir <<<"$OUTT")/server.pid")"; sleep 3
  ok "tmux session ends when the server exits" '! tmux has-session -t triage-ui-tm 2>/dev/null'
  tmux kill-session -t triage-ui-tm 2>/dev/null
fi

echo "Passed: $PASS  Failed: $FAIL"
[ "$FAIL" -eq 0 ]
