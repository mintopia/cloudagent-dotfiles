#!/usr/bin/env bash
set -euo pipefail

DOTFILES_DIR="$(cd "$(dirname "$0")" && pwd)"
CLAUDE_DIR="$HOME/.claude"
AGENTS_DIR="$HOME/.agents"
GEMINI_CONFIG_DIR="$HOME/.gemini/config"

info()  { printf '\033[36m▸\033[0m %s\n' "$*"; }
ok()    { printf '\033[32m✔\033[0m %s\n' "$*"; }
warn()  { printf '\033[33m⚠\033[0m %s\n' "$*"; }
err()   { printf '\033[31m✘\033[0m %s\n' "$*" >&2; }

usage() {
  cat <<'EOF'
Usage: ./install.sh [--cleanup] [--target auto|claude|antigravity|all]

  --cleanup           Also purge components these dotfiles used to install but
                      have since dropped (see the DEPRECATED_* lists in this
                      script). Off by default: a plain run only adds and
                      updates, never removes.
  --target <harness>  Which harness(es) to configure: auto (default), claude,
                      antigravity, or all. Under auto, each harness is enabled
                      when its CLI or config directory is present (both if
                      neither is detected yet).
  -h, --help          Show this help.
EOF
}

CLEANUP=false
TARGET="auto"
while [ $# -gt 0 ]; do
  case "$1" in
    --cleanup)
      CLEANUP=true
      ;;
    --target)
      if [ $# -lt 2 ]; then
        err "--target requires a value (auto|claude|antigravity|all)"
        exit 1
      fi
      TARGET="$2"
      shift
      ;;
    --target=*)
      TARGET="${1#--target=}"
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      err "Unknown option: $1"
      echo
      usage
      exit 1
      ;;
  esac
  shift
done

INSTALL_CLAUDE=false
INSTALL_AGY=false
case "$TARGET" in
  auto)
    if command -v claude >/dev/null 2>&1 || [ -d "$CLAUDE_DIR" ]; then
      INSTALL_CLAUDE=true
    fi
    if command -v agy >/dev/null 2>&1 || [ -d "$HOME/.gemini" ]; then
      INSTALL_AGY=true
    fi
    if [ "$INSTALL_CLAUDE" = false ] && [ "$INSTALL_AGY" = false ]; then
      INSTALL_CLAUDE=true
      INSTALL_AGY=true
    fi
    ;;
  claude)
    INSTALL_CLAUDE=true
    ;;
  antigravity)
    INSTALL_AGY=true
    ;;
  all)
    INSTALL_CLAUDE=true
    INSTALL_AGY=true
    ;;
  *)
    err "Unknown --target value: '$TARGET' (expected auto, claude, antigravity, or all)"
    exit 1
    ;;
esac

ensure_json_object() {
  local target="$1"
  if [ ! -s "$target" ] || ! grep -q '[^[:space:]]' "$target" 2>/dev/null; then
    printf '{}\n' > "$target"
  fi
}

jq_write_atomic() {
  local target="$1"; shift
  local tmp; tmp=$(mktemp)
  if jq "$@" > "$tmp" && [ -s "$tmp" ]; then
    mv "$tmp" "$target"
  else
    rm -f "$tmp"
    err "Failed to update $target via jq; left it unchanged"
    exit 1
  fi
}

DEPRECATED_PLUGINS=(
  "superpowers@claude-plugins-official"
  "impeccable@impeccable"
)
DEPRECATED_MARKETPLACES=(
  "impeccable"
)
DEPRECATED_SKILLS=(
  "local-llm-development"
  "quality-gate"
  "caveman"
  "caveman-commit"
  "caveman-review"
  "caveman-compress"
  "caveman-stats"
  "cavecrew"
  "caveman-help"
  "codex-review"
)

