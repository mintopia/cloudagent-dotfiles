#!/usr/bin/env bash
# Ground-truth skill catalogue for /ask-jess.
# Lists installed skills (name + description) across Antigravity and Claude Code
# skill directories, deduplicated by skill name (earlier directories win).
set -euo pipefail

dirs=()
if [ -n "${SKILLS_DIRS:-}" ]; then
  IFS=':' read -r -a dirs <<< "$SKILLS_DIRS"
elif [ -n "${CLAUDE_SKILLS_DIR:-}" ]; then
  dirs=("$CLAUDE_SKILLS_DIR")
else
  dirs=("$HOME/.gemini/config/skills" "$HOME/.agents/skills" "$HOME/.claude/skills")
fi

existing=()
for dir in "${dirs[@]}"; do
  [ -d "$dir" ] && existing+=("$dir")
done

if [ "${#existing[@]}" -eq 0 ]; then
  echo "No skills directory found" >&2
  exit 1
fi

seen="|"
count=0
lines=()

extract_frontmatter_description() {
  awk '
    /^---/{c++; next}
    c==1 && /^description:/{
      sub(/^description:[[:space:]]*/,""); v=$0
      if (v ~ /^[>|][0-9+-]*[[:space:]]*$/) { grab=1; next }
      print v; exit
    }
    c==1 && grab && /[^[:space:]]/{ sub(/^[[:space:]]+/,""); print; exit }
  ' "$1"
}

for skills_dir in "${existing[@]}"; do
  for d in "$skills_dir"/*/; do
    f="$d/SKILL.md"
    [ -f "$f" ] || continue
    name=$(awk '/^---/{c++;next} c==1 && /^name:/{sub(/^name:[[:space:]]*/,"");print;exit}' "$f")
    [ -n "$name" ] || name=$(basename "$d")
    case "$seen" in
      *"|$name|"*) continue ;;
    esac
    seen="${seen}${name}|"

    desc="$(extract_frontmatter_description "$f")"
    desc=${desc#\"}; desc=${desc%\"}
    [ "${#desc}" -gt 160 ] && desc="${desc:0:157}..."
    lines+=("$(printf '%-32s %s' "$name" "$desc")")
    count=$((count + 1))
  done
done

if [ "$count" -gt 0 ]; then
  printf '%s\n' "${lines[@]}" | sort
fi

echo
echo "$count skills across ${existing[*]}" >&2
