-- Test helpers: each case gets its own temporary home; workspaces are real servers,
-- UIs real nvims on a pseudo-terminal. Needs `nix develop` (ROOST_TEST_NVIM, tools).

local uv = vim.uv
local H = {}

H.TESTS = vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p"))
H.ROOT = vim.fs.dirname(H.TESTS)
H.TEST_NVIM = vim.env.ROOST_TEST_NVIM

H.eq = MiniTest.expect.equality

--- Poll `predicate` until it returns something truthy (errors count as falsy); return it.
---@param what string what we wait for, for the failure message
---@param predicate fun(): any
---@param timeout? integer milliseconds (default 8000)
function H.wait_for(what, predicate, timeout)
  local deadline = uv.hrtime() + (timeout or 8000) * 1e6
  local last
  while uv.hrtime() < deadline do
    local ok, value = pcall(predicate)
    if ok and value then
      return value
    end
    last = value
    vim.wait(50)
  end
  error(("timed out waiting for %s (last value: %s)"):format(what, vim.inspect(last)), 2)
end

function H.read(path)
  local f = assert(io.open(path, "r"))
  local text = f:read("*a")
  f:close()
  return text
end

function H.write(path, text)
  local f = assert(io.open(path, "w"))
  f:write(text)
  f:close()
end

function H.exists(path)
  return uv.fs_stat(path) ~= nil
end

function H.contains(list, value)
  return vim.tbl_contains(list, value)
end

--- Whether `s` contains `needle` (plain text).
function H.has(s, needle)
  return type(s) == "string" and s:find(needle, 1, true) ~= nil
end

--- The keys of a table, sorted.
function H.keys(t)
  local out = vim.tbl_keys(t)
  table.sort(out)
  return out
end

