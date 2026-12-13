# Decision: The Home Repo uses cloudagent-dotfiles for shared setup

Status: accepted
Date: 2026-12-13

## Context

ADR 0021 made the Home Repo (`mintopia/home`) the owner of skills, config, hooks, the installer and the shared rules, with `cloudagent-dotfiles` to be archived. Cloud Agent workspaces still need `cloudagent-dotfiles`, so it was revived as a mirror of the Home Repo. Two full copies drifted: a change made in one had to be copied by hand to the other.

## Decision

- `cloudagent-dotfiles` is the single source for skills, `config/`, `hooks/`, `install.sh`, `statusline-command.sh`, `GLOSSARY.md`, `docs/` and the shared-rules block in `AGENTS.md`.
- The Home Repo keeps only its repo index: `AGENTS.md` (a copy of the shared-rules block plus the `repos/` pointers), `README.md` and `repos/*.md`. `cloudagent-dotfiles` sits in a gitignored subfolder like any other child repo.
- Setup on any machine is `cloudagent-dotfiles/install.sh`.

## Consequences

- One place to change skills and setup; no mirror to keep in step.
- The Home Repo's `AGENTS.md` carries a copy of the shared-rules block, like other child repos, and is updated by hand when the rules change.
- Issues and specs for skills and setup live in `cloudagent-dotfiles`.

## Supersedes

0021-dotfiles-become-the-home-repo.md
