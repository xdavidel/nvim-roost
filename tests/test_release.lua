-- Releasing: scripts/release bumps M.version, commits and tags; scripts/check-tag and
-- the pre-push hook refuse a tag that doesn't match the version of its commit.
local H = require("helpers")
local eq = H.eq

local env ---@type roost.test.Env
local T = H.new_set(function(e)
  env = e
end)

local function copy(from, to)
  vim.fn.mkdir(vim.fs.dirname(to), "p")
  H.write(to, H.read(from))
  vim.uv.fs_chmod(to, vim.uv.fs_stat(from).mode)
end

--- A repo with roost's init.lua (at version 0.0.2), the release scripts and the hook,
--- and a bare "origin" it pushes to, with the hook enabled.
local function setup_repo()
  local repo = env:mkdir("roost")
  for _, f in ipairs({ "lua/roost/init.lua", "scripts/release", "scripts/check-tag", ".githooks/pre-push" }) do
    copy(H.ROOT .. "/" .. f, repo .. "/" .. f)
  end
  local init = repo .. "/lua/roost/init.lua"
  H.write(init, (H.read(init):gsub('\nM%.version = "[^"]*"\n', '\nM.version = "0.0.2"\n')))
  env:git(repo, "init", "-q")
  env:git(repo, "add", ".")
  env:git(repo, "commit", "-qm", "init")
  local origin = env:mkdir("origin.git")
  env:git(origin, "init", "-q", "--bare")
  env:git(repo, "remote", "add", "origin", origin)
  env:git(repo, "config", "core.hooksPath", ".githooks")
  return repo
end

local function version(repo, rev)
  local file = env:git(repo, "show", (rev or "HEAD") .. ":lua/roost/init.lua")
  return file:match('\nM%.version = "([^"]*)"')
end

local function release(repo, v)
  return env:run({ "bash", repo .. "/scripts/release", v }, { cwd = repo })
end

T["release bumps the version, commits and tags"] = function()
  local repo = setup_repo()
  local r = release(repo, "0.1.0")
  eq({ r.code, r.stderr }, { 0, "" })
  eq(version(repo), "0.1.0")
  eq(env:git(repo, "log", "-1", "--format=%s"), "Release v0.1.0")
  eq(env:git(repo, "rev-parse", "v0.1.0^{commit}"), env:git(repo, "rev-parse", "HEAD"))
  eq(env:git(repo, "cat-file", "-t", "v0.1.0"), "tag") -- annotated
  eq(env:git(repo, "status", "--porcelain"), "")
end

T["release bumps by the kind of change"] = function()
  local repo = setup_repo()
  local function bump(what)
    local r = release(repo, what)
    eq({ r.code, r.stderr }, { 0, "" })
    return version(repo)
  end
  -- --dry-run only tells
  local r = release(repo, "--dry-run")
  eq(r.code, 1) -- needs a kind
  r = env:run({ "bash", repo .. "/scripts/release", "--dry-run", "feature" }, { cwd = repo })
  eq(vim.trim(r.stdout), "0.0.2 -> 0.1.0")
  eq(version(repo), "0.0.2")
  eq(bump("fix"), "0.0.3")
  eq(bump("bugfix"), "0.0.4")
  eq(bump("feature"), "0.1.0")
  eq(bump("breaking"), "0.2.0") -- before 1.0: the minor version
  eq(bump("1.4.2"), "1.4.2")
  eq(bump("feat"), "1.5.0")
  eq(bump("patch"), "1.5.1")
  eq(bump("breaking"), "2.0.0")
  eq(
    env:git(repo, "tag", "-l", "--sort=v:refname"):gsub("\n", " "),
    "v0.0.3 v0.0.4 v0.1.0 v0.2.0 v1.4.2 v1.5.0 v1.5.1 v2.0.0"
  )
end

T["release refuses what it can't do cleanly"] = function()
  local repo = setup_repo()
  local function refused(v, why)
    local r = release(repo, v)
    eq(r.code, 1)
    assert(H.has(r.stderr, why), r.stderr)
  end
  refused("1.0", "usage")
  refused("0.0.2", "not newer")
  refused("0.0.1", "not newer")
  H.write(repo .. "/notes.txt", "wip\n")
  refused("0.1.0", "uncommitted changes")
  os.remove(repo .. "/notes.txt")
  env:git(repo, "tag", "v0.3.0")
  refused("0.3.0", "already exists")
  eq(version(repo), "0.0.2") -- nothing changed
end

T["a tag that doesn't match the version is refused"] = function()
  local repo = setup_repo()
  local function check(tag)
    return env:run({ "bash", repo .. "/scripts/check-tag", tag }, { cwd = repo })
  end
  -- tagged by hand, without the bump
  env:git(repo, "tag", "-a", "v0.2.0", "-m", "oops")
  local r = check("v0.2.0")
  eq(r.code, 1)
  assert(H.has(r.stderr, "M.version is 0.0.2"), r.stderr)
  -- the pre-push hook stops it from leaving
  r = env:run({ "git", "push", "-q", "origin", "v0.2.0" }, { cwd = repo })
  eq(r.code, 1)
  assert(H.has(r.stderr, "M.version is 0.0.2"), r.stderr)
  eq(env:git(env.work .. "/origin.git", "tag", "-l"), "")
  -- a real release goes through
  release(repo, "0.1.0")
  r = env:run({ "git", "push", "-q", "origin", "HEAD:refs/heads/master", "v0.1.0" }, { cwd = repo })
  eq({ r.code, r.stderr }, { 0, "" })
  eq(env:git(env.work .. "/origin.git", "tag", "-l"), "v0.1.0")
  -- a commit from before M.version existed passes, with a notice
  local init = repo .. "/lua/roost/init.lua"
  H.write(init, (H.read(init):gsub('\nM%.version = "[^"]*"\n', "\n")))
  env:git(repo, "commit", "-qam", "no version line")
  env:git(repo, "tag", "v0.0.9")
  r = check("v0.0.9")
  eq(r.code, 0)
  assert(H.has(r.stderr, "predates M.version"), r.stderr)
end

T["M.version is a line the flake and the scripts can read"] = function()
  -- flake.nix and the scripts match `M.version = "X.Y.Z"` on a line of its own
  local lines = vim.split(H.read(H.ROOT .. "/lua/roost/init.lua"), "\n")
  local found = vim.tbl_filter(function(l)
    return l:match('^M%.version = "%d+%.%d+%.%d+"$') ~= nil
  end, lines)
  eq(#found, 1)
end

return T