# Entries must be fully qualified (plugin@marketplace) so the cache path below
# can be derived unambiguously.
remove_plugin() {
  local plugin="$1"
  case "$plugin" in
    *@*) ;;
    *)   err "Expected plugin@marketplace, got: '$plugin'"; return ;;
  esac
  local name="${plugin%@*}" marketplace="${plugin##*@}"
  case "$name$marketplace" in
    *[/[:space:]]*|'') err "Refusing unsafe plugin spec: '$plugin'"; return ;;
  esac

  if command -v claude >/dev/null 2>&1; then
    if claude plugin list 2>/dev/null | grep -q "$plugin"; then
      info "Uninstalling plugin: $plugin"
      if claude plugin uninstall "$plugin"; then
        ok "Uninstalled: $plugin"
      else
        err "Failed to uninstall plugin: $plugin"
      fi
    else
      ok "Plugin not installed: $plugin"
    fi
  fi

  local cache="$CLAUDE_DIR/plugins/cache/$marketplace/$name"
  if [ -d "$cache" ]; then
    rm -rf "$cache"
    ok "Purged plugin cache: $marketplace/$name"
  fi
}

remove_marketplace() {
  local name="$1"
  command -v claude >/dev/null 2>&1 || return
  if ! claude plugin marketplace list 2>/dev/null | grep -q "$name"; then
    ok "Marketplace not configured: $name"
    return
  fi
  info "Removing marketplace: $name"
  if claude plugin marketplace remove "$name"; then
    ok "Removed marketplace: $name"
  else
    err "Failed to remove marketplace: $name"
  fi
}

