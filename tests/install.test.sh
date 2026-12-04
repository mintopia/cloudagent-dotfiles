#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
INSTALL="$REPO/install.sh"
PASS=0; FAIL=0

ok() {
  if eval "$2"; then PASS=$((PASS+1)); echo "  ✔ $1";
  else FAIL=$((FAIL+1)); echo "  ✘ $1  [$2]"; fi
}

STANDARD_UTILS=(bash jq sed awk grep cat cp mv rm mkdir mktemp ln chmod find basename dirname uname printf tr head tail touch env)

make_isolated_bin_with_stubs() {
  local bin="$1" log="$2"
  shift 2
  mkdir -p "$bin"
  for cmd in "${STANDARD_UTILS[@]}"; do
    local p; p="$(command -v "$cmd" 2>/dev/null || true)"
    [ -n "$p" ] && ln -sf "$p" "$bin/$cmd"
  done
  for stub in "$@"; do
    cat > "$bin/$stub" <<EOF
#!/usr/bin/env bash
printf '%s %s\n' "$stub" "\$*" >> "$log"
exit 0
EOF
    chmod +x "$bin/$stub"
  done
}

W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT

test_antigravity_only_off_cloudagent() {
  local h="$W/h1" b="$W/b1" l="$W/l1.log"
  mkdir -p "$h/.gemini/config"
  make_isolated_bin_with_stubs "$b" "$l" agy npx npm pipx fj git codex
  printf '{"mcpServers":{"existing":{"command":"foo"}}}\n' > "$h/.gemini/config/mcp_config.json"
  printf '# Existing rules\n' > "$h/.gemini/config/AGENTS.md"

  env -i HOME="$h" PATH="$b" bash "$INSTALL" --target antigravity >/dev/null 2>&1
  local rc=$?
  ok "antigravity-only install succeeds" '[ "$rc" -eq 0 ]'
  ok "installs local skills to ~/.agents/skills" '[ -f "$h/.agents/skills/adr/SKILL.md" ] && [ -f "$h/.agents/skills/visual-companion/scripts/launch-persistent.sh" ]'
  ok "skips cloudagent skill off Cloud Agent" '[ ! -d "$h/.agents/skills/cloudagent" ]'
  ok "does not create ~/.claude/settings.json" '[ ! -e "$h/.claude/settings.json" ]'
  ok "does not create ~/.claude/CLAUDE.md" '[ ! -e "$h/.claude/CLAUDE.md" ]'
  ok "does not install i-have-adhd to Antigravity" '[ ! -e "$h/.claude/output-styles/i-have-adhd.md" ] && ! grep -q "I Have ADHD" "$h/.gemini/config/AGENTS.md"'
  ok "syncs shared-rules into ~/.gemini/config/AGENTS.md" 'grep -q "<!-- shared-rules:start" "$h/.gemini/config/AGENTS.md" && grep -q "# Existing rules" "$h/.gemini/config/AGENTS.md"'
  ok "registers jcodemunch in mcp_config.json preserving existing" 'jq -e ".mcpServers.jcodemunch.command == \"jcodemunch-mcp\" and .mcpServers.existing.command == \"foo\"" "$h/.gemini/config/mcp_config.json" >/dev/null'
  ok "passes --agent antigravity (not claude-code) to npx skills" 'grep -q "npx .*--agent antigravity" "$l" && ! grep -q -- "--agent claude-code" "$l"'
  ok "links forgejo script into ~/.local/bin" '[ -L "$h/.local/bin/forgejo" ] && [ -x "$h/.local/bin/forgejo" ]'
  ok "does not write hooks.json off Cloud Agent" '[ ! -e "$h/.gemini/config/hooks.json" ]'

  env -i HOME="$h" PATH="$b" bash "$INSTALL" --target antigravity >/dev/null 2>&1
  ok "antigravity AGENTS.md sync is idempotent" '[ "$(grep -c "<!-- shared-rules:start" "$h/.gemini/config/AGENTS.md")" -eq 1 ]'

  : > "$h/.gemini/config/mcp_config.json"
  env -i HOME="$h" PATH="$b" bash "$INSTALL" --target antigravity >/dev/null 2>&1
  ok "handles 0-byte mcp_config.json created by Antigravity" 'jq -e ".mcpServers.jcodemunch.command == \"jcodemunch-mcp\"" "$h/.gemini/config/mcp_config.json" >/dev/null'
}

