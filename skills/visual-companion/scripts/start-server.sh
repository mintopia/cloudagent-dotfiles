#!/usr/bin/env bash
# Start the brainstorm server and output connection info
# Usage: start-server.sh [--project-dir <path>] [--host <bind-host>] [--url-host <display-host>] [--foreground] [--background]
#
# Starts server on a random high port, outputs JSON with URL.
# Each session gets its own directory to avoid conflicts.
#
# Options:
#   --project-dir <path>  Store session files under <path>/.visual-companion/brainstorm/
#                         instead of /tmp. Files persist after server stops.
#   --host <bind-host>    Host/interface to bind (default: 127.0.0.1).
#                         Use 0.0.0.0 in remote/containerized environments.
#   --url-host <host>     Hostname shown in returned URL JSON.
#   --idle-timeout-minutes <n>  Shut down after n minutes idle (default 240 = 4h).
#   --open                Auto-open the browser on the first screen (use only
#                         after the user approves the visual companion).
#   --grill               Serve the grill UI (grill-server.cjs) with its session
#                         under <project-dir>/.grill/ instead of mockups.
#   --triage              Serve the findings triage UI (triage-server.cjs) with its
#                         session under <project-dir>/.triage/ instead of mockups.
#   --review              Serve the mockup review UI (review-server.cjs) with its
#                         session under <project-dir>/.review/ instead of mockups.
#   --status              With --grill, --triage or --review: print the newest unfinished
#                         session as JSON (resume detection) and exit without
#                         starting. --grill-status is the same.
#   --new                 With --grill, --triage or --review: start a fresh session instead
#                         of resuming the newest unfinished one.
#   --foreground          Run server in the current terminal (no backgrounding).
#   --background          Force background mode (overrides Codex auto-foreground).

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# Parse arguments
PROJECT_DIR=""
FOREGROUND="false"
FORCE_BACKGROUND="false"
BIND_HOST="127.0.0.1"
URL_HOST=""
IDLE_TIMEOUT_MINUTES=""
MODE=""
STATUS="false"
NEW_SESSION="false"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --project-dir)
      PROJECT_DIR="$2"
      shift 2
      ;;
    --host)
      BIND_HOST="$2"
      shift 2
      ;;
    --url-host)
      URL_HOST="$2"
      shift 2
      ;;
    --idle-timeout-minutes)
      IDLE_TIMEOUT_MINUTES="$2"
      shift 2
      ;;
    --grill)
      MODE="grill"
      shift
      ;;
    --triage)
      MODE="triage"
      shift
      ;;
    --review)
      MODE="review"
      shift
      ;;
    --status|--grill-status)
      STATUS="true"
      shift
      ;;
    --new)
      NEW_SESSION="true"
      shift
      ;;
    --open)
      export BRAINSTORM_OPEN=1
      shift
      ;;
    --foreground|--no-daemon)
      FOREGROUND="true"
      shift
      ;;
    --background|--daemon)
      FORCE_BACKGROUND="true"
      shift
      ;;
    *)
      echo "{\"error\": \"Unknown argument: $1\"}"
      exit 1
      ;;
  esac
done

if [[ -z "$URL_HOST" ]]; then
  if [[ "$BIND_HOST" == "127.0.0.1" || "$BIND_HOST" == "localhost" ]]; then
    URL_HOST="localhost"
  else
    URL_HOST="$BIND_HOST"
  fi
fi

if [[ -n "$IDLE_TIMEOUT_MINUTES" ]]; then
  if ! [[ "$IDLE_TIMEOUT_MINUTES" =~ ^[0-9]+$ ]] || [[ "$IDLE_TIMEOUT_MINUTES" -lt 1 ]]; then
    echo "{\"error\": \"--idle-timeout-minutes must be a positive integer\"}"
    exit 1
  fi
  export BRAINSTORM_IDLE_TIMEOUT_MS=$(( IDLE_TIMEOUT_MINUTES * 60 * 1000 ))
fi

is_windows_like_shell() {
  case "${OSTYPE:-}" in
    msys*|cygwin*|mingw*) return 0 ;;
  esac
  if [[ -n "${MSYSTEM:-}" ]]; then
    return 0
  fi
  local uname_s
  uname_s="$(uname -s 2>/dev/null || true)"
  case "$uname_s" in
    MSYS*|MINGW*|CYGWIN*) return 0 ;;
  esac
  return 1
}

# Some environments reap detached/background processes. Auto-foreground when detected.
if [[ -n "${CODEX_CI:-}" && "$FOREGROUND" != "true" && "$FORCE_BACKGROUND" != "true" ]]; then
  FOREGROUND="true"
fi

# Windows/Git Bash reaps nohup background processes. Auto-foreground when detected.
if [[ "$FOREGROUND" != "true" && "$FORCE_BACKGROUND" != "true" ]]; then
  if is_windows_like_shell; then
    FOREGROUND="true"
  fi
