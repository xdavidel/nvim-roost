-- roost.server through :Roost: starting, naming, listing, stopping and forgetting
-- workspaces, and which nvim command lines open one.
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
  eq(env:roost("stop", "proj").code, 0)
  eq(env:workspaces(), { proj = "saved" })
  local state = env:state_dir() .. "/proj.vim"
  eq(vim.split(H.read(state), "\n")[1], '" roost-root: ' .. proj)

  env:ensure(proj)
  local r = env:roost("forget", "proj")
  eq(r.code, 1)
  assert(H.has(r.stderr, "is running: stop it first"), r.stderr)
  r = env:roost("stop", "proj")
  eq({ r.code, r.stderr }, { 0, "" })
  r = env:roost("forget", "proj")
  eq({ r.code, r.stderr }, { 0, "" })
  eq(env:workspaces(), {})
end

T["stop refuses unsaved changes unless forced"] = function()
  local proj = env:mkdir("proj")
  local sock = env:ensure(proj)
  env:lua(sock, 'vim.cmd.edit("f.txt"); vim.api.nvim_buf_set_lines(0, 0, -1, false, {"hello"})')
  local r = env:roost("stop", "proj")
  eq(r.code, 1)
  assert(H.has(r.stderr, "workspace 'proj' has unsaved changes (f.txt)"), r.stderr)
  eq(env:workspaces(), { proj = "detached" })
  local forced = env:roost("stop!", "proj")
  eq({ forced.code, forced.stderr }, { 0, "" })
  eq(env:workspaces(), { proj = "saved" })
end

T["stop-all stops every running workspace"] = function()
  local socks = {}
  for _, n in ipairs({ "a", "b", "c" }) do
    socks[n] = env:ensure(env:mkdir(n))
  end
  env:lua(socks.b, 'vim.cmd.edit("f.txt"); vim.api.nvim_buf_set_lines(0, 0, -1, false, {"hello"})')
  local r = env:roost("stop-all")
  eq(r.code, 1)
  assert(H.has(r.stderr, "workspace 'b' has unsaved changes (f.txt)"), r.stderr)
  assert(H.has(r.stderr, "stopped a, c"), r.stderr)
  eq(env:workspaces(), { a = "saved", b = "detached", c = "saved" })

  -- from inside a workspace: the others, with ! even unsaved ones; not itself
  local c = env:ensure(env.work .. "/c")
  env:lua(c, 'vim.cmd("Roost! stop-all")')
  eq(env:workspaces(), { a = "saved", b = "saved", c = "detached" })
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
  env:roost("stop", "proj")
  env:roost("forget", "proj")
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
  eq(vim.trim(env:roost("ensure", proj).stdout), sock)
  wait_for("the server to be free", function()
    return env:ev(sock, "getpid()")
  end, 10000)
  vim.fn.chanclose(ch)
  eq(env:ev(sock, "getpid()"), pid) -- the same server, not a second one
  eq(env:workspaces(), { proj = "detached" })
end

T["list counts terminals running something"] = function()
  local sock = env:ensure(env:mkdir("proj"))
  eq(env:running(), { proj = "0" })
  env:lua(sock, "vim.cmd.terminal()") -- an idle shell
  wait_for("shell started", function()
    return env:lua(sock, "return vim.b.terminal_job_pid") ~= vim.NIL
  end)
  eq(env:running(), { proj = "0" })
  env:lua(sock, 'vim.fn.chansend(vim.bo.channel, "sleep 30\\r")')
  wait_for("command counted", function()
    return env:running().proj == "1"
  end)
  env:lua(sock, 'vim.cmd("tabnew | terminal sleep 30")') -- a program as the job itself
  wait_for("program counted", function()
    return env:running().proj == "2"
  end)
end

