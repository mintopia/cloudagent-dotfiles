#!/usr/bin/env python3
"""Forgejo helper CLI for what `fj` can't do. Stdlib only.

  forgejo.py tickets validate PLAN [--repo owner/name]
  forgejo.py tickets apply PLAN [--dry-run] [--repo owner/name]
  forgejo.py ci SHA [--repo owner/name] [--timeout SECS]
  forgejo.py repo sync [--dry-run] [--repo owner/name]

Credentials: FORGEJO_URL, FORGEJO_USERNAME, FORGEJO_API_KEY from the
environment; a `.env` found walking up from cwd overrides the keys it defines.

Plan file (JSON):
{
  "epic": {"title": "...", "description": "...", "due_on": "2026-12-01",
           "milestone_id": 12},                 # milestone_id optional: reuse
  "tickets": [
    {"id": "schema", "title": "...", "body": "..." | ["line", "line"],
     "ready": "agent" | "human" | "none",       # default "agent"
     "labels": ["extra-label"], "assignees": ["user"],
     "blocked_by": ["other-local-id", "#42"]}
  ]
}
"""
from __future__ import annotations

import argparse
import http.client
import json
import os
import re
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any, Callable, Iterable, Mapping

READY_AGENT = "ready-for-agent"
READY_HUMAN = "ready-for-human"
CONFIG_KEYS = ("FORGEJO_URL", "FORGEJO_USERNAME", "FORGEJO_API_KEY")

CANONICAL_TRIAGE_LABELS: dict[str, dict[str, str]] = {
    "needs-triage": {"color": "fbca04", "description": "Maintainer needs to evaluate this issue"},
    "needs-info": {"color": "d4c5f9", "description": "Waiting on reporter for more information"},
    "ready-for-agent": {"color": "0e8a16", "description": "Fully specified, ready for an AFK agent"},
    "ready-for-human": {"color": "1d76db", "description": "Requires human implementation"},
    "wontfix": {"color": "cccccc", "description": "Will not be actioned"},
}
PROTECTED_BRANCH = "main"
PR_ONLY_PROTECTION: dict[str, Any] = {
    "enable_push": False,
    "enable_push_whitelist": False,
    "enable_merge_whitelist": False,
    "required_approvals": 0,
    "apply_to_admins": True,
}

Transport = Callable[[str, str, dict[str, str], "bytes | None"], "tuple[int, bytes]"]


class UserError(Exception):
    pass


def parse_env_file(path: Path) -> dict[str, str]:
    out: dict[str, str] = {}
    for line in path.read_text().splitlines():
        line = line.strip().removeprefix("export ").strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        out[k.strip()] = v.strip().strip('"').strip("'")
    return out


def nearest_forgejo_dotenv(start: Path) -> dict[str, str]:
    for d in (start, *start.parents):
        f = d / ".env"
        if f.is_file():
            found = {k: v for k, v in parse_env_file(f).items()
                     if k in CONFIG_KEYS and v}
            if found:
                return found
    return {}


def load_config(environ: Mapping[str, str], cwd: Path) -> dict[str, str]:
    cfg = {k: environ[k] for k in CONFIG_KEYS if environ.get(k)}
    cfg.update(nearest_forgejo_dotenv(cwd))
    for k in CONFIG_KEYS:
        if not cfg.get(k):
            raise UserError(f"{k} not set (environment or .env)")
    return cfg


def parse_remote(url: str) -> str:
    m = re.search(r"[:/]([^/:]+/[^/]+?)(?:\.git)?/?$", url.strip())
    if not m:
        raise UserError(f"could not parse owner/name from remote: {url}")
    return m.group(1)


def resolve_repo(override: str | None) -> str:
    if override:
        return override
    try:
        url = subprocess.check_output(["git", "remote", "get-url", "origin"],
                                      text=True, stderr=subprocess.DEVNULL)
    except (subprocess.CalledProcessError, OSError):
        raise UserError("could not read git remote 'origin'; pass --repo owner/name")
    return parse_remote(url)


