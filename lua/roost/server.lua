-- Workspace servers: naming, starting, listing, stopping and forgetting them.
-- Files: <run>/roost/<appname>/<name>.{sock,root}, stdpath("state")/roost/<name>.vim.

local M = {}

local uv = vim.uv

--- mkdir -p that another process creating the same directories at once can't fail
--- (vim.fn.mkdir errors when a parent appears between its check and its mkdir).
local function mkdir_p(dir, mode)
  if uv.fs_stat(dir) then
    return
  end
  mkdir_p(vim.fs.dirname(dir), mode)
  local ok, err = uv.fs_mkdir(dir, mode or tonumber("755", 8))
  if not ok and not tostring(err):match("^EEXIST") then
    error(("can't create %s: %s"):format(dir, err), 0)
  end
end

local ROOT_HEADER = '^" (%a+)%-root: (.*)$' -- roost-root (vis-root / nvs-root: earlier names)

-- Paths ----------------------------------------------------------------------------------

function M.ws_dir()
  local run = vim.env.XDG_RUNTIME_DIR
  if not run or run == "" then
    run = "/tmp/roost-" .. uv.getuid()
  end
  return run .. "/roost/" .. (vim.env.NVIM_APPNAME or "nvim")
end

local migrated = false

function M.state_dir()
  local dir = vim.fn.stdpath("state") .. "/roost"
  if not migrated then
    migrated = true
    -- saved states from before the rename to roost: move them over once
    local old = vim.fn.stdpath("state") .. "/workspaces"
    if not uv.fs_stat(dir) and uv.fs_stat(old) then
      mkdir_p(vim.fs.dirname(dir))
      uv.fs_rename(old, dir)
    end
  end
  return dir
end

function M.sock_of(name)
  return M.ws_dir() .. "/" .. name .. ".sock"
end

