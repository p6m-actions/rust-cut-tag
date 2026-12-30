# Versioning

This document specifies how `rust-cut-tag` bumps the version and decides which version it
releases. For what it commits, tags and pushes, see [Publishing](publishing.md). The logic is
`scripts/cut-tag.sh`, which the action's one bash step runs.

Each normative statement carries a `<!-- claim: id -->` anchor, proven by the proofs in
`proofs/cut_tag.prova.lua`. The proofs run the script in a clone of a bare "origin" repository
with a fake `cargo` on `PATH`. The fake records every command it's given and, for
`cargo release version`, bumps the `version = "X.Y.Z"` lines in `Cargo.toml` the way
`cargo-release` would.

Two steps are delegated and not proven here: `p6m-actions/token-exchange` provides the credential
the push uses, and `baptiste0928/cargo-install` installs `cargo-release`. Whether `cargo-release`
bumps your manifests correctly is `cargo-release`'s business; these proofs pin down the command
the action asks for and what it does with the result.

## The steps

<!-- claim: steps-wired -->
`action.yml` runs the token exchange, installs `cargo-release` with `--no-default-features`, then
runs `scripts/cut-tag.sh` in `working-directory`. The step hands every other input to the script
through `INPUT_*` environment variables and interpolates none into its `run` line, so an input is
data, never shell code.

## The bump

<!-- claim: invalid-level-refused -->
A `version-level` other than `patch`, `minor` or `major` is refused before the action runs
`cargo`, commits, tags or pushes anything.

<!-- claim: bump-with-cargo-release -->
The action bumps the version by running
`cargo release version LEVEL --execute --no-confirm`, adding `--workspace` when `workspace` is
`true`, which is the default. That command changes the manifests and nothing else: it doesn't
commit, tag or push.

## Which version is released

<!-- claim: version-from-metadata -->
The released version is the version of the first package that
`cargo metadata --format-version 1 --no-deps` reports after the bump. It handles versions a
member inherits from the workspace.

<!-- claim: version-fallback-workspace -->
When `cargo metadata` fails or reports no version, the released version is the `version` on the
line directly after `[workspace.package]` in `Cargo.toml`.

<!-- claim: version-fallback-package -->
When that finds nothing either, the released version is the first `version` within the ten lines
after `[package]` in `Cargo.toml`.

<!-- claim: no-version-fails -->
When no version is found, the action fails with `Could not determine version from Cargo.toml`
and commits, tags and pushes nothing.

<!-- claim: outputs -->
The `version` output is the released version and the `tag` output is that version prefixed with
`v`. Both are written before the action commits or pushes, so they are set even when a push
fails.
