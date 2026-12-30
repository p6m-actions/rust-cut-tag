# Publishing

This document specifies what `rust-cut-tag` records in the repository after the bump, and how the
release reaches the remote. For how the version is chosen, see [Versioning](versioning.md).

Each normative statement carries a `<!-- claim: id -->` anchor, proven by the proofs in
`proofs/cut_tag.prova.lua` against real git repositories: a bare origin, the workflow's clone of
it, and a second clone that stands in for another merge landing while the workflow runs.

## The bump commit

<!-- claim: bump-commit -->
When `commit-changes` is `true`, the default, the action stages every change in the repository
(`git add -A`), so the bumped manifests of every workspace member and `Cargo.lock` are committed
together, with `commit-message` as the message and `{version}` in it replaced by the released
version.

<!-- claim: nothing-to-commit -->
When the bump changed nothing, the action prints `No changes to commit` and carries on to tag the
checked-out commit.

<!-- claim: commit-changes-off -->
When `commit-changes` is not `true`, the action commits nothing: the bumped manifests stay in the
working tree, uncommitted, and the tag marks the checked-out commit.

## The tag

<!-- claim: annotated-tag -->
The action creates the annotated tag `vVERSION` with the message `Release vVERSION` on `HEAD`,
which is the bump commit when there is one.

## Pushing

<!-- claim: push-branch-then-tag -->
Unless `skip-push` is `true`, the action pushes the checked-out branch with
`git push origin HEAD --force-with-lease` when `commit-changes` is `true`, then pushes the tag.
With `commit-changes` off, it pushes the tag alone.

<!-- claim: moved-branch-refused -->
When the remote branch has moved since the checkout, for example because another merge landed
while the workflow ran, the lease refuses the branch push: the step fails, and neither the bump
commit nor the tag reaches the remote. The action doesn't retry; re-running the workflow starts
from the new tip.

<!-- claim: skip-push-local -->
When `skip-push` is `true`, the action commits and tags locally and pushes nothing.
