-- bin/roost: starting, naming, listing, stopping and forgetting workspaces.
local H = require("helpers")
local eq, wait_for = H.eq, H.wait_for

local env ---@type roost.test.Env
local T = H.new_set(function(e)
  env = e
end)

local function name_of(sock)
  return (vim.fs.basename(sock):gsub("%.sock$", ""))
end

T["ensure starts a detached server"] = function()
  local proj = env:mkdir("proj")
  local sock = env:ensure(proj)
  eq(sock, env:sock("proj"))
  eq(env:workspaces(), { proj = "detached" })
  eq(env:lua(sock, 'return require("roost").name()'), "proj")
  eq(env:ev(sock, "getcwd()"), proj)
  -- the same directory gives the same server
  eq(env:ensure(proj), sock)
  assert(env:ev(sock, "getpid()") > 0)
end

T["stop saves state and forget removes it"] = function()
  local proj = env:mkdir("proj")
  env:ensure(proj)
  eq(env:roost("-k", "proj").code, 0)
  eq(env:workspaces(), { proj = "saved" })
  local state = env:state_dir() .. "/proj.vim"
  eq(vim.split(H.read(state), "\n")[1], '" roost-root: ' .. proj)

  env:ensure(proj)
  local r = env:roost("-f", "proj")
  eq(r.code, 1)
  assert(H.has(r.stderr, "is running: stop it first"), r.stderr)
  env:roost("-k", "proj")
  eq(env:roost("-f", "proj").code, 0)
  eq(env:workspaces(), {})
end

T["stop refuses unsaved changes unless forced"] = function()
  local proj = env:mkdir("proj")
  local sock = env:ensure(proj)
  env:lua(sock, 'vim.cmd.edit("f.txt"); vim.api.nvim_buf_set_lines(0, 0, -1, false, {"hello"})')
  local r = env:roost("-k", "proj")
  eq(r.code, 1)
  assert(H.has(r.stderr, "workspace 'proj' has unsaved changes (f.txt)"), r.stderr)
  eq(env:workspaces(), { proj = "detached" })
  eq(env:roost("-k", "proj", "--force").code, 0)
  eq(env:workspaces(), { proj = "saved" })
end

T["names"] = function()
  for _, d in ipairs({ "a/x/proj", "b/x/proj", "c/x/proj", "y/proj" }) do
    env:mkdir(d)
  end
  local function name(d)
    return name_of(env:ensure(env.work .. "/" .. d))
  end
  eq(name("a/x/proj"), "proj")
  eq(name("b/x/proj"), "x-proj") -- basename taken: parent-basename
  eq(name("c/x/proj"), "x-proj-2") -- that too: a number
  eq(name("c/x/proj"), "x-proj-2") -- stable
  eq(name("y/proj"), "y-proj")
  -- a directory keeps its name after the other one is forgotten
  env:roost("-k", "proj")
  env:roost("-f", "proj")
  eq(name("y/proj"), "y-proj")
end

T["linked worktree name"] = function()
  local repo = env:mkdir("app")
  env:git(repo, "init", "-q")
  env:git(repo, "commit", "-q", "--allow-empty", "-m", "init")
  env:git(repo, "worktree", "add", "-q", "-b", "feat", env.work .. "/app.feat")
  eq(env:ensure(env.work .. "/app.feat"), env:sock("app@feat"))
end

