-- Proofs for scripts/cut-tag.sh and the step in action.yml that runs it.
--
-- Each proof builds a bare "origin" and a clone of it (the workflow's checkout), puts a fake
-- `cargo` first on PATH, runs the script in the clone, and reads the outcome from origin: the
-- tags and commits it holds are what the action's callers see. A second clone stands in for
-- another merge landing while the workflow runs.
--
-- CUT_TAG_SCRIPT points the suite at another copy of the script (to see a proof go red against
-- another version of it).

local SCRIPT = os.getenv("CUT_TAG_SCRIPT") or (prova.root .. "/scripts/cut-tag.sh")
local V = "docs/design/versioning.md#"
local P = "docs/design/publishing.md#"

-- The fake cargo. Each call appends one line to $FAKE_LOG: its arguments joined by the unit
-- separator (\31), so an argument with spaces stays one field.
--   cargo release version LEVEL ...  bumps every `version = "X.Y.Z"` line of ./Cargo.toml, or of
--                                    every Cargo.toml in the repository when --workspace is
--                                    given, as cargo-release would. FAKE_RELEASE=noop changes nothing.
--   cargo metadata ...               prints {"packages":[{"version": V}]}, V the first
--                                    `version = "X.Y.Z"` line of ./Cargo.toml.
--                                    FAKE_METADATA=fail exits 101; =empty prints no packages;
--                                    =version:V reports V whatever Cargo.toml says.
local FAKE = [=[#!/usr/bin/env bash
( IFS=$'\037'; printf '%s\n' "$*" ) >> "$FAKE_LOG"
bump() {
  awk -v level="$1" '
    /^[ \t]*version[ \t]*=[ \t]*"[0-9]+\.[0-9]+\.[0-9]+"/ {
      match($0, /[0-9]+\.[0-9]+\.[0-9]+/)
      split(substr($0, RSTART, RLENGTH), p, ".")
      if (level == "major") { p[1]++; p[2] = 0; p[3] = 0 }
      else if (level == "minor") { p[2]++; p[3] = 0 }
      else { p[3]++ }
      $0 = substr($0, 1, RSTART - 1) p[1] "." p[2] "." p[3] substr($0, RSTART + RLENGTH)
    }
    { print }' "$2" > "$2.fake" && mv "$2.fake" "$2"
}
case "$1" in
  release)
    [ "${FAKE_RELEASE:-}" = "noop" ] && exit 0
    files=./Cargo.toml
    for a in "$@"; do
      [ "$a" = "--workspace" ] && files=$(find "$(git rev-parse --show-toplevel)" -name Cargo.toml -not -path '*/.git/*')
    done
    for f in $files; do bump "$3" "$f"; done
    ;;
  metadata)
    case "${FAKE_METADATA:-}" in
      fail) echo "error: failed to parse manifest" >&2; exit 101 ;;
      empty) echo '{"packages":[]}'; exit 0 ;;
      version:*) printf '{"packages":[{"name":"app","version":"%s"}]}\n' "${FAKE_METADATA#version:}"; exit 0 ;;
    esac
    v=$(awk 'match($0, /^[ \t]*version[ \t]*=[ \t]*"[0-9]+\.[0-9]+\.[0-9]+"/) {
      match($0, /[0-9]+\.[0-9]+\.[0-9]+/); print substr($0, RSTART, RLENGTH); exit }' Cargo.toml)
    printf '{"packages":[{"name":"app","version":"%s"}]}\n' "$v"
    ;;
esac
exit 0
]=]

-- Hermetic git: no user or system config (signing, hooks, default branch), a fixed identity.
local GIT_ENV = {
  GIT_CONFIG_GLOBAL = "/dev/null",
  GIT_CONFIG_NOSYSTEM = "1",
  GIT_AUTHOR_NAME = "prova",
  GIT_AUTHOR_EMAIL = "prova@example.invalid",
  GIT_COMMITTER_NAME = "prova",
  GIT_COMMITTER_EMAIL = "prova@example.invalid",
}

local function git(dir, args)
  local argv = { "git", "-C", dir }
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  return shell.run(argv, { env = GIT_ENV, check = true }).stdout
end

local function trim(s) return (s:gsub("%s+$", "")) end

