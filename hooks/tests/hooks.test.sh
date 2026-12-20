#!/usr/bin/env bash
# Tests for the SessionStart hook and settings-hooks.jq:
#   - settings-hooks.jq   (wires the cloudagent-skill hook)
#   - cloudagent-skill.sh (loads the cloudagent skill in a workspace)
# Run: bash hooks/tests/hooks.test.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
HOOKS="$(cd "$HERE/.." && pwd)"
FILTER="$HOOKS/settings-hooks.jq"
PASS=0; FAIL=0

# ok <name> <test-expression>
ok() {
  if eval "$2"; then PASS=$((PASS+1)); echo "  ✔ $1";
  else FAIL=$((FAIL+1)); echo "  ✘ $1  [$2]"; fi
}

# --- settings-hooks.jq ------------------------------------------------------
wire() { jq --arg session_start_cmd "HH session" -f "$FILTER"; }

OUT="$(printf '{}' | wire)"
ok "adds cloudagent SessionStart cmd" 'printf "%s" "$OUT" | jq -e "[.hooks.SessionStart[].hooks[].command]|index(\"HH session\")" >/dev/null'
ok "no Stop hook wired"               'printf "%s" "$OUT" | jq -e "(.hooks.Stop // []) | length == 0" >/dev/null'
ok "no UserPromptSubmit hook wired"   'printf "%s" "$OUT" | jq -e "(.hooks.UserPromptSubmit // []) | length == 0" >/dev/null'

OUT="$(printf '{}' | wire | wire)"
ok "idempotent: no duplicate SessionStart cmds" 'test "$(printf "%s" "$OUT" | jq "[.hooks.SessionStart[].hooks[].command]|length")" -eq 1'

EXISTING='{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"other.sh"}]}]}}'
OUT="$(printf '%s' "$EXISTING" | wire)"
ok "preserves existing SessionStart hook" 'printf "%s" "$OUT" | jq -e "[.hooks.SessionStart[].hooks[].command]|index(\"other.sh\")" >/dev/null'
ok "adds ours alongside existing"         'test "$(printf "%s" "$OUT" | jq "[.hooks.SessionStart[].hooks[].command]|length")" -eq 2'

# --- cloudagent-skill.sh ----------------------------------------------------
CASKILL="$HOOKS/cloudagent-skill.sh"

# In a Cloud Agent workspace (CLOUDAGENT_API_URL set): emits SessionStart context.
OUT="$(printf '{}' | env CLOUDAGENT_API_URL=https://example bash "$CASKILL" 2>/dev/null)"
ok "cloudagent emits additionalContext" 'printf "%s" "$OUT" | jq -e ".hookSpecificOutput.additionalContext" >/dev/null'
ok "context names the cloudagent skill" 'printf "%s" "$OUT" | jq -re ".hookSpecificOutput.additionalContext" | grep -q "cloudagent"'
ok "context no longer mentions kanban"  '! (printf "%s" "$OUT" | jq -re ".hookSpecificOutput.additionalContext" | grep -qi "kanban")'
ok "cloudagent hookEventName SessionStart" 'printf "%s" "$OUT" | jq -e ".hookSpecificOutput.hookEventName==\"SessionStart\"" >/dev/null'

# Kill switch wins even inside a workspace.
OUT="$(printf '{}' | env CLOUDAGENT_API_URL=https://example CLOUDAGENT_SKILL_HOOK_DISABLE=1 bash "$CASKILL" 2>/dev/null)"
ok "cloudagent kill switch suppresses output" '[ -z "$OUT" ]'

# Outside a Cloud Agent workspace: no API URL and cloudagent not on PATH.
CABIN="$(mktemp -d)"
ln -s "$(command -v bash)" "$CABIN/bash"
ln -s "$(command -v jq)"   "$CABIN/jq"
OUT="$(printf '{}' | env -i PATH="$CABIN" CLOUDAGENT_API_URL= bash "$CASKILL" 2>/dev/null)"
ok "cloudagent outside workspace is silent" '[ -z "$OUT" ]'
rm -rf "$CABIN"

AGY_FILTER="$HOOKS/agy-hooks.jq"
agy_wire() { jq --arg session_start_cmd "HH agy-session" -f "$AGY_FILTER"; }

OUT="$(printf '{}' | agy_wire 2>/dev/null || true)"
ok "agy-hooks adds cloudagent-skill SessionStart" 'printf "%s" "$OUT" | jq -e ".[\"cloudagent-skill\"].SessionStart[0] == {type: \"command\", command: \"HH agy-session\"}" >/dev/null'

OUT="$(printf '{}' | agy_wire 2>/dev/null | agy_wire 2>/dev/null || true)"
ok "agy-hooks idempotent: single SessionStart entry" 'test "$(printf "%s" "$OUT" | jq ".[\"cloudagent-skill\"].SessionStart | length")" -eq 1'

AGY_EXISTING='{"lint-checker":{"PostToolUse":[{"matcher":"run_command","hooks":[{"type":"command","command":"lint.sh"}]}]}}'
OUT="$(printf '%s' "$AGY_EXISTING" | agy_wire 2>/dev/null || true)"
ok "agy-hooks preserves existing named hooks" 'printf "%s" "$OUT" | jq -e ".[\"lint-checker\"].PostToolUse[0].matcher == \"run_command\" and .[\"cloudagent-skill\"].SessionStart[0].command == \"HH agy-session\"" >/dev/null'

OUT="$(printf '{}' | env CLOUDAGENT_API_URL=https://example bash "$CASKILL" --format antigravity 2>/dev/null || true)"
ok "agy format emits strict injectSteps schema" 'printf "%s" "$OUT" | jq -e "(keys == [\"injectSteps\"]) and (.injectSteps | length == 1) and (.injectSteps[0] | keys == [\"systemMessage\"]) and (.injectSteps[0].systemMessage | keys == [\"systemMessage\"])" >/dev/null'
ok "agy format names the cloudagent skill" 'printf "%s" "$OUT" | jq -re ".injectSteps[0].systemMessage.systemMessage" | grep -q "cloudagent"'

OUT="$(printf '{"conversationId":"c1","hookEventName":"SessionStart"}' | env CLOUDAGENT_API_URL=https://example bash "$CASKILL" 2>/dev/null || true)"
ok "auto-detects Antigravity stdin payload" 'printf "%s" "$OUT" | jq -e "keys == [\"injectSteps\"]" >/dev/null'

OUT="$(printf '{}' | env CLOUDAGENT_API_URL=https://example CLOUDAGENT_SKILL_HOOK_DISABLE=1 bash "$CASKILL" --format antigravity 2>/dev/null || true)"
ok "agy format respects kill switch" '[ -z "$OUT" ]'

# === SUMMARY (keep last) ===
echo "Passed: $PASS  Failed: $FAIL"
[ "$FAIL" -eq 0 ]
