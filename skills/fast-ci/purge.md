# Purge

Expect to delete a lot: the working assumption is that half the suite could go unnoticed. A test stays because it has evidence or a clear job, not because it exists.

## 1. Find the good tests

A **good test** has caught a real mistake: it failed, and the fix changed the code rather than the test. Search the last 30 days of:

- **CI failures on PRs**: the failing test names in each failed run (all attempts, as in the baseline), matched to the commit that turned the run green.
- **Local agent runs**: failing test output in this project's session transcripts, `~/.claude/projects/<project-path-with-dashes>/*.jsonl`, including any worktree's directory, plus other agents' transcripts if they exist. Extract with a script; the files are too large to read.

Record each good test with its evidence (run URL or session file, and the mistake it caught). Good tests are kept and skip the next step.

Done when every failed run and every transcript in the window has been searched.

## 2. Judge the rest

Run a workflow (the Workflow tool, or parallel subagents where there is none) that fans the remaining test files out to small, cheap agents such as Haiku. Give each a small batch of files, the source those files cover, and this rubric. Scale the number of agents to the suite.

Each test gets one verdict:

- **Delete**, naming the reason:
  - `cannot-fail`: no plausible bug in our code turns it red.
  - `types-prove-it`: the type checker already rejects the failure.
  - `tests-the-framework`: it exercises a library or a mock, not our code.
  - `removed-feature`: it checks that something deleted is still gone.
- **Trim**: it has a job, but carries cases, assertions or setup that match a delete reason. Name what to cut.
- **Keep**: name the bug it would catch.

A flake gets a verdict like any other test. If it is kept, fix its cause in this PR.

Done when every test in the suite is either a good test or has a verdict.

## 3. Check and apply

Cheap agents misjudge, so review every delete and trim yourself against the source before applying it; an unconvincing reason becomes a keep. Then compare coverage before and after. Where a deletion left source code with no coverage at all, look at that test again and restore it if it guarded real behaviour.

Merging duplicated tests that each have a job is `consolidate-tests`' work; name candidates in the PR and leave them alone here.

## 4. Prove it in one PR

Push the branch, open the PR and measure its CI as in the baseline. Repeat the 10 local runs.

If CI wall time did not drop, the tests were not on the critical path. Find what is, fix it in this PR, and measure again.

The PR body has:

- a before and after table: test count, suite time, CI wall time, flakes in 10 runs, coverage
- deletions counted by reason
- the good tests, with their evidence

Done when CI is green, wall time is down and all 10 local runs pass.
