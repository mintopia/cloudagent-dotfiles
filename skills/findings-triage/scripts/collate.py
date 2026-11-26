#!/usr/bin/env python3
"""Collate a triage session's findings.json + decisions.json into Markdown on stdout.

Usage: collate.py <session_dir>
"""
import json
import sys
from pathlib import Path


def collate(findings: dict, decisions: dict) -> str:
    sev_label = {s["id"]: s["label"] for s in findings["severities"]}
    rows = []
    for f in findings["findings"]:
        d = decisions.get(str(f["id"]), {})
        options = {o["key"]: o for o in f["options"]}
        recommended = next((o["key"] for o in f["options"] if o.get("recommended")), f["options"][0]["key"])
        rows.append((f, d.get("decision"), options.get(d.get("approach")), d.get("approach") != recommended, (d.get("note") or "").strip()))

    resolve = [r for r in rows if r[1] == "resolve"]
    allow = [r for r in rows if r[1] == "allow"]
    undecided = [r for r in rows if r[1] is None]
    out = [f"# {findings['title']}: decisions", "",
           f"{len(resolve)} resolve · {len(allow)} allow · {len(undecided)} undecided · {len(rows)} total", ""]

    changed = [r for r in resolve if r[3] or r[4]] + [r for r in allow if r[4]]
    if changed:
        out += ["## Notes and non-default choices", ""]
        for f, dec, opt, nondefault, note in changed:
            bits = []
            if dec == "resolve" and nondefault:
                bits.append(f"chose \"{opt['label']}\" over the recommended fix")
            if note:
                bits.append(f"note: {note}")
            out.append(f"- **{f['id']}. {f['title']}** ({dec}): " + "; ".join(bits))
        out.append("")

    def section(title, items, show_fix):
        if not items:
            return
        out.extend([f"## {title}", ""])
        for sev in findings["severities"]:
            group = [r for r in items if r[0]["severity"] == sev["id"]]
            if not group:
                continue
            out.extend([f"### {sev_label[sev['id']]}", ""])
            for f, _, opt, _, note in group:
                line = f"- **{f['id']}. {f['title']}**"
                if show_fix and opt:
                    line += f": {opt['label']}"
                if f.get("where"):
                    line += f" (`{f['where']}`)"
                out.append(line)
                if note:
                    out.append(f"  - Note: {note}")
            out.append("")

    section("Resolve", resolve, True)
    section("Allow", allow, False)
    section("Undecided", undecided, False)
    return "\n".join(out).rstrip() + "\n"


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    session = Path(sys.argv[1])
    findings = json.loads((session / "findings.json").read_text())
    decisions_file = session / "decisions.json"
    decisions = json.loads(decisions_file.read_text()) if decisions_file.exists() else {}
    sys.stdout.write(collate(findings, decisions))


if __name__ == "__main__":
    main()
