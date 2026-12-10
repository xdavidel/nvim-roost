-- Workspaces: tmux-like sessions backed by detached nvim servers (nvim 0.12+).
--
-- The `bin/roost` script owns naming, starting and listing workspaces; this module
-- only calls it, then switches the UI between servers with the builtin `:connect`.
-- Optional: tmux-style prefix bindings that work the same in normal and terminal mode,
-- a tabline, and a statusline component.
--
--   require("roost").setup({
--     prefix = "<C-a>",        -- press it twice to send it through
--     keys = false,            -- map the bindings below under `prefix` (normal + terminal)
--     tabline = false,         -- set 'tabline' to the workspace tab bar
--     terminal_insert = false, -- focusing a running terminal starts typing in it
--     save_interval = 60,      -- seconds between periodic saves (0: off)
--   })
--
-- snacks.nvim is optional: with it pickers have previews and action keys; without it
-- they use vim.ui.select / vim.ui.input. Linux only (/proc, setsid, flock).
-- See :h roost, and :checkhealth roost.

local M = {}

M.defaults = {
  prefix = "<C-a>",
  keys = false,
  tabline = false,
  terminal_insert = false,
  save_interval = 60, -- seconds between periodic saves of the workspace (0: off)
}
M.config = vim.deepcopy(M.defaults)
M.prefix = M.config.prefix -- for which-key and other integrations

-- bin/roost next to this plugin: <root>/lua/roost/init.lua -> <root>/bin/roost
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")
local cli = root .. "/bin/roost"
M.cli_path = cli

--- The nvim that workspace servers run: on Nix ROOST_NVIM is the wrapped nvim (set by
--- the flake), while v:progpath is the plain binary without your config.
function M.nvim()
  return vim.env.ROOST_NVIM or vim.v.progpath
end

--- Run `bin/roost` asynchronously; `on_done(stdout_lines)` runs on the main loop.
--- On failure `on_error(stderr)` runs if given, otherwise the error is shown.
function M.cli(args, on_done, on_error)
  local env = { ROOST_NVIM = M.nvim() }
  vim.system(vim.list_extend({ "bash", cli }, args), { text = true, env = env }, function(res)
    vim.schedule(function()
      local err = vim.trim(res.stderr or "")
      if res.code ~= 0 then
        if on_error then
          on_error(err)
        else
          vim.notify(err ~= "" and err or "roost failed", vim.log.levels.ERROR, { title = "roost" })
        end
        return
      end
      on_done(vim.split(vim.trim(res.stdout or ""), "\n", { trimempty = true }))
    end)
  end)
end

--- Name of the workspace this nvim is serving, or nil for a plain nvim. `bin/roost` hands
--- the server ROOST_NAME and ROOST_SOCK; checking the socket keeps a plain nvim started
--- inside a workspace terminal (which inherits them) from thinking it's the workspace.
function M.name()
  if vim.env.ROOST_NAME and vim.env.ROOST_SOCK == vim.v.servername then
    return vim.env.ROOST_NAME
  end
  return nil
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
    M.cli({ "--set-last", vim.v.servername }, function()
      vim.cmd.connect(vim.fn.fnameescape(sock))
    end)
  elseif has_unsaved_work() then
    -- A plain nvim has no address we can come back to: don't orphan its work.
    vim.notify("Unsaved buffers or running terminals: save/close them, or :detach first", vim.log.levels.WARN)
  else
    vim.cmd("connect! " .. vim.fn.fnameescape(sock)) -- stop this plain nvim
  end
end

--- Switch to the workspace for `dir`, starting it if needed.
function M.open(dir)
  M.cli({ "--ensure", dir }, function(lines)
    M.connect(lines[1])
  end)
end

--- Toggle to the previously used workspace (like tmux `prefix L`).
function M.last()
  M.cli({ "--last" }, function(lines)
    M.connect(lines[1])
  end, function()
    vim.notify("No previous workspace", vim.log.levels.INFO)
  end)
end

function M.detach()
  if not M.name() then
    vim.notify("Not a workspace (see roost): closing this nvim would end it", vim.log.levels.WARN)
    return
  end
  vim.cmd.detach()
end