T["a workspace lists itself with its real state"] = function()
  local sock = env:ensure(env:mkdir("proj"))
  -- answered directly, not over its own socket (that request would wait on itself)
  local item = env:lua(sock, 'return require("roost").list()[1]')
  eq({ item.state, item.running, item.current }, { "detached", 0, true })
end

T["list prefers the shell's OSC 133 marks"] = function()
  local sock = env:ensure(env:mkdir("proj"))
  env:lua(sock, "vim.cmd.terminal()")
  wait_for("shell started", function()
    return env:lua(sock, "return vim.b.terminal_job_pid") ~= vim.NIL
  end)
  -- bash shell integration: prompt (A) and command start (C)
  local function send(text)
    env:lua(sock, "vim.fn.chansend(vim.bo.channel, ...)", text .. "\r")
  end
  send([[PS1='\[\e]133;A\a\]$ '; PS0='\e]133;C\a']])
  wait_for("marks seen", function()
    return env:lua(sock, "return vim.b.roost_command") == false
  end)
  send("sleep 30 &") -- /proc would count the background job
  vim.wait(1000)
  eq(env:running(), { proj = "0" })
  send("sleep 30")
  wait_for("command counted", function()
    return env:running().proj == "1"
  end)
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
      vim.system(
        { H.TEST_NVIM, "--headless", "+Roost ensure " .. proj, "+qa!" },
        { env = env.env, clear_env = true, cwd = env.work, text = true }
      )
    )
  end
  local socks = {}
  for _, p in ipairs(procs) do
    local r = p:wait(30000)
    local sock = vim.trim(r.stdout or "")
    -- the error when there's no socket (stderr alone may hold unrelated startup noise)
    socks[sock ~= "" and sock or ("error: " .. vim.trim(r.stderr or ""))] = true
  end
  eq(H.keys(socks), { env:sock("proj") })
  local servers = env:run({ "pgrep", "-fc", "--", "--listen " .. env:sock("proj") })
  eq(vim.trim(servers.stdout), "1")
end

T["failed start gives one clean error"] = function()
  local r = env:roost("ensure", env:mkdir("proj"), { env = { ROOST_TEST_SERVER_NVIM = "false" } })
  eq(r.code, 1)
  eq(vim.trim(r.stderr), "roost: workspace 'proj' did not start")
end

T["ensure rejects an empty directory argument"] = function()
  local r = env:run({
    H.TEST_NVIM,
    "--headless",
    "-c",
    [[lua io.stdout:write(select(2, require("roost.server").ensure("")))]],
    "+qa!",
  })
  eq(r.stdout, "no directory given")
  -- without a directory, :Roost ensure means the current one
  eq(vim.trim(env:roost("ensure", { cwd = env:mkdir("here") }).stdout), env:sock("here"))
end