class _Conn(http.client.HTTPSConnection):
    """Tries IPv4 first: some hosts black-hole IPv6, stalling every request."""

    def connect(self) -> None:
        infos = sorted(socket.getaddrinfo(self.host, self.port, type=socket.SOCK_STREAM),
                       key=lambda i: i[0] != socket.AF_INET)
        err: OSError | None = None
        for fam, typ, proto, _, addr in infos:
            try:
                sock = socket.socket(fam, typ, proto)
                sock.settimeout(10)
                sock.connect(addr)
                sock.settimeout(self.timeout)
                self.sock = self._context.wrap_socket(sock, server_hostname=self.host)
                return
            except OSError as e:
                err = e
        raise err or OSError(f"cannot resolve {self.host}")


class _Handler(urllib.request.HTTPSHandler):
    def https_open(self, req: urllib.request.Request) -> Any:
        return self.do_open(_Conn, req)


_opener = urllib.request.build_opener(_Handler)


def urllib_transport(method: str, url: str, headers: dict[str, str],
                     data: bytes | None) -> tuple[int, bytes]:
    req = urllib.request.Request(url, data=data, method=method, headers=headers)
    try:
        with _opener.open(req, timeout=60) as r:
            return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()
    except (urllib.error.URLError, OSError) as e:
        raise UserError(f"{method} {url} failed: {getattr(e, 'reason', e)}")


class Client:
    def __init__(self, base: str, token: str, repo: str,
                 transport: Transport = urllib_transport) -> None:
        self.api = base.rstrip("/") + "/api/v1"
        self.token = token
        self.repo = repo
        self.transport = transport

    def _scrub(self, s: str) -> str:
        return s.replace(self.token, "***") if self.token else s

    def raw(self, method: str, path: str, body: Any = None) -> bytes:
        headers = {"Authorization": "token " + self.token,
                   "Content-Type": "application/json"}
        data = json.dumps(body).encode() if body is not None else None
        status, out = self.transport(method, self.api + path, headers, data)
        if status >= 400:
            msg = out.decode(errors="replace")[:300]
            raise UserError(self._scrub(f"{method} {path} -> HTTP {status}: {msg}"))
        return out

    def req(self, method: str, path: str, body: Any = None) -> Any:
        out = self.raw(method, path, body)
        return json.loads(out) if out else None

    def text(self, path: str) -> str:
        return self.raw("GET", path).decode(errors="replace")

    def paged(self, path: str, key: str | None = None, limit: int = 50) -> list[Any]:
        sep = "&" if "?" in path else "?"
        rows: list[Any] = []
        for page in range(1, 1000):
            got = self.req("GET", f"{path}{sep}page={page}&limit={limit}") or []
            if key:
                got = got.get(key, [])
            rows += got
            if len(got) < limit:
                return rows
        return rows

    def repo_path(self, suffix: str) -> str:
        return f"/repos/{self.repo}{suffix}"

    def labels(self) -> dict[str, dict[str, Any]]:
        return {x["name"]: x for x in self.paged(self.repo_path("/labels"))}

    def milestones(self) -> list[dict[str, Any]]:
        return self.paged(self.repo_path("/milestones?state=all"))

    def milestone_issues(self, ms_id: int) -> list[dict[str, Any]]:
        return self.paged(self.repo_path(f"/issues?type=issues&state=all&milestones={ms_id}"))

    def get_issue(self, n: int) -> dict[str, Any]:
        return self.req("GET", self.repo_path(f"/issues/{n}"))

    def deps(self, n: int) -> set[int]:
        return {d["number"] for d in self.req("GET", self.repo_path(f"/issues/{n}/dependencies")) or []}


