---
name: forgejo
description: >-
  Use for any work against a Forgejo forge (a remote on git.mintopia.net, or any host serving /api/v1): issues, pull requests, labels, milestones, CI runs and logs, pushes, the package registry. Also use before applying a ticket plan or watching CI after a push.
---

# Forgejo

Run `git remote get-url origin` first. A Forgejo host means `fj` plus the `forgejo` script; `gh` and `glab` stay out of it.

## Credentials

Three variables: `FORGEJO_URL`, `FORGEJO_USERNAME`, `FORGEJO_API_KEY`. The environment supplies them; a `.env` in the working directory or any parent that defines them overrides. The `forgejo` script resolves this itself. For raw REST calls, load them the same way:

```sh
set -a; [ -f .env ] && . ./.env; set +a
curl -s -H "Authorization: token $FORGEJO_API_KEY" "$FORGEJO_URL/api/v1/..."
```

The key stays inside variables: reference `$FORGEJO_API_KEY` by name in every command, never echo, print or write its value. Read credentials only from these variables; `fj`'s `keys.json` and `git credential fill` stay closed.

Push over HTTPS with the key as a header when no credential helper is set:

```sh
git -c http."$FORGEJO_URL/".extraHeader="Authorization: token $FORGEJO_API_KEY" push
```

## Tools

Reach for `fj` first; it infers the repo from the remote. Use `forgejo` (on the PATH, from this skill's `scripts/`) for what `fj` lacks:

- `forgejo tickets validate PLAN` / `forgejo tickets apply PLAN [--dry-run]`: create a milestone, issues, dependencies and ready labels from a JSON plan (schema in `scripts/example.plan.json`). Re-runnable: existing milestones and issues are matched by title and reused, so a crashed run converges on re-run.
- `forgejo ci SHA`: wait for every Actions job on that commit, print results and failed-job logs; exits non-zero unless all succeeded.
- `forgejo repo sync`: ensure the triage labels and `main` branch protection exist.

Issue-tracker work (creating, reading, labelling, blocking, ticket sets, triage, wayfinding) follows [`ISSUES.md`](ISSUES.md).

Anything neither covers: REST with JSON bodies built by `jq -n` or `python3 -c 'import json…'`, never hand-escaped strings. The instance's `/swagger.v1.json` is the API reference.

## Gotchas

- `fj issue create` and `fj pr create` hang waiting for an editor without a body: always pass `--body` or `--body-file`.
- Where the host's IPv6 times out (the Mac at home), `curl` stalls about 60s per call; add `-4`. The `forgejo` script already prefers IPv4.
- `fj pr status` crashes on a commit with no status yet; use `forgejo ci SHA`.
- A failed gate job fails the run and silently skips downstream jobs (image builds). Judge CI by the run result, which `forgejo ci` does; a skipped job inside a successful run is an `if:` condition.
- One commit pushed to two branches gets one run per branch; all must be green.

## After every push

Run `forgejo ci "$(git rev-parse HEAD)"` and stay on it until green. On red, read the failed logs, fix the root cause, push, and watch again. Work is done only on green CI for the pushed SHA.

## Workflows and registry

- Workflows live in `.forgejo/workflows/` and run on `runs-on: docker` (a self-hosted `macos` runner exists for blur).
- Secrets come from `${{ secrets.NAME }}`; images push to `<forgejo host>/<owner>/<name>`, private ones under `mintopia-private`.
- Give each CI run's compose project a unique name so parallel runs don't collide.

## Branches

`main` is protected: changes land only by merged pull request. Work branches from `develop`; releases follow the `forgejo-release` skill.
