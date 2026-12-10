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