assert_safe_skill_name() {
  case "$1" in
    ''|.|..|*/*)
      err "Refusing to remove unsafe skill name: '$1'"
      return 1
      ;;
  esac
}

remove_skill() {
  local name="$1"
  assert_safe_skill_name "$name" || return
  local roots=()
  if [ "$INSTALL_CLAUDE" = true ]; then roots+=("$CLAUDE_DIR/skills"); fi
  if [ "$INSTALL_AGY" = true ]; then roots+=("$AGENTS_DIR/skills" "$GEMINI_CONFIG_DIR/skills"); fi

  local removed=false dir target
  for dir in "${roots[@]}"; do
    target="$dir/$name"
    if [ -e "$target" ] || [ -L "$target" ]; then
      info "Removing skill: $name ($dir)"
      rm -rf "$target"
      ok "Removed skill: $name ($dir)"
      removed=true
    fi
  done
  if [ "$removed" = false ]; then
    ok "Skill not installed: $name"
  fi
}

run_cleanup() {
  info "Purging deprecated components..."
  local item
  if [ "$INSTALL_CLAUDE" = true ]; then
    for item in "${DEPRECATED_PLUGINS[@]}";      do remove_plugin "$item";      done
    for item in "${DEPRECATED_MARKETPLACES[@]}"; do remove_marketplace "$item"; done
  fi
  for item in "${DEPRECATED_SKILLS[@]}";         do remove_skill "$item";       done
  echo
}

claude_install_plugin() {
  local name="$1" marketplace="$2"
  if claude plugin list 2>/dev/null | grep -q "$name@$marketplace"; then
    ok "Plugin already installed: $name"
    return
  fi
  info "Installing plugin: $name from $marketplace"
  if claude plugin install "$name@$marketplace"; then
    ok "Installed: $name"
  else
    err "Failed to install plugin: $name"
  fi
}

claude_add_marketplace() {
  local repo="$1" name="$2"
  if claude plugin marketplace list 2>/dev/null | grep -q "$name"; then
    ok "Marketplace already added: $name"
    return
  fi
  info "Adding marketplace: $repo"
  if claude plugin marketplace add "$repo"; then
    ok "Added marketplace: $name"
  else
    err "Failed to add marketplace: $repo"
  fi
}

targets_label=""
if [ "$INSTALL_CLAUDE" = true ]; then targets_label="Claude Code"; fi
if [ "$INSTALL_AGY" = true ]; then
  targets_label="${targets_label:+$targets_label + }Antigravity"
fi
info "Setting up Cloud Agent dotfiles ($targets_label)..."
echo

# Detect a Cloud Agent workspace the same way the skill and hook do: the
# `cloudagent` CLI on PATH or the CLOUDAGENT_API_URL env var. The cloudagent
# skill and the cloudagent-skill hook are installed ONLY in that environment;
# elsewhere they are skipped.
if command -v cloudagent >/dev/null 2>&1 || [ -n "${CLOUDAGENT_API_URL:-}" ]; then
  IS_CLOUDAGENT=true
  info "Cloud Agent workspace detected: cloudagent skill + hook will install"
else
  IS_CLOUDAGENT=false
  warn "No Cloud Agent workspace detected: skipping cloudagent skill + hook"
fi
echo

# Purge before installing, so a removal can never race a fresh install.
if [ "$CLEANUP" = true ]; then
  run_cleanup
fi

install_claude_plugins() {
  mkdir -p "$CLAUDE_DIR"
  if command -v claude >/dev/null 2>&1; then
    info "Configuring Claude Code plugin marketplaces..."
    claude_add_marketplace "mksglu/context-mode" "context-mode"
    claude_add_marketplace "karanb192/claude-code-mods" "claude-code-mods"
    echo

    # context-mode stays a plugin: its ctx_* MCP server and PreToolUse routing hook ship only in plugin packaging.
    info "Installing Claude Code plugins..."
    claude_install_plugin "context-mode" "context-mode"
    claude_install_plugin "frontend-design" "claude-plugins-official"

    # Mods install like plugins but need Claude Code 2.1.287+ to load.
    info "Installing Claude Code mods..."
    claude_install_plugin "cache-tax" "claude-code-mods"

    if [ -f "$DOTFILES_DIR/hooks/patch-context-mode-localhost.mjs" ] && command -v node >/dev/null 2>&1; then
      info "Patching context-mode hook to allow localhost..."
      if CLAUDE_DIR="$CLAUDE_DIR" node "$DOTFILES_DIR/hooks/patch-context-mode-localhost.mjs"; then
        ok "context-mode localhost bypass applied"
      else
        warn "context-mode localhost patch did not apply (hook may have changed upstream)"
      fi
    fi
    echo
  else
    warn "claude CLI not found: skipping Claude Code plugins and mods"
    echo
  fi
}

if [ "$INSTALL_CLAUDE" = true ]; then
  install_claude_plugins
fi

# ---------------------------------------------------------------------------
# MCP Servers
# ---------------------------------------------------------------------------

info "Configuring MCP servers..."

JCODEMUNCH_REPO="https://github.com/jgravelle/jcodemunch-mcp.git"

if command -v pipx >/dev/null 2>&1; then
  JCODEMUNCH_CMD="pipx"
elif command -v pip >/dev/null 2>&1; then
  JCODEMUNCH_CMD="pip"
else
  err "Neither pipx nor pip found: cannot install jcodemunch-mcp"
  JCODEMUNCH_CMD=""
fi

if [ -n "$JCODEMUNCH_CMD" ]; then
  info "Installing jcodemunch-mcp via $JCODEMUNCH_CMD from $JCODEMUNCH_REPO..."
  if "$JCODEMUNCH_CMD" install "git+$JCODEMUNCH_REPO" 2>/dev/null; then
    ok "Installed jcodemunch-mcp via $JCODEMUNCH_CMD"
  else
    warn "jcodemunch-mcp may already be installed, continuing..."
  fi

  if [ "$INSTALL_CLAUDE" = true ] && command -v claude >/dev/null 2>&1; then
    if grep -q '"jcodemunch"' "$HOME/.claude.json" 2>/dev/null; then
      ok "Claude MCP server already configured: jcodemunch"
    else
      info "Adding jcodemunch MCP server to Claude Code..."
      if claude mcp add -s user jcodemunch -- jcodemunch-mcp; then
        ok "Added Claude MCP server: jcodemunch"
      else
        err "Failed to add jcodemunch MCP server to Claude Code"
      fi
    fi
  fi

  if [ "$INSTALL_AGY" = true ]; then
    mkdir -p "$GEMINI_CONFIG_DIR"
    AGY_MCP_FILE="$GEMINI_CONFIG_DIR/mcp_config.json"
    ensure_json_object "$AGY_MCP_FILE"
    jq_write_atomic "$AGY_MCP_FILE" \
      '(.mcpServers //= {}) | .mcpServers.jcodemunch = ((.mcpServers.jcodemunch // {}) + {command: "jcodemunch-mcp"})' \
      "$AGY_MCP_FILE"
    ok "Configured Antigravity MCP server: jcodemunch ($AGY_MCP_FILE)"
  fi
fi
echo

info "Installing npm global dependencies..."
if command -v npm >/dev/null 2>&1; then
  if command -v codex >/dev/null 2>&1; then
    ok "Already installed: @openai/codex"
  else
    info "Installing @openai/codex..."
    if npm install -g @openai/codex; then
      ok "Installed: @openai/codex"
    else
      err "Failed to install @openai/codex"
    fi
  fi
else
  err "npm not found: cannot install @openai/codex"
fi
echo

# ---------------------------------------------------------------------------
# Forgejo CLI (fj), used by the forgejo skill
# ---------------------------------------------------------------------------

FJ_VERSION="v0.7.0"
info "Installing Forgejo CLI (fj)..."
if command -v fj >/dev/null 2>&1; then
  ok "Already installed: fj"
elif [ "$(uname -s)" = "Darwin" ] && command -v brew >/dev/null 2>&1; then
  if brew install forgejo-cli; then ok "Installed: fj (brew)"; else err "Failed to install forgejo-cli via brew"; fi
elif [ "$(uname -s)" = "Linux" ]; then
  fj_arch="$(uname -m)"; [ "$fj_arch" = "arm64" ] && fj_arch="aarch64"
  mkdir -p "$HOME/.local/bin"
  if curl -fsSL "https://codeberg.org/forgejo-contrib/forgejo-cli/releases/download/$FJ_VERSION/forgejo-cli-$fj_arch-linux.tar.gz" \
      | tar xz -C "$HOME/.local/bin" fj; then
    ok "Installed: fj $FJ_VERSION ($fj_arch)"
  else
    err "Failed to install fj $FJ_VERSION for $fj_arch"
  fi
else
  err "No install method for fj on this platform"
fi
echo

remove_stale_harmonic_hook() {
  local hooks_dir="$CLAUDE_DIR/hooks"
  local stale_hook="$hooks_dir/harmonic-start.sh"
  if [ -f "$CLAUDE_DIR/settings.json" ] \
     && grep -q 'harmonic-start.sh' "$CLAUDE_DIR/settings.json" 2>/dev/null; then
    info "Removing stale harmonic-start hook wiring from settings.json..."
    jq_write_atomic "$CLAUDE_DIR/settings.json" '
      (.hooks.SessionStart) |= ((. // [])
        | map(.hooks |= map(select((.command // "") | endswith("harmonic-start.sh") | not)))
        | map(select((.hooks | length) > 0)))
    ' "$CLAUDE_DIR/settings.json"
    ok "Unwired harmonic-start hook from settings.json"
  fi
  if [ -e "$stale_hook" ]; then
    rm -f "$stale_hook"
    ok "Removed stale hook file: harmonic-start.sh"
  fi
}

configure_claude_code() {
  info "Setting up Claude Code statusline..."
  cp "$DOTFILES_DIR/statusline-command.sh" "$CLAUDE_DIR/statusline-command.sh"
  chmod +x "$CLAUDE_DIR/statusline-command.sh"
  ok "Statusline installed"
  echo

  info "Configuring Claude Code settings..."
  if [ -f "$CLAUDE_DIR/settings.json" ]; then
    jq_write_atomic "$CLAUDE_DIR/settings.json" \
      -s '.[0] * .[1]' "$CLAUDE_DIR/settings.json" "$DOTFILES_DIR/config/settings.json"
    ok "Merged settings.json"
  else
    cp "$DOTFILES_DIR/config/settings.json" "$CLAUDE_DIR/settings.json"
    ok "Installed settings.json"
  fi

  jq_write_atomic "$CLAUDE_DIR/settings.json" \
     --arg cmd "$CLAUDE_DIR/statusline-command.sh" \
     '.statusLine = {type: "command", command: $cmd}' \
     "$CLAUDE_DIR/settings.json"
  ok "Wired statusline into settings.json"

  # Native Claude Code output style (ADR 0009); kept Claude-only.
  info "Installing Claude Code output style..."
  OUTPUT_STYLES_DIR="$CLAUDE_DIR/output-styles"
  mkdir -p "$OUTPUT_STYLES_DIR"
  cp "$DOTFILES_DIR/config/output-styles/i-have-adhd.md" "$OUTPUT_STYLES_DIR/i-have-adhd.md"
  ok "Installed output style: I Have ADHD"
  echo

  remove_stale_harmonic_hook
  echo

  if [ "$IS_CLOUDAGENT" = true ]; then
    info "Installing Claude Code hooks..."
    HOOKS_DIR="$CLAUDE_DIR/hooks"
    mkdir -p "$HOOKS_DIR"
    cp "$DOTFILES_DIR/hooks/cloudagent-skill.sh" "$HOOKS_DIR/cloudagent-skill.sh"
    chmod +x "$HOOKS_DIR/cloudagent-skill.sh"
    ok "Installed Claude cloudagent-skill.sh"

    SESSION_START_CMD="$HOOKS_DIR/cloudagent-skill.sh"
    jq_write_atomic "$CLAUDE_DIR/settings.json" \
       --arg session_start_cmd "$SESSION_START_CMD" \
       -f "$DOTFILES_DIR/hooks/settings-hooks.jq" \
       "$CLAUDE_DIR/settings.json"
    ok "Wired cloudagent-skill hook into Claude settings.json"
    echo
  else
    info "Skipping Claude Code hooks (not a Cloud Agent workspace)"
    echo
  fi

  cp "$DOTFILES_DIR/config/keybindings.json" "$CLAUDE_DIR/keybindings.json"
  ok "Installed keybindings.json"
  echo
}

install_antigravity_hooks() {
  if [ "$IS_CLOUDAGENT" = true ]; then
    info "Installing Antigravity hooks..."
    AGY_HOOKS_DIR="$GEMINI_CONFIG_DIR/hooks"
    AGY_HOOKS_FILE="$GEMINI_CONFIG_DIR/hooks.json"
    mkdir -p "$AGY_HOOKS_DIR"
    cp "$DOTFILES_DIR/hooks/cloudagent-skill.sh" "$AGY_HOOKS_DIR/cloudagent-skill.sh"
    chmod +x "$AGY_HOOKS_DIR/cloudagent-skill.sh"
    ok "Installed Antigravity cloudagent-skill.sh"

    ensure_json_object "$AGY_HOOKS_FILE"
    jq_write_atomic "$AGY_HOOKS_FILE" \
      --arg session_start_cmd "$AGY_HOOKS_DIR/cloudagent-skill.sh --format antigravity" \
      -f "$DOTFILES_DIR/hooks/agy-hooks.jq" \
      "$AGY_HOOKS_FILE"
    ok "Wired cloudagent-skill hook into $AGY_HOOKS_FILE"
    echo
  else
    info "Skipping Antigravity hooks (not a Cloud Agent workspace)"
    echo
  fi
}

if [ "$INSTALL_CLAUDE" = true ]; then
  configure_claude_code
fi

if [ "$INSTALL_AGY" = true ]; then
  install_antigravity_hooks
fi

RULES=$(sed -n '/<!-- shared-rules:start/,/<!-- shared-rules:end -->/p' "$DOTFILES_DIR/AGENTS.md")
if [ -z "$RULES" ]; then
  err "Shared-rules markers not found in $DOTFILES_DIR/AGENTS.md"
  exit 1
fi

sync_shared_rules() {
  local target="$1"
  mkdir -p "$(dirname "$target")"
  touch "$target"
  local tmp; tmp=$(mktemp)
  sed '/<!-- shared-rules:start/,/<!-- shared-rules:end -->/d' "$target" > "$tmp"
  printf '%s\n' "$RULES" >> "$tmp"
  mv "$tmp" "$target"
  ok "Synced shared rules into $target"
}

info "Syncing shared rules into user AGENTS.md..."
if [ "$INSTALL_CLAUDE" = true ]; then sync_shared_rules "$CLAUDE_DIR/AGENTS.md"; fi
if [ "$INSTALL_AGY" = true ]; then sync_shared_rules "$GEMINI_CONFIG_DIR/AGENTS.md"; fi

# Claude Code loads ~/.claude/CLAUDE.md, never AGENTS.md, so import it from there.
if [ "$INSTALL_CLAUDE" = true ]; then
  USER_CLAUDE_MD="$CLAUDE_DIR/CLAUDE.md"
  touch "$USER_CLAUDE_MD"
  if ! grep -qx '@AGENTS.md' "$USER_CLAUDE_MD"; then
    printf '@AGENTS.md\n' >> "$USER_CLAUDE_MD"
  fi
  ok "User CLAUDE.md imports AGENTS.md"
fi
echo

# ---------------------------------------------------------------------------
# Skills
# ---------------------------------------------------------------------------

INSTALLED_SKILLS=()

copy_local_skills() {
  local dest="$1" record="$2"
  mkdir -p "$dest"
  local skill_dir skill_name action res_dir
  for skill_dir in "$DOTFILES_DIR"/skills/*/; do
    skill_name="$(basename "$skill_dir")"
    if [ "$skill_name" = "cloudagent" ] && [ "$IS_CLOUDAGENT" != true ]; then
      if [ "$record" = true ]; then info "Skipping cloudagent skill (not a Cloud Agent workspace)"; fi
      continue
    fi
    action="Installed"
    if [ -d "$dest/$skill_name" ] && [ -f "$dest/$skill_name/SKILL.md" ]; then action="Updated"; fi
    mkdir -p "$dest/$skill_name"
    cp "$skill_dir/SKILL.md" "$dest/$skill_name/SKILL.md"
    find "$skill_dir" -maxdepth 1 -name '*.md' ! -name 'SKILL.md' -exec cp {} "$dest/$skill_name/" \;
    for res_dir in scripts references assets; do
      if [ -d "$skill_dir/$res_dir" ]; then
        cp -r "$skill_dir/$res_dir" "$dest/$skill_name/"
      fi
    done
    ok "$action skill: $skill_name ($dest)"
    if [ "$record" = true ]; then INSTALLED_SKILLS+=("$skill_name"); fi
  done
}

