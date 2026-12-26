-- :checkhealth roost
local H = require("helpers")
local eq, wait_for = H.eq, H.wait_for

local TERMINALS = [[len(filter(nvim_list_bufs(), 'getbufvar(v:val, "&buftype") == "terminal"'))]]

local env ---@type roost.test.Env
local T = H.new_set(function(e)
  env = e
end)

-- Runs :checkhealth roost and returns the report. Since Neovim 0.13 the checks fill it
-- in asynchronously: wait for the last one (zoxide).
local CHECKHEALTH = [[
vim.cmd("checkhealth roost")
local buf = vim.api.nvim_get_current_buf()
local function text()
  return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
end
vim.wait(10000, function()
  return text():find("zoxide", 1, true) ~= nil
end)
return text()
]]

--- The :checkhealth roost report of a new workspace started with `extra_env`.
local function report(extra_env)
  local proj = env:mkdir("proj")
  local r = env:roost("ensure", proj, { env = extra_env })
  assert(r.code == 0, r.stderr)
  return env:lua(vim.trim(r.stdout), CHECKHEALTH)
end

T["all good with snacks and which-key"] = function()
  local out = report()
  assert(not H.has(out, "ERROR"), out)
  for _, line in ipairs({ "Linux", "Servers run: ", "setup() was called", "Workspace 'proj'", "snacks.nvim: pickers" }) do
    assert(H.has(out, line), ("no %q in:\n%s"):format(line, out))
  end
  assert(H.has(out, "which-key.nvim: <prefix>"), out)
  assert(H.has(out, "worktrunk: "), out)
  assert(H.has(out, "notify-send: notifications"), out)
end

T["without snacks: the fallbacks, no errors"] = function()
  local out = report({ ROOST_TEST_NO_SNACKS = "1" })
  assert(not H.has(out, "ERROR"), out)
  assert(H.has(out, "pickers and prompts use vim.ui.select"), out)
  assert(H.has(out, "which-key.nvim not found"), out)
end

T["a server command that doesn't exist is an error"] = function()
  local proj = env:mkdir("proj")
  local sock = env:ensure(proj)
  env:lua(sock, 'require("roost").config.nvim = "/nonexistent/nvim"')
  local out = env:lua(sock, CHECKHEALTH)
  assert(H.has(out, "ERROR") and H.has(out, "Servers would run /nonexistent/nvim, which isn't executable"), out)
  eq(env:workspaces(), { proj = "detached" })
end

T["shell integration: reported per shell terminal"] = function()
  local sock = env:ensure(env:mkdir("proj"))
  local out = env:lua(sock, CHECKHEALTH) -- tries 'shell' in a hidden terminal
  assert(H.has(out, "WARNING") and H.has(out, "sends no OSC 133 marks in a terminal"), out)
  assert(H.has(out, "activity markers and notifications are off for its terminals"), out)
  env:lua(sock, [[vim.env.PROMPT_COMMAND = [=[printf '\e]133;A\a']=] ]])
  out = env:lua(sock, CHECKHEALTH)
  assert(H.has(out, "sends its marks"), out)
  eq(env:ev(sock, TERMINALS), 0) -- and closes it again
  eq(env:mode(sock), "n") -- not left in Insert mode by terminal_insert
  env:lua(sock, "vim.env.PROMPT_COMMAND = nil")
  env:lua(sock, "vim.cmd.terminal()")
  wait_for("shell started", function()
    return env:lua(sock, "return vim.b.terminal_job_pid") ~= vim.NIL
  end)
  out = env:lua(sock, CHECKHEALTH)
  assert(H.has(out, "WARNING") and H.has(out, "1 of 1 shell terminals send no OSC 133 marks"), out)
  env:lua(
    sock,
    [[
    local buf = vim.fn.bufnr("term://*")
    vim.fn.chansend(vim.bo[buf].channel, "PS1='\\[\\e]133;A\\a\\]$ '\r")
  ]]
  )
  wait_for("marks seen", function()
    return env:lua(sock, 'return vim.b[vim.fn.bufnr("term://*")].roost_command') == false
  end)
  out = env:lua(sock, CHECKHEALTH)
  assert(H.has(out, "Shell integration (OSC 133) in 1 of 1 shell terminals"), out)
end

return T
