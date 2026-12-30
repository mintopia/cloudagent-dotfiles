# Decision: Add a user-invoked `fast-ci` skill

Status: accepted
Date: 2026-12-30

## Context
A prompt for purging useless tests and speeding up CI was being pasted by hand into each project. `consolidate-tests` (ADR 0016) merges tests while keeping every guarantee; it does not decide which tests deserve to exist, and it does not touch CI.

## Decision
- Add `skills/fast-ci/`, authored here and installed by the local-skills copy loop.
- Make it user-invoked: it deletes tests and opens PRs, so only the user starts it.
- Keep the baseline and final report in `SKILL.md`, and put each phase in its own file (`purge.md`, `speed.md`), so either can run alone and later steps stay out of view.
- Protect tests that caught a real mistake in the last 30 days. The rest are judged by cheap agents, and the main agent reviews every deletion.
- Merging always needs the user's approval, including low-risk PRs.

## Consequences
- A run is long and costly: 10 full suite runs, a fan-out over every test file and repeated CI runs.
- It relies on `pingdotgg/t3code` keeping its workflow file names.
- Retiring it: `git rm` the skill and add it to `DEPRECATED_SKILLS`.

## Supersedes
None. Complements ADR 0016.