fi

# Session files (server.log, server-info, .last-token) embed the session key —
# keep everything this script and the server create owner-only.
umask 077

newest_unfinished_session() {
  local d
  while IFS= read -r d; do
    [[ -f "$d/finished.json" ]] || { printf '%s' "$d"; return; }
  done < <(ls -d "$1"/session-* 2>/dev/null | sort -r)
}

kill_project_servers() {
  local pf
  for pf in "$1"/session-*/state/server.pid; do
    [[ -f "$pf" && "$(cat "$pf")" =~ ^[0-9]+$ ]] && kill "$(cat "$pf")" 2>/dev/null
  done
  sleep 0.3
}

# Generate unique session directory
SESSION_ID="$$-$(date +%s)"

if [[ -n "$MODE" ]]; then
  if [[ -z "$PROJECT_DIR" ]]; then
    echo "{\"error\": \"--$MODE requires --project-dir\"}"
    exit 1
  fi
  MODE_ROOT="${PROJECT_DIR}/.${MODE}"
  SESSION_DIR="$(newest_unfinished_session "$MODE_ROOT")"
  if [[ "$STATUS" == "true" ]]; then
    if [[ -z "$SESSION_DIR" ]]; then
      echo "{\"type\":\"${MODE}-status\",\"unfinished\":null}"
    elif [[ "$MODE" == "grill" ]]; then
      ROUNDS="$(ls "$SESSION_DIR"/round-*.json 2>/dev/null | wc -l | tr -d ' ')"
      ANSWERED="$(ls "$SESSION_DIR"/answers-*.json 2>/dev/null | wc -l | tr -d ' ')"
      node -e 'console.log(JSON.stringify({type: "grill-status", unfinished: process.argv[1], rounds: +process.argv[2], answered: +process.argv[3]}))' "$SESSION_DIR" "$ROUNDS" "$ANSWERED"
    else
      node -e 'console.log(JSON.stringify({type: process.argv[2] + "-status", unfinished: process.argv[1]}))' "$SESSION_DIR" "$MODE"
    fi
    exit 0
  fi
  RESUMED="true"
  if [[ "$NEW_SESSION" == "true" || -z "$SESSION_DIR" ]]; then
    SESSION_DIR="${MODE_ROOT}/session-$(date +%Y%m%d-%H%M%S)"
    RESUMED="false"
  fi
  mkdir -p "$SESSION_DIR"
  if [[ "$MODE" == "grill" ]]; then
    [[ -f "$SESSION_DIR/decisions.md" ]] || printf '# Decision log\n' > "$SESSION_DIR/decisions.md"
  fi
  export BRAINSTORM_RESUMED="$RESUMED"
  export BRAINSTORM_PORT_FILE="${MODE_ROOT}/.last-port"
  export BRAINSTORM_TOKEN_FILE="${MODE_ROOT}/.last-token"
  BRAINSTORM_PROJECT_DIR="$(cd "$PROJECT_DIR" && pwd -P)"
  export BRAINSTORM_PROJECT_DIR
  SERVER_FILE="${MODE}-server.cjs"
elif [[ -n "$PROJECT_DIR" ]]; then
  SESSION_DIR="${PROJECT_DIR}/.visual-companion/brainstorm/${SESSION_ID}"
  # Persist the bound port and key per project so a restart reuses them and an
  # already-open browser tab reconnects to the same URL with a valid cookie.
  export BRAINSTORM_PORT_FILE="${PROJECT_DIR}/.visual-companion/brainstorm/.last-port"
  export BRAINSTORM_TOKEN_FILE="${PROJECT_DIR}/.visual-companion/brainstorm/.last-token"
else
  SESSION_DIR="/tmp/brainstorm-${SESSION_ID}"
fi

STATE_DIR="${SESSION_DIR}/state"
PID_FILE="${STATE_DIR}/server.pid"
LOG_FILE="${STATE_DIR}/server.log"
SERVER_ID_FILE="${STATE_DIR}/server-instance-id"

# Create fresh session directory with content and state peers
mkdir -p "${SESSION_DIR}/content" "$STATE_DIR"

