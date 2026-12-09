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

  health.start("roost: Neovim and system")
  if vim.fn.has("nvim-0.12") == 1 and vim.fn.exists(":connect") == 2 then
    health.ok("Neovim " .. tostring(vim.version()))
  else
    health.error("Neovim 0.12+ is required (:connect, :detach, :restart)", "Upgrade Neovim")
  end
  if vim.uv.os_uname().sysname == "Linux" then
    health.ok("Linux")
  else
    health.error("roost only supports Linux (it reads /proc and uses setsid and flock)")
  end
  for _, exe in ipairs({ "bash", "setsid", "flock" }) do
    if vim.fn.executable(exe) == 1 then
      health.ok(exe .. " found")
    else
      health.error(exe .. " not found", exe == "bash" and "Install bash" or "Install util-linux")
    end
  end

  health.start("roost: launcher")
  if vim.fn.filereadable(roost.cli_path) == 1 then
    health.ok("bin/roost: " .. roost.cli_path)
  else
    health.error("bin/roost not found at " .. roost.cli_path, "Reinstall the plugin")
  end
  local nvim = roost.nvim()
  if vim.fn.executable(nvim) == 1 then
    health.ok("Workspace servers run " .. nvim .. (vim.env.ROOST_NVIM and " ($ROOST_NVIM)" or " (v:progpath)"))
  else
    health.error("Workspace servers would run " .. nvim .. ", which isn't executable", "Set $ROOST_NVIM to your nvim")
  end
  if not vim.env.ROOST_NVIM and vim.v.progpath:match("^/nix/store/") then
    health.warn(
      "v:progpath is the unwrapped nvim: on Nix, workspace servers would start without your config",
      "Set ROOST_NVIM to the wrapped nvim, e.g. `wrapProgram $out/bin/nvim --set ROOST_NVIM $out/bin/nvim`"
    )
  end
  -- not --list: that probes every server, this one too, which is busy running this check
  local help = run({ "bash", roost.cli_path, "--help" }, { ROOST_NVIM = nvim })
  if help.code == 0 then
    health.ok("bin/roost runs")
  else
    health.error("`roost --help` failed: " .. (help.stderr ~= "" and help.stderr or ("exit " .. help.code)))
  end
  if vim.fn.executable("roost") == 1 then
    health.ok("`roost` on PATH: " .. vim.fn.exepath("roost"))
  else
    health.info("No `roost` command on PATH: start workspaces with :Roost, or put bin/roost on PATH")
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