def find_cycle(depends_on: Mapping[str, Iterable[str]]) -> list[str] | None:
    color: dict[str, int] = {}
    stack: list[str] = []

    def visit(n: str) -> list[str] | None:
        color[n] = 1
        stack.append(n)
        for m in depends_on.get(n, ()):
            if color.get(m, 0) == 1:
                return stack[stack.index(m):] + [m]
            if color.get(m, 0) == 0 and (c := visit(m)):
                return c
        stack.pop()
        color[n] = 2
        return None

    for n in list(depends_on):
        if color.get(n, 0) == 0 and (c := visit(n)):
            return c
    return None


def body_text(b: Any) -> str:
    return "\n".join(b) if isinstance(b, list) else (b or "")


def is_existing_issue_ref(b: Any) -> bool:
    return bool(re.fullmatch(r"#\d+", str(b)))


def load_plan(path: str) -> tuple[dict[str, Any], list[dict[str, Any]]]:
    try:
        plan = json.loads(Path(path).read_text())
    except (OSError, ValueError) as e:
        raise UserError(f"could not read plan {path}: {e}")
    epic = plan.get("epic") or {}
    if not epic.get("title"):
        raise UserError("plan.epic.title is required")
    tickets = plan.get("tickets") or []
    if not tickets:
        raise UserError("plan.tickets is empty")
    ids = [t.get("id") for t in tickets]
    if any(not i for i in ids):
        raise UserError("every ticket needs a unique 'id'")
    if len(set(ids)) != len(ids):
        raise UserError("ticket ids must be unique")
    for t in tickets:
        if not t.get("title"):
            raise UserError(f"ticket '{t['id']}' needs a title")
        if t.get("ready", "agent") not in ("agent", "human", "none"):
            raise UserError(f"ticket '{t['id']}': ready must be agent|human|none")
        for b in t.get("blocked_by", []):
            if b not in ids and not is_existing_issue_ref(b):
                raise UserError(f"ticket '{t['id']}' blocked_by '{b}' is not a known local id or #number")
    titles = [t["title"] for t in tickets]
    if len(set(titles)) != len(titles):
        raise UserError("ticket titles must be unique (used to match existing issues)")
    return epic, tickets


def check_cycles(c: Client, tickets: list[dict[str, Any]],
                 epic: dict[str, Any] | None = None) -> None:
    key = f"ms:{epic['milestone_id']}" if epic and epic.get("milestone_id") else "epic:new"
    edges: dict[str, set[str]] = {}
    epic_of: dict[str, str] = {}
    frontier: list[str] = []
    for t in tickets:
        epic_of[t["id"]] = key
        edges[t["id"]] = {"#" + str(b).lstrip("#") if is_existing_issue_ref(b) else b
                          for b in t.get("blocked_by", [])}
        frontier += [str(b) for b in t.get("blocked_by", []) if is_existing_issue_ref(b)]
    seen: set[str] = set()
    while frontier:
        node = "#" + str(int(frontier.pop().lstrip("#")))
        if node in seen:
            continue
        seen.add(node)
        n = int(node[1:])
        ms = c.get_issue(n).get("milestone")
        epic_of[node] = f"ms:{ms['id']}" if ms else f"noms:{n}"
        blockers = {f"#{d}" for d in c.deps(n)}
        edges.setdefault(node, set()).update(blockers)
        frontier += [b for b in blockers if b not in seen]
    if cyc := find_cycle(edges):
        raise UserError("circular blocker dependency: " + " -> ".join(cyc))
    ep_edges: dict[str, set[str]] = {}
    for n, bs in edges.items():
        for b in bs:
            if epic_of.get(n, "?") != epic_of.get(b, "?"):
                ep_edges.setdefault(epic_of.get(n, "?"), set()).add(epic_of.get(b, "?"))
    if cyc := find_cycle(ep_edges):
        raise UserError("circular blocker dependency between epics: " + " -> ".join(cyc))


def ready_label(t: dict[str, Any]) -> str | None:
    return {"agent": READY_AGENT, "human": READY_HUMAN}.get(t.get("ready", "agent"))


