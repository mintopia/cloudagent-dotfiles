#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
PASS=0; FAIL=0
ok() { if eval "$2"; then PASS=$((PASS+1)); echo "  ✔ $1"; else FAIL=$((FAIL+1)); echo "  ✘ $1  [$2]"; fi; }

S="$(mktemp -d)"; trap 'rm -rf "$S"' EXIT
cat > "$S/findings.json" <<'JSON'
{"title":"Demo","severities":[{"id":"must","label":"Must fix"},{"id":"nice","label":"Nice to have"}],
 "findings":[
  {"id":"1","severity":"must","title":"Leak","where":"a.php:1","options":[{"key":"a","label":"Hide","recommended":true},{"key":"b","label":"Rotate"}]},
  {"id":"2","severity":"must","title":"Race","options":[{"key":"a","label":"Lock"}]},
  {"id":"3","severity":"nice","title":"Dead","options":[{"key":"a","label":"Delete"}]},
  {"id":"4","severity":"nice","title":"Slow","options":[{"key":"a","label":"Cache"}]}]}
JSON
cat > "$S/decisions.json" <<'JSON'
{"1":{"decision":"resolve","approach":"b","note":"rotate keys too"},
 "2":{"decision":"resolve","approach":"a"},
 "3":{"decision":"allow","note":"kept for v2"}}
JSON
OUT="$(python3 "$HERE/../scripts/collate.py" "$S")"

ok "counts every finding"                 'grep -q "2 resolve · 1 allow · 1 undecided · 4 total" <<<"$OUT"'
ok "resolve lists the chosen fix"         'grep -q -- "- \*\*1. Leak\*\*: Rotate (\`a.php:1\`)" <<<"$OUT"'
ok "non-default choice is called out"     'grep -q "chose \"Rotate\" over the recommended fix; note: rotate keys too" <<<"$OUT"'
ok "allow notes are surfaced"             'grep -q "3. Dead\*\* (allow): note: kept for v2" <<<"$OUT"'
ok "default resolve without note not in notes" '! sed -n "/## Notes/,/## Resolve/p" <<<"$OUT" | grep -q "Race"'
ok "undecided findings are listed"        'sed -n "/## Undecided/,\$p" <<<"$OUT" | grep -q "4. Slow"'
ok "missing decisions file means all undecided" 'rm "$S/decisions.json"; python3 "$HERE/../scripts/collate.py" "$S" | grep -q "0 resolve · 0 allow · 4 undecided"'

echo; echo "collate: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
