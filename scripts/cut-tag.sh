#!/usr/bin/env bash
# The logic of p6m-actions/rust-cut-tag: bump the Cargo version with cargo-release, commit it,
# tag it and push both. action.yml runs it in `working-directory`.
#
# Inputs arrive as INPUT_* environment variables, never interpolated into the script, so an input
# containing a quote or `$(...)` is data, not code. Defaults are action.yml's, used only when a
# variable is unset:
#
#   INPUT_VERSION_LEVEL   patch | minor | major (default "patch")
#   INPUT_WORKSPACE       "true" to bump every workspace member (default "true")
#   INPUT_COMMIT_CHANGES  "true" to commit the bump (default "true")
#   INPUT_COMMIT_MESSAGE  commit message; {version} is replaced
#                         (default "Bump version to {version} [skip ci]")
#   INPUT_SKIP_PUSH       "true" to commit and tag locally only (default "false")
#
# Outputs go to $GITHUB_OUTPUT: version, tag. The specification is docs/design/versioning.md and
# docs/design/publishing.md.
set -euo pipefail

default_message='Bump version to {version} [skip ci]'
version_level="${INPUT_VERSION_LEVEL-patch}"
workspace="${INPUT_WORKSPACE-true}"
commit_changes="${INPUT_COMMIT_CHANGES-true}"
commit_message="${INPUT_COMMIT_MESSAGE-$default_message}"
skip_push="${INPUT_SKIP_PUSH-false}"
output="${GITHUB_OUTPUT:-/dev/null}"

# Validate version-level input
if [[ ! "$version_level" =~ ^(patch|minor|major)$ ]]; then
  echo "Error: version-level must be 'patch', 'minor', or 'major'"
  exit 1
fi

# Build cargo release command
cmd=(cargo release version "$version_level" --execute --no-confirm)

# Add workspace flag if enabled
if [[ "$workspace" == "true" ]]; then
  cmd+=(--workspace)
fi

# Note: cargo release version only bumps versions in Cargo.toml files.
# It does NOT commit, tag, or push - we handle those steps manually below.

echo "Executing: ${cmd[*]}"
"${cmd[@]}"

# Get the new version using cargo metadata (handles workspace inheritance properly)
NEW_VERSION=$(cargo metadata --format-version 1 --no-deps 2>/dev/null | jq -r '.packages[0].version' || true)

# Fallback: try parsing workspace.package.version from root Cargo.toml
if [[ -z "$NEW_VERSION" || "$NEW_VERSION" == "null" ]]; then
  NEW_VERSION=$(grep -A1 '\[workspace\.package\]' Cargo.toml | grep -E '^\s*version\s*=' | sed 's/.*=\s*"\([^"]*\)".*/\1/' || true)
fi

# Fallback: try package.version from root Cargo.toml
if [[ -z "$NEW_VERSION" ]]; then
  NEW_VERSION=$(grep -A10 '^\[package\]' Cargo.toml | grep -E '^\s*version\s*=' | head -1 | sed 's/.*=\s*"\([^"]*\)".*/\1/' || true)
fi

if [[ -z "$NEW_VERSION" ]]; then
  echo "Error: Could not determine version from Cargo.toml"
  exit 1
fi

echo "New version: $NEW_VERSION"
TAG="v$NEW_VERSION"
echo "Tag: $TAG"

echo "version=$NEW_VERSION" >> "$output"
echo "tag=$TAG" >> "$output"

# Commit version changes (cargo release version only modifies files, doesn't commit)
if [[ "$commit_changes" == "true" ]]; then
  COMMIT_MESSAGE="${commit_message//\{version\}/$NEW_VERSION}"

  git add -A
  git commit -m "$COMMIT_MESSAGE" || echo "No changes to commit"
fi

# Create annotated tag
git tag -a "$TAG" -m "Release $TAG"
echo "Created tag: $TAG"

# Push commit and tag to remote
if [[ "$skip_push" != "true" ]]; then
  echo "Pushing changes to remote..."

  if [[ "$commit_changes" == "true" ]]; then
    # Use --force-with-lease for safety - fails if someone else pushed
    git push origin HEAD --force-with-lease
    echo "Pushed commit to origin"
  fi

  git push origin "$TAG"
  echo "Pushed tag $TAG to origin"
else
  echo "Skipping push (skip-push=true)"
fi