def find_milestone(c: Client, epic: dict[str, Any]) -> dict[str, Any] | None:
    if epic.get("milestone_id"):
        return {"id": epic["milestone_id"], "title": epic["title"]}
    return next((m for m in c.milestones() if m["title"] == epic["title"]), None)


def apply_plan(c: Client, plan_path: str, dry_run: bool, out: Callable[[str], None] = print) -> None:
    epic, tickets = load_plan(plan_path)
    labels = c.labels()
    for name in [READY_AGENT, READY_HUMAN] + [n for t in tickets for n in t.get("labels", [])]:
        if name not in labels:
            raise UserError(f"label '{name}' not found in {c.repo}; create it first")
    check_cycles(c, tickets, epic)
    tag = "[dry-run] " if dry_run else ""
    out(f"{tag}repo {c.repo}")

    ms = find_milestone(c, epic)
    if ms:
        out(f"{tag}milestone #{ms['id']}: {ms['title']} (reused)")
    elif dry_run:
        out(f"{tag}milestone: {epic['title']} (would create)")
    else:
        due = epic.get("due_on")
        body = {"title": epic["title"], "description": epic.get("description") or ""}
        if due:
            body["due_on"] = due + ("" if "T" in due else "T00:00:00Z")
        ms = c.req("POST", c.repo_path("/milestones"), body)
        out(f"milestone #{ms['id']}: {ms['title']} (created)")

    existing = {i["title"]: i for i in c.milestone_issues(ms["id"])} if ms else {}
    index_of: dict[str, int | None] = {}
    for t in tickets:
        issue = existing.get(t["title"])
        if issue:
            index_of[t["id"]] = issue["number"]
            have = {x["name"] for x in issue.get("labels") or []}
            missing = [n for n in t.get("labels", []) if n not in have]
            if missing and not dry_run:
                c.req("POST", c.repo_path(f"/issues/{issue['number']}/labels"),
                      {"labels": [labels[n]["id"] for n in missing]})
            out(f"{tag}  #{issue['number']}: {t['title']} (reused"
                + (f", +labels {missing}" if missing else "") + ")")
        elif dry_run:
            index_of[t["id"]] = None
            out(f"{tag}  {t['id']}: {t['title']} (would create)")
        else:
            payload: dict[str, Any] = {"title": t["title"], "body": body_text(t.get("body")),
                                       "milestone": ms["id"]}
            if t.get("labels"):
                payload["labels"] = [labels[n]["id"] for n in t["labels"]]
            if t.get("assignees"):
                payload["assignees"] = t["assignees"]
            issue = c.req("POST", c.repo_path("/issues"), payload)
            index_of[t["id"]] = issue["number"]
            out(f"  #{issue['number']}: {t['title']} (created)")

    def resolve(ref: Any) -> int | None:
        return int(str(ref).lstrip("#")) if is_existing_issue_ref(ref) else index_of[str(ref)]

    for t in tickets:
        idx = index_of[t["id"]]
        have = c.deps(idx) if idx else set()
        for b in t.get("blocked_by", []):
            bi = resolve(b)
            label = f"{f'#{idx}' if idx else t['id']} blocked-by {f'#{bi}' if bi else b}"
            if idx and bi and bi in have:
                out(f"{tag}  {label} (reused)")
            elif dry_run or not idx or not bi:
                out(f"{tag}  {label} (would add)")
            else:
                owner, name = c.repo.split("/", 1)
                c.req("POST", c.repo_path(f"/issues/{idx}/dependencies"),
                      {"index": bi, "owner": owner, "repo": name})
                out(f"  {label} (added)")

    for t in tickets:
        lab = ready_label(t)
        idx = index_of[t["id"]]
        if not lab:
            continue
        if dry_run or not idx:
            out(f"{tag}  {t['id']} -> {lab} (would apply after verifying milestone + blockers)")
            continue
        issue = c.get_issue(idx)
        if not issue.get("milestone"):
            raise UserError(f"#{idx} has no milestone; refusing to mark ready")
        want = {resolve(b) for b in t.get("blocked_by", [])}
        if not want <= c.deps(idx):
            raise UserError(f"#{idx} missing blockers {want - c.deps(idx)}; refusing to mark ready")
        if lab in {x["name"] for x in issue.get("labels") or []}:
            out(f"  #{idx} -> {lab} (reused)")
        else:
            c.req("POST", c.repo_path(f"/issues/{idx}/labels"), {"labels": [labels[lab]["id"]]})
            out(f"  #{idx} -> {lab} (added)")
    out(f"{tag}done: {len(tickets)} tickets")


