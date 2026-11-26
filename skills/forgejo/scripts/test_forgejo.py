#!/usr/bin/env python3
import contextlib
import io
import json
import os
import re
import tempfile
import unittest
import urllib.parse
from pathlib import Path
from unittest import mock

import forgejo as f

KEY = "s3cr3t-key-123"
REPO = "o/r"


class Crash(Exception):
    pass


class FakeForgejo:
    def block(self, issue, by):
        self.deps.setdefault(issue, []).append(by)

    def __init__(self, labels=None):
        self.labels = [dict(id=i + 1, name=n, color="000000", description="", exclusive=False)
                       for i, n in enumerate(labels or [])]
        self.milestones, self.issues, self.deps, self.prot = [], [], {}, []
        self.runs, self.jobs, self.logs = [], {}, {}
        self.calls, self.writes, self.crash_after = [], 0, None
        self.fail_body = None

    def label_names(self, n):
        return {x["name"]: x for x in self.labels}

    def issue(self, n):
        return next(i for i in self.issues if i["number"] == n)

    def __call__(self, method, url, headers, data):
        assert headers["Authorization"] == "token " + KEY
        u = urllib.parse.urlparse(url)
        path, q = u.path.removeprefix("/api/v1/repos/o/r"), urllib.parse.parse_qs(u.query)
        body = json.loads(data) if data else None
        self.calls.append((method, path))
        if self.fail_body is not None:
            return 500, self.fail_body.encode()
        if method != "GET":
            if self.crash_after is not None and self.writes >= self.crash_after:
                raise Crash()
            self.writes += 1
        code, res = self.route(method, path, q, body)
        return code, (res if isinstance(res, bytes) else json.dumps(res).encode())

    def page(self, rows, q):
        p, lim = int(q.get("page", [1])[0]), int(q.get("limit", [50])[0])
        return rows[(p - 1) * lim:p * lim]

    def route(self, m, p, q, b):
        if p == "/labels" and m == "GET":
            return 200, self.page(self.labels, q)
        if p == "/labels" and m == "POST":
            self.labels.append(dict(id=len(self.labels) + 1, exclusive=False, **b))
            return 201, self.labels[-1]
        if (g := re.fullmatch(r"/labels/(\d+)", p)) and m == "PATCH":
            lab = next(x for x in self.labels if x["id"] == int(g[1]))
            lab.update(b)
            return 200, lab
        if p == "/milestones" and m == "GET":
            return 200, self.page(self.milestones, q)
        if p == "/milestones" and m == "POST":
            self.milestones.append(dict(id=len(self.milestones) + 10, **b))
            return 201, self.milestones[-1]
        if p == "/issues" and m == "GET":
            ms = int(q["milestones"][0])
            rows = [i for i in self.issues if (i["milestone"] or {}).get("id") == ms]
            return 200, self.page(rows, q)
        if p == "/issues" and m == "POST":
            ms = next((x for x in self.milestones if x["id"] == b["milestone"]), None)
            names = {x["id"]: x["name"] for x in self.labels}
            self.issues.append(dict(number=len(self.issues) + 1, title=b["title"], body=b["body"],
                                    milestone=ms, labels=[{"name": names[i]} for i in b.get("labels", [])]))
            return 201, self.issues[-1]
        if (g := re.fullmatch(r"/issues/(\d+)", p)) and m == "GET":
            return 200, self.issue(int(g[1]))
        if (g := re.fullmatch(r"/issues/(\d+)/dependencies", p)):
            n = int(g[1])
            if m == "GET":
                return 200, [dict(number=d) for d in self.deps.get(n, [])]
            self.deps.setdefault(n, []).append(b["index"])
            return 201, {}
        if (g := re.fullmatch(r"/issues/(\d+)/labels", p)) and m == "POST":
            names = {x["id"]: x["name"] for x in self.labels}
            self.issue(int(g[1]))["labels"] += [{"name": names[i]} for i in b["labels"]]
            return 200, []
        if p == "/branch_protections" and m == "GET":
            return 200, self.prot
        if p == "/branch_protections" and m == "POST":
            self.prot.append(dict(b))
            return 201, b
        if (g := re.fullmatch(r"/branch_protections/(.+)", p)) and m == "PATCH":
            next(x for x in self.prot if x["rule_name"] == g[1]).update(b)
            return 200, {}
        if p == "/actions/runs":
            sha = q["head_sha"][0]
            return 200, {"workflow_runs": self.page([r for r in self.runs if r["commit_sha"] == sha], q)}
        if (g := re.fullmatch(r"/actions/runs/(\d+)/jobs", p)):
            return 200, self.jobs.get(int(g[1]), [])
        if (g := re.fullmatch(r"/actions/jobs/(\d+)/logs", p)):
            return 200, self.logs.get(int(g[1]), "").encode()
        return 404, b"nope"


