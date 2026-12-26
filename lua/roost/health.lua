-- :checkhealth roost
local M = {}

local health = vim.health

local function run(cmd, env)
  local ok, res = pcall(function()
    return vim.system(cmd, { text = true, env = env }):wait(5000)
  end)
  if not ok then
    return { code = -1, stdout = "", stderr = tostring(res) }
  end
  return { code = res.code, stdout = vim.trim(res.stdout or ""), stderr = vim.trim(res.stderr or "") }
end

local function version(cmd)
  local res = run(cmd)
  return res.code == 0 and res.stdout:match("[^\n]*") or nil
end

--- Whether 'shell' sends an OSC 133 mark within `ms`: started in a hidden terminal,
--- then stopped. nil and the error if it didn't start.
local function shell_sends_marks(ms)
  local buf = vim.api.nvim_create_buf(false, true)
  local seen = false
  vim.api.nvim_create_autocmd("TermRequest", {
    buffer = buf,
    callback = function(ev)
      seen = seen or require("roost.activity").sequence(ev):match("^\27%]133;") ~= nil
    end,
  })
  -- no autocommands: TermOpen handlers would act on it (e.g. start Insert mode)
  local ignore = vim.o.eventignore
  vim.o.eventignore = "all"
  local ok, job = pcall(vim.api.nvim_buf_call, buf, function()
    return vim.fn.jobstart(vim.o.shell, { term = true })
  end)
  vim.o.eventignore = ignore
  if ok and job > 0 then
    vim.wait(ms, function()
      return seen
    end, 20)
    vim.fn.jobstop(job)
  end
  pcall(vim.api.nvim_buf_delete, buf, { force = true })
  if not (ok and job > 0) then
    return nil, ok and ("jobstart() returned " .. job) or tostring(job)
  end
  return seen
end

local MARKS_ADVICE = {
  "Turn on your shell's integration: OSC 133;A at each prompt, 133;C before each command, "
    .. "133;D;<exit code> after it",
  "Without it, busy status comes from /proc, where background jobs count as running",
}
local MARKS_OFF = ": activity markers and notifications are off for its terminals"

--- Whether shells send OSC 133 marks (see util.terminal_busy): 'shell', tried in a
--- hidden terminal, and the shell terminals open now.
function M.check_shell_marks()
  local sends, e = shell_sends_marks(3000)
  if sends then
    health.ok(("Shell integration (OSC 133): %s sends its marks, so tabs show activity"):format(vim.o.shell))
  elseif sends == false then
    health.warn(("%s sends no OSC 133 marks in a terminal%s"):format(vim.o.shell, MARKS_OFF), MARKS_ADVICE)
  else
    health.warn(("Couldn't start %s to check for shell integration (OSC 133): %s"):format(vim.o.shell, e))
  end

  local util = require("roost.util")
  local shells, marked = 0, 0
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local pid = vim.b[buf].terminal_job_pid
    local av = pid and util.terminal_running(buf) and util.argv(pid)
    if av and util.SHELLS[util.exe(av)] then
      shells = shells + 1
      marked = marked + (vim.b[buf].roost_command ~= nil and 1 or 0)
    end
  end
  if shells > 0 and marked == shells then
    health.ok(("Shell integration (OSC 133) in %d of %d shell terminals"):format(marked, shells))
  elseif shells > 0 then
    -- e.g. started before the integration was turned on
    local msg = ("%d of %d shell terminals send no OSC 133 marks"):format(shells - marked, shells)
    health.warn(msg .. ": no activity markers or notifications for them", MARKS_ADVICE)
  end
end

function M.check()
  local roost = require("roost")

  health.start("roost " .. roost.version .. ": Neovim and system")
  if vim.fn.has("nvim-0.12") == 1 and vim.fn.exists(":connect") == 2 then
    health.ok("Neovim " .. tostring(vim.version()))
  else
    health.error("Neovim 0.12+ is required (:connect, :detach, :restart)", "Upgrade Neovim")
  end
  if vim.uv.os_uname().sysname == "Linux" then
    health.ok("Linux")
  else
    health.error("roost only supports Linux (it reads terminals' directories from /proc)")
  end

  health.start("roost: workspaces")
  local server = require("roost.server")
  local cmd = server.nvim_cmd()
  local shown = table.concat(cmd, " ")
  if #shown > 120 then
    shown = shown:sub(1, 117) .. "..."
  end
  if vim.fn.executable(cmd[1]) == 1 then
    health.ok("Servers run: " .. shown)
  else
    health.error("Servers would run " .. cmd[1] .. ", which isn't executable", "Fix the `nvim` setup option")
  end
  local ws = server.ws_dir()
  local parent = ws
  while not vim.uv.fs_stat(parent) and parent ~= "/" do
    parent = vim.fs.dirname(parent)
  end
  if vim.fn.filewritable(parent) == 2 then
    health.ok("Sockets: " .. ws)
  else
    health.error("Can't create sockets in " .. ws, "Check $XDG_RUNTIME_DIR")
  end
  if #ws + 8 + 6 > 107 then
    health.error("The socket directory is too long for unix sockets: " .. ws)
  end
  health.ok("Saved states: " .. server.state_dir())
  if roost.config.auto_attach then
    health.ok("auto_attach: `nvim` / `nvim <dir|name>` opens the workspace")
  else
    health.info("auto_attach is off: open workspaces with :Roost")
  end

  health.start("roost: this nvim")
  if roost.did_setup then
    health.ok("setup() was called")
  else
    health.warn("setup() wasn't called: no :Roost command, session saving or keys", 'require("roost").setup({})')
  end
  local name = roost.name()
  health.info(name and ("Workspace '" .. name .. "'") or "A plain nvim, not a workspace")
  M.check_shell_marks()
  if not roost.config.notify then
    health.info("notify is off: no desktop notifications when a command or agent finishes")
  elseif vim.fn.executable("notify-send") == 1 then
    health.ok("notify-send: notifications when a command or agent finishes out of view")
  else
    health.warn("notify is on, but `notify-send` isn't on PATH: no notifications", "Install libnotify")
  end

  health.start("roost: optional tools")
  if require("roost.ui").has_snacks() then
    health.ok("snacks.nvim: pickers with previews and action keys")
  else
    health.info("snacks.nvim not found: pickers and prompts use vim.ui.select / vim.ui.input")
  end
  if pcall(require, "which-key") then
    health.ok("which-key.nvim: <prefix> shows the bindings")
  else
    health.info("which-key.nvim not found: no popup after <prefix>")
  end
  local wt = vim.fn.executable("wt") == 1 and version({ "wt", "--version" })
  if wt then
    health.ok("worktrunk: " .. wt)
  else
    health.warn("worktrunk (`wt`) not found: the worktree picker won't work", "https://worktrunk.dev")
  end
  local z = vim.fn.executable("zoxide") == 1 and version({ "zoxide", "--version" })
  if z then
    health.ok(z .. ": its directories are in the workspace picker")
  else
    health.info("zoxide not found: the workspace picker shows only running and saved workspaces")
  end
end

return M
