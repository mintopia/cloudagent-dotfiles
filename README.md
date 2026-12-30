# Mintopia's Cloud Agent Dotfiles

Dotfiles for [Cloud Agent](https://cloudagent.mintopia.net) environments and this Mac, supporting both **Claude Code** and **Antigravity**. Automates the setup of plugins, skills, MCP servers, hooks, statusline, settings, and agent instructions for a new workspace.

This is the single source for shared skills, setup and the shared rules. The Home Repo (`mintopia/home`, at `~/Projects/personal`) keeps only the index of child repos and checks this repo out at `~/Projects/personal/cloudagent-dotfiles` (ADR 0024).

## Install

```bash
git clone https://github.com/mintopia/cloudagent-dotfiles.git ~/dotfiles
cd ~/dotfiles
./install.sh                  # auto-detects Claude Code and/or Antigravity
./install.sh --target all     # explicitly configure both harnesses
./install.sh --target antigravity
./install.sh --target claude
```

The script is idempotent and safe to run multiple times. Restart Claude Code and/or Antigravity after running for all changes to take effect.

Under the default `--target auto`, each harness is configured when its CLI (`claude` / `agy`) or config directory (`~/.claude` / `~/.gemini`) is present (both if neither is detected yet):

- **Shared**: local skills (`~/.claude/skills/` and `~/.agents/skills/`), third-party `npx skills` (`--agent claude-code` and/or `--agent antigravity`), `jcodemunch-mcp`, `@openai/codex`, Forgejo CLI (`fj`), shared rules in `AGENTS.md` (`~/.claude/AGENTS.md` and `~/.gemini/config/AGENTS.md`), and the Cloud Agent `SessionStart` hook (`~/.claude/settings.json` and `~/.gemini/config/hooks.json`).
- **Claude Code only**: plugins (`context-mode`, `frontend-design`), mods (`cache-tax`), statusline, `settings.json`, `keybindings.json`, and the native "I Have ADHD" output style (`~/.claude/output-styles/`).
- **Antigravity**: local and upstream skills in `~/.agents/skills/`, `jcodemunch` in `~/.gemini/config/mcp_config.json`, shared rules in `~/.gemini/config/AGENTS.md`, and (on Cloud Agent) `cloudagent-skill` in `~/.gemini/config/hooks.json`.

The **cloudagent skill** and the **cloudagent-skill hook** are installed only
when a Cloud Agent workspace is detected (the `cloudagent` CLI on `PATH` or the
`CLOUDAGENT_API_URL` env var). On other machines they are skipped; everything
else installs normally.

### Removing retired components

A plain run only adds and updates — it never removes anything. To also purge
components these dotfiles used to install but have since dropped:

```bash
./install.sh --cleanup
```

This uninstalls the plugins, marketplaces, and skills listed in the
`DEPRECATED_PLUGINS`, `DEPRECATED_MARKETPLACES`, and `DEPRECATED_SKILLS` arrays
near the top of `install.sh`, then continues with the normal install. It is safe
to re-run: anything already gone is reported and skipped. Retiring something in
future is a one-line addition to the relevant array.

Currently retired: the **superpowers** plugin, the **local-llm-development**
skill, the **quality-gate** skill, the **caveman** family, and the **impeccable**
plugin + marketplace (impeccable is now installed as a skill instead).

## What It Does

### Plugins

- [Context Mode](https://github.com/mksglu/context-mode) — context window protection and FTS5 knowledge base. Stays a plugin: its skills wrap the `ctx_*` MCP server and a PreToolUse routing hook that only the plugin provides.
- **Frontend Design** — Claude Code's `frontend-design` plugin skill (from the built-in `claude-plugins-official` marketplace), for building and refining UI.

(Impeccable used to be a plugin here; it is now installed as a skill — see below.)

### Mods

[Mods](https://code.claude.com/docs/en/plugins/mods/overview) change Claude Code's own interface and behaviour. They install like plugins (marketplace + `claude plugin install`) but need Claude Code 2.1.287 or later.

- [Cache Tax](https://github.com/karanb192/cache-tax) — keeps the prompt cache warm during breaks and guards cold sends. `/keepwarm` (default six hours, or e.g. `/keepwarm 90m`) pings the cache after 50 idle minutes; when you return to a cold context of 50k+ tokens it drops your message once and shows the estimated rewrite cost — resend to pay it, or `/clear`. `/cache-tax` shows the cache card. Needs a one-hour main cache (the subscription default; API-key sessions need `promptCacheTtl: "1h"`). Installed from the `karanb192/claude-code-mods` marketplace. See [ADR 0018](docs/decisions/0018-add-cache-tax-mod.md).

### MCP Servers

- [jCodeMunch](https://j.gravelle.us/jCodeMunch) — codebase indexing and analysis (via pipx/pip)

### CLI dependencies

- [`@openai/codex`](https://github.com/openai/codex) — the OpenAI Codex CLI, installed globally via npm (`npm i -g @openai/codex`, idempotent — skipped if `codex` is already on `PATH`). Required by the tsmura grill/codex skills.

### Skills

- **adr** — Architecture Decision Record enforcement and creation. Hard-blocks on conflicting ADRs, sequential numbering, `/adr` command for interactive creation.
- **cloudagent** — Complete `cloudagent` CLI reference and workspace conventions. Covers file/URL presentation (`open-file`, `open-url`), HTTP forwards for web servers (including the `wss://` and `0.0.0.0` binding requirements), and notifications.
- **comment-check**: Read-only comment-discipline gate (`/comment-check`). The check-only sibling of `no-comments`: dispatches a hostile critic (persona in `references/comment-critic.md`) over a scope, then reports its `COMMENT-CHECK: PASS`/`FAIL` verdict verbatim. Flags narration, workaround sermons, commented-out corpses, and unsafe lint/TS suppressions; never edits code, so it works as a critic quality gate.
- **consolidate-tests**: Verification-gated test consolidation (`/consolidate-tests`). Condenses a sprawling TDD-grown suite into fewer, faster tests (parameterise, lift setup, merge near-duplicate files, share fixtures) while a baseline→consolidate→prove loop guarantees coverage and behavioural guarantees are unchanged (coverage-diff per file + deliberate source break, escalating to mutation score for high-stakes suites). `techniques.md` holds the before/after pattern catalog.
- **fast-ci**: Purges tests that prove nothing, then makes CI 2x to 4x faster and cheaper (`/fast-ci [tests | ci]`, user-invoked). Takes a baseline, protects tests that caught real mistakes in the last 30 days, has cheap agents judge the rest, and ships measured PRs ranked by win and risk (ADR 0028).
- **deep-analysis**: Explicitly-invoked depth harness (`/deep-analysis`) that runs a diverge → refute → converge loop with fresh-context adversarial subagents, killing weak directions on majority-refute with the parent agent as final arbiter. For high-stakes design, architecture, and tradeoff calls where getting it right beats getting it fast.
- **findings-triage**: Turns any findings report (audit, code review, security or UX review) into user-owned decisions. The agent writes `findings.json`; a local key-protected page (served by `visual-companion --triage`) shows each finding with Resolve (and which fix) or Allow, plus notes, saving to `decisions.json` as you go; **Send to agent** hands back, and `scripts/collate.py` turns the decisions into Markdown for `/to-tickets`. Local server, not a claude.ai Artifact. See [ADR 0022](docs/decisions/0022-add-findings-triage-on-visual-companion.md).
- **mockup-review**: Review loop for HTML mockups or pages of a running site. A local key-protected page (served by `visual-companion --review`) shows each Mockup in an iframe at 1440/768/375; the user pins Comments to elements and sends them as a Batch; the agent edits the sources and replies per Comment (Changed, Question, Declined); the user marks each Resolved or Reopens it, and repeats. Running sites are proxied so Pins work and frame-blocking headers do not apply. See [ADR 0025](docs/decisions/0025-add-mockup-review-on-visual-companion.md).
- **grill-me-codex** (+ family) — Two-act plan hardening (`/grill-me-codex`). Act 1 interviews you one question at a time until intent is locked (the `grill-with-docs-codex` variant additionally challenges your plan against `CONTEXT.md`/ADRs and updates them inline); Act 2 hands the plan to Codex for adversarial cross-model review, converging via `VERDICT:APPROVED`/`REVISE`. Installs `grill-me-codex`, `grill-with-docs-codex`, and `codex-plan-review` via `npx skills add tsmura/grill-me-codex` from [tsmura's grill-me-codex](https://github.com/tsmura/grill-me-codex) (MIT); `codex-build` is skipped automatically (broken upstream `SKILL.md` YAML).
- **impeccable** — Frontend design/critique skill (`/impeccable`) covering UX review, visual hierarchy, accessibility, theming, and reusable design systems. Moved from a plugin to a skill in v2 (it is a single self-contained skill with no MCP/hooks), installed via `npx skills add pbakaus/impeccable` from [pbakaus/impeccable](https://github.com/pbakaus/impeccable).
- **mattpocock/skills** — All of [Matt Pocock's skills](https://github.com/mattpocock/skills) (MIT), installed via `npx skills add mattpocock/skills --skill '*' -g -y --copy`.
- **pickup** — Lightweight session recap (`/pickup`, or "where were we?") that reconstructs context from durable artifacts (session JSONL, git state, memory) instead of replaying the full conversation like `/resume`. Includes `scripts/extract_session.py`.
- **ponytail** (+ family) — Lazy-senior-dev mode (`/ponytail`): the smallest change that fully solves the task, with `lite`/`full`/`ultra` intensity levels. The full family is installed: `ponytail-review` (quality review of a change — logic, safety, load, test coverage, speed, and whether every line is needed), `ponytail-audit` (the same quality audit across the whole repo), `ponytail-debt` (harvest `shortcut:` and older `ponytail:` comments into a debt ledger), `ponytail-gain` (impact scoreboard), and `ponytail-help` (reference card). Installed via `npx skills add` from [DietrichGebert's ponytail](https://github.com/DietrichGebert/ponytail) (MIT).
- **show-me** — User-invoked (`/show-me`) visual explainer for the current topic: picks the smallest view that makes the point — pseudocode, call tree, component tree, shallow file tree, Mermaid diagram, diff, or a focused HTML artifact — with minimal prose. Installed via `npx skills add humanlayer/skills --skill show-me` from [humanlayer/skills](https://github.com/humanlayer/skills) (MIT); the rest of that repo is not installed. See [ADR 0019](docs/decisions/0019-add-show-me-skill.md).
- **roast** — Pressure-tests an idea before you build it (`/roast`). Convenes a 5-persona adversarial council (Contrarian, Expansionist, Logician, Researcher, Buyer) in parallel to attack and defend the idea from every angle, then a Judge synthesizes one `GO`/`RESHAPE`/`KILL` verdict with the cheapest test to de-risk it.
- **subagent-finder**: Searches the [awesome-claude-code-subagents](https://github.com/VoltAgent/awesome-claude-code-subagents) catalog (150+ agents) to find and run a specialist subagent without loading them all into context. Includes `/subagents` command to scan a project's tech stack, recommend matching agents, and install them to `.agents/agents/` and/or `.claude/agents/`.
- **ui-design** — User-invoked (`/ui-design`) UI/UX rulebook with concrete values: a 7-step build-and-verify process (classify surface → inventory content → tokens → layout → states → motion → Playwright verification incl. axe, keyboard, 320px/200% zoom) plus always-loaded rules for hierarchy, spacing, type, the WCAG 2.2 accessibility baseline, and loading/empty/error/destructive states. Branch files are disclosed by need: `PRODUCT-UI.md`, `MARKETING.md`, `COLOR.md`, `MOTION.md`, `FORMS.md`, `WIDGETS.md`, `RESPONSIVE.md`, `I18N.md`, `REVIEW.md`. Distilled from Kole Jain / uxpeak design videos and a deep-research pass over WCAG 2.2, APG, NN/g, Baymard and GOV.UK. User-invoked so it never competes with `impeccable` for triggers. See [ADR 0017](docs/decisions/0017-add-ui-design-skill.md).
- **visual-companion** — Browser-based visual companion that serves HTML mockups, wireframes, and diagrams to the user's browser and records their click selections, for design/frontend/architecture questions that are better *seen* than read. Vendored from the superpowers `brainstorming` skill (MIT, obra/superpowers) as a standalone skill so it survives the superpowers drop ([ADR 0002](docs/decisions/0002-drop-superpowers-and-retire-via-cleanup-flag.md)); made Cloud Agent-aware — `start-companion.sh` auto-creates a TLS `http-forward` and the patched `helper.js` upgrades the WebSocket to `wss://` on https pages, while off Cloud Agent it runs plain localhost. See [ADR 0014](docs/decisions/0014-vendor-visual-companion-as-standalone-skill.md).

#### pstack skills (see [ADR 0012](docs/decisions/0012-adopt-selected-pstack-skills.md))

A curated subset of [pstack](https://github.com/cursor/plugins/tree/main/pstack) (poteto's Cursor plugin), in two lanes. Most of pstack is deliberately **not** adopted — it duplicates skills we already run, and `poteto-mode` is skipped as a driver (it competes with ponytail + the wayfinder pipeline).

- **Installed from upstream, unchanged** (except that `install.sh` strips one dead link from `show-me-your-work`, ADR 0027) via `npx skills add cursor/plugins --skill …` (need no rework): **unslop** (cut AI tells from prose), **blast-radius** (prove what a change breaks by running code), **typescript-best-practices** (always-on for `.ts/.tsx`), **show-me-your-work** (TSV decision log for unattended runs).
- **Vendored as first-party skills** under `skills/` with light generic Cursor→Claude rework (model panel → Claude subagents + codex; UI driving → playwright; no ticket-MCP wiring):
  - **why** — evidence-backed design rationale; discovers MCPs at runtime and queries each evidence category in parallel.
  - **interrogate** — multi-model adversarial diff review (independent Claude subagents + a codex reviewer). Separate from `code-review`.
  - **create-verification-skill** / **maintain-verification-skill** — generate and maintain a per-repo skill that drives the app like a user (playwright for UI/web).
  - **reflect** — spawn review subagents over the transcript and route each learning into an edit on an existing skill.

The five cherry-picked pstack **principles** (type-system discipline, model the domain, idempotency, prove it works, guard the context window) are encoded as always-apply rules in the shared-rules block of `AGENTS.md`, not installed as skills.

#### ask-jess

- **ask-jess**: a router over the whole installed stack (`/ask-jess`). Given a situation, it points to the skill or flow that fits (the Matt Pocock idea→ship flow, the vendored pstack skills, ponytail mode, and the first-party skills here). Falls back to `scripts/catalog.sh`, which lists installed skills across `~/.gemini/config/skills`, `~/.agents/skills` and `~/.claude/skills`, when the situation isn't in its curated map.

Beyond what this repo installs, the `skills` CLI ships its own discovery tool: run `npx skills find [query]` to search for third-party skills without installing anything.

### Configuration

- **Statusline** — Custom statusline showing cwd, git branch, model, context bar chart, token counts (cumulative + per-call with read/write/cached), session cost estimate, and clock.
- **Settings** — Opus model, dark theme, dangerous mode skip, in-process teammate mode, 5% skill listing budget.
- **Git** — Global user name and email (Jessica Smith \<jess@mintopia.net\>).
- **Keybindings** — Shift+Enter for newline in chat.
- **Decision memory** — ADR-based decision tracking appended to user `AGENTS.md`, teaching agents to search for and respect existing architecture decisions.
- **Output style ("I Have ADHD")** — action-first output shaping (next step first, numbered steps, no preamble). Installed as a native Claude Code output style: `config/output-styles/i-have-adhd.md` is copied to `~/.claude/output-styles/` and `settings.json` sets `"outputStyle": "I Have ADHD"` to make it active.

## Cloudagent skill hook

`hooks/cloudagent-skill.sh` is a `SessionStart` hook that makes the agent always load
the `cloudagent` skill at the start of every session, so Cloud Agent workspace
conventions (presenting files/URLs, exposing web servers, notifications) are in
context before the agent does anything.

How it works:

- On `SessionStart`, the hook emits `additionalContext` for Claude Code (wired into
  `~/.claude/settings.json` via `hooks/settings-hooks.jq`) or `injectSteps` for
  Antigravity (wired into `~/.gemini/config/hooks.json` via `hooks/agy-hooks.jq`,
  passing `--format antigravity`; also auto-detected from stdin).
- It only fires inside a Cloud Agent workspace (detected via the `cloudagent` CLI on
  `PATH` or the `CLOUDAGENT_API_URL` env var), so it stays silent on other machines.

Configuration (environment variables):

| Var | Default | Meaning |
|-----|---------|---------|
| `CLOUDAGENT_SKILL_HOOK_DISABLE` | _(unset)_ | Set to any value to disable the hook. |

Run the hook tests with `bash hooks/tests/hooks.test.sh`.

`install.sh` also retires the old `harmonic-start` hook: if a previous install
wired it into `~/.claude/settings.json`, the script unwires it and deletes
`~/.claude/hooks/harmonic-start.sh`. This runs on every install (not only under
`--cleanup`) because a stale wiring would keep firing on each `SessionStart`.

## Structure

```
├── install.sh                              # Main setup script
├── statusline-command.sh                   # Custom Claude Code statusline
├── config/
│   ├── settings.json                       # Claude Code settings (incl. active outputStyle)
│   ├── keybindings.json                    # Keybinding overrides
│   └── output-styles/i-have-adhd.md        # "I Have ADHD" output style
├── hooks/
│   ├── cloudagent-skill.sh                 # SessionStart: load the cloudagent skill (Claude + Antigravity)
│   ├── settings-hooks.jq                   # Idempotent Claude Code SessionStart hook wiring
│   ├── agy-hooks.jq                        # Idempotent Antigravity SessionStart hook wiring
│   └── tests/hooks.test.sh                 # Hook + jq tests
├── skills/
│   ├── adr/SKILL.md                        # ADR enforcement and /adr command
│   ├── cloudagent/SKILL.md                 # CLI reference and workspace conventions
│   ├── consolidate-tests/
│   │   ├── SKILL.md                        # Verification-gated test consolidation loop
│   │   └── techniques.md                   # Before/after consolidation pattern catalog
│   ├── deep-analysis/SKILL.md              # Diverge→refute→converge depth harness
│   ├── fast-ci/
│   │   ├── SKILL.md                        # Baseline, phase choice, ranked final report
│   │   ├── purge.md                        # Good tests → verdicts → one PR
│   │   └── speed.md                        # Critical path → one PR per win
│   ├── findings-triage/
│   │   ├── SKILL.md                        # Findings → Resolve/Allow decisions → collate → tickets
│   │   ├── scripts/collate.py              # decisions.json + findings.json → Markdown
│   │   └── tests/collate.test.sh
│   ├── mockup-review/SKILL.md              # Pin Comments on mockups → Batch → Revision → check, repeat
│   ├── pickup/
│   │   ├── SKILL.md                        # /pickup session recap from artifacts
│   │   └── scripts/extract_session.py      # Session JSONL extractor
│   ├── roast/SKILL.md                      # 5-persona adversarial idea council
│   ├── subagent-finder/
│   │   ├── SKILL.md                        # Agent search and /subagents command
│   │   └── scripts/
│   │       ├── search.sh                   # Keyword search against agent catalog
│   │       └── assess.sh                   # Project tech stack scanner
│   ├── ui-design/
│   │   ├── SKILL.md                        # /ui-design steps + always-needed UI rules
│   │   └── *.md                            # Disclosed branches: product UI, marketing, colour, motion, forms, widgets, responsive, i18n, review
│   └── visual-companion/
│       ├── SKILL.md                        # Browser mockup/diagram companion
│       └── scripts/
│           ├── start-companion.sh          # Cloud Agent-aware launcher (auto http-forward)
│           ├── stop-companion.sh           # Teardown: remove forward + stop server
│           ├── helper.js                   # Client script (patched ws://→wss:// on https)
│           ├── grill-server.cjs            # Grill mode server (--grill)
│           ├── companion-server.cjs        # Shared helpers for the mode servers
│           ├── triage-server.cjs           # Triage mode server (--triage)
│           ├── triage-page.html            # Triage UI page
│           ├── review-server.cjs           # Mockup review mode server (--review)
│           ├── review-page.html            # Mockup review UI page
│           ├── ae-static.cjs + ae/         # Vendored Applied Entropy CSS, fonts, mark (served at /ae/)
│           └── …                           # server.cjs + start/stop-server + frame-template (upstream, AE-styled)
├── AGENTS.md                               # Home rules; shared-rules block synced to ~/.claude/AGENTS.md and ~/.gemini/config/AGENTS.md
├── repos/                                  # Pointers to child repos, one file per area
└── docs/decisions/
    └── 0001-serve-js-html-via-http-forward.md  # Use web server for interactive HTML
```