info "Installing local skills..."
recorded=false
if [ "$INSTALL_CLAUDE" = true ]; then
  copy_local_skills "$CLAUDE_DIR/skills" true
  recorded=true
fi
if [ "$INSTALL_AGY" = true ]; then
  if [ "$recorded" = true ]; then
    copy_local_skills "$AGENTS_DIR/skills" false
  else
    copy_local_skills "$AGENTS_DIR/skills" true
  fi
fi

mkdir -p "$HOME/.local/bin"
FORGEJO_SCRIPT=""
if [ "$INSTALL_AGY" = true ] && [ -f "$AGENTS_DIR/skills/forgejo/scripts/forgejo.py" ]; then
  FORGEJO_SCRIPT="$AGENTS_DIR/skills/forgejo/scripts/forgejo.py"
elif [ -f "$CLAUDE_DIR/skills/forgejo/scripts/forgejo.py" ]; then
  FORGEJO_SCRIPT="$CLAUDE_DIR/skills/forgejo/scripts/forgejo.py"
fi
if [ -n "$FORGEJO_SCRIPT" ]; then
  chmod +x "$FORGEJO_SCRIPT"
  ln -sf "$FORGEJO_SCRIPT" "$HOME/.local/bin/forgejo"
  ok "Linked forgejo script into ~/.local/bin"
