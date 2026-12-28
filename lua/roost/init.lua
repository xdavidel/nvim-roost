-- Workspaces: tmux-like sessions on detached nvim servers, switched with :connect.
-- Setup options and usage: :h roost.

local M = {}

-- Set by scripts/release, which also tags the commit v<version>; the flake reads it too
M.version = "0.6.0"

M.defaults = {
  auto_attach = false,
  prefix = "<C-a>",
  keys = false,
  tabline = false,
  title = false, -- window title "<workspace>: <tab>"
  notify = false, -- desktop notification when a command or agent finishes out of view
  terminal_insert = false,
  save_interval = 60, -- seconds between periodic saves of the workspace (0: off)
  nvim = nil, -- string or list: the command workspace servers run (default: this nvim)
}
M.config = vim.deepcopy(M.defaults)
M.prefix = M.config.prefix -- for which-key and other integrations

local server = require("roost.server")
local roost_command, complete, auto_attach -- defined further down

local function err(msg)
  vim.notify(msg, vim.log.levels.ERROR, { title = "roost" })
end

--- This nvim's workspace ({ name, root, sock, state_dir }), or nil in a plain nvim.
--- The socket check rejects a g:roost that isn't this server's.
function M.info()
  local g = vim.g.roost
  if type(g) == "table" and g.sock == vim.v.servername then
    return g
  end
end

--- Name of the workspace this nvim is serving, or nil for a plain nvim.
function M.name()
  local info = M.info()
  return info and info.name or nil
end

local function has_unsaved_work()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.bo[buf].modified and vim.bo[buf].buftype == "" then
      return true
    end
    if require("roost.util").terminal_running(buf) then
      return true
    end
  end
  return false
end

--- Move this UI to the server at `sock`.
function M.connect(sock)
  if sock == vim.v.servername then
    return
  end
  if M.name() then
    server.set_last(vim.v.servername)
    vim.cmd.connect(vim.fn.fnameescape(sock))
  elseif has_unsaved_work() then
    -- A plain nvim has no address we can come back to: don't orphan its work.
    vim.notify("Unsaved buffers or running terminals: save/close them, or :detach first", vim.log.levels.WARN)
  else
    -- this plain nvim stops once its UI moves on
    vim.cmd.connect(vim.fn.fnameescape(sock))
  end
end

--- Switch to the workspace for `dir`, starting it if needed.
function M.open(dir)
  local sock, e = server.ensure(dir)
  if not sock then
    return err(e)
  end
  M.connect(sock)
end

--- Switch to what `arg` names: a directory, a running or saved workspace, or a zoxide
--- match (see roost.server.resolve).
function M.open_target(arg)
  local target = server.resolve(arg)
  if not target then
    return err("Not a directory or a workspace: " .. arg)
  end
  if target.sock then
    return M.connect(target.sock)
  end
  M.open(target.dir)
end

--- Toggle to the previously used workspace (like tmux `prefix L`).
function M.last()
  local sock = server.last()
  if not sock then
    return vim.notify("No previous workspace", vim.log.levels.INFO)
  end
  M.connect(sock)
end

function M.detach()
  if not M.name() then
    vim.notify("Not a workspace (see roost): closing this nvim would end it", vim.log.levels.WARN)
    return
  end
  vim.cmd.detach()
end

--- Running and saved workspaces, as roost.server.list() gives them, with `current`.
--- With `on_done`, it gets them too.
function M.list(on_done)
  local items = server.list()
  for _, item in ipairs(items) do
    item.current = item.sock ~= nil and item.sock == vim.v.servername
  end
  if on_done then
    on_done(items)
  end
  return items
end

--- Icon and highlight for a workspace state (shared by the pickers).
function M.state_icon(item)
  local icons = { attached = "◉ ", detached = "○ ", busy = "◔ ", saved = "◌ " }
  local icon = item.current and "● " or icons[item.state] or "  "
  return icon, item.current and "Special" or (item.sock and "Function" or "Comment")