def client(fake):
    return f.Client("https://x", KEY, REPO, fake)


def write_plan(d):
    p = tempfile.NamedTemporaryFile("w", suffix=".json", delete=False)
    json.dump(d, p)
    p.close()
    return p.name


def plan(**over):
    d = {"epic": {"title": "E"}, "tickets": [
        {"id": "a", "title": "A"},
        {"id": "b", "title": "B", "blocked_by": ["a", "#7"], "ready": "human", "labels": ["extra"]},
        {"id": "c", "title": "C", "ready": "none"}]}
    d.update(over)
    return d


def new_fake():
    fk = FakeForgejo([f.READY_AGENT, f.READY_HUMAN, "extra"])
    fk.issues.append(dict(number=7, title="old", body="", milestone=None, labels=[]))
    return fk


def apply(fk, pl=None, dry=False):
    buf = []
    f.apply_plan(client(fk), write_plan(pl or plan()), dry, buf.append)
    return "\n".join(buf)


def snapshot_state(fk):
    return (fk.milestones, [(i["number"], i["title"], sorted(x["name"] for x in i["labels"]))
                            for i in fk.issues], fk.deps)


class PlanValidation(unittest.TestCase):
    def bad(self, pl, msg):
        with self.assertRaisesRegex(f.UserError, msg):
            f.load_plan(write_plan(pl))

    def test_rules(self):
        self.bad({"epic": {}, "tickets": [{}]}, "epic.title")
        self.bad({"epic": {"title": "x"}, "tickets": []}, "empty")
        self.bad({"epic": {"title": "x"}, "tickets": [{"id": "a", "title": "t"}, {"id": "a", "title": "u"}]}, "unique")
        self.bad({"epic": {"title": "x"}, "tickets": [{"id": "a", "title": "t"}, {"id": "b", "title": "t"}]}, "titles")
        self.bad({"epic": {"title": "x"}, "tickets": [{"id": "a"}]}, "needs a title")
        self.bad({"epic": {"title": "x"}, "tickets": [{"id": "a", "title": "t", "ready": "x"}]}, "agent\\|human\\|none")
        self.bad({"epic": {"title": "x"}, "tickets": [{"id": "a", "title": "t", "blocked_by": ["zz"]}]}, "not a known")

    def test_example_plan_loads(self):
        f.load_plan(str(Path(__file__).with_name("example.plan.json")))

    def test_missing_label(self):
        fk = FakeForgejo([f.READY_AGENT])
        with self.assertRaisesRegex(f.UserError, "label 'ready-for-human'"):
            apply(fk)
        self.assertEqual(fk.writes, 0)


class Cycles(unittest.TestCase):
    def test_find_cycle(self):
        self.assertIsNone(f.find_cycle({"a": ["b"], "b": []}))
        self.assertEqual(f.find_cycle({"a": ["a"]}), ["a", "a"])
        cyc = f.find_cycle({"a": ["b"], "b": ["c"], "c": ["a"]})
        self.assertEqual(cyc[0], cyc[-1])
        self.assertIsNone(f.find_cycle({"a": ["b", "c"], "b": ["d"], "c": ["d"], "d": []}))

    def test_plan_cycle(self):
        pl = plan(tickets=[{"id": "a", "title": "A", "blocked_by": ["b"]},
                           {"id": "b", "title": "B", "blocked_by": ["a"]}])
        with self.assertRaisesRegex(f.UserError, "circular"):
            apply(new_fake(), pl)

    def test_cycle_via_existing_issues(self):
        fk = new_fake()
        fk.block(7, by=8)
        fk.issues.append(dict(number=8, title="x", body="", milestone={"id": 4}, labels=[]))
        fk.block(8, by=7)
        with self.assertRaisesRegex(f.UserError, "circular"):
            apply(fk)
        self.assertEqual(fk.writes, 0)

    def test_epic_level_cycle(self):
        fk = new_fake()
        fk.issues.append(dict(number=9, title="ext", body="", milestone={"id": 6}, labels=[]))
        fk.issues.append(dict(number=10, title="back", body="", milestone={"id": 5}, labels=[]))
        fk.block(9, by=10)
        pl = plan(epic={"title": "E", "milestone_id": 5},
                  tickets=[{"id": "a", "title": "A", "blocked_by": ["#9"]}])
        with self.assertRaisesRegex(f.UserError, "between epics"):
            apply(fk, pl)


