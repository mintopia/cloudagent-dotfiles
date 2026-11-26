# Forgejo issues

The issue-tracker operations every Forgejo repo shares. A repo's `docs/agents/issue-tracker.md` names its repo and points here; repo-specific notes live there.

## Setup

Run inside the repo's clone; `fj` infers the repo from the remote. For REST, load credentials as in `SKILL.md`, then:

```sh
REPO="$(git remote get-url origin | sed -E 's#^.*[:/]([^/]+/[^/]+)$#\1#; s#\.git$##')"
API="$FORGEJO_URL/api/v1/repos/$REPO"
AUTH="Authorization: token $FORGEJO_API_KEY"
label_id() { curl -s -H "$AUTH" "$API/labels?limit=100" | jq -r --arg n "$1" '.[] | select(.name == $n) | .id'; }
```

Issues are `#<index>`; issues and pull requests share one index space.

## Operations

- **Create**: `fj issue create "<title>" --body-file <file>` (always a body). Labels afterwards (see **Labels**).
- **Read**: `fj issue view <n>`; comments `fj issue view <n> comments`. Raw JSON: `GET "$API/issues/<n>"`, `GET "$API/issues/<n>/comments"`.
- **List**: `GET "$API/issues?type=issues&state=open&labels=ready-for-agent"`. `type=issues` excludes PRs; `labels=` takes comma-separated **names**; `state` is `open`/`closed`/`all`.
- **Comment**: `fj issue comment <n> "<body>"`.
- **Labels**: applied by numeric id. Add: `POST "$API/issues/<n>/labels"` with `{"labels":[<id>]}` (id from `label_id <name>`). Remove: `DELETE "$API/issues/<n>/labels/<id>"`.
- **Claim**: `fj issue assign <n> "$FORGEJO_USERNAME"`.
- **Close**: `fj issue close <n> --with-msg "<why>"`.
- **Parent and child**: no native sub-issues. Add `- [ ] #<child>` to the parent body and put `Part of #<parent>` at the top of the child body.
- **Blocking**: native issue dependencies. `<child>` depends on `<blocker>`: `POST "$API/issues/<child>/dependencies"` with `{"index":<blocker>}`; list `GET .../dependencies`; remove `DELETE .../dependencies` with the same body. A ticket is **unblocked** when every dependency is closed (count entries with `state: open`).

## Ticket sets

For one piece of work, write a plan and run `forgejo tickets validate PLAN` then `forgejo tickets apply PLAN`. The epic becomes a milestone, blockers become dependencies, and `ready-for-agent`/`ready-for-human` go on last, once milestone and blockers are confirmed. Plan schema: `scripts/example.plan.json`.

## Triage labels

`needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`, each label string equal to its role. `forgejo repo sync` creates any that are missing.

## Pull requests as a triage surface

Off unless the repo's `issue-tracker.md` says **PRs as a request surface: yes**. Then list with `GET "$API/pulls?state=open"`, read with `fj pr view <n>` and its diff, and comment, label and close through the issue operations above.

## Skill hooks

- **"Publish to the issue tracker"**: Create, as above.
- **"Fetch the relevant ticket"**: Read, as above.

## Wayfinding

Used by `/wayfinder`.

- **Map**: one issue labelled `wayfinder:map`, holding the Notes / Decisions-so-far / Fog body.
- **Child ticket**: listed in the map as `- [ ] #<child>`, `Part of #<map>` at the top of its body, labelled `wayfinder:<type>` (`research`/`prototype`/`grilling`/`task`).
- **Frontier**: the map's open children with no open blocker and no assignee; first in map order wins.
- **Claim**: assign yourself, the session's first write.
- **Resolve**: comment the answer, close the issue, append a context pointer to the map's Decisions-so-far.

Create the `wayfinder:*` labels on first use with `POST "$API/labels"`.
