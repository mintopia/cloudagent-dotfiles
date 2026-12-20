#!/usr/bin/env bash
# Launch the visual companion so it outlives the launching shell call.
#
# Cloud Agent: runs under a detached tmux session (below). Anywhere else (e.g.
# Claude Code or Antigravity on a laptop): launches directly with the watchdog
# tied to the agent harness process, since tmux there gets killed with the sandbox.
#
# Why: server.cjs watches BRAINSTORM_OWNER_PID (the process that owns the launch)
# and self-terminates the moment that owner exits — the "owner process exited"
# death. Two things kill a naive launch: the harness reaps the whole process
# group when the shell turn ends, and the auto-resolved owner PID is the launcher
# shell, which exits straight away. This wrapper fixes both: it runs the launcher
# inside a detached tmux session (tmux reparents it, escaping the group reap) and
# pins the owner PID to that session's shell, which waits on the server and
# exits with it.
#
# Drop-in for start-companion.sh: same arguments, prints its server-started JSON
# (or an error JSON) on stdout.
#
# Usage: launch-persistent.sh --project-dir <path> [--open] [start-server flags...]
set -euo pipefail

is_cloudagent() {
  [[ -n "${CLOUDAGENT_API_URL:-}" ]] && command -v cloudagent >/dev/null 2>&1
}

is_harness_cmd() {
  local args="$1"
  [[ "$args" =~ (^|/)claude([[:space:]]|$)|claude-code|/claude/versions/|Claude\.app/|/claude-[a-z-]*/|(^|/)agy([[:space:]]|$)|[Aa]ntigravity|language_server_(macos|linux) ]]
}

find_nearest_harness_ancestor_pid() {
  local pid=$PPID args
  for _ in $(seq 1 20); do
    [[ -z "$pid" || "$pid" -le 1 ]] && return 1
    args="$(ps -o args= -p "$pid" 2>/dev/null || true)"
    if is_harness_cmd "$args"; then
      printf '%s' "$pid"; return 0
    fi
    pid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
  done
  return 1
}

if [[ "${1:-}" == "--lib-only" ]]; then
  return 0 2>/dev/null || exit 0
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR=""
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
  [[ "${args[i]}" == "--project-dir" ]] && PROJECT_DIR="${args[i+1]:-}"
done
SLUG="$(basename "${PROJECT_DIR:-visual-companion}" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9\n-' '-' | tr -s '-' | sed 's/^-//; s/-$//' | cut -c1-40 | sed 's/-$//')"
PREFIX="visual-companion"
for a in "$@"; do
  [[ "$a" == "--grill" ]] && PREFIX="grill-ui"
  [[ "$a" == "--triage" ]] && PREFIX="triage-ui"
  [[ "$a" == "--review" ]] && PREFIX="review-ui"
done
SESSION="${VC_TMUX_SESSION:-${PREFIX}-${SLUG:-project}}"
TMP="${TMPDIR:-/tmp}"
OUT="$(mktemp "$TMP/visual-companion-launch.XXXXXX")"

# Local (laptop) path: no tmux. A user's own tmux server or the harness sandbox
# both kill a tmux-launched server, so tie the watchdog to the agent harness
# process instead; if it can't be found, an empty owner disables the watchdog and
# the idle timeout / stop-companion.sh are the only shutdown.
if ! is_cloudagent || ! command -v tmux >/dev/null 2>&1; then
  BRAINSTORM_OWNER_PID_OVERRIDE="$(find_nearest_harness_ancestor_pid || true)"
  export BRAINSTORM_OWNER_PID_OVERRIDE
  RESULT="$("$SCRIPT_DIR/start-companion.sh" "$@" 2>&1 || true)"
  if grep -q '"type":"server-started"' <<<"$RESULT"; then
    grep -m1 '"type":"server-started"' <<<"$RESULT"
  else
    ERR="$(tr -d '\r"' <<<"$RESULT" | grep -m1 . || true)"
    echo "{\"error\": \"visual companion launch failed: ${ERR:-no output}. If the agent's sandbox is on, rerun this command with the sandbox disabled (it blocks listening ports and reaps processes when the command ends).\"}"
    exit 1
  fi
  exit 0
fi

# A previous run may still be waiting on its server; replace it.
tmux kill-session -t "$SESSION" 2>/dev/null || true

# Build a runner script so arg quoting survives the hand-off to tmux's shell. $$
# is the runner's own PID and the server's watchdog owner; it waits on the
# server and exits with it, so an idle-stopped server takes the session with it.
RUN="$(mktemp "$TMP/visual-companion-run.XXXXXX")"
{
  echo '#!/usr/bin/env bash'
  echo 'export BRAINSTORM_OWNER_PID_OVERRIDE=$$'
  printf '%q' "$SCRIPT_DIR/start-companion.sh"
  for a in "$@"; do printf ' %q' "$a"; done
  printf ' > %q 2>&1\n' "$OUT"
  printf 'STATE="$(sed -n %q %q | head -1)"\n' 's/.*"state_dir":"\([^"]*\)".*/\1/p' "$OUT"
  echo 'PID="$(cat "$STATE/server.pid" 2>/dev/null)"'
  echo 'while [[ -n "$PID" ]] && kill -0 "$PID" 2>/dev/null; do sleep 2; done'
} > "$RUN"
chmod +x "$RUN"

tmux new-session -d -s "$SESSION" "exec bash $(printf '%q' "$RUN")"

# Wait for the launcher to emit its result (server-started JSON, or an error).
for _ in $(seq 1 100); do
  if grep -q '"type":"server-started"\|"error"\|^Error' "$OUT" 2>/dev/null; then break; fi
  sleep 0.1
done

if grep -m1 '"type":"server-started"' "$OUT" 2>/dev/null; then
  :
else
  # start-companion.sh failed (e.g. the http-forward API). The local server may
  # still be up under tmux; surface the real error rather than a generic one.
  ERR="$(tr -d '\r' < "$OUT" | grep -m1 . || true)"
  echo "{\"error\": \"visual companion launch failed: ${ERR:-no output; see $OUT}\"}"
fi
