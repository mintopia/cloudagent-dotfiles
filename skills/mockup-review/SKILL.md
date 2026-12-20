---
name: mockup-review
description: Review HTML mockups, or pages of a running site, with the user in a local browser page where they pin Comments to elements, send them to the agent in Batches, and check each Revision. Use when the user asks to review, give feedback on or iterate on a mockup, design or prototype page, and offer it in one line after building or changing a mockup.
---

# Mockup review

A **Mockup review** is a loop over a set of **Mockups** (an HTML file in the project, or a page of a running site). The user writes **Comments** in the browser, optionally **Pinned** to an element, and sends the open ones as a **Batch**. You make a **Revision**: edit the sources in place and write one **Reply** per Comment. The user marks each Resolved or Reopens it, and the loop repeats until they finish. Terms are defined in the repo's `GLOSSARY.md`; the page is served by `visual-companion`'s review mode (ADR 0025).

## 1. Resume or start

Use the sibling `visual-companion` skill's scripts (at `../visual-companion/scripts/` relative to this skill's directory, i.e. `~/.agents/skills/visual-companion/scripts/` or `~/.claude/skills/visual-companion/scripts/`):

```bash
<visual-companion-scripts>/start-server.sh --review --status --project-dir "$PWD"
```

If `unfinished` is not null, ask whether to resume it or start fresh; fresh adds `--new` to the launch. Then launch:

```bash
<visual-companion-scripts>/launch-persistent.sh --review --project-dir "$PWD" --open
```

- The launch is synchronous and prints JSON; keep `url`, `session_dir`, `mockups_file`, `comments_file`, `batch_pattern`, `revision_pattern` and `finished_file`.
- Outside Cloud Agent run it with the shell sandbox disabled (`dangerouslyDisableSandbox: true` in Claude Code; `BypassSandbox: true` in Antigravity); never in background mode (`run_in_background` or `IsDaemon`).
- In a Cloud Agent workspace the `url` is a public HTTPS forward; also run `cloudagent open-url "<url>" --title "Mockup review"`.

## 2. Name the Mockups

Write `mockups_file` with the file-creation tool. The page shows "Waiting for agent" and the problem until it is valid.

```json
{
  "title": "API keys",
  "site": "http://localhost:5173",
  "mockups": [
    {"id": "list", "label": "List", "file": "docs/mockups/api-keys/list.html"},
    {"id": "admin", "label": "Admin", "path": "/admin/keys"}
  ]
}
```

- `file` is a path relative to the project; it must exist and contain no dot folders. Relative links and assets beside it work.
- `path` is a page of `site`, which the review server proxies so Pins work and frame-blocking headers do not apply. One `site` per review; leave `site` out for file-only reviews. Start the site's dev server first.
- `id` is stable: Comments are keyed by it. Rewrite the file at any time to add or relabel tabs; the page picks it up within 2 seconds.

Give the user the full `url` including `?key=`, in one line with the tab count. Then wait for the first Batch with a background wait (Monitor in Claude Code, or `run_command` with `WaitMsBeforeAsync: 500` in Antigravity):

```bash
until [ -f "<session_dir>/batch-001.json" ] || [ -f "<finished_file>" ]; do sleep 3; done; cat "<session_dir>/batch-001.json" "<finished_file>" 2>/dev/null
```

## 3. Make a Revision

`batch-NNN.json` lists each Comment with its `thread`, `mockup_label`, `source` (the tab's file or site URL), `page` (the file or URL the Comment was written on, including hash), `width` (1440, 768 or 375) and `pin` (`selector`, `x`/`y` offset in px inside the element, and `excerpt`, the element's HTML). Use the excerpt to find the element in the source; the selector is relative to the rendered page.

1. Edit the sources in place for every Comment you can act on. For a site, edit the app's source; its dev server reloads it.
2. Check the result: render the changed pages at the Comment's width (Playwright) when the change is visual.
3. Write `revision-NNN.json` (same number as the batch) with exactly one Reply per Comment in the Batch:

```json
{"batch": 1, "replies": [
  {"id": "c1", "kind": "changed", "text": "Cut the header padding to 16px."},
  {"id": "c2", "kind": "question", "text": "Stack at 768 or only at 375?"},
  {"id": "c3", "kind": "declined", "text": "The label is clearer than an icon here; Reopen if you still want it."}
]}
```

- `changed`: say what you did, in one or two sentences. `question`: you need a decision before changing anything; ask it. `declined`: you think it should not change; say why.
- A Comment's later messages are the user's follow-ups after a Reopen; act on the newest.
- Done when every Comment in the Batch has a Reply and every `changed` Reply is true of the source. If the page's status shows a revision error, fix the file; it is re-read on the next poll.

Then wait for the next Batch (`batch-<N+1>`) or `finished_file` the same way. The user may comment while you work; those Comments arrive in the next Batch.

## 4. Finish

When `finished_file` appears (the user pressed *Finish review*), stop waiting and report in the terminal: the Comment count, how many were resolved, and each unresolved Comment (`unresolved` lists ids; read `comments_file` for their last message). Stop the server only if asked: `<visual-companion-scripts>/stop-companion.sh <session_dir>`.

If the user says in the terminal that they are done, ask them to press *Finish review* so the review is not offered for resume.