fi

NPX_AGENT_FLAGS=()
if [ "$INSTALL_CLAUDE" = true ]; then NPX_AGENT_FLAGS+=(--agent claude-code); fi
if [ "$INSTALL_AGY" = true ]; then NPX_AGENT_FLAGS+=(--agent antigravity); fi

# mattpocock/skills: installed by explicit name (glob --all fails intermittently).
MATTPOCOCK_SKILLS=(
  ask-matt
  claude-handoff
  code-review
  codebase-design
  diagnosing-bugs
  domain-modeling
  git-guardrails-claude-code
  grill-me
  grill-with-docs
  grilling
  handoff
  implement
  implement-spec
  improve-codebase-architecture
  loop-me
  migrate-to-shoehorn
  pr
  prototype
  research
  resolving-merge-conflicts
  retro
  scaffold-exercises
  setup-matt-pocock-skills
  setup-pre-commit
  setup-ts-deep-modules
  tdd
  teach
  to-questionnaire
  to-spec
  to-tickets
  triage
  wait-what
  wayfinder
  wizard
  writing-beats
  writing-for-agents
  writing-fragments
  writing-shape
)
mp_skill_flags=()
for s in "${MATTPOCOCK_SKILLS[@]}"; do
  mp_skill_flags+=(--skill "$s")
