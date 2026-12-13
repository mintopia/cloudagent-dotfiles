# Decision: Style the visual companion, grill and triage pages with Applied Entropy

Status: accepted
Date: 2026-12-13

## Context

The frame template, grill page and triage page each had their own look (system font and Apple blue; teal and IBM Plex). Applied Entropy (`applied-chaos/branding`, checked out as `ae-branding`) now has a full design system and component library, and these pages should follow it. Hosts that install these skills do not have `ae-branding`, and the pages are served from local servers with key-gated routes. ADR 0014 kept `server.cjs` and `frame-template.html` unmodified for easy re-sync with superpowers, which is now deprecated and purged.

## Decision

- Vendor `applied-entropy.css`, `applied-entropy-icons.css`, the Red Hat woff2 fonts (OFL) and the small flask marks into `skills/visual-companion/scripts/ae/`. Only woff2 is shipped; the vendored CSS drops the ttf fallbacks.
- Serve them at `/ae/` from all three servers via one module, `ae-static.cjs`: an allow-list built from the folder at start-up, served before the key check because brand assets are public and it lets the key-required page be branded too.
- Restyle `frame-template.html`, `grill-page.html`, `triage-page.html`, the server's waiting and key-required pages and the helper's paused overlay on `--ae-*` tokens and `ae-*` components. Frame class names stay so existing fragments keep working; old frame variables alias AE tokens.
- `server.cjs` and `frame-template.html` are now locally modified.

## Consequences

- Brand changes in `ae-branding` do not flow through automatically: re-copy `css/`, `fonts/*.woff2` and `assets/mark-small*.svg`, re-apply the ttf-fallback strip, and run the visual-companion tests. Vendored from `ae-branding` commit `1a75ef0`.
- About 400 KB more per install.
- Re-syncing `server.cjs` or `frame-template.html` from upstream now needs a merge.

## Supersedes

None. Amends ADR 0014's "vendored unmodified" rule for `server.cjs` and `frame-template.html`.
