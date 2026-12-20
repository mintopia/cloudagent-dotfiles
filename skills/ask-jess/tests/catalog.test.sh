#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CATALOG="$(cd "$HERE/../scripts" && pwd)/catalog.sh"
PASS=0; FAIL=0
ok() {
  if eval "$2"; then PASS=$((PASS+1)); echo "  ✔ $1";
  else FAIL=$((FAIL+1)); echo "  ✘ $1  [$2]"; fi
}

W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT

make_skill() {
  local dir="$1" name="$2" desc="$3"
  mkdir -p "$dir/$name"
  printf -- '---\nname: %s\ndescription: %s\n---\n# %s\n' "$name" "$desc" "$name" > "$dir/$name/SKILL.md"
}

mkdir -p "$W/claude" "$W/agents" "$W/gemini"
make_skill "$W/claude" "only-claude" "Claude skill"
make_skill "$W/claude" "shared"      "From claude"
make_skill "$W/agents" "only-agents" "Agents skill"
make_skill "$W/agents" "shared"      "From agents"
make_skill "$W/gemini" "only-gemini" "Gemini skill"
make_skill "$W/gemini" "shared"      "From gemini"

OUT="$(CLAUDE_SKILLS_DIR="$W/claude" bash "$CATALOG" 2>/dev/null)"
ok "CLAUDE_SKILLS_DIR still works" 'grep -q "^only-claude " <<<"$OUT" && ! grep -q "^only-agents " <<<"$OUT"'

OUT="$(SKILLS_DIRS="$W/gemini:$W/agents:$W/claude" bash "$CATALOG" 2>/dev/null)"
ok "SKILLS_DIRS merges all existing dirs" 'grep -q "^only-claude " <<<"$OUT" && grep -q "^only-agents " <<<"$OUT" && grep -q "^only-gemini " <<<"$OUT"'
ok "SKILLS_DIRS deduplicates shared skill" '[ "$(grep -c "^shared " <<<"$OUT")" -eq 1 ]'
ok "earlier dir wins precedence" 'grep -q "^shared .*From gemini" <<<"$OUT"'

OUT="$(SKILLS_DIRS="$W/missing:$W/agents" bash "$CATALOG" 2>/dev/null)"
ok "skips missing dirs without failing" 'grep -q "^only-agents " <<<"$OUT"'

mkdir -p "$W/home/.agents/skills" "$W/home/.claude/skills"
make_skill "$W/home/.agents/skills" "alpha" "In agents"
make_skill "$W/home/.claude/skills" "beta"  "In claude"
OUT="$(HOME="$W/home" bash "$CATALOG" 2>/dev/null)"
ok "default scan includes ~/.agents/skills and ~/.claude/skills" 'grep -q "^alpha " <<<"$OUT" && grep -q "^beta " <<<"$OUT"'

echo "Passed: $PASS  Failed: $FAIL"
[ "$FAIL" -eq 0 ]