done
info "Installing ${#MATTPOCOCK_SKILLS[@]} mattpocock/skills by name..."
if npx -y skills add mattpocock/skills "${mp_skill_flags[@]}" "${NPX_AGENT_FLAGS[@]}" -g -y --copy; then
  ok "Installed mattpocock/skills (${#MATTPOCOCK_SKILLS[@]} named)"
else
  err "Failed to install mattpocock/skills"
fi
echo

# pstack (cursor/plugins): four upstream skills that need no rework (ADR 0012).
PSTACK_SKILLS=(
  unslop
  blast-radius
  typescript-best-practices
  show-me-your-work
)
pstack_skill_flags=()
for s in "${PSTACK_SKILLS[@]}"; do
  pstack_skill_flags+=(--skill "$s")
done
info "Installing ${#PSTACK_SKILLS[@]} pstack skills by name..."
if npx -y skills add cursor/plugins "${pstack_skill_flags[@]}" "${NPX_AGENT_FLAGS[@]}" -g -y --copy; then
  ok "Installed pstack skills (${#PSTACK_SKILLS[@]} named)"
else
  err "Failed to install pstack skills"
fi
# Upstream links an adapter doc that only exists inside its own plugin.
for skills_root in "$CLAUDE_DIR/skills" "$AGENTS_DIR/skills"; do
  adapter_skill="$skills_root/show-me-your-work/SKILL.md"
  if [ -f "$adapter_skill" ] && grep -q 'docs/harness/claude-code\.md' "$adapter_skill"; then
    tmp=$(mktemp)
    sed '/docs\/harness\/claude-code\.md/d' "$adapter_skill" > "$tmp"
    cat "$tmp" > "$adapter_skill"
    rm -f "$tmp"
    ok "Removed dead adapter link: $adapter_skill"
  fi
