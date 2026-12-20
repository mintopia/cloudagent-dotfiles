#!/usr/bin/env bash
# At session start, tell the agent to load the `cloudagent` skill so Cloud Agent
# workspace conventions are always in context. Supports Claude Code and Antigravity
# SessionStart JSON contracts (explicit --format or auto-detected from stdin).
set -euo pipefail

FORMAT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --format)     FORMAT="${2:-}"; shift 2 ;;
    --antigravity) FORMAT="antigravity"; shift ;;
    --claude)     FORMAT="claude"; shift ;;
    *)            shift ;;
  esac
done

is_cloudagent_workspace() {
  command -v cloudagent >/dev/null 2>&1 || [ -n "${CLOUDAGENT_API_URL:-}" ]
}

if [ -n "${CLOUDAGENT_SKILL_HOOK_DISABLE:-}" ]; then exit 0; fi

if ! is_cloudagent_workspace; then
  exit 0
fi

# Auto-detect Antigravity from its camelCase stdin metadata when --format is unset.
if [ -z "$FORMAT" ]; then
  STDIN_JSON=""
  if [ ! -t 0 ]; then
    STDIN_JSON="$(cat || true)"
  fi
  if [ -n "$STDIN_JSON" ] && printf '%s' "$STDIN_JSON" | jq -e 'has("conversationId") or has("hookEventName")' >/dev/null 2>&1; then
    FORMAT="antigravity"
  else
    FORMAT="claude"
  fi
fi

if [ "$FORMAT" = "antigravity" ]; then
  context="You are in a Cloud Agent workspace. Before responding, read and follow the \`cloudagent\` skill (SKILL.md) to load the Cloud Agent workspace conventions. They govern how you present files and URLs to the user, expose web servers, and send notifications. Follow them for the rest of this session."
  jq -n --arg ctx "$context" \
    '{injectSteps: [{systemMessage: {systemMessage: $ctx}}]}'
else
  context="You are in a Cloud Agent workspace. Before responding, invoke the \`cloudagent\` skill (via the Skill tool) to load the Cloud Agent workspace conventions. They govern how you present files and URLs to the user, expose web servers, and send notifications. Follow them for the rest of this session."
  jq -n --arg ctx "$context" \
    '{hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: $ctx}}'
fi