test_antigravity_in_cloudagent() {
  local h="$W/h2" b="$W/b2" l="$W/l2.log"
  mkdir -p "$h/.gemini/config"
  make_isolated_bin_with_stubs "$b" "$l" agy npx npm pipx fj git codex cloudagent
  printf '{"other":{"Stop":[{"type":"command","command":"x.sh"}]}}\n' > "$h/.gemini/config/hooks.json"

  env -i HOME="$h" PATH="$b" CLOUDAGENT_API_URL="https://ca.test" bash "$INSTALL" --target antigravity >/dev/null 2>&1
  ok "cloudagent skill installs to ~/.agents/skills on Cloud Agent" '[ -f "$h/.agents/skills/cloudagent/SKILL.md" ]'
  ok "cloudagent hook installs to ~/.gemini/config/hooks/" '[ -x "$h/.gemini/config/hooks/cloudagent-skill.sh" ]'
  ok "wires Antigravity hooks.json preserving existing hooks" 'jq -e ".[\"cloudagent-skill\"].SessionStart[0].command == \"$h/.gemini/config/hooks/cloudagent-skill.sh --format antigravity\" and .other.Stop[0].command == \"x.sh\"" "$h/.gemini/config/hooks.json" >/dev/null'

  : > "$h/.gemini/config/hooks.json"
  env -i HOME="$h" PATH="$b" CLOUDAGENT_API_URL="https://ca.test" bash "$INSTALL" --target antigravity >/dev/null 2>&1
  ok "handles 0-byte hooks.json" 'jq -e ".[\"cloudagent-skill\"].SessionStart[0].command == \"$h/.gemini/config/hooks/cloudagent-skill.sh --format antigravity\"" "$h/.gemini/config/hooks.json" >/dev/null'
}

test_dual_harness_and_cleanup() {
  local h="$W/h3" b="$W/b3" l="$W/l3.log"
  mkdir -p "$h/.claude/skills/quality-gate" "$h/.agents/skills/quality-gate" "$h/.gemini/config/skills/caveman" "$h/.claude/skills/codex-review"
  local root
  for root in .claude .agents; do
    mkdir -p "$h/$root/skills/show-me-your-work"
    printf 'keep\nRead [the adapter](../../docs/harness/claude-code.md) first.\n' > "$h/$root/skills/show-me-your-work/SKILL.md"
  done
  make_isolated_bin_with_stubs "$b" "$l" claude agy npx npm pipx fj git codex

  env -i HOME="$h" PATH="$b" bash "$INSTALL" --target all --cleanup >/dev/null 2>&1
  local rc=$?
  ok "dual-harness install + cleanup succeeds" '[ "$rc" -eq 0 ]'
  ok "cleanup purges deprecated skills from claude, agents and gemini" '[ ! -e "$h/.claude/skills/quality-gate" ] && [ ! -e "$h/.agents/skills/quality-gate" ] && [ ! -e "$h/.gemini/config/skills/caveman" ]'
  ok "cleanup purges codex-review" '[ ! -e "$h/.claude/skills/codex-review" ]'
  ok "strips the dead adapter link from show-me-your-work" '[ "$(cat "$h/.claude/skills/show-me-your-work/SKILL.md")" = keep ] && [ "$(cat "$h/.agents/skills/show-me-your-work/SKILL.md")" = keep ]'
  ok "installs local skills to both ~/.claude/skills and ~/.agents/skills" '[ -f "$h/.claude/skills/adr/SKILL.md" ] && [ -f "$h/.agents/skills/adr/SKILL.md" ]'
  ok "syncs shared-rules to both Claude and Antigravity AGENTS.md" 'grep -q "<!-- shared-rules:start" "$h/.claude/AGENTS.md" && grep -q "<!-- shared-rules:start" "$h/.gemini/config/AGENTS.md"'
  ok "installs i-have-adhd only to Claude" '[ -f "$h/.claude/output-styles/i-have-adhd.md" ] && ! grep -q "I Have ADHD" "$h/.gemini/config/AGENTS.md"'
  ok "registers jcodemunch for both harnesses" 'grep -q "claude mcp add -s user jcodemunch -- jcodemunch-mcp" "$l" && jq -e ".mcpServers.jcodemunch.command == \"jcodemunch-mcp\"" "$h/.gemini/config/mcp_config.json" >/dev/null'
  ok "passes both --agent flags to npx skills" 'grep -q "npx .*--agent claude-code --agent antigravity" "$l"'
}

test_auto_target_detection() {
  local h4="$W/h4" b4="$W/b4" l4="$W/l4.log"
  mkdir -p "$h4"
  make_isolated_bin_with_stubs "$b4" "$l4" agy npx npm pipx fj git codex
  env -i HOME="$h4" PATH="$b4" bash "$INSTALL" >/dev/null 2>&1
  ok "auto-detects Antigravity-only when only agy is present" '[ -f "$h4/.gemini/config/AGENTS.md" ] && [ ! -e "$h4/.claude/settings.json" ]'

  local h5="$W/h5" b5="$W/b5" l5="$W/l5.log"
  mkdir -p "$h5"
  make_isolated_bin_with_stubs "$b5" "$l5" claude npx npm pipx fj git codex
  env -i HOME="$h5" PATH="$b5" bash "$INSTALL" >/dev/null 2>&1
  ok "auto-detects Claude-only when only claude is present" '[ -f "$h5/.claude/settings.json" ] && [ ! -e "$h5/.gemini/config/AGENTS.md" ]'

  env -i HOME="$h5" PATH="$b5" bash "$INSTALL" >/dev/null 2>&1
  ok "user CLAUDE.md imports AGENTS.md exactly once after re-install" '[ "$(grep -cx "@AGENTS.md" "$h5/.claude/CLAUDE.md")" -eq 1 ]'
}

test_antigravity_only_off_cloudagent
test_antigravity_in_cloudagent
test_dual_harness_and_cleanup
test_auto_target_detection

echo "Passed: $PASS  Failed: $FAIL"
[ "$FAIL" -eq 0 ]
