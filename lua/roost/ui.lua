-- Pickers, prompts, floats and zoom: snacks.nvim if installed, else vim.ui.select /
-- vim.ui.input and plain windows.

local M = {}

function M.has_snacks()
  return pcall(require, "snacks") and _G.Snacks ~= nil
end

--- Plain text of a snacks-style format: a list of { text, hl } chunks.
local function chunks_text(chunks)
  return (table
    .concat(vim.tbl_map(function(c)
      return c[1]
    end, chunks))
    :gsub("%s+$", ""))
end

---@class roost.ui.Action
---@field key string snacks key in the picker input, like "<c-x>"
---@field name string
---@field desc string
---@field label? fun(item: table): string? the fallback's menu entry for `item`; nil hides it (default: desc)
---@field fn fun(item: table?, query: string)

---@class roost.ui.PickOpts
---@field title string
---@field items table[]
---@field format fun(item: table): { [1]: string, [2]: string? }[]
---@field confirm fun(item: table?, query: string) item is nil when nothing matches the query (snacks)
---@field open_label? string the fallback's menu entry for `confirm` when an item has actions (default "Open")
---@field actions? roost.ui.Action[]
---@field create? { label: string, prompt: string, fn: fun(name: string) } fallback entry that asks for a name
---@field preview? string snacks preview
---@field layout? string snacks layout preset

--- A picker. With snacks: one list, actions on keys. Without: vim.ui.select, then (when
--- the item has actions) a second menu of what to do with it.
---@param o roost.ui.PickOpts
function M.pick(o)
  if M.has_snacks() then
    -- act after the picker has closed and restored focus, or it takes it back
    local function closing(fn)
      return function(picker, item)
        local query = vim.trim(picker.input:get() or "")
        picker:close()
        vim.schedule(function()
          fn(item, query)
        end)
      end
    end
    local actions, keys = {}, {}
    for _, a in ipairs(o.actions or {}) do
      actions[a.name] = closing(a.fn)
      keys[a.key] = { a.name, mode = { "n", "i" }, desc = a.desc }
    end
    return Snacks.picker({
      title = o.title,
      items = o.items,
      layout = o.layout and { preset = o.layout } or nil,
      preview = o.preview,
      format = o.format,
      confirm = closing(o.confirm),
      on_close = o.on_close,
      actions = actions,
      win = { input = { keys = keys } },
    })
  end

  local entries = vim.list_extend({}, o.items)
  if o.create then
    table.insert(entries, { roost_create = true })
  end
  vim.ui.select(entries, {
    prompt = o.title,
    format_item = function(item)
      return item.roost_create and ("+ " .. o.create.label) or chunks_text(o.format(item))
    end,
  }, function(item)
    if not item then
      return
    end
    if item.roost_create then
      return M.input({ prompt = o.create.prompt }, function(name)
        name = vim.trim(name or "")
        if name ~= "" then
          o.create.fn(name)
        end
      end)
    end
    local menu = {}
    for _, a in ipairs(o.actions or {}) do
      local label = a.label and a.label(item) or (not a.label and a.desc)
      if label then
        menu[#menu + 1] = { label = label, fn = a.fn }
      end
    end
    if #menu == 0 then
      return o.confirm(item, "")
    end
    table.insert(menu, 1, { label = o.open_label or "Open", fn = o.confirm })
    vim.ui.select(menu, {
      prompt = chunks_text(o.format(item)),
      format_item = function(m)
        return m.label
      end,
    }, function(m)
      if m then
        m.fn(item, "")
      end
    end)
  end)
end

--- A one-line prompt: `on_confirm(text)`, nil when cancelled.
function M.input(opts, on_confirm)
  if not M.has_snacks() then
    return vim.ui.input(opts, on_confirm)
  end
  Snacks.input(opts, on_confirm)
  -- Opened from terminal mode, leaving the terminal undoes the prompt's own startinsert
  vim.schedule(function()
    if vim.bo.filetype == "snacks_input" then
      vim.cmd("startinsert!")
    end
  end)
end

--- A centered floating window on `buf`, else on a new scratch buffer that `q` closes.
--- Returns buf, win.
function M.float(title, buf)
  local scratch = buf == nil
  if scratch then
    buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
  end
  local width = math.max(20, math.floor(vim.o.columns * 0.8))
  local height = math.max(5, math.floor(vim.o.lines * 0.6))
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = math.floor((vim.o.lines - height) / 2),
    col = math.floor((vim.o.columns - width) / 2),
    border = vim.o.winborder ~= "" and vim.o.winborder or "rounded",
    title = " " .. title .. " ",
    title_pos = "center",
    style = "minimal",
  })
  if scratch then
    vim.keymap.set("n", "q", function()
      if vim.api.nvim_win_is_valid(win) then
        vim.api.nvim_win_close(win, true)
      end
    end, { buffer = buf, nowait = true, desc = "Close" })
  end
  return buf, win
end

--- Toggle the current window full screen (tmux's zoom). Without snacks: a tab of its own.
function M.zoom()
  if M.has_snacks() then
    return Snacks.zen.zoom()
  end
  if vim.t.roost_zoom then
    vim.cmd.tabclose()
  elseif #vim.api.nvim_tabpage_list_wins(0) > 1 then
    vim.cmd("tab split")
    vim.t.roost_zoom = true
  end
end

return M
