# Speed

Target: CI wall time at least 2x below the baseline, aiming for 4x, with billed minutes down as well.

## 1. Find the wins

Read how [`pingdotgg/t3code`](https://github.com/pingdotgg/t3code/tree/main/.github/workflows) structures `ci.yml`, `release.yml` and `release-desktop.yml`: it builds releases for half a dozen platforms in under 10 minutes by splitting work up and running it in parallel. Take the techniques that fit this repo.

Then walk the critical path from the baseline, longest item first, and list candidates: jobs that could run in parallel, suites to shard, repeated installs and builds to cache or share, work to skip when its inputs did not change, runners of the wrong size, triggers that run twice or on superseded commits.

Two checks on each candidate:

- **Wall time** falls only if the change is on the critical path. After each win, the path moves; work it out again.
- **Cost** can rise as wall time falls: every shard pays its own setup, and GitHub bills each job rounded up to a whole minute. Count both.

Every check that guards a merge today must still guard it afterwards. A job that is skipped, renamed or split can leave a required status check pending or silently passing, so compare against the branch protection rules.

Done when every item on the critical path has a candidate or a reason it cannot shrink.

## 2. Ship each win as its own PR

Branch each win from the default branch so it can be merged and measured alone. If one needs another, stack it and say so in its body.

Measure on the PR's real CI: the median of at least 3 runs, with caches warm, against the baseline. Keep a win only if the measurement shows one.

Start the PR body with:

```markdown
**CI Win**

- **Improvement:** 2m31s -> 1m54s (25% reduction)
- **30 days:** 852 hours -> 205 hours (~$85 saved)
- **Risk:** low | medium | high, and why
```

The 30-day line is the per-run saving multiplied by the baseline's run count, in billed hours, priced at the provider's current published rate for that runner. Where minutes are free (public repos, self-hosted runners), give hours only and say so.

Risk is the damage if the change is wrong: **low** cannot hide a failure or affect a release, **medium** changes what runs or when, **high** touches releases, deployment, secrets or required checks.

## 3. Check the total

Combine all the wins on a scratch branch, run CI and compare with the baseline, since separate savings on one critical path do not add up. Delete the branch afterwards. Below 2x, go back to step 1 with the new critical path.

Done when the combined run is at least 2x faster and nothing worth doing remains on the way to 4x, or every remaining item on the critical path has a stated reason it cannot shrink.
