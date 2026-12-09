-- :checkhealth roost
local H = require("helpers")
local eq = H.eq

local env ---@type roost.test.Env
local T = H.new_set(function(e)
  env = e
end)

--- The :checkhealth roost report of a new workspace started with `extra_env`.
local function report(extra_env)
  local proj = env:mkdir("proj")
  local r = env:roost("--ensure", proj, { env = extra_env })
  assert(r.code == 0, r.stderr)
  return env:lua(
    vim.trim(r.stdout),
    [[vim.cmd("checkhealth roost")
    return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")]]
  )
end

T["all good with snacks and which-key"] = function()
  local out = report()
  assert(not H.has(out, "ERROR"), out)
  for _, line in ipairs({ "Linux", "bin/roost runs", "setup() was called", "Workspace 'proj'", "snacks.nvim: pickers" }) do
    assert(H.has(out, line), ("no %q in:\n%s"):format(line, out))
  end
  assert(H.has(out, "which-key.nvim: <prefix>"), out)
  assert(H.has(out, "worktrunk: "), out)
end

T["without snacks: the fallbacks, no errors"] = function()
  local out = report({ ROOST_TEST_NO_SNACKS = "1" })
  assert(not H.has(out, "ERROR"), out)
  assert(H.has(out, "pickers and prompts use vim.ui.select"), out)
  assert(H.has(out, "which-key.nvim not found"), out)
end

T["a broken launcher nvim is an error"] = function()
  local proj = env:mkdir("proj")
  local sock = env:ensure(proj)
  local out = env:lua(
    sock,
    [[vim.env.ROOST_NVIM = "/nonexistent/nvim"
    vim.cmd("checkhealth roost")
    return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")]]
  )
  assert(H.has(out, "ERROR") and H.has(out, "/nonexistent/nvim, which isn't executable"), out)
  eq(env:workspaces(), { proj = "detached" })
end

return T
