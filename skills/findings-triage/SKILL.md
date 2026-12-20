---
name: findings-triage
description: Triage a list of findings in a local browser page where the user decides Resolve or Allow per finding, picks the fix and adds notes, then collate the decisions. Use after an audit, code review, security or UX review produces findings, or when the user asks to triage, decide on or work through findings.
---

# Findings triage

A **triage** turns a findings report into decisions the user owns. Each finding gets a verdict: **Resolve** (with one chosen fix) or **Allow** (accepted as is), plus optional notes. The page is served by `visual-companion`'s triage mode; you write `findings.json`, the user decides in the browser, and you read `decisions.json` back.

## 1. Resume or start

Use the sibling `visual-companion` skill's scripts (at `../visual-companion/scripts/` relative to this skill's directory, i.e. `~/.agents/skills/visual-companion/scripts/` or `~/.claude/skills/visual-companion/scripts/`):

```bash
<visual-companion-scripts>/start-server.sh --triage --status --project-dir "$PWD"
```

If `unfinished` is not null, ask whether to resume it or start fresh; fresh adds `--new` to the launch. Then launch:

```bash
<visual-companion-scripts>/launch-persistent.sh --triage --project-dir "$PWD" --open
```

- The launch is synchronous and prints JSON; keep `url`, `session_dir`, `findings_file`, `decisions_file` and `done_file`.
- Outside Cloud Agent run it with the shell sandbox disabled (`dangerouslyDisableSandbox: true` in Claude Code; `BypassSandbox: true` in Antigravity); never in background mode (`run_in_background` or `IsDaemon`).
- In a Cloud Agent workspace the `url` is a public HTTPS forward; also run `cloudagent open-url "<url>" --title "Triage"`.

## 2. Write the findings

Write `findings_file` with the file-creation tool. The page shows "Waiting for the agent" until it is valid, and an error line naming the problem if it is not.

```json
{
  "title": "Firewall audit triage",
  "eyebrow": "ponytail-audit · as204776/firewall · 2026-11-18",
  "lede": "optional intro; a default explains Resolve/Allow",
  "verdict": "optional one-line priority call",
  "footer": "optional: what was not checked",
  "severities": [{"id": "must", "label": "Must fix"}, {"id": "should", "label": "Should fix"}, {"id": "nice", "label": "Nice to have"}],
  "findings": [{
    "id": "1",
    "severity": "must",
    "area": "Security",
    "title": "Router API keys are broadcast to anyone",
    "where": "app/Events/RouterStatusUpdated.php:17-28",
    "details": {"What this is": "…", "Problem": "…", "Fix": "…", "If we skip it": "…"},
    "options": [{"key": "a", "label": "Hide the key and use a private channel", "recommended": true}, {"key": "b", "label": "Hide the key only"}]
  }]
}
```

- `severities` are ordered most severe first; the first four get distinct colours and the first is expanded by default.
- `details` is an ordered label → text map, so it fits any review: an audit's What/Problem/Fix/Skip, a UX review's Observed/Impact/Suggestion. Backticks render as code.
- `options` are the real alternative fixes, at most one `recommended`. A single option is fine when there is one sensible fix.
- `id` is stable: decisions are keyed by it.

Done when every finding in the source report is present exactly once, each with a concrete problem and at least one option, in priority order.

Give the user the full `url` including `?key=`, in one line with the finding count. Then start a background wait (Monitor in Claude Code, or `run_command` with `WaitMsBeforeAsync: 500` in Antigravity) so the hand-back wakes you:

```bash
until [ -f "<done_file>" ]; do sleep 3; done; cat "<done_file>"
```

## 3. Revise while the user works

To fix or add findings, rewrite `findings_file` keeping existing `id`s; the open page reloads it within 3 seconds and keeps every decision whose `id` still exists. When the user answers in the terminal instead, record each decision with `curl -s -X POST -H "x-triage-key: <key>" -d '{"finding":"<id>","decision":"resolve","approach":"b","note":"…"}' <base>/decision` (the key is the `url`'s `key` parameter) so the page and the file stay the one record.

## 4. Collate

On `done_file` appearing, or the user saying they are finished:

```bash
python3 <skill-dir>/scripts/collate.py "<session_dir>" > "<session_dir>/triage.md"
```

Report in the terminal: the counts, then every entry under "Notes and non-default choices" (a note that changes the fix is the decision; it overrides the option label), then the undecided findings by id. Done when every finding is accounted for as resolve, allow or undecided, and every note is reflected in what you report.

Editing after the hand-back deletes `done_file` and reopens the triage; re-arm the wait and collate again on the next hand-back.

## 5. Hand off

Offer to turn the Resolve items into tickets with the `to-tickets` skill, passing `<session_dir>/triage.md` as the source; group findings that change the same code into one ticket. After the hand-off completes, or if the user declines, write `<session_dir>/finished.json` (`{"finished_at": "<ISO time>"}`) so the session is no longer offered for resume. Stop the server only if asked: `<visual-companion-scripts>/stop-companion.sh <session_dir>`.
