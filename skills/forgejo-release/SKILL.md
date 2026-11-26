---
name: forgejo-release
description: Use when cutting a release, tagging a version, or merging develop into main on a Forgejo repo.
---

# Forgejo release

Releases go `develop` → `main` by pull request, then a tag and a Forgejo release. Uses the `forgejo` skill for credentials and tools. The user approves the merge and the tag before each happens.

1. **Green develop.** `develop` is pushed and `forgejo ci "$(git rev-parse origin/develop)"` is green.
2. **Version.** Read the latest tag (`git describe --tags --abbrev=0`). Pick the next semantic version from the changes since it: breaking → major, feature → minor, fix only → patch. Format is `vX.Y.Z`.
3. **Notes.** From `git log <last-tag>..develop`, write release notes in British English under `### Added`, `### Changed`, `### Removed`, `### Fixed` (omit empty headings). One line per user-visible change; leave out chores and internal refactors.
4. **Pull request.** `fj pr create --base main --head develop --body-file <notes>`, titled `Release vX.Y.Z`. Show the user the notes and PR link; wait for approval.
5. **Merge.** Merge with a merge commit (`Do: merge` via `POST /repos/{r}/pulls/{n}/merge`). Watch `forgejo ci` on the merge commit until green.
6. **Tag.** `git fetch && git tag -a vX.Y.Z origin/main -m "vX.Y.Z"`, then push the tag. A pushed tag is permanent: never move or delete one; a mistake gets the next patch version.
7. **Release.** `POST /repos/{r}/releases` with `tag_name`, `name: vX.Y.Z` and the notes as `body`.
8. **Sync develop.** Fast-forward `develop` to include the merge commit (`git merge --ff-only origin/main` on `develop`, push), so the branches do not diverge.

Done when the release page exists, `main` CI is green on the tag, and `develop` contains `main`.
