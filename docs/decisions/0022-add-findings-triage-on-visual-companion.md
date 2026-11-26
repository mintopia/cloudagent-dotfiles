# Decision: Add a `findings-triage` skill on visual-companion's triage mode

Status: accepted
Date: 2026-11-18

## Context

Audits and reviews (`ponytail-audit`, `code-review`, security or UX reviews) end in a long ranked list of findings. Deciding each one in the terminal is slow, and decisions plus notes get lost between the report and the tickets. A one-off claude.ai Artifact for the firewall audit (54 findings, Resolve/Allow with a chosen fix and notes, read back by Claude) worked well, but an Artifact is tied to claude.ai, needs its database capability, and is not a reusable home-level tool.

## Decision

- Add a first-party, model-invoked `findings-triage` skill under `skills/`, generic over any findings source: findings carry an ordered `details` label/text map and per-finding fix `options`, severities are supplied per run.
- Serve the page locally, not as an Artifact: a `--triage` mode in `visual-companion`, built exactly like grill mode (ADR 0020): its own server module (`triage-server.cjs`) and page beside the unmodified upstream server, session under `<project>/.triage/`, per-project port and key, `triage-<project>` forward on Cloud Agent, `--status` / `--new` resume handling shared with grill.
- Files are the record: Claude writes `findings.json`; the page saves each change to `decisions.json` (atomic rename); **Send to Claude** writes `done.json`, which a background wait picks up; any later edit deletes `done.json` to reopen. `collate.py` turns the session into Markdown for `/to-tickets`.

## Consequences

- One more server module and page to maintain in `visual-companion`, covered by `tests/triage.test.sh`; `start-server.sh` now generalises the grill flags to a mode (`--grill-status` kept as an alias of `--status`).
- Decisions live in the project's git-excluded `.triage/` folder, so they survive restarts but are not shared across machines.
- Retiring it: `git rm` the skill plus `triage-server.cjs`, `triage-page.html` and the test; the `--triage` launcher branch goes with them.

## Supersedes

None. Extends ADR 0020's grill-mode pattern to a second mode.