local function lines(s)
  local out = {}
  for l in (s or ""):gmatch("[^\n]+") do out[#out + 1] = l end
  return out
end

local function split(s, sep)
  local out = {}
  for field in (s .. sep):gmatch("(.-)" .. sep) do out[#out + 1] = field end
  return out
end

local function joined(list) return table.concat(list, " ") end

local function package_toml(version)
  return "[package]\nname = \"app\"\nversion = \"" .. version .. "\"\nedition = \"2021\"\n"
end

-- A repository world: origin, the workflow's checkout, a fake cargo, and helpers.
-- opts.files: path -> content of the seed commit (default: a single crate at 1.4.2).
local function world(t, opts)
  opts = opts or {}
  local root = t:tempdir("world")
  local w = {
    root = root, origin = root .. "/origin.git", work = root .. "/work",
    bin = root .. "/bin", log = root .. "/cargo.log",
  }
  fs.mkdir(w.bin)
  fs.write(w.bin .. "/cargo", FAKE)
  shell.run({ "chmod", "+x", w.bin .. "/cargo" }, { check = true })
  fs.write(w.log, "")

  shell.run({ "git", "init", "-q", "--bare", "-b", "main", w.origin }, { env = GIT_ENV, check = true })
  local seed = root .. "/seed"
  shell.run({ "git", "init", "-q", "-b", "main", seed }, { env = GIT_ENV, check = true })
  for path, content in pairs(opts.files or { ["Cargo.toml"] = package_toml("1.4.2") }) do
    local dir = (seed .. "/" .. path):match("^(.*)/[^/]+$")
    fs.mkdir(dir)
    fs.write(seed .. "/" .. path, content)
  end
  git(seed, { "add", "-A" })
  git(seed, { "commit", "-q", "-m", "seed" })
  git(seed, { "remote", "add", "origin", w.origin })
  git(seed, { "push", "-q", "origin", "main" })
  shell.run({ "git", "clone", "-q", w.origin, w.work }, { env = GIT_ENV, check = true })

  -- Another merge lands on origin's main after the checkout was made.
  function w.land_other()
    local other = root .. "/other"
    shell.run({ "git", "clone", "-q", w.origin, other }, { env = GIT_ENV, check = true })
    fs.write(other .. "/feature.txt", "other\n")
    git(other, { "add", "-A" })
    git(other, { "commit", "-q", "-m", "other merge" })
    git(other, { "push", "-q", "origin", "HEAD:refs/heads/main" })
  end

  -- Run the script in the checkout (or a directory below it). env: INPUT_* and FAKE_* overrides.
  function w.cut(env, subdir)
    local output = root .. "/github_output"
    fs.write(output, "")
    local e = {
      PATH = w.bin .. ":" .. (os.getenv("PATH") or "/usr/bin:/bin"),
      GITHUB_OUTPUT = output,
      FAKE_LOG = w.log,
    }
    for k, v in pairs(GIT_ENV) do e[k] = v end
    for k, v in pairs(env or {}) do e[k] = v end
    local cwd = subdir and (w.work .. "/" .. subdir) or w.work
    local r = shell.run({ "bash", SCRIPT }, { cwd = cwd, env = e, merge_stderr = true, timeout = "60s" })
    local out = {}
    for _, l in ipairs(lines(fs.read(output))) do
      local k, v = l:match("^([%w_]+)=(.*)$")
      if k then out[k] = v end
    end
    return { code = r.code, log = r.stdout, out = out }
  end

  -- Every cargo command so far, each a list of its arguments.
  function w.calls()
    local out = {}
    for _, l in ipairs(lines(fs.read(w.log))) do out[#out + 1] = split(l, "\31") end
    return out
  end

  function w.origin_tags() return lines(git(w.origin, { "tag", "-l", "--sort=version:refname" })) end
  function w.local_tags() return lines(git(w.work, { "tag", "-l" })) end
  function w.show(path, rev) return git(w.origin, { "show", (rev or "main") .. ":" .. path }) end
  function w.tag_commit(tag) return trim(git(w.origin, { "rev-parse", tag .. "^{commit}" })) end
  function w.main() return trim(git(w.origin, { "rev-parse", "main" })) end
  function w.subjects() return lines(git(w.origin, { "log", "--format=%s", "main" })) end
  function w.local_subjects() return lines(git(w.work, { "log", "--format=%s" })) end

  return w
end

local function expect_ok(t, r)
  t:expect(r.code, "exit code (log:\n" .. r.log .. ")"):equals(0)
end

local function opts(covers, extra)
  local o = { requires = { "bash", "git", "jq" }, covers = covers }
  for _, r in ipairs(extra or {}) do o.requires[#o.requires + 1] = r end
  return o
end

-- ── the steps ────────────────────────────────────────────────────────────────────────────────

prova.test("action.yml exchanges a token, installs cargo-release, runs the script", opts({ V .. "steps-wired" }), function(t)
  local action = fs.read(prova.root .. "/action.yml")
  local exchange = action:find("uses: p6m%-actions/token%-exchange@v2", 1)
  local install = action:find("uses: baptiste0928/cargo%-install@v3", 1)
  local script = action:find('run: bash "${GITHUB_ACTION_PATH}/scripts/cut-tag.sh"', 1, true)
  t:expect(exchange, "token exchange"):never():is_nil()
  t:expect(install, "cargo-install"):never():is_nil()
  t:expect(script, "the script step"):never():is_nil()
  t:expect(exchange < install and install < script, "token exchange, install, script, in order"):is_true()
  t:expect(action:sub(install, script)):contains("crate: cargo-release\n        args: --no-default-features")

  for run in action:gmatch("run: ([^\n]+)") do
    t:expect(run, "a run line interpolates an expression"):never():contains("${{")
  end
  local step = action:sub(action:find("- name: Bump version and create tag", 1, true), script)
  t:expect(step):contains("id: bump-version")
  t:expect(step):contains("working-directory: ${{ inputs.working-directory }}")
  for _, var in ipairs({
    "INPUT_VERSION_LEVEL: ${{ inputs.version-level }}", "INPUT_WORKSPACE: ${{ inputs.workspace }}",
    "INPUT_COMMIT_CHANGES: ${{ inputs.commit-changes }}", "INPUT_COMMIT_MESSAGE: ${{ inputs.commit-message }}",
    "INPUT_SKIP_PUSH: ${{ inputs.skip-push }}",
  }) do
    t:expect(step, "passes " .. var):contains(var)
  end
  t:expect(action):contains("value: ${{ steps.bump-version.outputs.version }}")
  t:expect(action):contains("value: ${{ steps.bump-version.outputs.tag }}")
end)

-- ── the bump ─────────────────────────────────────────────────────────────────────────────────

for _, level in ipairs({ "huge", "", "patch; touch pwned" }) do
  prova.test("version-level '" .. level .. "' is refused before anything runs", opts({ V .. "invalid-level-refused" }), function(t)
    local w = world(t)
    local r = w.cut({ INPUT_VERSION_LEVEL = level })
    t:expect(r.code, "exit code"):equals(1)
    t:expect(r.log):contains("Error: version-level must be 'patch', 'minor', or 'major'")
    t:expect(#w.calls(), "cargo calls"):equals(0)
    t:expect(w.local_tags(), "local tags"):equals({})
    t:expect(#w.local_subjects(), "local commits"):equals(1)
    t:expect(fs.exists(w.work .. "/pwned"), "the level ran as shell code"):is_false()
  end)
end

prova.test("cargo release version LEVEL, with --workspace by default", opts({ V .. "bump-with-cargo-release" }), function(t)
  local w = world(t)
  expect_ok(t, w.cut({ INPUT_VERSION_LEVEL = "minor", INPUT_SKIP_PUSH = "true" }))
  local calls = w.calls()
  t:expect(joined(calls[1])):equals("release version minor --execute --no-confirm --workspace")
  t:expect(joined(calls[2])):equals("metadata --format-version 1 --no-deps")
  t:expect(#calls, "cargo calls"):equals(2)
end)

prova.test("workspace off: no --workspace", opts({ V .. "bump-with-cargo-release" }), function(t)
  local w = world(t)
  expect_ok(t, w.cut({ INPUT_VERSION_LEVEL = "major", INPUT_WORKSPACE = "false", INPUT_SKIP_PUSH = "true" }))
  t:expect(joined(w.calls()[1])):equals("release version major --execute --no-confirm")
end)

-- ── which version is released ────────────────────────────────────────────────────────────────

for _, case in ipairs({
  { level = "patch", want = "1.4.3" },
  { level = "minor", want = "1.5.0" },
  { level = "major", want = "2.0.0" },
}) do
  prova.test("a " .. case.level .. " release is the version cargo metadata reports", opts({ V .. "version-from-metadata", V .. "outputs" }), function(t)
    local w = world(t)
    local r = w.cut({ INPUT_VERSION_LEVEL = case.level })
    expect_ok(t, r)
    t:expect(r.out.version, "version output"):equals(case.want)
    t:expect(r.out.tag, "tag output"):equals("v" .. case.want)
    t:expect(w.origin_tags(), "origin's tags"):equals({ "v" .. case.want })
  end)
end

prova.test("the metadata wins over what Cargo.toml says", opts({ V .. "version-from-metadata" }), function(t)
  local w = world(t)
  local r = w.cut({ FAKE_METADATA = "version:7.7.7" })
  expect_ok(t, r)
  t:expect(r.out.version):equals("7.7.7")
  t:expect(w.origin_tags()):equals({ "v7.7.7" })
  t:expect(w.subjects()[1]):equals("Bump version to 7.7.7 [skip ci]")
end)

prova.test("metadata failing: the version after [workspace.package]", opts({ V .. "version-fallback-workspace" }, { "gnu-sed" }), function(t)
  local w = world(t, { files = {
    ["Cargo.toml"] = "[workspace]\nmembers = [\"crates/app\"]\n\n[workspace.package]\nversion = \"0.9.4\"\nedition = \"2021\"\n",
    ["crates/app/Cargo.toml"] = "[package]\nname = \"app\"\nversion.workspace = true\n",
  } })
  local r = w.cut({ FAKE_METADATA = "fail" })
  expect_ok(t, r)
  t:expect(r.out.version):equals("0.9.5")
  t:expect(w.origin_tags()):equals({ "v0.9.5" })
end)

prova.test("metadata with no packages: the version after [workspace.package]", opts({ V .. "version-fallback-workspace" }, { "gnu-sed" }), function(t)
  local w = world(t, { files = { ["Cargo.toml"] = "[workspace.package]\n  version  =  \"2.1.0\"\n" } })
  local r = w.cut({ FAKE_METADATA = "empty", INPUT_SKIP_PUSH = "true" })
  expect_ok(t, r)
  t:expect(r.out.version):equals("2.1.1")
end)

prova.test("metadata failing, no [workspace.package]: the first version after [package]", opts({ V .. "version-fallback-package" }, { "gnu-sed" }), function(t)
  local w = world(t, { files = {
    ["Cargo.toml"] = "[package]\nname = \"app\"\nedition = \"2021\"\nversion = \"4.2.0\"\n\n[dependencies]\nserde = { version = \"1.0.1\" }\n",
  } })
  local r = w.cut({ FAKE_METADATA = "fail", INPUT_VERSION_LEVEL = "minor" })
  expect_ok(t, r)
  t:expect(r.out.version):equals("4.3.0")
  t:expect(w.origin_tags()):equals({ "v4.3.0" })
end)

prova.test("no version anywhere: the run fails and nothing is committed or tagged", opts({ V .. "no-version-fails" }, { "gnu-sed" }), function(t)
  local w = world(t, { files = { ["Cargo.toml"] = "[workspace]\nmembers = []\n" } })
  local r = w.cut({ FAKE_METADATA = "fail" })
  t:expect(r.code, "exit code"):equals(1)
  t:expect(r.log):contains("Error: Could not determine version from Cargo.toml")
  t:expect(w.local_tags(), "local tags"):equals({})
  t:expect(#w.local_subjects(), "local commits"):equals(1)
  t:expect(w.origin_tags(), "origin's tags"):equals({})
  t:expect(r.out.version, "version output"):is_nil()
end)

prova.test("the outputs are set before the push, even when it fails", opts({ V .. "outputs" }), function(t)
  local w = world(t)
  w.land_other()
  local r = w.cut({})
  t:expect(r.code, "exit code"):never():equals(0)
  t:expect(r.out.version):equals("1.4.3")
  t:expect(r.out.tag):equals("v1.4.3")
end)

-- ── the bump commit and the tag ──────────────────────────────────────────────────────────────

prova.test("the bump commit holds every member and Cargo.lock; the tag marks it", opts({ P .. "bump-commit", P .. "annotated-tag", P .. "push-branch-then-tag" }), function(t)
  local w = world(t, { files = {
    ["Cargo.toml"] = "[workspace]\nmembers = [\"crates/*\"]\n",
    ["crates/a/Cargo.toml"] = package_toml("1.0.0"),
    ["crates/b/Cargo.toml"] = package_toml("1.0.0"),
    ["Cargo.lock"] = "version = 3\n",
  } })
  -- cargo-release leaves Cargo.lock changed too; the fake doesn't, so stand in for it.
  fs.write(w.work .. "/Cargo.lock", "version = 3\n# relocked\n")
  local r = w.cut({}, "crates/a")
  expect_ok(t, r)
  t:expect(r.out.tag):equals("v1.0.1")
  t:expect(w.subjects(), "origin's main"):equals({ "Bump version to 1.0.1 [skip ci]", "seed" })
  t:expect(w.show("crates/a/Cargo.toml")):contains('version = "1.0.1"')
  t:expect(w.show("crates/b/Cargo.toml")):contains('version = "1.0.1"')
  t:expect(w.show("Cargo.lock")):contains("# relocked")
  t:expect(w.tag_commit("v1.0.1"), "the tag marks main"):equals(w.main())
  t:expect(trim(git(w.origin, { "cat-file", "-t", "v1.0.1" })), "an annotated tag"):equals("tag")
  t:expect(trim(git(w.origin, { "tag", "-l", "--format=%(contents:subject)", "v1.0.1" }))):equals("Release v1.0.1")
end)

prova.test("the commit message template takes {version}", opts({ P .. "bump-commit" }), function(t)
  local w = world(t)
  expect_ok(t, w.cut({ INPUT_COMMIT_MESSAGE = "chore: release {version} (\"$(touch pwned)\")" }))
  t:expect(w.subjects()[1]):equals("chore: release 1.4.3 (\"$(touch pwned)\")")
  t:expect(fs.exists(w.work .. "/pwned"), "the message ran as shell code"):is_false()
end)

prova.test("a bump that changes nothing still tags the checkout", opts({ P .. "nothing-to-commit" }), function(t)
  local w = world(t)
  local seed = w.main()
  local r = w.cut({ FAKE_RELEASE = "noop" })
  expect_ok(t, r)
  t:expect(r.log):contains("No changes to commit")
  t:expect(r.out.tag):equals("v1.4.2")
  t:expect(w.main(), "origin's main"):equals(seed)
  t:expect(w.tag_commit("v1.4.2"), "the tag marks the checkout"):equals(seed)
end)

prova.test("commit-changes off: only the tag is pushed, the bump stays uncommitted", opts({ P .. "commit-changes-off", P .. "push-branch-then-tag", P .. "annotated-tag" }), function(t)
  local w = world(t)
  local seed = w.main()
  local r = w.cut({ INPUT_COMMIT_CHANGES = "false" })
  expect_ok(t, r)
  t:expect(w.origin_tags()):equals({ "v1.4.3" })
  t:expect(w.main(), "origin's main"):equals(seed)
  t:expect(w.tag_commit("v1.4.3"), "the tag marks the checkout"):equals(seed)
  t:expect(w.show("Cargo.toml")):contains('version = "1.4.2"')
  t:expect(fs.read(w.work .. "/Cargo.toml"), "the working tree"):contains('version = "1.4.3"')
  t:expect(git(w.work, { "status", "--porcelain" }), "uncommitted changes"):equals(" M Cargo.toml\n")
end)

-- ── pushing ──────────────────────────────────────────────────────────────────────────────────

prova.test("another merge mid-run: the lease refuses the push, nothing reaches origin", opts({ P .. "moved-branch-refused" }), function(t)
  local w = world(t)
  w.land_other()
  local before = w.main()
  local r = w.cut({})
  t:expect(r.code, "exit code"):never():equals(0)
  t:expect(r.log):contains("stale info")
  t:expect(w.main(), "origin's main"):equals(before)
  t:expect(w.subjects(), "origin's main"):equals({ "other merge", "seed" })
  t:expect(w.origin_tags(), "origin's tags"):equals({})
end)

prova.test("skip-push commits and tags locally and leaves origin alone", opts({ P .. "skip-push-local" }), function(t)
  local w = world(t)
  local before = w.main()
  local r = w.cut({ INPUT_SKIP_PUSH = "true" })
  expect_ok(t, r)
  t:expect(r.log):contains("Skipping push (skip-push=true)")
  t:expect(w.origin_tags(), "origin's tags"):equals({})
  t:expect(w.main(), "origin's main"):equals(before)
  t:expect(w.local_tags(), "local tags"):equals({ "v1.4.3" })
  t:expect(w.local_subjects()[1], "local bump commit"):equals("Bump version to 1.4.3 [skip ci]")
end)
