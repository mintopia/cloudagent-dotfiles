# Agent Rules

<!-- shared-rules:start (source: cloudagent-dotfiles AGENTS.md; edit there, then copy) -->
## Shared rules

### Talking to me
- Be concise.
- British English in prose, docs, UI copy and commits; identifiers follow the language's convention. No em dashes.
- Plain industry-standard terms.

### Working
- Finish the task. Own problems found on the way, including pre-existing failures.
- Fix root causes.
- Prove it works against the real artifact (run it, read the value, inspect the diff) before saying done.
- Match UI to its mockup exactly; raise a wrong or missing mockup on the ticket.
- Type-system discipline: illegal states unrepresentable, parse at boundaries, exhaust variants, derive types from the authoritative schema.
- Model the domain in data structures, not scattered conditionals.
- Make operations idempotent across partial runs, crashes and retries.

### Headless Chrome
- `/tmp` is RAM-backed tmpfs; leaked Chrome profiles and temp files have OOM-killed the whole workspace.
- Launch Chrome/Chromium (Playwright, Puppeteer, CDP, `--headless`) in its own dir: `d=$(mktemp -d)`, then run it with `TMPDIR=$d` and `--user-data-dir=$d/profile`.
- Close the browser in a `finally` or `trap`, then `rm -rf "$d"`, on failure too.
- Before finishing, delete stray `/tmp/.com.google.Chrome.*`, `/tmp/com.google.Chrome.*`, `/tmp/scoped_dir*` and Chrome profile dirs you created that no running process uses.

### Quality gate
- Red/green TDD for new behaviour and bug fixes.
- Before commit: formatter, linter, static analysis and tests pass at the repo's level. The repo's AGENTS.md names commands and any coverage bar.
- Comments: non-obvious why only, one or two lines. Run /comment-check before finishing.

### Subagents
- Delegate only separable, sizeable work, such as independent research tracks or modules with a clean interface; run those in parallel. Do anything that takes a handful of tool calls directly.
- Set model and subagent type explicitly:
  - Planning, reasoning, deep debugging: Opus / Sol (Claude Code) or `pro` / Neon (Antigravity)
  - Explore, coding, review: Sonnet / Terra (Claude Code) or `inherit` / Carbon (Antigravity)
  - Trivial edits, docs: Haiku / Luna (Claude Code) or `flash` / `flash_lite` (Antigravity)
- Long results go to a scratchpad file; return one line plus the path.

### Git
- Work on the branch you started on; parallel work goes in a worktree off it.
- Rebase only onto your own base branch.
- Delete merged branches and worktrees, locally and on the remote; this needs no separate approval. Ask before deleting abandoned ones: their work may exist nowhere else.

### Decisions


Before proposing architecture, tooling, style, testing, repo structure, or workflow changes in any project:

1. Check for a `docs/decisions/` directory in the project root.
2. If it exists, search it for relevant ADRs (Architecture Decision Records).
3. Treat accepted ADRs as binding unless explicitly overridden by the user.
4. If a decision is outdated, propose a new ADR that supersedes it rather than silently ignoring.
5. Do not re-litigate accepted decisions unless new constraints are introduced.

When creating new ADRs, use this format:

```markdown
# Decision: [Title]

Status: [proposed|accepted|deprecated|superseded]
Date: [YYYY-MM-DD]

## Context
[Why this decision is needed]

## Decision
[What was decided]

## Consequences
[Trade-offs and implications]

## Supersedes
[Reference to previous ADR, or "None"]
```

### Code exploration

Prefer jCodeMunch for code navigation: who uses a symbol, what a change breaks, call graphs, or finding your way around a large repo. For a known file, a known name or a small repo, `Read` and `Grep` are fine.

The server exposes one of two tool sets; go by the tools you actually have. If they are deferred, load the ones you need in one `ToolSearch` call.
- **Individual tools** (`search_symbols` and so on): call them by name.
- **Front door** (`order`, `route`, `menu`): run the same tools as `order { "action": "<name>", "args": { ... } }`. `route { "query": "<goal>" }` picks one for you; `menu { "query": "<goal>" }` lists matches. Actions that change the index need `allow_state_change: true`.

**Start:** `resolve_repo` confirms the project is indexed; if it is not, `index_folder`.

**Then pick what fits:** `get_ranked_context` for "how does X work", `search_symbols` for a name, `search_text` for strings and config, `get_file_outline` for a file's shape, `get_symbol_source` for a body, `find_references` and `get_call_hierarchy` for usage. `jcodemunch_guide` has the rest.

**Interpreting results:**
- A `verdict` of `no_implementation_found` is evidence of absence. Report the gap; do not re-search with different wording.
- A `verdict` of `degraded` means a channel was unavailable, so absence is NOT proven. Read the note before relying on the result.
- `source: ""` alongside `source_status` means the body could not be read, not that the symbol is empty.

**After editing files:**
- With PostToolUse hooks installed (Claude Code), edited files are reindexed automatically.
- Otherwise run `register_edit` with the changed paths, batched for bulk changes.

<!-- shared-rules:end -->

## Agent skills

### Issue tracker

Issues and specs live in this repo's GitHub Issues, via the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

Default canonical labels (`needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`). See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: one `GLOSSARY.md` + `docs/decisions/` at the repo root. See `docs/agents/domain.md`.