done
echo

THIRDPARTY_REPOS=(
  "pbakaus/impeccable|impeccable skill"
  "DietrichGebert/ponytail|ponytail family"
  "tsmura/grill-me-codex|grill + codex-plan-review family"
  "petergyang/no-ai-slop|no-ai-slop skill"
)
for entry in "${THIRDPARTY_REPOS[@]}"; do
  repo="${entry%%|*}"
  label="${entry#*|}"
  info "Installing $repo ($label)..."
  if npx -y skills add "$repo" "${NPX_AGENT_FLAGS[@]}" -g -y --copy; then
    ok "Installed $repo"
  else
    err "Failed to install $repo"
  fi
done
echo

info "Installing humanlayer/skills (show-me)..."
if npx -y skills add humanlayer/skills --skill show-me "${NPX_AGENT_FLAGS[@]}" -g -y --copy; then
  ok "Installed humanlayer/skills (show-me)"
else
  err "Failed to install humanlayer/skills (show-me)"
fi
echo

# ---------------------------------------------------------------------------
# Git
# ---------------------------------------------------------------------------

info "Configuring git..."
git config --global user.name "Jessica Smith"
git config --global user.email "jess@mintopia.net"
ok "Git user: Jessica Smith <jess@mintopia.net>"
echo

# ---------------------------------------------------------------------------
# Done
# ---------------------------------------------------------------------------

