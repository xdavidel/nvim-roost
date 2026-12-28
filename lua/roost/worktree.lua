-- Git worktrees as workspaces through worktrunk (`wt`); `wt` runs in a float so its
-- prompts and hooks are visible (see :h roost-worktrees).

local M = {}

local ws = require("roost")

--- Runs `cmd` in a floating terminal: on success closes it and calls `on_success`,
--- on failure keeps it open (q closes it). `on_exit` runs either way.
local function run_float(title, cmd, cwd, on_success, on_exit)
  local buf, win = require("roost.ui").float(title)
  vim.api.nvim_buf_call(buf, function()
    vim.fn.jobstart(cmd, {
      term = true,
      cwd = cwd,
      on_exit = function(_, code)
        vim.schedule(function()
          if code == 0 then
            if vim.api.nvim_win_is_valid(win) then
              vim.api.nvim_win_close(win, true)
            end
            if on_success then
              on_success()
            end
          else
            vim.cmd.stopinsert()
            vim.notify(title .. " failed (see the window, q closes it)", vim.log.levels.WARN)
          end
          if on_exit then
            on_exit()
          end
        end)
      end,
    })
  end)
  vim.schedule(function()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_set_current_win(win)
      vim.cmd.startinsert() -- so worktrunk's prompts can be answered right away
    end
  end)
end

--- Path of the worktree for `branch`, from `wt list` (fallback when switch prints none).
local function lookup_path(branch, cwd)
  local res = vim.system({ "wt", "list", "--format=json" }, { cwd = cwd, text = true }):wait()
  local ok, data = pcall(vim.json.decode, res.stdout or "")
  for _, item in ipairs(ok and data.items or {}) do
    if item.branch == branch and type(item.worktree) == "table" then
      return item.worktree.path
    end
  end
end

--- `wt switch <args>` (creating the worktree if needed), then open it as a workspace.
local function switch(args, label, cwd)
  local out = vim.fn.tempname()
  -- JSON result goes to a file; the terminal keeps prompts and hook output
  local cmd = vim.list_extend({ "sh", "-c", 'wt switch "$@" --no-cd --format=json > "$0"', out }, args)
  run_float("wt switch " .. label, cmd, cwd, function()
    local ok, res = pcall(vim.json.decode, table.concat(vim.fn.readfile(out), "\n"))
    local path = ok and type(res) == "table" and type(res.path) == "string" and res.path
      or lookup_path(ok and type(res) == "table" and res.branch or label, cwd)
    if path then
      ws.open(path)
    else
      vim.notify("worktrunk returned no worktree path for " .. label, vim.log.levels.ERROR)
    end
  end, function()
    os.remove(out)
  end)
end

local function create(name, base, cwd)
  local args = { "--create", name }
  if base == "current" then
    vim.list_extend(args, { "--base", "@" })
  end
  switch(args, name, cwd)
end

--- Stop and forget the workspace of a removed worktree.
local function drop_workspace(item)
  local w = item.workspace
  if not w then
    return
  end
  -- in the background: stopping waits for the workspace to save and exit
  local server = require("roost.server")
  local function forget()
    server.run_async("Roost forget " .. w.name, function() end)
  end
  if not w.sock then
    return forget()
  end
  server.run_async("Roost stop " .. w.name, function(e)
    if e then
      return vim.notify(e, vim.log.levels.WARN, { title = "roost" })
    end
    forget()
  end)
end

local function remove(item, cwd)
  if not (item and item.path) then
    return
  end
  if item.main then
    return vim.notify("Can't remove the main worktree", vim.log.levels.WARN)
  end
  if item.workspace and item.workspace.current then
    return vim.notify("Switch to another workspace before removing this one", vim.log.levels.WARN)
  end
  -- wt asks for confirmation itself and refuses unmerged branches / untracked files
  run_float("wt remove " .. item.label, { "wt", "remove", "--foreground", item.ref }, cwd, function()
    drop_workspace(item)
    vim.notify("Removed worktree " .. item.label)
  end)
end

local function merge(item, cwd)
  if not (item and item.path) or item.main then
    return
  end
  if item.workspace and item.workspace.current then
    return vim.notify("Switch to another workspace before merging this one", vim.log.levels.WARN)
  end
  -- --no-remove: remove in the foreground afterwards, then drop the workspace
  run_float("wt merge " .. item.label, { "wt", "merge", "--no-remove", "-C", item.path }, cwd, function()
    remove(item, cwd)
  end)
end

--- `wt list --branches` as JSON items; `quick` caps the status checks (no symbols).
--- Async: run it in a task, and closing the task stops wt.
local function wt_list(cwd, quick)
  local cmd = { "wt", "list", "--branches", "--format=json" }
  if quick then
    table.insert(cmd, 2, "--config-set=list.timeout-ms=1")
  end
  local res = vim.async.await(3, vim.system, cmd, { cwd = cwd, text = true })
  vim.async.await(1, vim.schedule) -- out of the process callback, for the API
  local ok, data = pcall(vim.json.decode, res.stdout or "")
  if res.code ~= 0 or not ok or type(data) ~= "table" then
    return nil, vim.trim(res.stderr or "wt list failed")
  end
  return data.items or {}
