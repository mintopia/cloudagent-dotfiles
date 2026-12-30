---
name: fast-ci
description: Purge tests that prove nothing, then make CI 2x to 4x faster and cheaper, shipped as measured PRs.
disable-model-invocation: true
argument-hint: "[tests | ci] (default: both, tests first)"
---

# Fast CI

Two phases, both run against the same **baseline**:

- **Purge** ([purge.md](purge.md)): delete the tests nobody would miss. Ships as one PR.
- **Speed** ([speed.md](speed.md)): restructure CI to run at least 2x faster, aiming for 4x. Ships as one PR per win.

`tests` runs the purge only, `ci` runs speed only, and no argument runs the purge and then speed. Open a phase's file when you start that phase.

This invocation authorises the branches, pushes and PRs both phases need. Work through to the final report without checking in. Merging is the user's call.

## Baseline

Take it on the default branch before changing anything, and save the raw numbers to a scratch file. Every later claim is a diff against it.

1. **Suite time.** Run the full suite 10 times, one run at a time (overlapping runs distort timing and can exhaust memory). Record the median wall time, per-file times and every test whose result varied between runs: those are the **flakes**.
2. **CI time.** For each workflow, over the last 30 days: run count, median and p90 wall time, billed minutes per job, and the **critical path** (the chain of dependent jobs and steps that sets the wall time).
3. **CI noise.** The share of runs that failed for no good reason: a flake, a runner or network fault, or a pass on rerun of the same commit. `gh run list` reports only the latest attempt, so a failure that passed on rerun looks like a success. For every run with `attempt` above 1, read the earlier ones at `repos/{owner}/{repo}/actions/runs/{id}/attempts/{n}`.

On a Forgejo remote, use the `forgejo` skill in place of `gh`.

Done when all three have numbers, or a stated reason a number cannot be had.

## Final report

Lead with before and after for suite time, CI wall time, CI noise and billed minutes. Then list every PR opened, ranked by size of win and risk, high win and low risk first: link, improvement, 30-day saving, risk.

If two or more PRs are low risk, ask permission to auto-merge those. Merge only the ones the user approves.