TERMINAL = {"success", "failure", "cancelled", "skipped"}


def resolve_sha(sha: str) -> str:
    if len(sha) >= 40:
        return sha
    try:
        return subprocess.check_output(["git", "rev-parse", sha], text=True,
                                       stderr=subprocess.DEVNULL).strip()
    except (subprocess.CalledProcessError, OSError):
        return sha


def snapshot(c: Client, sha: str) -> list[tuple[dict[str, Any], list[dict[str, Any]]]]:
    runs = c.paged(c.repo_path(f"/actions/runs?head_sha={urllib.parse.quote(sha)}"), "workflow_runs")
    return [(r, c.req("GET", c.repo_path(f"/actions/runs/{r['id']}/jobs")) or []) for r in runs]


def ci_done(snap: list[tuple[dict[str, Any], list[dict[str, Any]]]]) -> bool:
    return bool(snap) and all(
        r["status"] in TERMINAL and all(j["status"] in TERMINAL for j in jobs)
        for r, jobs in snap)


def wait_ci(c: Client, sha: str, timeout: float, *, poll: float = 5, grace: float = 30,
            sleep: Callable[[float], None] = time.sleep,
            clock: Callable[[], float] = time.monotonic,
            out: Callable[[str], None] = print) -> int:
    sha = resolve_sha(sha)
    start = clock()
    while True:
        snap = snapshot(c, sha)
        if ci_done(snap):
            break
        waited = clock() - start
        if not snap and waited >= grace:
            out(f"error: no Actions runs for {sha} after {grace:.0f}s "
                "(no workflow triggered, or SHA not pushed?)")
            return 3
        if waited >= timeout:
            out(f"error: timeout after {timeout:.0f}s; still pending:")
            report(c, snap, out, logs=False)
            return 2
        sleep(poll)
    return 0 if report(c, snap, out, logs=True) else 1


def report(c: Client, snap: list[tuple[dict[str, Any], list[dict[str, Any]]]],
           out: Callable[[str], None], logs: bool) -> bool:
    ok = True
    for run, jobs in snap:
        out(f"run #{run['id']} {run.get('title', '')}: {run['status']}")
        # A failed gate fails the run; a skip inside a successful run is an `if:` condition.
        ok &= run["status"] == "success"
        for j in jobs:
            out(f"  {j['name']}: {j['status']}")
            if logs and j["status"] in ("failure", "cancelled"):
                try:
                    text = c.text(c.repo_path(f"/actions/jobs/{j['id']}/logs"))
                except UserError as e:
                    text = f"(could not fetch logs: {e})"
                out(f"----- logs: {j['name']} -----\n{text.rstrip()}\n----- end logs -----")
    return ok


def norm_color(s: str) -> str:
    return s.lstrip("#").lower()


def sync_labels(c: Client, dry_run: bool, out: Callable[[str], None]) -> None:
    have = c.labels()
    for name, want in CANONICAL_TRIAGE_LABELS.items():
        cur = have.get(name)
        if not cur:
            out(f"+ label {name} #{want['color']} {want['description']!r}")
            if not dry_run:
                c.req("POST", c.repo_path("/labels"), {"name": name, **want})
            continue
        diff = {k: (cur.get(k) or "", v) for k, v in want.items()
                if (norm_color(cur.get(k) or "") if k == "color" else cur.get(k) or "") != v}
        if diff:
            out(f"~ label {name}: " + "; ".join(f"{k} {a!r} -> {b!r}" for k, (a, b) in diff.items()))
            if not dry_run:
                c.req("PATCH", c.repo_path(f"/labels/{cur['id']}"), {k: b for k, (_, b) in diff.items()})
        else:
            out(f"= label {name}")