class ApplyIdempotency(unittest.TestCase):
    def test_fresh_apply(self):
        fk = new_fake()
        out = apply(fk)
        self.assertEqual(len(fk.issues), 4)
        self.assertEqual(len(fk.milestones), 1)
        self.assertEqual(sorted(fk.deps[3]), [2, 7])
        self.assertIn("B", [i["title"] for i in fk.issues])
        names = lambda n: sorted(x["name"] for x in fk.issue(n)["labels"])
        self.assertEqual(names(2), [f.READY_AGENT])
        self.assertEqual(names(3), ["extra", f.READY_HUMAN])
        self.assertEqual(names(4), [])
        self.assertIn("(created)", out)

    def test_rerun_noop(self):
        fk = new_fake()
        apply(fk)
        before, writes = snapshot_state(fk), fk.writes
        out = apply(fk)
        self.assertEqual(fk.writes, writes)
        self.assertEqual(snapshot_state(fk), before)
        self.assertNotIn("(created)", out)
        self.assertIn("(reused)", out)

    def test_crash_at_every_write_converges(self):
        ref = new_fake()
        apply(ref)
        for n in range(ref.writes):
            fk = new_fake()
            fk.crash_after = n
            with self.assertRaises(Crash):
                apply(fk)
            fk.crash_after = None
            apply(fk)
            self.assertEqual(snapshot_state(fk), snapshot_state(ref), f"crash at write {n}")

    def test_reuses_closed_issue_and_existing_milestone_id(self):
        fk = new_fake()
        fk.milestones.append({"id": 42, "title": "whatever"})
        fk.issues.append(dict(number=8, title="A", body="", milestone=fk.milestones[0], labels=[]))
        pl = plan(epic={"title": "E", "milestone_id": 42})
        apply(fk, pl)
        self.assertEqual([i["title"] for i in fk.issues].count("A"), 1)
        self.assertEqual(len(fk.milestones), 1)

    def test_milestone_reused_by_title(self):
        fk = new_fake()
        fk.milestones.append({"id": 10, "title": "E"})
        apply(fk)
        self.assertEqual(len(fk.milestones), 1)

    def test_pagination(self):
        fk = new_fake()
        fk.milestones = [{"id": 100 + i, "title": f"m{i}"} for i in range(120)] + [{"id": 10, "title": "E"}]
        apply(fk)
        self.assertEqual(len(fk.milestones), 121)

    def test_ready_applied_last(self):
        fk = new_fake()
        apply(fk)
        kinds = [(m, p) for m, p in fk.calls if m == "POST"]
        ready_idx = [i for i, (m, p) in enumerate(kinds) if p.endswith("/labels")]
        dep_idx = [i for i, (m, p) in enumerate(kinds) if p.endswith("/dependencies")]
        self.assertGreater(min(ready_idx), max(dep_idx))

    def test_refuses_ready_when_blockers_missing(self):
        fk = new_fake()
        real = fk.route

        def drop_dependency_posts(m, p, q, b):
            if m == "POST" and p.endswith("/dependencies"):
                return 201, {}
            return real(m, p, q, b)
        fk.route = drop_dependency_posts
        with self.assertRaisesRegex(f.UserError, "missing blockers"):
            apply(fk)

    def test_dry_run_gets_only(self):
        fk = new_fake()
        out = apply(fk, dry=True)
        self.assertEqual({m for m, _ in fk.calls}, {"GET"})
        self.assertIn("would create", out)
        fk2 = new_fake()
        apply(fk2)
        fk2.calls.clear()
        out = apply(fk2, dry=True)
        self.assertEqual({m for m, _ in fk2.calls}, {"GET"})
        self.assertIn("(reused)", out)


