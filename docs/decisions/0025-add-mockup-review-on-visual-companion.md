# Decision: Add a `mockup-review` skill on visual-companion's review mode, proxying running sites

Status: accepted
Date: 2026-12-13

## Context

Mockups (self-contained HTML under `docs/mockups/` or `docs/design/`, or pages of a running site) are reviewed by describing problems in the terminal, which loses where on the page each point applies and makes the fix-check-repeat loop slow. Pinning feedback to an element needs the page to script the Mockup's DOM, which a browser only allows same-origin; many sites also refuse to be framed.

## Decision

- Add a model-invocable `mockup-review` skill and a `--review` mode in `visual-companion`, built like triage (ADR 0022): `review-server.cjs` and `review-page.html`, per-project port, key and forward, sessions in git-excluded `.review/`, files as the record (`batch-NNN.json` from the page, `revision-NNN.json` from Claude), one Batch with Claude at a time.
- Keep every review route under `/__review/`. Serve file Mockups from the project behind the key (dot folders refused), and serve a running site through a reverse proxy in the review server: one base URL per review; any other request is forwarded to it, including WebSocket upgrades for dev-server reload; frame-blocking headers are stripped and the review key is never forwarded; the key travels as a cookie so subresources pass.
- Both make the iframe same-origin with the page, so the page scripts it directly for Pins; nothing is injected into Mockups.
- Pins store a CSS selector path, offset and element excerpt, plus page state and viewport width, so they re-anchor after a Revision.

## Consequences

- The companion server can now forward traffic to an arbitrary site. It forwards only to the base URL Claude set for the review, and only for requests carrying the key cookie.
- One site per review. Remote sites whose login depends on cookies scoped to their own domain may not work through the proxy.
- Revisions edit sources in place; there is no before/after view.
- Retiring it: `git rm` the skill, `review-server.cjs`, `review-page.html` and its test, and the `--review` launcher branch.

## Supersedes

None. Extends ADR 0022's mode pattern to a third mode.