def sync_protection(c: Client, dry_run: bool, out: Callable[[str], None]) -> None:
    cur = next((p for p in c.req("GET", c.repo_path("/branch_protections")) or []
                if p.get("rule_name") == PROTECTED_BRANCH), None)
    if not cur:
        out(f"+ branch protection {PROTECTED_BRANCH}: {PR_ONLY_PROTECTION}")
        if not dry_run:
            c.req("POST", c.repo_path("/branch_protections"), {"rule_name": PROTECTED_BRANCH, **PR_ONLY_PROTECTION})
        return
    diff = {k: (cur.get(k), v) for k, v in PR_ONLY_PROTECTION.items() if cur.get(k) != v}
    if diff:
        out(f"~ branch protection {PROTECTED_BRANCH}: "
            + "; ".join(f"{k} {a} -> {b}" for k, (a, b) in diff.items()))
        if not dry_run:
            c.req("PATCH", c.repo_path(f"/branch_protections/{PROTECTED_BRANCH}"),
                  {k: b for k, (_, b) in diff.items()})
    else:
        out(f"= branch protection {PROTECTED_BRANCH}")


def repo_sync(c: Client, dry_run: bool, out: Callable[[str], None] = print) -> None:
    out(f"{'[dry-run] ' if dry_run else ''}repo {c.repo}")
    sync_labels(c, dry_run, out)
    sync_protection(c, dry_run, out)


def build_parser() -> argparse.ArgumentParser:
    ap = argparse.ArgumentParser(description="Forgejo helper CLI.")
    sub = ap.add_subparsers(dest="cmd", required=True)

    def repo_arg(p: argparse.ArgumentParser) -> None:
        p.add_argument("--repo", help="owner/name (default: git remote origin)")

    t = sub.add_parser("tickets").add_subparsers(dest="sub", required=True)
    v = t.add_parser("validate", help="validate a plan, no writes")
    v.add_argument("plan")
    repo_arg(v)
    a = t.add_parser("apply", help="create/reuse tickets from a plan (idempotent)")
    a.add_argument("plan")
    a.add_argument("--dry-run", action="store_true")
    repo_arg(a)
    ci = sub.add_parser("ci", help="wait for Actions runs on a commit")
    ci.add_argument("sha")
    ci.add_argument("--timeout", type=float, default=900)
    repo_arg(ci)
    r = sub.add_parser("repo").add_subparsers(dest="sub", required=True)
    s = r.add_parser("sync", help="ensure triage labels + main branch protection")
    s.add_argument("--dry-run", action="store_true")
    repo_arg(s)
    return ap


def make_client(repo: str | None, transport: Transport = urllib_transport) -> Client:
    cfg = load_config(os.environ, Path.cwd())
    return Client(cfg["FORGEJO_URL"], cfg["FORGEJO_API_KEY"], resolve_repo(repo), transport)


def run(argv: list[str] | None = None, transport: Transport = urllib_transport) -> int:
    args = build_parser().parse_args(argv)
    c = make_client(args.repo, transport)
    if args.cmd == "tickets":
        apply_plan(c, args.plan, args.sub == "validate" or args.dry_run)
        return 0
    if args.cmd == "ci":
        return wait_ci(c, args.sha, args.timeout)
    repo_sync(c, args.dry_run)
    return 0


def main(argv: list[str] | None = None, transport: Transport = urllib_transport) -> None:
    try:
        sys.exit(run(argv, transport))
    except UserError as e:
        print("error: " + str(e), file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