--- Splits trailing options off varargs: f("a", "b", { env = ... }).
local function args_and_opts(...)
  local args = { ... }
  local opts = type(args[#args]) == "table" and table.remove(args) or {}
  return vim.tbl_map(tostring, args), opts
end

-- RPC to a server: a connection per call, since servers come and go (:restart, -k)
local function rpc(sock, method, ...)
  local ch = vim.fn.sockconnect("pipe", sock, { rpc = true })
  local ok, res = pcall(vim.rpcrequest, ch, method, ...)
  pcall(vim.fn.chanclose, ch)
  if not ok then
    error(("%s on %s failed: %s"):format(method, sock, res), 0)
  end
  return res
end

-- A UI: a terminal running roost (or nvim), driven like a user would ---------------------

---@class roost.test.UI
---@field job integer
---@field pid integer
---@field output string[]
---@field done boolean
local UI = {}
UI.__index = UI

local function new_ui(argv, env, cwd)
  local self = setmetatable({ output = {}, done = false }, UI)
  -- jobstart() always sets $NVIM (to the runner's address): drop it, like a real terminal,
  -- unless the case gives one (a UI started from inside a Neovim terminal)
  local cmd = { "env", "-u", "NVIM", "TERM=xterm-256color" }
  if env.NVIM then
    table.insert(cmd, "NVIM=" .. env.NVIM)
  end
  vim.list_extend(cmd, argv)
  self.job = vim.fn.jobstart(cmd, {
    pty = true,
    width = 80,
    height = 24,
    env = env,
    clear_env = true,
    cwd = cwd,
    on_stdout = function(_, data)
      table.insert(self.output, table.concat(data, "\n"))
    end,
    on_exit = function()
      self.done = true
    end,
  })
  assert(self.job > 0, "could not start " .. argv[1])
  self.pid = vim.fn.jobpid(self.job)
  return self
end

--- Let it run (and its output come in) for `ms` milliseconds.
function UI:drain(ms)
  vim.wait(ms or 300)
end

--- Type `data`; "\1" is <C-a>, "\27" is <Esc>, "\r" is <CR>. Then wait `settle` ms.
function UI:keys(data, settle)
  vim.fn.chansend(self.job, data)
  self:drain(settle or 300)
end

--- Everything the terminal printed so far, without escape sequences.
function UI:text()
  self:drain(200)
  local s = table.concat(self.output)
  s = s:gsub("\27%[[0-9;?]*[ -/]*[@-~]", " "):gsub("\27[()][A-Z0-9]", " "):gsub("\27[=>]", " ")
  return s
end

function UI:exited()
  return self.done
end

function UI:close()
  if self.done then
    return
  end
  uv.kill(self.pid, "sigkill")
  vim.fn.jobstop(self.job)
  vim.wait(2000, function()
    return self.done
  end)
end

-- Env: an isolated home for one case, with helpers to drive roost in it --------------------

---@class roost.test.Env
local Env = {}
Env.__index = Env

local DROP_PREFIXES = { "ROOST_", "NVIM", "XDG_", "VIMINIT", "GIT_" }
local DROP = { "MYVIMRC", "VIM", "VIMRUNTIME", "CLAUDE_CONFIG_DIR", "PS1", "PROMPT_COMMAND", "ENV", "BASH_ENV" }

function H.new_env()
  local base = assert(uv.fs_mkdtemp((vim.env.TMPDIR or "/tmp") .. "/roost-XXXXXX"))
  local self = setmetatable({ base = base, run_dir = base .. "/run", work = base .. "/work", uis = {} }, Env)
  vim.fn.mkdir(self.run_dir, "", tonumber("700", 8))
  for _, d in ipairs({ "home", "state", "data", "config", "cache", "claude", "work" }) do
    vim.fn.mkdir(base .. "/" .. d)
  end
  -- Terminals run a plain bash: no system or user rc files (prompts, aliases)
  local bash = vim.fn.exepath("bash")
  local shell = base .. "/bash"
  H.write(shell, ('#!%s\nexec -a bash %s --norc --noprofile "$@"\n'):format(bash, bash))
  uv.fs_chmod(shell, tonumber("755", 8))
  H.write(
    base .. "/gitconfig",
    "[user]\n\tname = roost tests\n\temail = tests@roost.invalid\n"
      .. "[init]\n\tdefaultBranch = main\n[advice]\n\tdetachedHead = false\n"
  )

  local env = {}
  for k, v in pairs(vim.fn.environ()) do
    local drop = vim.tbl_contains(DROP, k)
    for _, p in ipairs(DROP_PREFIXES) do
      drop = drop or vim.startswith(k, p)
    end
    if not drop then
      env[k] = v
    end
  end
  self.env = vim.tbl_extend("force", env, {
    HOME = base .. "/home",
    XDG_RUNTIME_DIR = self.run_dir,
    XDG_STATE_HOME = base .. "/state",
    XDG_DATA_HOME = base .. "/data",
    XDG_CONFIG_HOME = base .. "/config",
    XDG_CACHE_HOME = base .. "/cache",
    CLAUDE_CONFIG_DIR = base .. "/claude",
    GIT_CONFIG_GLOBAL = base .. "/gitconfig",
    GIT_CONFIG_NOSYSTEM = "1",
    PATH = H.TESTS .. "/bin:" .. vim.env.PATH,
    SHELL = shell,
    TERM = "xterm-256color",
    ROOST_TEST_INIT = H.TESTS .. "/init.lua",
    ROOST_SRC = H.ROOT,
    ROOST_TEST_NVIM = H.TEST_NVIM,
    ROOST_TEST_NOTIFY_LOG = base .. "/notify.log",
  })
  return self
end

-- paths

function Env:ws_dir()
  return self.run_dir .. "/roost/nvim"
end

function Env:state_dir()
  return self.base .. "/state/nvim/roost"
end

function Env:sock(name)
  return self:ws_dir() .. "/" .. name .. ".sock"
end

--- Makes <work>/<rel> (and parents); returns its path.
function Env:mkdir(rel)
  local d = self.work .. "/" .. rel
  vim.fn.mkdir(d, "p")
  return d
end

-- processes

---@return { code: integer, stdout: string, stderr: string }
function Env:run(argv, opts)
  opts = opts or {}
  local r = vim
    .system(argv, {
      env = vim.tbl_extend("force", self.env, opts.env or {}),
      clear_env = true,
      cwd = opts.cwd or self.work,
      text = true,
      timeout = opts.timeout or 30000,
    })
    :wait()
  return { code = r.code, stdout = r.stdout or "", stderr = r.stderr or "" }
end

--- Runs `nvim --headless "+Roost <args>" +qa`: env:roost("stop", "proj", { env = {...} }).
function Env:roost(...)
  local args, opts = args_and_opts(...)
  -- "stop!" is `:Roost! stop`
  local cmd = "Roost "
  if args[1] and vim.endswith(args[1], "!") then
    cmd, args[1] = "Roost! ", args[1]:sub(1, -2)
  end
  return self:run({ H.TEST_NVIM, "--headless", "+" .. cmd .. table.concat(args, " "), "+qa!" }, opts)
end

--- Runs git in `dir`; fails the case if it fails. Returns its trimmed output.
function Env:git(dir, ...)
  local r = self:run(vim.list_extend({ "git" }, { ... }), { cwd = dir })
  assert(r.code == 0, ("git %s failed: %s"):format(table.concat({ ... }, " "), r.stderr))
  return vim.trim(r.stdout)
end

--- `:Roost ensure <dir>`: its socket.
function Env:ensure(dir)
  local r = self:roost("ensure", dir)
  assert(r.code == 0, r.stderr)
  return vim.trim(r.stdout)
end

--- {name = busy terminals} from `:Roost list` ("" when it didn't answer).
function Env:running()
  local out = {}
  for _, row in ipairs(vim.split(self:roost("list").stdout, "\n", { trimempty = true })) do
    local f = vim.split(row, "\t")
    out[f[1]] = f[5]
  end
  return out
end

--- {name = state} from `:Roost list`.
function Env:workspaces()
  local out = {}
  for _, row in ipairs(vim.split(self:roost("list").stdout, "\n", { trimempty = true })) do
    local f = vim.split(row, "\t")
    out[f[1]] = f[4]
  end
  return out
end

--- {branch or "(detached)" = path} from `git worktree list --porcelain`.
function Env:worktrees(repo)
  local out, path = {}, nil
  for _, line in ipairs(vim.split(self:git(repo, "worktree", "list", "--porcelain"), "\n")) do
    if vim.startswith(line, "worktree ") then
      path = line:sub(#"worktree " + 1)
    elseif vim.startswith(line, "branch ") then
      out[line:match("[^/]+$")] = path
    elseif line == "detached" then
      out["(detached)"] = path
    end
  end
  return out
end

--- <work>/app: a repo with a `feature` branch and a detached worktree. New worktrees go
--- to <work>/wt/<branch> (worktrunk's user config in the case's own XDG_CONFIG_HOME).
function Env:worktree_repo()
  local repo = self:mkdir("app")
  self:git(repo, "init", "-q")
  H.write(repo .. "/a.txt", "a\n")
  self:git(repo, "add", ".")
  self:git(repo, "commit", "-qm", "init")
  self:git(repo, "branch", "feature")
  self:git(repo, "worktree", "add", "-q", "--detach", self.work .. "/detached-wt", "HEAD")
  local cfg = self.base .. "/config/worktrunk"
  vim.fn.mkdir(cfg, "p")
  H.write(
    cfg .. "/config.toml",
    ('worktree-path = "%s/wt/{{ branch | sanitize }}"\n'):format(self.work) .. "skip-commit-generation-prompt = true\n" -- else `wt merge` asks about an LLM first
  )
  return repo
end

-- talking to servers

--- Evaluates a Vimscript expression on a server.
function Env:ev(sock, expr)
  return rpc(sock, "nvim_eval", expr)
end

--- Runs Lua on a server (a chunk: use `return`); extra arguments are its `...`.
function Env:lua(sock, code, ...)
  return rpc(sock, "nvim_exec_lua", code, { ... })
end

function Env:mode(sock)
  return self:ev(sock, "mode()")
end

function Env:wait_mode(sock, mode, timeout)
  return H.wait_for("mode " .. mode, function()
    return self:mode(sock) == mode
  end, timeout or 5000)
end

-- UIs

--- Starts a UI on a pseudo-terminal: `nvim <args>` (auto_attach), or any `argv`. Workspaces it starts
--- inherit `env` too: env:ui(dir, { env = { ... }, cwd = ..., argv = { ... } }).
---@return roost.test.UI
function Env:ui(...)
  local args, opts = args_and_opts(...)
  local argv = opts.argv or vim.list_extend({ H.TEST_NVIM }, args)
  local ui = new_ui(argv, vim.tbl_extend("force", self.env, opts.env or {}), opts.cwd or self.work)
  table.insert(self.uis, ui)
  return ui
end

--- Opens a UI on a new workspace `name` (default "proj"); returns the UI and its socket.
function Env:attach(name, ui_env)
  name = name or "proj"
  local ui = self:ui(self:mkdir(name), { env = ui_env })
  local sock = self:sock(name)
  H.wait_for(name .. " attached", function()
    return self:workspaces()[name] == "attached"
  end)
  H.wait_for("startup done", function()
    return self:ev(sock, "v:vim_did_enter") == 1
  end)
  return ui, sock
end

--- Lines `notify-send` got (tests/bin/notify-send logs them).
function Env:notifications()
  local f = io.open(self.base .. "/notify.log", "r")
  if not f then
    return {}
  end
  local lines = vim.split(f:read("*a"), "\n", { trimempty = true })
  f:close()
  return lines
end

function Env:cleanup()
  for _, ui in ipairs(self.uis) do
    ui:close()
  end
  for name, state in pairs(self:workspaces()) do
    if state ~= "saved" then
      self:roost("stop!", name)
    end
  end
  -- anything still listening in this home (crashed cases, busy servers)
  self:run({ "pkill", "-9", "-f", "--", "--listen " .. self.run_dir })
  vim.fn.delete(self.base, "rf")
end

-- Sets ------------------------------------------------------------------------------------

local CASE_TIMEOUT = 120000 -- a hung UI or server fails the run instead of hanging it

--- A test set whose cases each get a fresh Env, passed to `bind` before the case runs.
---@param bind fun(env: roost.test.Env)
function H.new_set(bind)
  local current, watchdog
  return MiniTest.new_set({
    hooks = {
      pre_case = function()
        current = H.new_env()
        bind(current)
        local base, run_dir = current.base, current.run_dir
        watchdog = uv.new_timer()
        -- a timer still fires while a case is stuck in an RPC request
        watchdog:start(CASE_TIMEOUT, 0, function()
          io.stderr:write(("\ncase timed out after %ds; giving up\n"):format(CASE_TIMEOUT / 1000))
          os.execute(("pkill -9 -f -- '--listen %s'; rm -rf '%s'"):format(run_dir, base))
          os.exit(1)
        end)
      end,
      post_case = function()
        watchdog:stop()
        watchdog:close()
        current:cleanup()
      end,
    },
  })
end

return H