end

--- `s` padded with spaces to `width` display cells (markers are one cell, several bytes).
local function pad(s, width)
  return s .. string.rep(" ", width - vim.fn.strdisplaywidth(s))
end

--- "2 running" or "idle" (after its activity marker) for a workspace that answered, else
--- ""; and the label's highlight group.
function M.running_label(item)
  if not item.running then
    return "", "Comment"
  end
  local label = item.running > 0 and (item.running .. " running") or "idle"
  local marker = require("roost.activity").marker(item.unseen, item.running > 0)
  if not marker then
    return label, "Comment"
  end
  return marker[1] .. " " .. label, marker[3]
end

--- Picker order: running workspaces, then saved (stopped) ones, each most recently used
--- first, with the current workspace last of the running ones.
local function by_recent_use(a, b)
  local function rank(item)
    return item.current and 1 or item.sock and 0 or 2
  end
  if rank(a) ~= rank(b) then
    return rank(a) < rank(b)
  end
  if (a.last_used or 0) ~= (b.last_used or 0) then
    return (a.last_used or 0) > (b.last_used or 0)
  end
  return a.name < b.name
end

--- Picker: running workspaces, then saved (stopped) ones, then zoxide directories.
function M.pick()
  M.list(function(items)
    table.sort(items, by_recent_use)
    local roots = {}
    for _, item in ipairs(items) do
      roots[item.root] = true
      item.text = table.concat({ item.name, (M.running_label(item)), item.root }, " ")
    end
    if vim.fn.executable("zoxide") == 0 then
      return M._show_picker(items)
    end
    vim.system({ "zoxide", "query", "--list" }, { text = true }, function(res)
      vim.schedule(function()
        for _, dir in ipairs(vim.split(res.stdout or "", "\n", { trimempty = true })) do
          if not roots[dir] then
            items[#items + 1] = { text = dir, root = dir }
          end
        end
        M._show_picker(items)
      end)
    end)
  end)
end

function M._show_picker(items)
  require("roost.ui").pick({
    title = "Workspaces",
    items = items,
    layout = "select",
    format = function(item)
      if not item.name then
        return { { "  ", "Comment" }, { vim.fn.fnamemodify(item.root, ":~"), "Comment" } }
      end
      local icon, hl = M.state_icon(item)
      local label, label_hl = M.running_label(item)
      return {
        { icon, hl },
        { string.format("%-20s ", item.name), "Title" },
        { pad(label, 12) .. " ", label_hl },
        { vim.fn.fnamemodify(item.root, ":~"), "Comment" },
      }
    end,
    confirm = function(item)
      if not item then
        return
      end
      if item.sock then
        M.connect(item.sock)
      elseif (item.root or "") == "" then
        -- a saved state without its directory line (e.g. an interrupted save)
        vim.notify("Workspace '" .. item.name .. "' has no saved directory", vim.log.levels.WARN)
      else
        M.open(item.root)
      end
    end,
    actions = {
      -- Stop a running workspace (its state is saved), or forget a saved one
      {
        key = "<c-x>",
        name = "ws_kill",
        desc = "Stop / forget workspace",
        label = function(item)
          if item.name and not item.current then
            return item.sock and "Stop (save its state)" or "Forget saved state"
          end
        end,
        fn = function(item)
          if not (item and item.name) or item.current then
            return
          end
          local verb = item.sock and "Stop" or "Forget saved"
          if vim.fn.confirm(verb .. " workspace '" .. item.name .. "'?", "&Yes\n&No", 2) == 1 then
            -- in the background: stopping waits for it to save and exit
            server.run_async(("Roost %s %s"):format(item.sock and "stop" or "forget", item.name), function(e)
              if e then
                err(e)
              end
            end)
          end
        end,
      },
    },
  })
end

--- Terminal buffer, or a restored one not started yet: a terminal hidden in no window
--- is saved as a bare `term://` name, and opening it starts its restore command.
local function is_terminal(buf)
  return vim.bo[buf].buftype == "terminal"
    or (not vim.api.nvim_buf_is_loaded(buf) and vim.startswith(vim.api.nvim_buf_get_name(buf), "term://"))
end

--- Picker over terminal buffers (the snacks buffers picker when snacks is there).
function M.pick_terminal()
  if require("roost.ui").has_snacks() then
    return Snacks.picker.buffers({
      title = "Terminals",
      hidden = true,
      jump = { reuse_win = true },
      filter = {
        filter = function(item)
          return item.buf and is_terminal(item.buf)
        end,
      },
    })
  end
  local items = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if is_terminal(buf) then
      items[#items + 1] = { buf = buf, label = M._buf_label(buf), location = M._buf_location(buf) }
    end
  end
  require("roost.ui").pick({
    title = "Terminals",
    items = items,
    format = function(item)
      return { { string.format("%-30s ", item.label) }, { vim.fn.fnamemodify(item.location, ":~"), "Comment" } }
    end,
    confirm = function(item)
      if not item then
        return
      end
      local win = vim.fn.bufwinid(item.buf) -- in this tab: go there, like snacks' reuse_win
      if win ~= -1 then
        vim.api.nvim_set_current_win(win)
      else
        vim.api.nvim_set_current_buf(item.buf)
      end
    end,
  })
end

--- Open a terminal in a new split/tab (`cmd` like "vsplit", "split", "tabnew").
local function new_term(cmd)
  return function()
    vim.cmd(cmd)
    vim.cmd.terminal()
  end
end

local function to_normal()
  vim.api.nvim_feedkeys(vim.keycode("<C-\\><C-n>"), "n", false)
end

--- Pass the prefix key itself through (unmapped), so nvim encodes it for the terminal job.
local function send_prefix()
  local count = vim.fn.mode() == "n" and vim.v.count > 0 and tostring(vim.v.count) or ""
  vim.api.nvim_feedkeys(count .. vim.keycode(M.prefix), "n", false)
end

--- Move the current tab `delta` places (stays put at either end).
local function move_tab(delta)
  return function()
    local target = vim.fn.tabpagenr() + delta
    if target >= 1 and target <= vim.fn.tabpagenr("$") then
      vim.cmd.tabmove(delta > 0 and ("+" .. delta) or tostring(delta))
    end
  end
end

--- Toggle this tab's floating terminal; it keeps running while hidden.
local function float_terminal()
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.w[win].roost_float then
      return vim.api.nvim_win_close(win, true)
    end
  end
  local buf = vim.t.roost_float_buf
  local reuse = buf and vim.api.nvim_buf_is_valid(buf) and require("roost.util").terminal_running(buf)
  local _, win = require("roost.ui").float("Terminal", reuse and buf or nil)
  vim.w[win].roost_float = true
  if not reuse then
    vim.cmd.terminal()
    vim.t.roost_float_buf = vim.api.nvim_get_current_buf()
  end
  vim.cmd.startinsert()
end

--- Switch to the running workspace `delta` places away, in name order (wrapping around).
function M.cycle(delta)
  local socks = {}
  for _, item in ipairs(server.list()) do
    if item.sock then
      socks[#socks + 1] = item.sock
    end
  end
  table.sort(socks)
  local here = vim.tbl_contains(socks, vim.v.servername) and vim.v.servername
  if #socks == 0 or (here and #socks == 1) then
    return vim.notify("No other running workspace", vim.log.levels.INFO)
  end
  local i = 0
  for j, sock in ipairs(socks) do
    if sock == here then
      i = j
    end
  end
  if i == 0 and delta < 0 then
    i = 1 -- from a plain nvim, ( goes to the last one like ) goes to the first
  end
  M.connect(socks[(i - 1 + delta) % #socks + 1])
end

local function rename_tab()
  local tab = vim.api.nvim_get_current_tabpage()
  require("roost.ui").input({ prompt = "Tab name: ", default = vim.t.roost_title }, function(name)
    if name and vim.api.nvim_tabpage_is_valid(tab) then
      vim.t[tab].roost_title = name ~= "" and name or nil
      vim.cmd.redrawtabline()
    end
  end)
end

local function close_pane()
  if vim.bo.buftype ~= "terminal" then
    vim.cmd("confirm bdelete") -- asks to save or discard unsaved changes
  elseif vim.fn.confirm("Kill this terminal?", "&Yes\n&No", 2) == 1 then
    vim.cmd("bdelete!")
  end
end

--- An Ex command as a function. Bindings are all functions: which-key then calls them
--- directly instead of replaying keys (which would hit the terminal prefix map again).
local function cmd(c)
  return function()
    vim.cmd(c)
  end
end

-- Bindings after the prefix key, mapped in normal and terminal mode as `<prefix>{key}`.
-- In terminals the prefix itself opens which-key (see terminal_prefix).
M.bindings = {
  { "s", M.pick, "Workspaces" },
  { "d", M.detach, "Detach" },
  { "L", M.last, "Last workspace" },
  {
    "(",
    function()
      M.cycle(-1)
    end,
    "Previous workspace",
  },
  {
    ")",
    function()
      M.cycle(1)
    end,
    "Next workspace",
  },
  { "w", M.pick_terminal, "Terminals" },
  {
    "f",
    function()
      M.pick_pane()
    end,
    "Find pane (tabs, splits, terminals)",
  },
  {
    "g",
    function()
      require("roost.worktree").pick({ base = "default" })
    end,
    "Worktrees (new from default branch)",
  },
  {
    "G",
    function()
      require("roost.worktree").pick({ base = "current" })
    end,
    "Worktrees (new from current branch)",
  },
  { "c", new_term("tabnew"), "New terminal tab" },
  { "t", float_terminal, "Floating terminal (toggle)" },
  { "|", new_term("vsplit"), "Split right with terminal" },
  { "%", new_term("vsplit"), "Split right with terminal" },
  { "-", new_term("split"), "Split below with terminal" },
  { '"', new_term("split"), "Split below with terminal" },
  { "h", cmd("wincmd h"), "Focus left" },
  { "j", cmd("wincmd j"), "Focus down" },
  { "k", cmd("wincmd k"), "Focus up" },
  { "l", cmd("wincmd l"), "Focus right" },
  { "<Left>", cmd("wincmd h"), "Focus left" },
  { "<Down>", cmd("wincmd j"), "Focus down" },
  { "<Up>", cmd("wincmd k"), "Focus up" },
  { "<Right>", cmd("wincmd l"), "Focus right" },
  { "o", cmd("wincmd w"), "Next window" },
  {
    "z",
    function()
      require("roost.ui").zoom()
    end,
    "Zoom",
  },
  { "x", cmd("close"), "Close window (terminal keeps running)" },
  { "X", close_pane, "Kill pane" },
  { "n", cmd("tabnext"), "Next tab" },
  { "p", cmd("tabprevious"), "Previous tab" },
  { "<", move_tab(-1), "Move tab left" },
  { ">", move_tab(1), "Move tab right" },
  { ",", rename_tab, "Rename tab" },
  { "[", to_normal, "Normal mode (copy mode)" },
  { "<prefix>", send_prefix, "Send prefix key" }, -- the prefix itself, twice
}
for i = 1, 9 do
  table.insert(M.bindings, { tostring(i), cmd("tabnext " .. i), "Tab " .. i })
end

--- Short label for what buffer `buf` shows: a terminal's title (or "<program>:<cwd>"
--- when the program set none), otherwise the file name.
local function buf_label(buf)
  if vim.bo[buf].buftype == "terminal" then
    local title = (vim.b[buf].term_title or ""):gsub("^term://.-//%d+:", "")
    if title == "" or title:sub(1, 1) == "/" then
      -- No title set by the program (just its path): show "<program>:<cwd>"
      local cwd = require("roost.util").terminal_cwd(buf)
      title = vim.fn.fnamemodify(title:match("^%S*"), ":t") .. (cwd and (":" .. vim.fn.fnamemodify(cwd, ":t")) or "")
    end
    return title
  end
  local name = vim.api.nvim_buf_get_name(buf)
  local cmd = name:match("^term://.-//%d+:(.*)$")
  if cmd then -- restored terminal not started yet
    return cmd
  end
  return name == "" and "[No Name]" or vim.fn.fnamemodify(name, ":t")
end

M._buf_label = buf_label

local function tab_label(tab)
  local ok, title = pcall(vim.api.nvim_tabpage_get_var, tab, "roost_title")
  if ok and title then
    return title
  end
  return buf_label(vim.api.nvim_win_get_buf(vim.api.nvim_tabpage_get_win(tab)))
end

--- Where buffer `buf` lives: a terminal's current directory, otherwise the file path.
local function buf_location(buf)
  if vim.bo[buf].buftype == "terminal" then
    return require("roost.util").terminal_cwd(buf) or ""
  end
  local name = vim.api.nvim_buf_get_name(buf)
  return name:match("^term://(.-)//") or name
end

M._buf_location = buf_location

--- Picker over every pane in every tab, plus terminals shown in no window.
--- Picking one focuses it (a hidden terminal opens in the current window).
function M.pick_pane()
  local items, shown = {}, {}
  local cur_win = vim.api.nvim_get_current_win()
  for t, tab in ipairs(vim.api.nvim_list_tabpages()) do
    local tlabel = tab_label(tab)
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
      if vim.api.nvim_win_get_config(win).relative == "" then -- skip floats
        local buf = vim.api.nvim_win_get_buf(win)
        shown[buf] = true
        local label, loc = buf_label(buf), buf_location(buf)
        items[#items + 1] = {
          text = table.concat({ t, tlabel, label, loc }, " "),
          tab = t,
          tab_label = tlabel,
          label = label,
          location = loc,
          win = win,
          buf = buf,
          pos = vim.api.nvim_win_get_cursor(win), -- preview where the pane is
          current = win == cur_win,
        }
      end
    end
  end
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if not shown[buf] and is_terminal(buf) then
      local label, loc = buf_label(buf), buf_location(buf)
      items[#items + 1] = {
        text = table.concat({ "hidden", label, loc }, " "),
        label = label,
        location = loc,
        buf = buf,
        pos = { math.max(1, vim.api.nvim_buf_line_count(buf)), 0 },
      }
    end
  end

  require("roost.ui").pick({
    title = "Panes",
    items = items,
    preview = "file", -- snacks: shows the buffer itself (terminals included)
    format = function(item)
      local tab = item.tab and string.format("%d:%s", item.tab, item.tab_label) or "hidden"
      return {
        { item.current and "● " or "  ", "Special" },
        { string.format("%-24s ", tab), item.tab and "Title" or "Comment" },
        { string.format("%-30s ", item.label), "Normal" },
        { vim.fn.fnamemodify(item.location, ":~"), "Comment" },
      }
    end,
    confirm = function(item)
      if not item then
        return
      elseif item.win and vim.api.nvim_win_is_valid(item.win) then
        vim.api.nvim_set_current_win(item.win)
      elseif vim.api.nvim_buf_is_valid(item.buf) then
        vim.api.nvim_set_current_buf(item.buf)
      end
    end,
  })
end

function M.tabline()
  local s, current = {}, vim.api.nvim_get_current_tabpage()
  for i, tab in ipairs(vim.api.nvim_list_tabpages()) do
    local label = tab_label(tab):gsub("%%", "%%%%")
    local hl = tab == current and "%#TabLineSel#" or "%#TabLine#"
    local marker = require("roost.activity").tab_marker(tab)
    local mark = marker and ("%#" .. marker[2] .. (tab == current and "Sel" or "") .. "#" .. marker[1] .. hl .. " ")
      or ""
    s[#s + 1] = hl .. "%" .. i .. "T " .. i .. ":" .. mark .. label .. " "
  end
  local name = M.name()
  return table.concat(s) .. "%#TabLineFill#%T%=" .. (name and ("%#TabLineSel# " .. name .. " ") or "")
end

--- Window title: "<workspace>: <tab>", or just the tab outside a workspace.
function M.title()
  local name, tab = M.name(), tab_label(vim.api.nvim_get_current_tabpage())
  return name and (name .. ": " .. tab) or tab
end

local function hook_ctx()
  local info = M.info()
  return { name = info and info.name, root = info and info.root }
end

--- Runs the trusted `<root>/.roost.lua` with { name, root } as `...`.
--- Untrusted (new or changed): view it, :trust it, then :RoostInit.
function M.run_project_hook()
  local ctx = hook_ctx()
  if not ctx.name then
    return vim.notify("Not a workspace", vim.log.levels.WARN)
  end
  local file = ctx.root .. "/.roost.lua"
  if vim.fn.filereadable(file) == 0 then
    return
  end
  local code = vim.secure.read(file)
  if not code then
    return vim.notify(".roost.lua is not trusted: view it, `:trust` it, then :RoostInit", vim.log.levels.WARN)
  end
  local chunk, err = loadstring(code, "@" .. file)
  local ok = chunk ~= nil
  if chunk then
    ok, err = pcall(chunk, ctx)
  end
  if not ok then
    vim.notify(".roost.lua failed: " .. tostring(err), vim.log.levels.ERROR, { title = "roost" })
  end
end

--- A workspace with no saved state: fires `User RoostNew`, then runs `.roost.lua`.
--- Both wait for the first UI (the trust prompt needs a screen).
function M.on_new()
  local function run()
    vim.api.nvim_exec_autocmds("User", { pattern = "RoostNew", data = hook_ctx() })
    M.run_project_hook()
  end
  if #vim.api.nvim_list_uis() > 0 then
    run()
  else
    vim.api.nvim_create_autocmd("UIEnter", { once = true, callback = vim.schedule_wrap(run) })
  end
end

--- Statusline component: workspace name, empty outside a workspace.
function M.statusline()
  local name = M.name()
  return name and ("󰆍 " .. name) or ""
end

--- <prefix> in a terminal: opens which-key (no auto-trigger in terminal mode); without
--- it, unmaps itself and re-feeds the prefix (getchar() can't see terminal input).
local function terminal_prefix()
  local ok, wk = pcall(require, "which-key")
  if ok and type(wk) == "table" then
    return wk.show({ keys = M.prefix, mode = "t" })
  end
  pcall(vim.keymap.del, "t", M.prefix, { buffer = 0 })
  vim.api.nvim_feedkeys(vim.keycode(M.prefix), "mi", false)
end

--- which-key: name the prefix group. Waits for which-key to load (lazy loaders often do
--- that on UIEnter) instead of loading it early.
local function which_key_group()
  local function add()
    local ok, wk = pcall(require, "which-key")
    if ok and type(wk) == "table" then
      wk.add({ { M.prefix, group = "Workspace", mode = { "n", "t" } } })
    end
  end
  if package.loaded["which-key"] or #vim.api.nvim_list_uis() > 0 then
    add()
  else
    vim.api.nvim_create_autocmd("UIEnter", { once = true, callback = vim.schedule_wrap(add) })
  end
end

--- `nvim --headless "+Roost list" +qa` from a shell: output to stdout, errors to stderr
--- and exit status 1.
local function cli_mode()
  return #vim.api.nvim_list_uis() == 0 and not M.name() and vim.tbl_contains(vim.v.argv, "--headless")
end

local function fail(msg)
  if cli_mode() then
    io.stderr:write("roost: " .. msg .. "\n")
    vim.cmd("cquit 1")
  end
  err(msg)
end

local SUBCOMMANDS = { "list", "stop", "stop-all", "forget", "ensure" }

function roost_command(opts)
  -- fargs, not args: `\ ` in a path (as completion inserts it) is a space there
  local sub = opts.fargs[1]
  local arg = #opts.fargs > 1 and table.concat(opts.fargs, " ", 2) or nil
  if not sub then
    return M.pick()
  elseif sub == "list" then
    local items = M.list()
    if cli_mode() then
      for _, it in ipairs(items) do
        local fields = { it.name, it.sock or "", it.root, it.state, it.running or "", it.unseen or "" }
        io.stdout:write(table.concat(fields, "\t"), "\n")
      end
      return
    end
    local lines = {}
    for _, it in ipairs(items) do
      local icon = M.state_icon(it)
      local root = vim.fn.fnamemodify(it.root, ":~")
      local label = M.running_label(it)
      lines[#lines + 1] = { ("%s%-24s %-9s %s %s\n"):format(icon, it.name, it.state, pad(label, 12), root) }
    end
    return vim.api.nvim_echo(#lines > 0 and lines or { { "No workspaces" } }, true, {})
  elseif sub == "stop" or sub == "forget" then
    if not arg then
      return fail(("usage: :Roost %s%s {name}"):format(sub, sub == "stop" and "[!]" or ""))
    end
    local ok, e
    if sub == "stop" then
      ok, e = server.stop(arg, opts.bang)
    else
      ok, e = server.forget(arg)
    end
    if not ok then
      return fail(e)
    end
  elseif sub == "stop-all" then
    local stopped, errors = server.stop_all(opts.bang)
    local done = #stopped > 0 and ("stopped " .. table.concat(stopped, ", ")) or "no other running workspaces"
    if #errors > 0 then
      return fail(table.concat(errors, "\n") .. "\n(" .. done .. ")")
    elseif not cli_mode() then
      vim.notify("Roost: " .. done)
    end
  elseif sub == "ensure" then
    local sock, e = server.ensure(arg or vim.fn.getcwd())
    if not sock then
      return fail(e)
    end
    if cli_mode() then
      io.stdout:write(sock, "\n")
    else
      vim.notify(sock)
    end
  else
    M.open_target(table.concat(opts.fargs, " "))
  end
end

--- Completion: subcommands, workspace names and directories.
function complete(lead, line)
  local words = vim.split(line, "%s+", { trimempty = true })
  local nth = #words + (line:match("%s$") and 1 or 0) - 1 -- which argument is being typed
  local names = {}
  for _, f in ipairs(vim.fn.glob(server.ws_dir() .. "/*.sock", true, true)) do
    names[vim.fn.fnamemodify(f, ":t:r")] = true
  end
  for _, f in ipairs(vim.fn.glob(server.state_dir() .. "/*.vim", true, true)) do
    names[vim.fn.fnamemodify(f, ":t:r")] = true
  end
  local candidates = vim.tbl_keys(names)
  table.sort(candidates)
  if nth == 1 then
    candidates =
      vim.list_extend(vim.list_extend(vim.deepcopy(SUBCOMMANDS), candidates), vim.fn.getcompletion(lead, "dir"))
  elseif not (nth == 2 and (words[2] == "stop" or words[2] == "forget")) then
    return words[2] == "ensure" and vim.fn.getcompletion(lead, "dir") or {}
  end
  return vim.tbl_filter(function(c)
    return vim.startswith(c, lead)
  end, candidates)
end

--- Started as `nvim` (or `nvim <dir|name>`) in a terminal: become that workspace's UI.
--- Not inside a Neovim terminal ($NVIM): that would nest a UI in a workspace.
function auto_attach()
  if M.name() or vim.env.NVIM or #vim.api.nvim_list_uis() == 0 then
    return
  end
  -- text piped in (`git log | nvim`): an unnamed, modified buffer to keep (unlike a
  -- directory listing, which is unnamed too)
  local buf = vim.api.nvim_get_current_buf()
  if vim.api.nvim_buf_get_name(buf) == "" and vim.bo[buf].modified then
    return
  end
  local target = server.startup_target(vim.v.argv)
  if not target then
    return
  end
  if target.sock then
    return M.connect(target.sock)
  end
  M.open(target.dir)
end

function M.setup(opts)
  M.did_setup = true
  M.config = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
  M.prefix = M.config.prefix
  require("roost.session").setup()
  require("roost.activity").setup()

  if M.config.tabline then
    vim.o.tabline = "%!v:lua.require'roost'.tabline()"
  end
  if M.config.title then
    vim.o.title = true
    vim.o.titlestring = "%{v:lua.require'roost'.title()}"
  end
  if M.config.keys then
    for _, b in ipairs(M.bindings) do
      local key = b[1] == "<prefix>" and M.prefix or b[1]
      vim.keymap.set({ "n", "t" }, M.prefix .. key, b[2], { desc = b[3] })
    end
    local function map_terminal(buf)
      -- "which-key-trigger" in desc: which-key leaves its own trigger maps out of the key
      -- tree; otherwise it would see this map as <prefix>'s action and run it again
      vim.keymap.set("t", M.prefix, terminal_prefix, { buffer = buf, nowait = true, desc = "which-key-trigger roost" })
    end
    vim.api.nvim_create_autocmd("TermOpen", {
      group = vim.api.nvim_create_augroup("roost_terminal_prefix", { clear = true }),
      desc = "The prefix key in terminals",
      callback = function(ev)
        map_terminal(ev.buf)
      end,
    })
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.bo[buf].buftype == "terminal" then
        map_terminal(buf)
      end
    end
    which_key_group()
  end

  vim.api.nvim_create_user_command("Roost", function(opts)
    local ok, e = pcall(roost_command, opts)
    if not ok then
      fail(tostring(e)) -- from a shell: exit status 1, not a Vim error with status 0
    end
  end, {
    nargs = "*",
    bang = true,
    complete = complete,
    desc = "Pick, open, list, stop or forget workspaces",
  })
  if M.name() then
    -- :connect stops the server it leaves unless the UI is detachable
    vim.api.nvim_create_autocmd("UIEnter", {
      group = vim.api.nvim_create_augroup("roost_detachable", { clear = true }),
      desc = "Keep the workspace running when its UI switches away",
      callback = function()
        pcall(vim.api.nvim_chan_set, vim.v.event.chan, { detach = true })
      end,
    })
  end
  if M.config.auto_attach and vim.v.vim_did_enter == 0 then
    vim.api.nvim_create_autocmd("UIEnter", {
      once = true,
      desc = "Open the workspace this nvim was started for",
      callback = vim.schedule_wrap(auto_attach),
    })
  end
  vim.api.nvim_create_user_command("RoostInit", M.run_project_hook, { desc = "Run the project's .roost.lua" })

  if M.config.terminal_insert then
    local group = vim.api.nvim_create_augroup("roost_terminal_insert", { clear = true })
    vim.api.nvim_create_autocmd({ "TermOpen", "BufWinEnter", "WinEnter" }, {
      group = group,
      pattern = "term://*",
      desc = "Focusing a running terminal starts typing in it (like a tmux pane)",
      callback = function(ev)
        -- not in an autocommand window: a terminal opened unseen (nvim_buf_call)
        local seen = vim.api.nvim_get_current_buf() == ev.buf and vim.fn.win_gettype() ~= "autocmd"
        -- a window left in Normal mode (scrolled back, copying) stays there
        local kept_normal = ev.event == "WinEnter" and vim.w.roost_terminal_mode == false
        if seen and not kept_normal and require("roost.util").terminal_running(ev.buf) then
          vim.cmd.startinsert()
        end
      end,
    })
    vim.api.nvim_create_autocmd("WinLeave", {
      group = group,
      pattern = "term://*",
      desc = "Remember whether this terminal window was in Terminal mode",
      callback = function()
        vim.w.roost_terminal_mode = vim.fn.mode() == "t"
      end,
    })
  end
end

return M
