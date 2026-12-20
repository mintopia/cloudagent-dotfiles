# Cloud Agent Dotfiles

Setup of skills, plugins, hooks and settings for Cloud Agent workspaces, plus the local skills this repo authors.

## Grill UI

**Grill session**:
One run of a grilling interview, from first round to an empty frontier, presented in the browser.
A session is unfinished until it has a `finished.json`; the newest unfinished one is offered for resume.
_Avoid_: Grill, interview session

**Round**:
One batch of frontier questions with their recommended answers and the agent's notes, presented together.
_Avoid_: Step, page, batch

**Submission**:
The user's answers to one round, sent back as a whole.
_Avoid_: Response, reply

**Decision log**:
The running record of decisions a grill session has settled, kept beside its rounds and reloaded on resume.
_Avoid_: History, transcript

**Agent notes**:
Agent output attached to a round that isn't a question: findings, sub-agent reports, glossary and ADR changes.
_Avoid_: Commentary, log

**Docs changed**:
The glossary and ADR files a grill-with-docs session created or edited, listed in the summary panel and empty (hidden) otherwise.
_Avoid_: Changelog

**Shared understanding**:
The final Round of a grill session, posted once the frontier is empty. It summarises every decision and offers the end actions: To spec, To tickets, Keep grilling, End session.
_Avoid_: Summary page, wrap-up

**Done page**:
The page shown after the spec or tickets are published (`done.json`), linking to the spec or to every published issue.

**Tickets Round**:
A Round of type `tickets` showing a proposed `to-tickets` breakdown: a card per ticket, a dependency graph, per-ticket approve / merge / split / note controls and a granularity question. Revisions are new Rounds until approved.
_Avoid_: Breakdown page

## Mockup review

**Mockup review**:
One run of reviewing a set of Mockups in the browser, from the first Comment until the user finishes it. Unfinished reviews are offered for resume.
_Avoid_: Review session, design review

**Mockup**:
One page under review, shown as a tab: a self-contained HTML file or a page of a running site, local or remote.
_Avoid_: Design, screen, prototype

**Comment**:
One piece of feedback on a Mockup, with or without a Pin, kept as a thread with the agent's Replies. Records the page state and viewport width it was written at. Open until the user marks it Resolved.
_Avoid_: Feedback item, issue, note

**Pin**:
A point on a Mockup's element that a Comment is attached to. Detached when a Revision removes the element.
_Avoid_: Marker, annotation

**Batch**:
The open Comments sent to the agent together with *Send to agent*.
_Avoid_: Submission (that is a grill term)

**Reply**:
The agent's answer to one Comment in a Revision: Changed (what was done), Question (needs a decision first) or Declined (why not).
_Avoid_: Response

**Revision**:
The agent's update of the Mockups in response to one Batch, which the user then checks Comment by Comment: Resolved or Reopen.
_Avoid_: Iteration, pass