--- Running and saved workspaces: `on_done({ {name, sock?, root, state, current}, ... })`.
function M.list(on_done)
  M.cli({ "--list-tsv" }, function(lines)
    local items = {}
    for _, line in ipairs(lines) do
      local name, sock, root, state = unpack(vim.split(line, "\t"))
      items[#items + 1] = {
        name = name,
        sock = sock ~= "" and sock or nil,
        root = root,
        state = state, -- attached | detached | saved
        current = sock == vim.v.servername,
      }
    end
    on_done(items)
  end)
end

--- Icon and highlight for a workspace state (shared by the pickers).
function M.state_icon(item)
  local icons = { attached = "◉ ", detached = "○ ", busy = "◔ ", saved = "◌ " }
  local icon = item.current and "● " or icons[item.state] or "  "
  return icon, item.current and "Special" or (item.sock and "Function" or "Comment")
end

--- Picker: running workspaces, then saved (stopped) ones, then zoxide directories.
function M.pick()
  M.list(function(items)
    local roots = {}
    for _, item in ipairs(items) do
      roots[item.root] = true
      item.text = item.name .. " " .. item.root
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
      return {
        { icon, hl },
        { string.format("%-20s ", item.name), "Title" },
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
          local verb, flag = "Stop", "-k"
          if not item.sock then
            verb, flag = "Forget saved", "-f"
          end
          if vim.fn.confirm(verb .. " workspace '" .. item.name .. "'?", "&Yes\n&No", 2) == 1 then
            M.cli({ flag, item.name }, function() end)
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

--- Picker over every pane (window) in every tab, plus terminals running in no window
--- (closed with <prefix>x). Matches tab names, pane titles, programs and directories;
--- picking one focuses it (a hidden terminal opens in the current window).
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
    s[#s + 1] = (tab == current and "%#TabLineSel#" or "%#TabLine#") .. "%" .. i .. "T " .. i .. ":" .. label .. " "
  end
  local name = M.name()
  return table.concat(s) .. "%#TabLineFill#%T%=" .. (name and ("%#TabLineSel# " .. name .. " ") or "")
end

local function hook_ctx()
  return { name = M.name(), root = vim.env.ROOST_ROOT }
end

--- Run the project's `<root>/.roost.lua` (it gets { name, root } as `...`). It goes
--- through vim.secure like 'exrc': a new or changed file isn't run until you view it
--- and `:trust` it, then run it with :RoostInit.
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

--- A workspace started with no saved state (the first time, or after `roost -f`): fire
--- `User RoostNew` (data: { name, root }) for hooks in the config, then run the
--- project's `.roost.lua`. Both wait for the first UI: the trust prompt needs a
--- screen, and layouts should be built at its size.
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

--- <prefix> pressed in a terminal. which-key has no automatic triggers in terminal mode,
--- so this buffer-local, nowait map opens its popup for the bindings at once.
--- Without which-key the map steps aside for good in this terminal: it removes itself
--- and puts the prefix back in front of the typed keys, so the global <prefix>{key}
--- maps apply (waiting up to 'timeoutlen' for the next key). It can't read the next key
--- itself: in terminal mode that key goes to the job, not to getchar().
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

function M.setup(opts)
  M.did_setup = true
  M.config = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
  M.prefix = M.config.prefix
  require("roost.session").setup()

  if M.config.tabline then
    vim.o.tabline = "%!v:lua.require'roost'.tabline()"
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
    if opts.args == "" then
      M.pick()
    else
      M.open(vim.fn.fnamemodify(opts.args, ":p"))
    end
  end, { nargs = "?", complete = "dir", desc = "Pick or open a workspace" })
  vim.api.nvim_create_user_command("RoostInit", M.run_project_hook, { desc = "Run the project's .roost.lua" })

  if M.config.terminal_insert then
    vim.api.nvim_create_autocmd({ "TermOpen", "BufWinEnter", "WinEnter" }, {
      group = vim.api.nvim_create_augroup("roost_terminal_insert", { clear = true }),
      pattern = "term://*",
      desc = "Focusing a running terminal starts typing in it (like a tmux pane)",
      callback = function(ev)
        if require("roost.util").terminal_running(ev.buf) and vim.api.nvim_get_current_buf() == ev.buf then
          vim.cmd.startinsert()
        end
      end,
    })
  end
end

return M
