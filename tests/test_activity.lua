-- Tab markers and notifications from OSC 133 marks and OSC 9;4 progress (roost.activity).
local H = require("helpers")
local eq, wait_for = H.eq, H.wait_for

local env ---@type roost.test.Env
local T = H.new_set(function(e)
  env = e
end)

-- bash shell integration: D (exit code) and A at each prompt, C before each command
local MARKS = [[PROMPT_COMMAND='printf "\e]133;D;%s\a" $?'; PS1='\[\e]133;A\a\]$ '; PS0='\e]133;C\a']]

--- Types `text` and Enter into the current buffer's terminal on `sock`.
local function type_in(sock, text)
  env:lua(sock, "vim.fn.chansend(vim.bo.channel, ...)", text .. "\r")
end

--- Opens a shell terminal in the current window on `sock`, with OSC 133 marks if `marks`.
local function shell(sock, marks)
  env:lua(sock, "vim.cmd.terminal()")
  wait_for("shell started", function()
    return env:lua(sock, "return vim.b.terminal_job_pid") ~= vim.NIL
  end)
  if marks then
    type_in(sock, MARKS)
    wait_for("marks seen", function()
      return env:lua(sock, "return vim.b.roost_command") == false
    end)
  end
end

local function tabline(sock)
  return env:lua(sock, 'return require("roost").tabline()')
end

T["a command out of view: running, then failed, with a notification"] = function()
  local sock = env:ensure(env:mkdir("proj")) -- no UI: nothing is in view
  shell(sock, true)
  type_in(sock, "sleep 1; (exit 3)")
  wait_for("running marker", function()
    return H.has(tabline(sock), "●")
  end)
  wait_for("failed marker", function()
    return H.has(tabline(sock), "✗")
  end)
  local n = wait_for("notification", function()
    return env:notifications()[1]
  end)
  assert(H.has(n, "proj ") and H.has(n, "command failed (exit 3) after 1s"), n)
  type_in(sock, "true")
  wait_for("second notification", function()
    return env:notifications()[2]
  end)
  assert(H.has(env:notifications()[2], "command finished"), env:notifications()[2])
  assert(H.has(tabline(sock), "✗"), tabline(sock)) -- the failure stays marked until seen
end

T["the workspace list shows activity not yet seen"] = function()
  local sock = env:ensure(env:mkdir("proj"))
  shell(sock, true)
  eq(env:list_column(6), { proj = "" })
  type_in(sock, "false")
  wait_for("failure listed", function()
    return env:list_column(6).proj == "fail"
  end)
  local label = env:lua(sock, 'return { require("roost").running_label(require("roost").list()[1]) }')
  eq(label, { "✗ idle", "DiagnosticError" })
end

T["no OSC 133 marks: no markers, no notifications"] = function()
  local sock = env:ensure(env:mkdir("proj"))
  shell(sock, false)
  type_in(sock, "sleep 1; false")
  vim.wait(2000)
  local line = tabline(sock)
  assert(not (H.has(line, "●") or H.has(line, "✗") or H.has(line, "✓")), line)
  eq(env:notifications(), {})
  eq(env:lua(sock, "return vim.b.roost_command"), vim.NIL)
end

T["an agent's progress: working while it reports, notified when its turn ends"] = function()
  local sock = env:ensure(env:mkdir("proj"))
  shell(sock, true)
  -- an "agent": reports progress for a while, then idles (still running)
  type_in(sock, [[printf '\e]9;4;3\a'; sleep 1; printf '\e]9;4;0\a'; sleep 30]])
  wait_for("agent working", function()
    return env:lua(sock, "return vim.b.roost_agent") == true
  end)
  assert(H.has(tabline(sock), "●"), tabline(sock))
  local n = wait_for("agent notification", function()
    return env:notifications()[1]
  end)
  assert(H.has(n, "agent finished after 1s"), n)
  assert(H.has(tabline(sock), "✓"), tabline(sock))
end

T["a command after an agent exited shows as running"] = function()
  local sock = env:ensure(env:mkdir("proj"))
  shell(sock, true)
  type_in(sock, [[printf '\e]9;4;3\a'; sleep 0.5; printf '\e]9;4;0\a']]) -- reports, then exits
  wait_for("agent exited", function()
    return env:lua(sock, "return vim.b.roost_command") == false and env:notifications()[2]
  end)
  env:lua(sock, "vim.b.roost_unseen = nil") -- seen: the marker would show that instead
  type_in(sock, "sleep 20")
  wait_for("running marker", function()
    return H.has(tabline(sock), "●")
  end)
end

T["marker colors: the diagnostic's color on the tab bar's background"] = function()
  local sock = env:ensure(env:mkdir("proj"))
  local hl = env:lua(
    sock,
    [[
    vim.api.nvim_set_hl(0, "TabLine", { fg = "#000001", bg = "#111111" })
    vim.api.nvim_set_hl(0, "TabLineSel", { fg = "#000002", bg = "#222222" })
    vim.api.nvim_set_hl(0, "DiagnosticError", { fg = "#ff0000" })
    vim.api.nvim_exec_autocmds("ColorScheme", {})
    local function get(n)
      return vim.api.nvim_get_hl(0, { name = n })
    end
    return { get("RoostTabFail"), get("RoostTabFailSel") }
  ]]
  )
  eq({ hl[1].fg, hl[1].bg, hl[2].fg, hl[2].bg }, { 0xff0000, 0x111111, 0xff0000, 0x222222 })
end

T["in view: no notification; out of view: marked until visited"] = function()
  local ui, sock = env:attach()
  ui:keys("\1c") -- terminal tab 2, in view
  wait_for("terminal tab", function()
    return env:ev(sock, "tabpagenr()") == 2 and env:lua(sock, "return vim.b.terminal_job_pid") ~= vim.NIL
  end)
  type_in(sock, MARKS)
  wait_for("marks seen", function()
    return env:lua(sock, "return vim.b.roost_command") == false
  end)
  type_in(sock, "false")
  vim.wait(1000)
  eq(env:notifications(), {})
  type_in(sock, "sleep 2; false")
  ui:keys("\0011") -- away to tab 1
  local n = wait_for("notification", function()
    return env:notifications()[1]
  end)
  assert(H.has(n, "command failed (exit 1)"), n)
  assert(H.has(tabline(sock), " 2:%#RoostTabFail#✗"), tabline(sock))
  ui:keys("\0012") -- back: seen
  wait_for("marker cleared", function()
    return not H.has(tabline(sock), "✗")
  end)
  ui:keys("\27[O") -- the window loses focus: even the current tab is out of view
  type_in(sock, "sleep 1; false")
  wait_for("notification without focus", function()
    return env:notifications()[2]
  end)
  assert(H.has(tabline(sock), "✗"), tabline(sock))
  ui:keys("\27[I") -- focus back: seen
  wait_for("marker cleared on focus", function()
    return not H.has(tabline(sock), "✗")
  end)
end

return T
