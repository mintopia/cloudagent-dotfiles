# Decision: Dotfiles become the Home Repo

Status: superseded
Date: 2026-11-13

## Context
Shared skills, agent rules and setup lived in `cloudagent-dotfiles`, while generic rules were copied, diverging, across child repos. A single Home Repo should hold the shared material and point at the other repos.

## Decision
- `cloudagent-dotfiles`, with its history, becomes the Home Repo (`mintopia/home`, private) at `~/Projects/personal`. Child repos stay in gitignored subfolders.
- `AGENTS.md` holds a shared-rules block between `shared-rules` markers. It replaces `config/agents-append.md` and `decision-memory/`.
- `install.sh` replaces the marked block in `~/.claude/AGENTS.md` on every run instead of appending once.
- Child repos keep a copy of the block, because they may be checked out on their own.
- `repos/*.md` point at each child repo, grouped by area.

## Consequences
- Rule changes are made once here, then copied to child repos by hand.
- Cloud Agent workspaces must clone `mintopia/home` instead of `cloudagent-dotfiles`.
- `cloudagent-dotfiles` can be archived.

## Supersedes
None