printf '\033[32m━━━ Setup complete (%s) ━━━\033[0m\n' "$targets_label"
echo
skills_joined=$(printf ', %s' "${INSTALLED_SKILLS[@]}"); skills_joined=${skills_joined:2}
echo "Installed:"
if [ "$INSTALL_CLAUDE" = true ]; then
  echo "  Plugins:     context-mode, frontend-design (Claude Code)"
  echo "  Mods:        cache-tax (Claude Code)"
fi
echo "  MCP servers: jcodemunch ($targets_label)"
echo "  npm:         @openai/codex"
echo "  Skills:      $skills_joined"
echo "  Skills (mp): ${#MATTPOCOCK_SKILLS[@]} mattpocock/skills (named)"
echo "  Skills (ps): ${#PSTACK_SKILLS[@]} pstack skills (named)"
echo "  Skills (3p): impeccable, ponytail family, tsmura grill/codex family, no-ai-slop, show-me (via npx skills)"
if [ "$IS_CLOUDAGENT" = true ]; then
  echo "  Hooks:       cloudagent-skill (SessionStart, $targets_label)"
else
  echo "  (cloudagent skill + hook skipped: not a Cloud Agent workspace)"
fi
if [ "$INSTALL_CLAUDE" = true ]; then
  echo "  Output style: I Have ADHD (~/.claude/output-styles, Claude Code only)"
  echo "  Statusline:  ~/.claude/statusline-command.sh"
  echo "  Settings:    ~/.claude/settings.json"
  echo "  Keybindings: ~/.claude/keybindings.json"
  echo "  AGENTS.md:   ~/.claude/AGENTS.md (shared rules)"
fi
if [ "$INSTALL_AGY" = true ]; then
  echo "  Skills dir:  ~/.agents/skills"
  echo "  MCP config:  ~/.gemini/config/mcp_config.json"
  echo "  AGENTS.md:   ~/.gemini/config/AGENTS.md (shared rules)"
fi
echo "  Git:         Jessica Smith <jess@mintopia.net>"
if [ "$CLEANUP" = true ]; then
  purged_joined=$(printf ', %s' \
    "${DEPRECATED_PLUGINS[@]}" "${DEPRECATED_MARKETPLACES[@]}" "${DEPRECATED_SKILLS[@]}")
  echo
  echo "Purged (--cleanup):"
  echo "  ${purged_joined:2}"
fi
echo
echo "Restart your agent harness ($targets_label) for all changes to take effect."
