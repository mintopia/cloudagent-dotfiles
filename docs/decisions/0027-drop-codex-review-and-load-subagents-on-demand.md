# Decision: Drop codex-review and load catalogue subagents on demand

Status: accepted
Date: 2026-12-21

## Context
A prompt audit found instructions that did not match how the setup works.

- `codex-review` and the upstream `codex-plan-review` share trigger phrases. Only the upstream copy redirects stdin, without which it says `codex exec` blocks in a non-interactive shell.
- `subagent-finder` waited for the user to pick an agent. The catalogue is not meant to be loaded by default, so the finder is the only route to a specialist.
- The shared rules described only jCodeMunch's front door. New installs use it; older installs expose individual tools.
- The upstream `show-me-your-work` skill links a document that `npx skills add` does not install.

## Decision
- Remove `codex-review`, add it to `DEPRECATED_SKILLS`, and use `codex-plan-review`.
- Let `subagent-finder` choose and run an agent for sizeable specialist work. Installing one permanently still needs the user's confirmation.
- Describe both jCodeMunch tool sets in the shared rules, and allow `Read` and `Grep` for simple lookups.
- Limit delegation to separable, sizeable work. Merged branches may be deleted freely; abandoned ones need approval.
- Have `install.sh` remove the dead link after installing `show-me-your-work`. The other pstack skills stay as upstream ships them.

## Consequences
- Existing machines need `./install.sh --cleanup` to lose `codex-review`.
- Catalogue definitions keep their upstream boilerplate, so the finder tells the subagent to ignore it.

## Supersedes
The part of ADR 0004 that keeps `codex-review` alongside `codex-plan-review`, and, for this one link in `show-me-your-work`, ADR 0012's rule against modifying third-party skills in place.
