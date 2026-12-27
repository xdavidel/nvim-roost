-- Tab markers and notifications from OSC 133 marks (and agents' OSC 9;4 progress);
-- terminals whose shell sends no OSC 133 get neither. State: b:roost_{command,agent,unseen}.

local M = {}

local uv = vim.uv
local focused = true -- the UI's window has focus (FocusLost / FocusGained)

--- The escape sequence of a TermRequest event (a string before 0.11).
function M.sequence(ev)
  local seq = type(ev.data) == "table" and ev.data.sequence or ev.data
  return type(seq) == "string" and seq or ""
end

--- Whether `buf` is in front of someone: shown in the current tab of an attached, focused UI.
local function seen(buf)
  if not focused or #vim.api.nvim_list_uis() == 0 then
    return false
  end
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_buf(win) == buf then
      return true
    end
  end
  return false
end

local function duration(ns)
  local s = math.floor(ns / 1e9)
  if s < 60 then
    return s .. "s"
  elseif s < 3600 then
    return ("%dm %ds"):format(math.floor(s / 60), s % 60)
  end
  return ("%dh %dm"):format(math.floor(s / 3600), math.floor(s % 3600 / 60))
end

local function notify(buf, text)
  if not require("roost").config.notify or vim.fn.executable("notify-send") == 0 then
    return
  end
  local title = require("roost").name() or "nvim"
  local body = require("roost")._buf_label(buf) .. ": " .. text
  pcall(vim.system, { "notify-send", "--app-name=roost", title, body }, { detach = true })
end

local function redraw()
  vim.schedule(function()
    pcall(vim.cmd.redrawtabline)
  end)
end

--- A command or an agent's turn ended in `buf`: mark it and notify, unless it's in view.
--- `exit`: the command's exit code, if the shell gave one.
local function finished(buf, what, exit)
  if seen(buf) then
    return
  end
  local failed = exit ~= nil and exit ~= 0
  if vim.b[buf].roost_unseen ~= "fail" then -- an unseen failure stays until seen
    vim.b[buf].roost_unseen = failed and "fail" or "ok"
  end
  local started = vim.b[buf].roost_started
  local took = started and (" after " .. duration(uv.hrtime() - started)) or ""
  if what == "agent" then
    notify(buf, "agent finished" .. took)
  else
    notify(buf, (failed and ("command failed (exit %d)"):format(exit) or "command finished") .. took)
  end
end

local function on_request(ev)
  local buf, seq = ev.buf, M.sequence(ev)
  local b = vim.b[buf]
  local mark, rest = seq:match("^\27%]133;(%a)(.*)")
  if mark == "C" then
    -- agent progress counts within the command that reports it
    b.roost_command, b.roost_started, b.roost_agent = true, uv.hrtime(), nil
    redraw()
  elseif mark == "A" or mark == "D" then
    local was = b.roost_command
    b.roost_command, b.roost_agent = false, nil
    if was then
      finished(buf, "command", mark == "D" and tonumber(rest:match("^;(%-?%d+)")) or nil)
      redraw()
    end
  elseif b.roost_command ~= nil then -- progress counts only where the shell sends marks
    local state = tonumber(seq:match("^\27%]9;4;(%d)"))
    if state then
      local was = b.roost_agent
      b.roost_agent = state ~= 0
      if state ~= 0 and not was then
        b.roost_started = uv.hrtime()
      elseif state == 0 and was then
        finished(buf, "agent")
      end
      redraw()
    end
  end
end

--- Whether terminal `buf` is working: its agent reports progress, else a command runs.
local function working(buf)
  local b = vim.b[buf]
  if b.roost_agent ~= nil then
    return b.roost_agent
  end
  return b.roost_command == true
end

--- The worse of two unseen states: "fail" over "ok" over nil.
local function worse(a, b)
  return (a == "fail" or b == "fail") and "fail" or (a or b)
end

-- text, tab bar group, and diagnostic group (elsewhere) of each marker
local MARKERS = {
  fail = { "✗", "RoostTabFail", "DiagnosticError" },
  ok = { "✓", "RoostTabDone", "DiagnosticOk" },
  busy = { "●", "RoostTabBusy", "DiagnosticWarn" },
}

--- Marker for an unseen state, else for work in progress: { text, tab bar group,
--- diagnostic group }, or nil.
function M.marker(unseen, busy)
  return MARKERS[unseen or (busy and "busy")]
end

--- Marker for tab `tab` (see marker()).
function M.tab_marker(tab)
  local unseen, busy
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
    local buf = vim.api.nvim_win_get_buf(win)
    if vim.bo[buf].buftype == "terminal" then
      unseen = worse(unseen, vim.b[buf].roost_unseen)
      busy = busy or working(buf)
    end
  end
  return M.marker(unseen, busy)
end

--- This nvim's worst unseen state over all its terminals, shown or hidden.
function M.unseen()
  local unseen
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    unseen = worse(unseen, vim.b[buf].roost_unseen)
  end
  return unseen
end

-- Marker groups: the diagnostic's color on the tab bar's background (<group>Sel: current tab)
local function define_highlights()
  local function hl(name)
    return vim.api.nvim_get_hl(0, { name = name, link = false })
  end
  for _, m in pairs(MARKERS) do
    local group, fg = m[2], hl(m[3])
    for suffix, tabline in pairs({ [""] = "TabLine", Sel = "TabLineSel" }) do
      local bg = hl(tabline)
      vim.api.nvim_set_hl(0, group .. suffix, { fg = fg.fg, ctermfg = fg.ctermfg, bg = bg.bg, ctermbg = bg.ctermbg })
    end
  end
end

--- Clear the markers of what is in view now.
local function clear_seen()
  local changed = false
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local buf = vim.api.nvim_win_get_buf(win)
    if vim.b[buf].roost_unseen and seen(buf) then
      vim.b[buf].roost_unseen = nil
      changed = true
    end
  end
  if changed then
    redraw()
  end
end

function M.setup()
  local group = vim.api.nvim_create_augroup("roost_activity", { clear = true })
  define_highlights()
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    desc = "Tab marker colors for the new colorscheme",
    callback = define_highlights,
  })
  vim.api.nvim_create_autocmd({ "FocusLost", "FocusGained", "UIEnter" }, {
    group = group,
    desc = "Out of view while the window has no focus",
    callback = function(ev)
      focused = ev.event ~= "FocusLost"
      if focused then
        vim.schedule(clear_seen)
      end
    end,
  })
  vim.api.nvim_create_autocmd("TermRequest", {
    group = group,
    desc = "Track commands and agents from OSC 133 marks and OSC 9;4 progress",
    callback = on_request,
  })
  vim.api.nvim_create_autocmd({ "TabEnter", "WinEnter", "BufWinEnter", "UIEnter" }, {
    group = group,
    desc = "Clear activity markers of terminals now in view",
    callback = vim.schedule_wrap(clear_seen),
  })
end

return M