--- Unix socket paths are limited to 107 bytes: names get what's left after
--- "<ws_dir>/" and ".sock", at most 64.
local function max_name()
  return math.min(64, 107 - #M.ws_dir() - 6)
end

local function read_file(path)
  local f = io.open(path, "r")
  if not f then
    return nil
  end
  local s = f:read("*a")
  f:close()
  return s
end

local function write_file(path, text)
  local f = assert(io.open(path, "w"))
  f:write(text)
  f:close()
end

local function glob(pattern)
  return vim.fn.glob(pattern, true, true)
end

local function basename_no_ext(path, ext)
  return vim.fs.basename(path):sub(1, -#ext - 1)
end

--- A file's modification time in nanoseconds (0 if it's missing), like v:useractive.
local function mtime_ns(path)
  local st = uv.fs_stat(path)
  return st and st.mtime.sec * 1e9 + st.mtime.nsec or 0
end

-- Talking to servers -----------------------------------------------------------------------

--- An API call made locally; nvim_exec_lua exists only over RPC, so run its chunk here.
local function call_self(method, params)
  if method == "nvim_exec_lua" then
    return assert(loadstring(params[1]))(unpack(params[2] or {}))
  end
  return vim.api[method](unpack(params))
end

--- msgpack-rpc requests to several servers at once; per socket a state: alive (with
--- result), busy (no answer in time), gone (no socket or refused), or error (unknown).
---@param calls { sock: string, method: string, params: any[] }[]
local function request_all(calls, timeout)
  local results, pending, pipes = {}, 0, {}
  for _, call in ipairs(calls) do
    local sock = call.sock
    if sock == vim.v.servername then
      -- ourselves: answer directly (a request to our own socket would wait on us)
      local ok, res = pcall(call_self, call.method, call.params)
      results[sock] = ok and { state = "alive", result = res } or { state = "error", err = res }
    elseif not uv.fs_stat(sock) then
      results[sock] = { state = "gone" }
    else
      pending = pending + 1
      local pipe = assert(uv.new_pipe(false))
      pipes[sock] = pipe
      local function done(r)
        if results[sock] then
          return
        end
        results[sock] = r
        pending = pending - 1
        if not pipe:is_closing() then
          pipe:close()
        end
      end
      pipe:connect(sock, function(err)
        if err then
          local gone = err:match("^ECONNREFUSED") or err:match("^ENOENT")
          return done(gone and { state = "gone" } or { state = "error", err = err })
        end
        local buf = ""
        pipe:read_start(function(rerr, chunk)
          if rerr or not chunk then
            -- closed or reset mid-answer (exiting, restarting): not proof it's gone
            return done({ state = "error", err = rerr or "connection closed" })
          end
          buf = buf .. chunk
          local ok, msg = pcall(vim.mpack.decode, buf)
          if ok and type(msg) == "table" and msg[1] == 1 then
            if msg[3] ~= vim.NIL and msg[3] ~= nil then
              done({ state = "error", err = vim.inspect(msg[3]) })
            else
              done({ state = "alive", result = msg[4] })
            end
          end
        end)
        pipe:write(vim.mpack.encode({ 0, 1, call.method, call.params }))
      end)
    end
  end
  vim.wait(timeout, function()
    return pending == 0
  end, 5)
  for sock, pipe in pairs(pipes) do
    if not results[sock] then
      results[sock] = { state = "busy" }
      if not pipe:is_closing() then
        pipe:close()
      end
    end
  end
  return results
end

local function request(sock, method, params, timeout)
  return request_all({ { sock = sock, method = method, params = params } }, timeout or 2000)[sock]
end

-- What the picker shows of a server; `busy`, `unseen` are nil where roost predates them
local STATUS = [[local ok, util = pcall(require, "roost.util")
local aok, activity = pcall(require, "roost.activity")
return {
  uis = #vim.api.nvim_list_uis(),
  busy = ok and util.busy_terminals and util.busy_terminals() or nil,
  unseen = aok and activity.unseen and activity.unseen() or nil,
  active = vim.v.useractive,
}]]

--- "alive" | "busy" | "gone" | "error" for the server at `sock`.
function M.probe(sock)
  return request(sock, "nvim_eval", { "1" }).state
end

--- Whether a server may be there: anything but "gone". For decisions that must never
--- replace or delete a live workspace.
local function running(sock)
  return M.probe(sock) ~= "gone"
end

--- Whether a UI can switch to it: it answers, or it listens but is busy.
local function reachable(sock)
  local state = M.probe(sock)
  return state == "alive" or state == "busy"
end

--- Polls `cond` every 50 ms for up to `ms`; whether it became true. (Not vim.wait with
--- a condition: conditions here make requests, which wait themselves.)
local function poll(ms, cond)
  local deadline = uv.hrtime() + ms * 1e6
  repeat
    if cond() then
      return true
    end
    vim.wait(50)
  until uv.hrtime() > deadline
  return cond()
end

-- Names -------------------------------------------------------------------------------------

local function running_root(name)
  return vim.trim(read_file(M.ws_dir() .. "/" .. name .. ".root") or "")
end

--- The directory a saved state file belongs to (its first line), or "" (no file, or
--- no header: e.g. an interrupted save).
function M.state_root(file)
  local f = io.open(file, "r")
  if not f then
    return ""
  end
  local first = f:read("*l") or ""
  f:close()
  local kind, root = first:match(ROOT_HEADER)
  if kind == "roost" or kind == "vis" or kind == "nvs" then
    return root
  end
  return ""
end

--- The directory of a saved workspace; "" without a saved state.
function M.saved_root(name)
  return M.state_root(M.state_dir() .. "/" .. name .. ".vim")
end

local function sanitize(s)
  s = s:gsub("[^A-Za-z0-9._@-]", "_"):sub(1, max_name())
  return s ~= "" and s or "root"
end

--- The name a running or saved workspace for `dir` already has.
local function existing_name(dir)
  for _, f in ipairs(glob(M.ws_dir() .. "/*.root")) do
    local name = basename_no_ext(f, ".root")
    if running_root(name) == dir and running(M.sock_of(name)) then
      return name
    end
  end
  for _, f in ipairs(glob(M.state_dir() .. "/*.vim")) do
    local name = basename_no_ext(f, ".vim")
    if M.saved_root(name) == dir then
      return name
    end
  end
end

--- Whether `name` belongs to a directory other than `dir` (running or saved).
local function name_taken(name, dir)
  local other
  if running(M.sock_of(name)) then
    other = running_root(name)
    if other == "" then
      return true -- running, directory unknown: don't share it
    end
  else
    other = M.saved_root(name)
  end
  return other ~= "" and other ~= dir
end

local function git(dir, ...)
  local res = vim.system({ "git", "-C", dir, ... }, { text = true }):wait()
  return res.code == 0 and vim.trim(res.stdout or "") or nil
end

--- A directory's workspace name: the one it has, else basename (<repo>@<dir> for a
--- linked worktree), then parent-basename, then a numeric suffix until it's free.
function M.name_for_dir(dir)
  local name = existing_name(dir)
  if name then
    return name
  end
  name = vim.fs.basename(dir)
  local common = vim.fn.executable("git") == 1 and git(dir, "rev-parse", "--path-format=absolute", "--git-common-dir")
  if common and git(dir, "rev-parse", "--path-format=absolute", "--git-dir") ~= common then
    local repo = vim.fs.basename((common:gsub("/%.git$", ""))):gsub("%.git$", "")
    for _, sep in ipairs({ ".", "-" }) do -- worktrunk's default path is <repo>.<branch>
      if vim.startswith(name, repo .. sep) then
        name = name:sub(#repo + 2)
      end
    end
    name = repo .. "@" .. name
  end
  name = sanitize(name)
  if name_taken(name, dir) then
    local base = sanitize(vim.fs.basename(vim.fs.dirname(dir)) .. "-" .. vim.fs.basename(dir))
    name = base
    local i = 2
    while name_taken(name, dir) do
      name = base:sub(1, max_name() - #tostring(i) - 1) .. "-" .. i -- suffix after the cut
      i = i + 1
    end
  end
  return name
end

-- Starting ----------------------------------------------------------------------------------

-- Flags of the nvim that starts a server which it gets too: its config, plugins, shada
local KEEP_WITH_VALUE = { ["-u"] = true, ["--cmd"] = true, ["-i"] = true }
local KEEP = { ["--clean"] = true, ["--noplugin"] = true, ["-n"] = true }
-- Other flags that take a value (skipped with it)
local SKIP_WITH_VALUE = {
  ["-c"] = true,
  ["--startuptime"] = true,
  ["--listen"] = true,
  ["--server"] = true,
  ["-S"] = true,
  ["-s"] = true,
  ["-w"] = true,
  ["-W"] = true,
  ["-t"] = true,
  ["-q"] = true,
  ["-l"] = true,
}

--- The command servers run: setup's `nvim`, or this nvim with its config flags
--- (so a wrapped nvim's plugins and config come along).
function M.nvim_cmd()
  local cfg = require("roost").config.nvim
  if cfg then
    return type(cfg) == "string" and { cfg } or vim.deepcopy(cfg)
  end
  local cmd, argv, i = { vim.v.progpath }, vim.v.argv, 2
  while i <= #argv do
    local a = argv[i]
    if a == "--" then
      break
    elseif KEEP_WITH_VALUE[a] then
      local v = argv[i + 1]
      -- not the identity of the workspace that is starting this one
      if v and not (a == "--cmd" and vim.startswith(v, "lua vim.g.roost = ")) then
        vim.list_extend(cmd, { a, v })
      end
      i = i + 1
    elseif SKIP_WITH_VALUE[a] then
      i = i + 1
    elseif KEEP[a] then
      table.insert(cmd, a)
    end
    i = i + 1
  end
  return cmd
end

local ffi = require("ffi")
pcall(ffi.cdef, "int flock(int fd, int operation);")
local LOCK_EX, LOCK_NB, LOCK_UN = 2, 4, 8

--- Runs `fn` holding the start lock, so two starts never both start a server.
--- flock: released if the holder dies, not inherited by the server (close-on-exec).
local function with_lock(fn)
  local path = M.ws_dir() .. "/.lock"
  local fd = uv.fs_open(path, "w", tonumber("600", 8))
  if not fd then
    return nil, "can't open " .. path
  end
  local deadline = uv.hrtime() + 120e9 -- a holder stuck that long is a bug, not a slow start
  while ffi.C.flock(fd, LOCK_EX + LOCK_NB) ~= 0 do
    if uv.hrtime() > deadline then
      uv.fs_close(fd)
      return nil, "timed out waiting for " .. path
    end
    vim.wait(20)
  end
  local ok, a, b = pcall(fn)
  ffi.C.flock(fd, LOCK_UN)
  uv.fs_close(fd)
  if not ok then
    error(a, 0)
  end
  return a, b
end

local function start(dir, name, sock)
  os.remove(sock)
  write_file(M.ws_dir() .. "/" .. name .. ".root", dir .. "\n")
  local identity = { name = name, root = dir, sock = sock, state_dir = M.state_dir() }
  local cmd = M.nvim_cmd()
  vim.list_extend(cmd, {
    "--headless",
    "--listen",
    sock,
    "--cmd",
    "lua vim.g.roost = " .. vim.inspect(identity, { newline = " ", indent = "" }),
  })
  -- this environment, but not $NVIM (vim.system would set it to this nvim's address):
  -- the server isn't running inside this nvim
  local env = vim.fn.environ()
  env.NVIM = nil
  local exited = false
  local ok, err = pcall(vim.system, cmd, {
    cwd = dir,
    env = env,
    clear_env = true,
    detach = true, -- its own session: it outlives this nvim and its terminal
    stdout = false,
    stderr = false,
  }, function()
    exited = true
  end)
  if not ok then
    return nil, ("workspace '%s' did not start: %s"):format(name, tostring(err))
  end
  -- Started once it answers, or once it listens but is busy: restoring a large saved
  -- session can keep it from answering for a while. Failed if the process exits first.
  local state
  poll(30000, function()
    state = M.probe(sock)
    return exited or state == "alive" or state == "busy"
  end)
  if state ~= "alive" and state ~= "busy" then
    return nil, ("workspace '%s' did not start"):format(name)
  end
  return sock
end

--- Starts the workspace for `dir` if it isn't running. Returns its socket, or nil and
--- an error.
function M.ensure(dir)
  if not dir or dir == "" then
    return nil, "no directory given"
  end
  if max_name() < 8 then
    return nil, "runtime directory too long for unix sockets: " .. M.ws_dir()
  end
  local real = uv.fs_realpath(vim.fn.fnamemodify(dir, ":p"))
  local stat = real and uv.fs_stat(real)
  if not stat or stat.type ~= "directory" then
    return nil, "no such directory: " .. dir
  end
  mkdir_p(M.ws_dir(), tonumber("700", 8))
  uv.fs_chmod(M.ws_dir(), tonumber("700", 8))
  return with_lock(function()
    local name = M.name_for_dir(real)
    local sock = M.sock_of(name)
    if running(sock) then
      return sock
    end
    return start(real, name, sock)
  end)
end

-- Listing, stopping, forgetting -------------------------------------------------------------

--- Running and saved workspaces: { name, sock?, root, state, running?, unseen? }; state is
--- attached | detached | busy | saved. Answering servers give `running` (busy terminals)
--- and `unseen` ("fail" | "ok", see roost.activity). Drops the sockets of crashed servers.
function M.list()
  local items, live, calls = {}, {}, {}
  local socks = glob(M.ws_dir() .. "/*.sock")
  for _, sock in ipairs(socks) do
    table.insert(calls, { sock = sock, method = "nvim_exec_lua", params = { STATUS, {} } })
  end
  local results = request_all(calls, 2000)
  for _, sock in ipairs(socks) do
    local name, r = basename_no_ext(sock, ".sock"), results[sock]
    if r.state == "gone" then
      os.remove(sock) -- crashed or killed server
      os.remove(M.ws_dir() .. "/" .. name .. ".root")
    else
      live[name] = true
      local state, status = "busy", r.state == "alive" and type(r.result) == "table" and r.result or {}
      if r.state == "alive" then
        state = (tonumber(status.uis) or 0) > 0 and "attached" or "detached"
      end
      table.insert(items, {
        name = name,
        sock = sock,
        root = running_root(name),
        state = state,
        running = tonumber(status.busy),
        unseen = (status.unseen == "fail" or status.unseen == "ok") and status.unseen or nil,
        -- the last key a UI sent it, or (none yet) when it started
        last_used = (tonumber(status.active) or 0) > 0 and tonumber(status.active)
          or mtime_ns(M.ws_dir() .. "/" .. name .. ".root"),
      })
    end
  end
  for _, f in ipairs(glob(M.state_dir() .. "/*.vim")) do
    local name = basename_no_ext(f, ".vim")
    if not live[name] then
      -- saved when it stopped
      table.insert(items, { name = name, root = M.saved_root(name), state = "saved", last_used = mtime_ns(f) })
    end
  end
  return items
end

-- Buffers with unsaved changes (normal files only), comma separated
local MODIFIED_EXPR = [[join(map(filter(getbufinfo({"bufmodified": 1}), ]]
  .. [[{_, b -> empty(getbufvar(b.bufnr, "&buftype"))}), ]]
  .. [[{_, b -> empty(b.name) ? "[No Name]" : fnamemodify(b.name, ":~:.")}), ", ")]]

--- Stops a workspace (it saves its state). Refuses when it has unsaved changes,
--- unless `force`. Returns true, or nil and an error.
function M.stop(name, force)
  local sock = M.sock_of(name)
  if sock == vim.v.servername then
    return nil, "this is workspace '" .. name .. "': quit it instead (:qa)"
  end
  local state = M.probe(sock)
  if state == "busy" or state == "error" then
    -- just started (restoring its session), briefly busy, or a dropped connection:
    -- give it a moment
    poll(5000, function()
      state = M.probe(sock)
      return state == "alive" or state == "gone"
    end)
  end
  if state == "gone" then
    return nil, "no running workspace '" .. name .. "'"
  elseif state ~= "alive" then
    return nil, "workspace '" .. name .. "' is busy (not answering); try again"
  end
  if not force then
    local r = request(sock, "nvim_eval", { MODIFIED_EXPR })
    if r.state ~= "alive" then
      return nil, "could not query workspace '" .. name .. "'"
    elseif r.result ~= "" then
      return nil, ("workspace '%s' has unsaved changes (%s): save them, or force it"):format(name, r.result)
    end
  end
  -- a request, not a notification: it answers once :qa! is scheduled, while a
  -- notification followed by closing the connection can be dropped unread
  local r = request(sock, "nvim_exec_lua", { "vim.schedule(function() vim.cmd('qa!') end)", {} }, 5000)
  if r.state ~= "alive" then
    return nil, ("could not stop workspace '%s' (%s)"):format(name, r.state)
  end
  -- wait until it's gone (and has saved its state)
  if not poll(10000, function()
    return M.probe(sock) == "gone"
  end) then
    return nil, "workspace '" .. name .. "' is still running"
  end
  os.remove(M.ws_dir() .. "/" .. name .. ".root")
  return true
end

--- Stops every running workspace but this one. Returns the names stopped and the errors.
function M.stop_all(force)
  local stopped, errors = {}, {}
  for _, sock in ipairs(glob(M.ws_dir() .. "/*.sock")) do
    local name = basename_no_ext(sock, ".sock")
    if M.sock_of(name) ~= vim.v.servername and running(M.sock_of(name)) then
      local ok, e = M.stop(name, force)
      table.insert(ok and stopped or errors, ok and name or e)
    end
  end
  return stopped, errors
end

--- Forgets the saved state of a stopped workspace. Returns true, or nil and an error.
function M.forget(name)
  if running(M.sock_of(name)) then
    return nil, ("workspace '%s' is running: stop it first"):format(name)
  end
  local file = M.state_dir() .. "/" .. name .. ".vim"
  if not uv.fs_stat(file) then
    return nil, "no saved workspace '" .. name .. "'"
  end
  for _, f in ipairs({ file, file .. ".tmp", file .. ".failed" }) do
    os.remove(f)
  end
  return true
end

--- The previously used workspace's socket, if it is still running.
function M.last()
  local sock = vim.trim(read_file(M.ws_dir() .. "/.last") or "")
  if sock ~= "" and reachable(sock) then
    return sock
  end
end

function M.set_last(sock)
  mkdir_p(M.ws_dir(), tonumber("700", 8))
  write_file(M.ws_dir() .. "/.last", sock .. "\n")
end

--- Runs `:Roost <args>` in a headless nvim of this config, so this one doesn't block.
--- `on_done(err)` runs on the main loop; err is nil on success.
function M.run_async(args, on_done)
  local cmd = vim.list_extend(M.nvim_cmd(), { "--headless", "+" .. args, "+qa!" })
  local env = vim.fn.environ()
  env.NVIM = nil
  vim.system(cmd, { text = true, env = env, clear_env = true }, function(res)
    vim.schedule(function()
      if res.code == 0 then
        return on_done(nil)
      end
      local e = vim.trim(res.stderr or ""):gsub("^roost: ", "")
      on_done(e ~= "" and e or (args .. " failed"))
    end)
  end)
end

-- Finding the workspace to open -------------------------------------------------------------

--- What `arg` names: { dir = ... } or { sock = ... } (directory, workspace, zoxide
--- match), or nil for a file (existing, or looking like a path).
function M.resolve(arg, cwd)
  local path = arg
  if vim.startswith(path, "~") then
    path = vim.fn.expand(path)
  elseif not vim.startswith(path, "/") then
    path = (cwd or vim.fn.getcwd()) .. "/" .. path
  end
  path = vim.fs.normalize(path)
  local stat = uv.fs_stat(path)
  if stat then
    return stat.type == "directory" and { dir = path } or nil
  end
  if arg:match("^[A-Za-z0-9._@-]+$") and not arg:match("^[-+]") then -- could be a workspace name
    if reachable(M.sock_of(arg)) then
      return { sock = M.sock_of(arg) }
    end
    local root = M.saved_root(arg)
    if root ~= "" and vim.fn.isdirectory(root) == 1 then
      return { dir = root }
    end
  end
  if arg:find("/") or arg:find("%.") or arg:match("^[-+]") then
    return nil -- looks like a path to a new file
  end
  if vim.fn.executable("zoxide") == 1 then
    local res = vim.system({ "zoxide", "query", "--", arg }, { text = true }):wait()
    local dir = vim.trim(res.stdout or "")
    if res.code == 0 and dir ~= "" then
      return { dir = dir }
    end
  end
end

-- Flags nvim's own startup may carry that don't make it a "plain editor" invocation
local STARTUP_WITH_VALUE = { ["-u"] = true, ["--cmd"] = true, ["-i"] = true, ["--startuptime"] = true }
local STARTUP = { ["--embed"] = true, ["--clean"] = true, ["--noplugin"] = true, ["-n"] = true }

--- The positional arguments of nvim's command line `argv` (v:argv), or nil when it has
--- other flags (`-d`, `+cmd`, `-c`, ...): then it's a plain editor, never a workspace.
function M.startup_args(argv)
  local args, i = {}, 2
  while i <= #argv do
    local a = argv[i]
    if a == "--" then
      vim.list_extend(args, argv, i + 1)
      break
    elseif STARTUP_WITH_VALUE[a] then
      i = i + 1
    elseif STARTUP[a] then
      -- how nvim started, not what to open
    elseif a:match("^[-+]") then
      return nil
    else
      table.insert(args, a)
    end
    i = i + 1
  end
  return args
end

--- The workspace this nvim was started for, from its command line: no arguments (the
--- current directory) or one that names a directory or a workspace (see resolve()).
function M.startup_target(argv, cwd)
  local args = M.startup_args(argv)
  if not args or #args > 1 then
    return nil
  end
  if #args == 0 then
    return { dir = cwd or vim.fn.getcwd() }
  end
  return M.resolve(args[1], cwd)
end

return M