# Keep session files out of git via the repo-local exclude (no .gitignore edit).
if [[ -n "$PROJECT_DIR" ]] && EXCLUDE="$(git -C "$PROJECT_DIR" rev-parse --git-path info/exclude 2>/dev/null)"; then
  [[ "$EXCLUDE" == /* ]] || EXCLUDE="${PROJECT_DIR}/${EXCLUDE}"
  mkdir -p "$(dirname "$EXCLUDE")"
  for pat in .grill/ .triage/ .review/ .visual-companion/; do
    grep -qxF "$pat" "$EXCLUDE" 2>/dev/null || echo "$pat" >> "$EXCLUDE"
  done
fi

SERVER_FILE="${SERVER_FILE:-server.cjs}"
SERVER_ID=""
if [[ -r /dev/urandom ]]; then
  SERVER_ID="$(od -An -N24 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n' || true)"
fi
if ! [[ "$SERVER_ID" =~ ^[A-Za-z0-9_-]{32,64}$ ]]; then
  SERVER_ID="$(printf '%08x%08x%08x%08x' "$$" "$(date +%s)" "${RANDOM:-0}" "${RANDOM:-0}")"
fi
printf '%s\n' "$SERVER_ID" > "$SERVER_ID_FILE"
chmod 600 "$SERVER_ID_FILE" 2>/dev/null || true

# Kill any existing server
if [[ -n "$MODE" ]]; then
  kill_project_servers "$MODE_ROOT"
fi
if [[ -f "$PID_FILE" ]]; then
  old_pid=$(cat "$PID_FILE")
  kill "$old_pid" 2>/dev/null
  rm -f "$PID_FILE"
fi

cd "$SCRIPT_DIR" || exit 1

# An explicit owner from the launcher wins: a detached launcher (see
# launch-persistent.sh) points the watchdog at a process that outlives this
# script, so the server survives the launching turn instead of dying with the
# ephemeral harness shell ("owner process exited").
# Set-but-empty disables the watchdog.
if [[ -n "${BRAINSTORM_OWNER_PID_OVERRIDE+x}" ]]; then
  OWNER_PID="$BRAINSTORM_OWNER_PID_OVERRIDE"
else
  # Resolve the harness PID (grandparent of this script).
  # $PPID is the ephemeral shell the harness spawned to run us — it dies
  # when this script exits. The harness itself is $PPID's parent.
  OWNER_PID="$(ps -o ppid= -p "$PPID" 2>/dev/null | tr -d ' ')"
  if [[ -z "$OWNER_PID" || "$OWNER_PID" == "1" ]]; then
    OWNER_PID="$PPID"
  fi
fi

# Windows/MSYS2: Node.js cannot see POSIX PIDs from the MSYS2 namespace.
# Passing a PID node cannot verify causes server to log owner-pid-invalid
# and self-terminate at the 60-second lifecycle check. Clear it so the
# watchdog is disabled and the idle timeout becomes the only shutdown trigger.
if is_windows_like_shell; then
  OWNER_PID=""
fi

# Foreground mode for environments that reap detached/background processes.
if [[ "$FOREGROUND" == "true" ]]; then
  env BRAINSTORM_DIR="$SESSION_DIR" BRAINSTORM_HOST="$BIND_HOST" BRAINSTORM_URL_HOST="$URL_HOST" BRAINSTORM_OWNER_PID="$OWNER_PID" node "$SERVER_FILE" "--brainstorm-server-id=$SERVER_ID" &
  SERVER_PID=$!
  echo "$SERVER_PID" > "$PID_FILE"
  wait "$SERVER_PID"
  exit $?
fi

# Start server, capturing output to log file
# Use nohup to survive shell exit; disown to remove from job table
nohup env BRAINSTORM_DIR="$SESSION_DIR" BRAINSTORM_HOST="$BIND_HOST" BRAINSTORM_URL_HOST="$URL_HOST" BRAINSTORM_OWNER_PID="$OWNER_PID" node "$SERVER_FILE" "--brainstorm-server-id=$SERVER_ID" > "$LOG_FILE" 2>&1 &
SERVER_PID=$!
disown "$SERVER_PID" 2>/dev/null
echo "$SERVER_PID" > "$PID_FILE"

# Wait for server-started message (check log file)
for _ in {1..50}; do
  if grep -q '^{"error"' "$LOG_FILE" 2>/dev/null; then
    grep -m1 '^{"error"' "$LOG_FILE"
    exit 1
  fi
  if grep -q "server-started" "$LOG_FILE" 2>/dev/null; then
    # Verify server is still alive after a short window (catches process reapers)
    alive="true"
    for _ in {1..20}; do
      if ! kill -0 "$SERVER_PID" 2>/dev/null; then
        alive="false"
        break
      fi
      sleep 0.1
    done
    if [[ "$alive" != "true" ]]; then
      echo "{\"error\": \"Server started but was killed. Retry in a persistent terminal with: $SCRIPT_DIR/start-server.sh${PROJECT_DIR:+ --project-dir $PROJECT_DIR} --host $BIND_HOST --url-host $URL_HOST --foreground\"}"
      exit 1
    fi
    grep "server-started" "$LOG_FILE" | head -1
    exit 0
  fi
  sleep 0.1
done

# Timeout - server didn't start
echo '{"error": "Server failed to start within 5 seconds"}'
exit 1