T["long names fit the socket limit"] = function()
  -- names get the room the runtime dir leaves (at most 64), whatever its length; a
  -- numbered suffix goes after the cut, so it can't be cut off
  local long = ("x"):rep(100)
  local socks, names, seen = {}, {}, {}
  for _, d in ipairs({ "a", "b", "c" }) do
    local s = env:ensure(env:mkdir(d .. "/p/" .. long))
    table.insert(socks, s)
    table.insert(names, name_of(s))
    seen[name_of(s)] = true
  end
  for i = 1, 3 do
    assert(#socks[i] <= 107, socks[i])
    assert(#names[i] <= 64, names[i])
  end
  assert(vim.startswith(names[1], "xxx"), names[1])
  assert(vim.startswith(names[2], "p-xxx"), names[2])
  assert(vim.endswith(names[3], "-2"), names[3])
  eq(#H.keys(seen), 3)
end

T["busy server is listed busy, not replaced"] = function()
  local proj = env:mkdir("proj")
  local sock = env:ensure(proj)
  local pid = env:ev(sock, "getpid()")
  -- keep the server busy for a while
  local ch = vim.fn.sockconnect("pipe", sock, { rpc = true })
  vim.rpcnotify(ch, "nvim_command", "call system('sleep 4')")
  vim.wait(500)
  eq(env:workspaces(), { proj = "busy" })
  assert(H.exists(sock))
  eq(vim.trim(env:roost("--ensure", proj).stdout), sock)
  wait_for("the server to be free", function()
    return env:ev(sock, "getpid()")
  end, 10000)
  vim.fn.chanclose(ch)
  eq(env:ev(sock, "getpid()"), pid) -- the same server, not a second one
  eq(env:workspaces(), { proj = "detached" })
end

T["crashed server is cleaned up"] = function()
  local sock = env:ensure(env:mkdir("proj"))
  vim.uv.kill(env:ev(sock, "getpid()"), "sigkill")
  wait_for("crashed workspace dropped", function()
    return vim.deep_equal(env:workspaces(), {})
  end)
  assert(not H.exists(sock))
end

T["concurrent starts give one server"] = function()
  local proj = env:mkdir("proj")
  local procs = {}
  for _ = 1, 4 do
    table.insert(
      procs,
      vim.system({ "bash", H.CLI, "--ensure", proj }, { env = env.env, clear_env = true, cwd = env.work, text = true })
    )
  end
  local socks = {}
  for _, p in ipairs(procs) do
    socks[vim.trim(p:wait(30000).stdout or "")] = true
  end
  eq(H.keys(socks), { env:sock("proj") })
  local servers = env:run({ "pgrep", "-fc", "--", "--listen " .. env:sock("proj") })
  eq(vim.trim(servers.stdout), "1")
end

T["broken nvim never drops live sockets"] = function()
  env:ensure(env:mkdir("a"))
  env:ensure(env:mkdir("b"))
  local r = env:roost("-l", { env = { ROOST_NVIM = "/nonexistent/nvim" } })
  eq(r.code, 1)
  assert(H.has(r.stderr, "could not query") and H.has(r.stderr, "exit 127"), r.stderr)
  eq(H.keys(env:workspaces()), { "a", "b" })
end

T["failed start gives one clean error"] = function()
  local r = env:roost(env:mkdir("proj"), { env = { ROOST_NVIM = "false" } })
  eq(r.code, 1)
  eq(vim.trim(r.stderr), "roost: workspace 'proj' did not start")
end

T["ensure rejects an empty directory argument"] = function()
  local r = env:roost("--ensure", "")
  eq(r.code, 1)
  assert(H.has(r.stderr, "no directory given"), r.stderr)
end

T["files and flags open the plain editor"] = function()
  H.write(env.work .. "/f.txt", "hi\n")
  env:mkdir("dir")
  for _, args in ipairs({
    { "f.txt" },
    { "+3", "f.txt" },
    { "new.txt" },
    { "sub/new" },
    { "-v" },
    { "a", "b" },
    { "nomatch" },
  }) do
    local r = env:run(vim.list_extend({ "bash", H.CLI }, args), { env = { ROOST_NVIM = "echo" } })
    eq(vim.trim(r.stdout), table.concat(args, " "))
  end
  eq(env:workspaces(), {})
end

T["appnames are kept apart"] = function()
  local proj = env:mkdir("proj")
  local other = { env = { NVIM_APPNAME = "other" } }
  local a = env:ensure(proj)
  local b = vim.trim(env:roost("--ensure", proj, other).stdout)
  assert(vim.endswith(a, "/roost/nvim/proj.sock"), a)
  assert(vim.endswith(b, "/roost/other/proj.sock"), b)
  env:roost("-k", "proj", other)
  assert(H.exists(env.base .. "/state/other/roost/proj.vim"))
end

T["old state dir is migrated and old headers restore"] = function()
  local proj = env:mkdir("proj")
  H.write(proj .. "/f.txt", "hi\n")
  local sock = env:ensure(proj)
  env:ev(sock, "execute('edit f.txt')")
  env:roost("-k", "proj")
  local state = env:state_dir() .. "/proj.vim"
  local saved = H.read(state)
  for _, header in ipairs({ "vis-root", "nvs-root" }) do
    local old = env.base .. "/state/nvim/workspaces"
    vim.fn.mkdir(old, "p")
    H.write(old .. "/proj.vim", (saved:gsub('^" roost%-root:', '" ' .. header .. ":")))
    os.remove(state)
    vim.uv.fs_rmdir(env:state_dir())
    eq(env:workspaces(), { proj = "saved" }) -- moved over
    assert(not H.exists(old))
    sock = env:ensure(proj)
    wait_for(header .. " state restored", function()
      return env:ev(sock, "expand('%:t')") == "f.txt"
    end)
    env:roost("-k", "proj")
    assert(vim.startswith(H.read(state), '" roost-root:'))
  end
end

T["empty state file starts cleanly"] = function()
  local proj = env:mkdir("proj")
  vim.fn.mkdir(env:state_dir(), "p")
  H.write(env:state_dir() .. "/proj.vim", "")
  local sock = env:ensure(proj)
  vim.wait(1000)
  eq(env:ev(sock, "execute('messages')"), "")
end

T["help names itself after the command"] = function()
  local r = env:roost("--help")
  eq(r.code, 0)
  assert(vim.startswith(r.stdout, "roost "), r.stdout)
end

T["no nesting from inside a Neovim terminal"] = function()
  local proj = env:mkdir("proj")
  local sock = env:ensure(proj)
  local inside = { env = { NVIM = sock } } -- what a terminal in workspace `proj` has
  -- its own workspace: it would show the workspace inside itself
  local r = env:roost(proj, inside)
  eq(r.code, 1)
  assert(H.has(r.stderr, "already in workspace 'proj'"), r.stderr)
  -- another workspace: switch from the UI instead
  r = env:roost(env:mkdir("other"), inside)
  eq(r.code, 1)
  assert(H.has(r.stderr, ":Roost <dir>") and H.has(r.stderr, "--nest"), r.stderr)
  -- files still open the plain editor
  H.write(env.work .. "/f.txt", "hi\n")
  r = env:run({ "bash", H.CLI, "f.txt" }, { env = { NVIM = sock, ROOST_NVIM = "echo" } })
  eq(vim.trim(r.stdout), "f.txt")
end

T["--nest attaches from inside a Neovim terminal anyway"] = function()
  local other = env:ensure(env:mkdir("other"))
  env:ui("--nest", env:mkdir("proj"), { env = { NVIM = other } })
  wait_for("proj attached", function()
    return env:workspaces().proj == "attached"
  end)
end

T["forget removes leftover temp and failed copies too"] = function()
  local proj = env:mkdir("proj")
  env:ensure(proj)
  env:roost("-k", "proj")
  local base = env:state_dir() .. "/proj.vim"
  H.write(base .. ".tmp", "")
  H.write(base .. ".failed", "")
  eq(env:workspaces(), { proj = "saved" }) -- they aren't workspaces
  eq(env:roost("-f", "proj").code, 0)
  assert(not H.exists(base .. ".tmp") and not H.exists(base .. ".failed"))
end
return T