class Config(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp()).resolve()
        self.deep = self.tmp / "a" / "b"
        self.deep.mkdir(parents=True)

    def env(self, d, text):
        (d / ".env").write_text(text)

    def test_env_vars_default(self):
        cfg = f.load_config({"FORGEJO_URL": "u", "FORGEJO_USERNAME": "n", "FORGEJO_API_KEY": "k"}, self.deep)
        self.assertEqual(cfg["FORGEJO_URL"], "u")

    def test_dotenv_overrides_per_key(self):
        self.env(self.tmp, 'FORGEJO_API_KEY="fromfile"\nOTHER=1\n')
        cfg = f.load_config({"FORGEJO_URL": "u", "FORGEJO_USERNAME": "n", "FORGEJO_API_KEY": "k"}, self.deep)
        self.assertEqual((cfg["FORGEJO_API_KEY"], cfg["FORGEJO_URL"]), ("fromfile", "u"))

    def test_nearest_dotenv_with_forgejo_key_wins(self):
        self.env(self.tmp, "FORGEJO_API_KEY=far\nFORGEJO_URL=farurl\n")
        self.env(self.deep, "FORGEJO_API_KEY=near\n")
        self.env(self.tmp / "a", "UNRELATED=1\n")
        cfg = f.load_config({"FORGEJO_URL": "u", "FORGEJO_USERNAME": "n"}, self.deep)
        self.assertEqual(cfg["FORGEJO_API_KEY"], "near")
        self.assertEqual(cfg["FORGEJO_URL"], "u", msg="far .env not merged")

    def test_missing_names_variable(self):
        with self.assertRaisesRegex(f.UserError, "FORGEJO_USERNAME"):
            f.load_config({"FORGEJO_URL": "u", "FORGEJO_API_KEY": "k"}, self.deep)

    def test_parse_remote(self):
        for u in ("git@git.mintopia.net:as204776/ipam.git", "https://h.example/as204776/ipam.git",
                  "ssh://git@h:2222/as204776/ipam", "https://h/as204776/ipam/"):
            self.assertEqual(f.parse_remote(u), "as204776/ipam", u)
        with self.assertRaises(f.UserError):
            f.parse_remote("garbage")


class KeyNeverPrinted(unittest.TestCase):
    def test_error_scrubs_key(self):
        fk = FakeForgejo()
        fk.fail_body = f"bad token {KEY}"
        with self.assertRaises(f.UserError) as cm:
            client(fk).labels()
        self.assertNotIn(KEY, str(cm.exception))
        self.assertIn("***", str(cm.exception))

    def test_cli_output_has_no_key(self):
        fk = new_fake()
        pf = write_plan(plan())
        env = {"FORGEJO_URL": "https://x", "FORGEJO_USERNAME": "u", "FORGEJO_API_KEY": KEY}
        for argv in (["tickets", "apply", pf, "--dry-run", "--repo", REPO], ["repo", "sync", "--repo", REPO],
                     ["tickets", "apply", pf, "--repo", REPO]):
            out, err = io.StringIO(), io.StringIO()
            with mock.patch.dict(os.environ, env), mock.patch("forgejo.Path.cwd", return_value=Path("/")), \
                    contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                f.run(argv, fk)
            self.assertNotIn(KEY, out.getvalue() + err.getvalue())
        fk.fail_body = KEY
        err = io.StringIO()
        with mock.patch.dict(os.environ, env), mock.patch("forgejo.Path.cwd", return_value=Path("/")), \
                contextlib.redirect_stderr(err), contextlib.redirect_stdout(io.StringIO()), \
                self.assertRaises(SystemExit):
            f.main(["repo", "sync", "--repo", REPO], fk)
        self.assertNotIn(KEY, err.getvalue())
        self.assertIn("error:", err.getvalue())


def run_row(i, sha, status="success"):
    return {"id": i, "title": f"wf{i}", "commit_sha": sha, "status": status}


def job(i, run, name, status):
    return {"id": i, "run_id": run, "name": name, "status": status}


