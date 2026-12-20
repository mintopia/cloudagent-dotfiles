# Idempotently wire cloudagent-skill into Antigravity's ~/.gemini/config/hooks.json.
# Args: --arg session_start_cmd "<abs path to cloudagent-skill.sh --format antigravity>"

(. // {})
| .["cloudagent-skill"] = {
    SessionStart: [{type: "command", command: $session_start_cmd}]
  }