T["which nvim command lines open a workspace"] = function()
  H.write(env.work .. "/f.txt", "hi\n")
  local dir = env:mkdir("dir")
  local proj = env:mkdir("proj")
  env:ensure(proj)
  env:roost("stop", "proj") -- a saved workspace, opened by name
  local running = env:ensure(env:mkdir("elsewhere/live")) -- a running one (a directory of that name here would win)
  local dotted = env:ensure(env:mkdir("elsewhere/my.app")) -- a name that looks like a file
  local cases = {
    { { "nvim" }, { dir = env.work } }, -- the current directory
    { { "nvim", "dir" }, { dir = dir } },
    { { "nvim", dir .. "/" }, { dir = dir } },
    { { "nvim", "proj" }, { dir = proj } },
    { { "nvim", "live" }, { sock = running } },
    { { "nvim", "my.app" }, { sock = dotted } },
    -- how a wrapped nvim starts (Nix): still the same
    { { "nvim", "--embed", "--cmd", "set rtp^=x", "-u", "rc.lua", "--startuptime", "/tmp/s", "dir" }, { dir = dir } },
    -- files, new files, flags and several arguments: the plain editor
    { { "nvim", "f.txt" }, vim.NIL },
    { { "nvim", "new.txt" }, vim.NIL },
    { { "nvim", "sub/new" }, vim.NIL },
    { { "nvim", "nomatch" }, vim.NIL },
    { { "nvim", "+3", "f.txt" }, vim.NIL },
    { { "nvim", "-d", "a", "b" }, vim.NIL },
    { { "nvim", "-c", "echo", "dir" }, vim.NIL },
    { { "nvim", "dir", "proj" }, vim.NIL },
    { { "nvim", "--", "dir" }, { dir = dir } },
  }
  local argvs = vim.tbl_map(function(c)
    return c[1]
  end, cases)
  local r = env:run({
    H.TEST_NVIM,
    "--headless",
    "-c",
    "lua local s = require('roost.server') local out = {} "
      .. "for i, argv in ipairs(vim.json.decode(vim.env.ARGVS)) do out[i] = s.startup_target(argv) or vim.NIL end "
      .. "io.stdout:write(vim.json.encode(out))",
    "+qa!",
  }, { env = { ARGVS = vim.json.encode(argvs) } })
  local got = vim.json.decode(r.stdout)
  for i, c in ipairs(cases) do
    eq({ argv = c[1], target = got[i] }, { argv = c[1], target = c[2] })
  end
end

T["appnames are kept apart"] = function()
  local proj = env:mkdir("proj")
  local other = { env = { NVIM_APPNAME = "other" } }
  local a = env:ensure(proj)
  local b = vim.trim(env:roost("ensure", proj, other).stdout)
  assert(vim.endswith(a, "/roost/nvim/proj.sock"), a)
  assert(vim.endswith(b, "/roost/other/proj.sock"), b)
  env:roost("stop", "proj", other)
  assert(H.exists(env.base .. "/state/other/roost/proj.vim"))
end

T["old state dir is migrated and old headers restore"] = function()
  local proj = env:mkdir("proj")
  H.write(proj .. "/f.txt", "hi\n")
  local sock = env:ensure(proj)
  env:ev(sock, "execute('edit f.txt')")
  eq(env:roost("stop", "proj").stderr, "")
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
    eq(env:roost("stop", "proj").stderr, "")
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

T["nvim in a Neovim terminal stays a plain editor"] = function()
  local proj = env:mkdir("proj")
  local sock = env:ensure(proj)
  -- what a terminal in workspace `proj` has: the workspace would show inside itself
  local ui = env:ui(proj, { env = { NVIM = sock } })
  ui:drain(1500)
  assert(not ui:exited(), "it is still a running editor")
  eq(env:workspaces(), { proj = "detached" })
end

T["forget removes leftover temp and failed copies too"] = function()
  local proj = env:mkdir("proj")
  env:ensure(proj)
  env:roost("stop", "proj")
  local base = env:state_dir() .. "/proj.vim"
  H.write(base .. ".tmp", "")
  H.write(base .. ".failed", "")
  eq(env:workspaces(), { proj = "saved" }) -- they aren't workspaces
  eq(env:roost("forget", "proj").code, 0)
  assert(not H.exists(base .. ".tmp") and not H.exists(base .. ".failed"))
end
T["a server slow to start is not a failed start"] = function()
  local proj = env:mkdir("proj")
  local r = env:roost("ensure", proj, { env = { ROOST_TEST_SLOW_START = "7" }, timeout = 60000 })
  eq({ r.code, r.stderr }, { 0, "" })
  eq(vim.trim(r.stdout), env:sock("proj"))
  wait_for("it answers once started", function()
    return env:workspaces().proj == "detached"
  end, 15000)
end

T["paths with spaces"] = function()
  local dir = env:mkdir("My Projects")
  local r = env:roost("ensure", dir)
  eq({ r.code, r.stderr }, { 0, "" })
  eq(env:lua(vim.trim(r.stdout), "return vim.fn.getcwd()"), dir)
end
return T
