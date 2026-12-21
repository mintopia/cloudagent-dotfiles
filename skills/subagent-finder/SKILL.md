---
name: subagent-finder
description: >
  Find a specialist subagent in the awesome-claude-code-subagents catalog (150+ agents across
  10 categories), which is not loaded by default. Use it before delegating a sizeable task that
  needs domain expertise (security, infrastructure, databases, a particular language or
  framework), or when the user asks to find, list or browse subagents. Skip it for small tasks
  and general research. Also use when the user types /subagents: this scans the project,
  recommends agents, and installs the ones the user selects.
---

# Subagent Finder

Search the [awesome-claude-code-subagents](https://github.com/VoltAgent/awesome-claude-code-subagents)
catalog to find specialist agents without loading the entire collection into context.

## When to use

- You need to delegate work to a subagent and want to pick the best specialist
- The user asks to find, list, or browse available agents
- A task would benefit from deep domain expertise (security, infrastructure, data, etc.)

## How it works

1. **Search** — Run the bundled search script with keywords describing the expertise needed:

   ```bash
   bash <skill-dir>/scripts/search.sh <keyword> [keyword...]
   ```

   Examples:
   ```bash
   bash <skill-dir>/scripts/search.sh security audit
   bash <skill-dir>/scripts/search.sh kubernetes deploy
   bash <skill-dir>/scripts/search.sh react frontend components
   bash <skill-dir>/scripts/search.sh database migration schema
   ```

   The script clones and caches the repo locally (`~/.cache/awesome-claude-code-subagents`),
   then searches agent frontmatter (name + description) by keyword. Results are ranked by
   number of keyword matches.

2. **Pick the agent**: choose the best match from its name, description and model, and say in one
   line which you chose and why. If the user asked to browse or compare agents, show the top 2-3
   matches and let them pick. If nothing fits, use a general-purpose subagent.

3. **Load and spawn**: read the full definition from the cached file path in the search results,
   then spawn a subagent with it:
   - In Claude Code: use the `Agent` tool with `subagent_type: general-purpose`, the definition's body at the start of the prompt, and the frontmatter model (`opus`, `sonnet`, `haiku`).
   - In Antigravity: register it with `define_subagent` and run `invoke_subagent` (map `opus` -> `pro`, `sonnet` -> `inherit`, `haiku` -> `flash`).

   Add this to the prompt, because catalogue definitions carry boilerplate that does not apply here:
   "There is no context manager to query. Ignore the sample JSON messages, and report only what you
   did and measured; the figures in sample reports are invented."

## Tips

- Use 2–3 keywords that describe the domain and task, not full sentences
- If no results match, the script shows available categories — use a category name as a keyword
- If the user's task spans multiple domains, search once per domain and combine the best matches
- The cached repo auto-updates every 24 hours; pass no special flags

## `/subagents` command — Project assessment and installation

When the user types `/subagents`, enter project assessment mode. This scans the current
project's tech stack, recommends matching agents, and installs the user's selections
permanently into the project.

### Step 1: Assess the project

Run the bundled assessment script to detect the tech stack:

```bash
bash <skill-dir>/scripts/assess.sh <project-root>
```

This outputs keyword groups (one per line) based on detected config files, languages,
frameworks, and infrastructure. Each line is a set of search keywords.

### Step 2: Search for each keyword group

For each line of output from the assessment, run the search script:

```bash
bash <skill-dir>/scripts/search.sh <keywords>
```

Collect all unique agents across all searches. Deduplicate by agent name.

### Step 3: Curate and present recommendations

The raw search results will include some noise — agents that match a keyword but aren't
relevant to the project (e.g., `wordpress-master` matching on "backend"). Before
presenting, filter out agents that clearly don't fit the detected stack. Read the
one-line description of each candidate and drop any that are irrelevant.

Show the user a table of the curated agents grouped by category, with name, model, and
a one-line description. Note which tech stack signal triggered each match. Let the user
select which agents to install — they can pick individual agents, all of them, or none.

### Step 4: Install selected agents

For each agent the user selects:

1. Read the full agent definition from the cached file path
2. Copy it to the project's agent directory:
   - Antigravity: `.agents/agents/<agent-name>.md` (loaded via `agy --agent <name>` or `invoke_subagent`)
   - Claude Code: `.claude/agents/<agent-name>.md` (loaded via `claude --agent <name>` or the `Agent` tool)
   - Dual-harness projects: install to both if both harnesses are used.

```bash
mkdir -p .agents/agents .claude/agents
cp <cached-agent-file> .agents/agents/<agent-name>.md
cp <cached-agent-file> .claude/agents/<agent-name>.md
```

After installation, list what was installed and explain that these agents are now
permanently available in the project via `--agent <name>` or subagent invocation.

### Step 5: Offer to re-run

Tell the user they can run `/subagents` again any time to reassess after adding new
dependencies or infrastructure.

## What NOT to do

- Don't load every agent file into context — that's the whole point of this skill
- Don't guess agent names from memory — always search, the catalog evolves
- Don't install agents permanently without user confirmation
