# Decision: Support Antigravity alongside Claude Code

Status: accepted
Date: 2026-12-17

## Context

This repository holds the shared skills, rules, MCP setup, hooks and installer for workspaces (ADR 0024), originally built for Claude Code. Using Antigravity (`agy` CLI / App / IDE) on the same machines requires local skills, shared rules, `jcodemunch-mcp`, the Cloud Agent `SessionStart` hook, and helper scripts (`visual-companion`, `pickup`, `ask-jess`) to work natively in Antigravity without breaking Claude Code.

## Decision

- Add `--target auto|claude|antigravity|all` to `install.sh` (default `auto`, enabling each harness when its CLI or config directory is present, or both on a clean machine).
- Install local skills to `~/.agents/skills/` for Antigravity (alongside `~/.claude/skills/` for Claude Code) and pass explicit `--agent claude-code` / `--agent antigravity` flags to `npx skills add`.
- Sync the `shared-rules` block of `AGENTS.md` into `~/.gemini/config/AGENTS.md` (alongside `~/.claude/AGENTS.md`). Keep `i-have-adhd.md` Claude-only (ADR 0009).
- Register `jcodemunch-mcp` in `~/.gemini/config/mcp_config.json` via `jq` while preserving existing entries.
- Extend `hooks/cloudagent-skill.sh` to support Antigravity's strict protojson `SessionStart` contract (`injectSteps`) via `--format antigravity` (plus stdin camelCase auto-detection), and wire `~/.gemini/config/hooks.json` with `hooks/agy-hooks.jq` in Cloud Agent workspaces (ADR 0011).
- Make skills, scripts (`launch-persistent.sh`, `catalog.sh`, `extract_session.py`), and `visual-companion` browser UI pages harness-neutral, keeping backwards compatibility with legacy `from: "claude"` entries in saved mockup-review threads.

## Consequences

- One installer and one set of skills work on Claude-only, Antigravity-only, and dual-harness machines.
- Claude-only features (plugins, mods, statusline, `settings.json`, `keybindings.json`, `i-have-adhd.md` output style) stay gated behind Claude installation and do not pollute Antigravity config.
- Every skill and hook contract is covered by local tests (`tests/install.test.sh`, `hooks/tests/hooks.test.sh`, `skills/ask-jess/tests/catalog.test.sh`, `skills/pickup/scripts/test_extract_session.py`, `skills/visual-companion/tests/*.test.sh`).

## Supersedes

None