class CI(unittest.TestCase):
    SHA = "a" * 40

    def go(self, fk, **kw):
        out = []
        t = [0.0]

        def sleep(s):
            t[0] += s
            if fk.mutate:
                fk.mutate(t[0])
        code = f.wait_ci(client(fk), self.SHA, kw.pop("timeout", 100), sleep=sleep,
                         clock=lambda: t[0], out=out.append, **kw)
        return code, "\n".join(out)

    def fake(self):
        fk = FakeForgejo()
        fk.mutate = None
        return fk

    def test_success(self):
        fk = self.fake()
        fk.runs = [run_row(1, self.SHA)]
        fk.jobs = {1: [job(10, 1, "php", "success"), job(11, 1, "image", "success")]}
        code, out = self.go(fk)
        self.assertEqual(code, 0)
        self.assertIn("php: success", out)

    def test_failure_prints_logs_and_skipped(self):
        fk = self.fake()
        fk.runs = [run_row(1, self.SHA, "failure")]
        fk.jobs = {1: [job(10, 1, "gate", "failure"), job(11, 1, "image", "skipped")]}
        fk.logs = {10: "boom: lint failed\n"}
        code, out = self.go(fk)
        self.assertEqual(code, 1)
        self.assertIn("boom: lint failed", out)
        self.assertIn("image: skipped", out)

    def test_conditional_skip_in_successful_run_is_success(self):
        fk = self.fake()
        fk.runs = [run_row(1, self.SHA, "success")]
        fk.jobs = {1: [job(10, 1, "a", "success"), job(11, 1, "b", "skipped")]}
        self.assertEqual(self.go(fk)[0], 0)

    def test_polls_until_done(self):
        fk = self.fake()
        fk.runs = [run_row(1, self.SHA, "running")]
        fk.jobs = {1: [job(10, 1, "a", "running")]}

        def mutate(t):
            if t >= 15:
                fk.runs[0]["status"] = "success"
                fk.jobs[1][0]["status"] = "success"
        fk.mutate = mutate
        self.assertEqual(self.go(fk)[0], 0)

    def test_timeout(self):
        fk = self.fake()
        fk.runs = [run_row(1, self.SHA, "running")]
        fk.jobs = {1: [job(10, 1, "a", "running")]}
        code, out = self.go(fk, timeout=20)
        self.assertEqual(code, 2)
        self.assertIn("timeout", out)

    def test_no_runs(self):
        code, out = self.go(self.fake(), grace=10)
        self.assertEqual(code, 3)
        self.assertIn("no Actions runs", out)

    def test_run_appears_within_grace(self):
        fk = self.fake()

        def mutate(t):
            if t >= 10 and not fk.runs:
                fk.runs.append(run_row(1, self.SHA))
                fk.jobs = {1: [job(10, 1, "a", "success")]}
        fk.mutate = mutate
        self.assertEqual(self.go(fk)[0], 0)


class RepoSync(unittest.TestCase):
    def sync(self, fk, dry=False):
        buf = []
        f.repo_sync(client(fk), dry, buf.append)
        return "\n".join(buf)

    def test_creates_everything(self):
        fk = FakeForgejo()
        out = self.sync(fk)
        self.assertEqual({x["name"] for x in fk.labels}, set(f.CANONICAL_TRIAGE_LABELS))
        self.assertEqual(fk.prot[0]["rule_name"], "main")
        self.assertFalse(fk.prot[0]["enable_push"])
        self.assertIn("+ label needs-triage", out)
        self.assertIn("+ branch protection main", out)

    def test_noop_second_run(self):
        fk = FakeForgejo()
        self.sync(fk)
        w = fk.writes
        out = self.sync(fk)
        self.assertEqual(fk.writes, w)
        self.assertNotIn("+ ", out)
        self.assertNotIn("~ ", out)

    def test_updates_drift_and_keeps_extras(self):
        fk = FakeForgejo(["bug", "wontfix"])
        fk.labels[1].update(color="FF0000", description="old")
        fk.prot = [{"rule_name": "main", **f.PR_ONLY_PROTECTION, "enable_push": True}]
        out = self.sync(fk)
        wf = next(x for x in fk.labels if x["name"] == "wontfix")
        self.assertEqual((wf["color"], wf["description"]), ("cccccc", "Will not be actioned"))
        self.assertIn("bug", [x["name"] for x in fk.labels])
        self.assertFalse(fk.prot[0]["enable_push"])
        self.assertIn("~ label wontfix", out)
        self.assertIn("enable_push True -> False", out)

    def test_color_case_and_hash_not_drift(self):
        fk = FakeForgejo()
        self.sync(fk)
        fk.labels[0]["color"] = fk.labels[0]["color"].upper()
        w = fk.writes
        self.sync(fk)
        self.assertEqual(fk.writes, w)

    def test_dry_run_gets_only(self):
        fk = FakeForgejo()
        out = self.sync(fk, dry=True)
        self.assertEqual({m for m, _ in fk.calls}, {"GET"})
        self.assertIn("+ label", out)


if __name__ == "__main__":
    unittest.main()