end

local function to_item(it, by_root)
  local wt = type(it.worktree) == "table" and it.worktree or nil
  -- A worktree on a detached HEAD has no branch (JSON null): use its path
  local branch = type(it.branch) == "string" and it.branch or nil
  local sha = type(it.head) == "table" and it.head.short_sha or "?"
  local label = branch or ("(detached " .. sha .. ")")
  return {
    text = label .. " " .. (wt and wt.path or ""),
    label = label,
    ref = branch or (wt and wt.path), -- what `wt switch/remove` take
    branch = branch,
    path = wt and wt.path,
    main = wt and wt.main,
    symbols = type(it.display) == "table" and it.display.symbols or "",
    -- workspace roots have symlinks resolved
    workspace = wt and by_root[vim.uv.fs_realpath(wt.path) or wt.path],
  }
end

--- Picker over worktrees and branches. `opts.base`: "default" | "current" for new branches.
--- With snacks it opens from a quick `wt list`, then fills in the status symbols when
--- the full one (slow in big repos) is done.
function M.pick(opts)
  opts = opts or {}
  local async = vim.async
  local cwd = vim.fn.getcwd()
  async.run(function()
    local full = async.run(wt_list, cwd, false)
    -- with snacks the picker opens from a run without the slow status checks, then fills them in
    local quick = require("roost.ui").has_snacks() and async.run(wt_list, cwd, true) or nil
    local by_root = {}
    for _, w in ipairs(ws.list()) do
      by_root[w.root] = w
    end
    local first, list, err
    for task in async.iter(quick and { quick, full } or { full }) do
      first, list, err = task, async.await(task)
      -- a failed quick run (an old wt without the setting): wait for the full list
      if list or task == full then
        break
      end
    end
    if not list then
      return vim.notify(err, vim.log.levels.ERROR, { title = "worktrunk" })
    end
    local items = vim.tbl_map(function(it)
      return to_item(it, by_root)
    end, list)
    -- closing the picker stops a wt list still running
    local picker = M._show_picker(items, opts.base or "default", cwd, function()
      full:close()
    end)
    if first == full then
      return quick and quick:close()
    end
    local ok, symbols_from = async.pawait(full)
    if not (ok and symbols_from) or picker.closed then
      return
    end
    local symbols = {}
    for _, it in ipairs(symbols_from) do
      local item = to_item(it, by_root)
      symbols[item.ref or ""] = item.symbols
    end
    for _, item in ipairs(items) do
      item.symbols = symbols[item.ref or ""] or item.symbols
    end
    picker:find({ refresh = true })
  end)
end

function M._show_picker(items, base, cwd, on_close)
  return require("roost.ui").pick({
    on_close = on_close,
    title = "Worktrees (new from " .. (base == "current" and "current" or "default") .. " branch)",
    items = items,
    layout = "select",
    format = function(item)
      local icon, hl = "  ", "Comment"
      if item.workspace then
        icon, hl = ws.state_icon(item.workspace)
      end
      return {
        { icon, hl },
        { item.path and " " or " ", item.path and "Directory" or "Comment" },
        { string.format("%-30s ", item.label), item.path and "Title" or "Normal" },
        { string.format("%-6s ", item.symbols or ""), "Special" },
        { item.path and vim.fn.fnamemodify(item.path, ":~") or "", "Comment" },
      }
    end,
    confirm = function(item, query)
      if item and item.path then
        ws.open(item.path)
      elseif item then
        switch({ item.ref }, item.label, cwd) -- existing branch: wt creates the worktree
      elseif query ~= "" then
        create(query, base, cwd)
      end
    end,
    -- without snacks: a menu entry that asks for the new branch's name
    create = {
      label = "New branch…",
      prompt = "New branch: ",
      fn = function(name)
        create(name, base, cwd)
      end,
    },
    actions = {
      {
        key = "<a-cr>",
        name = "wt_create",
        desc = "Create the typed branch",
        label = function() end, -- the fallback has its own entry for this
        fn = function(_, query)
          if query ~= "" then
            create(query, base, cwd)
          end
        end,
      },
      {
        key = "<c-x>",
        name = "wt_remove",
        desc = "Remove worktree",
        label = function(item)
          return item.path and not item.main and "Remove worktree" or nil
        end,
        fn = function(item)
          remove(item, cwd)
        end,
      },
      {
        key = "<a-m>",
        name = "wt_merge",
        desc = "Merge worktree and remove it",
        label = function(item)
          return item.path and not item.main and "Merge into the default branch, then remove" or nil
        end,
        fn = function(item)
          merge(item, cwd)
        end,
      },
    },
  })
end

return M
