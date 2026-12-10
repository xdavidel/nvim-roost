-- Without snacks.nvim (and which-key): pickers and prompts go through vim.ui.select and
-- vim.ui.input, the worktree float and zoom are plain windows.
local H = require("helpers")
local eq, wait_for = H.eq, H.wait_for

local env ---@type roost.test.Env
local T = H.new_set(function(e)
  env = e
end)

local NO_SNACKS = { ROOST_TEST_NO_SNACKS = "1" }

-- Stand-ins for vim.ui.select / vim.ui.input that record what was asked (the entries
-- as format_item shows them) and wait for the case to answer.
local RECORDER = [[
_G.asked = {}
vim.ui.select = function(items, opts, cb)
  table.insert(_G.asked, { prompt = opts.prompt, entries = vim.tbl_map(opts.format_item or tostring, items) })
  _G.answer = function(i) cb(items[i]) end
end
vim.ui.input = function(opts, cb)
  table.insert(_G.asked, { prompt = opts.prompt, default = opts.default or "" })
  _G.answer = cb
end
]]

local function attach(name)
  local ui = env:ui(env:mkdir(name or "proj"), { env = NO_SNACKS })
  local sock = env:sock(name or "proj")
  wait_for("attached", function()
    return env:workspaces()[name or "proj"] == "attached"
  end)
  wait_for("startup done", function()
    return env:ev(sock, "v:vim_did_enter") == 1
  end)
  env:lua(sock, RECORDER)
  return ui, sock
end

--- The n-th question asked on `sock`, once it has been.
local function asked(sock, n)
  return wait_for("question " .. n, function()
    return env:lua(sock, "return _G.asked[...] or false", n)
  end)
end

--- Answers the open question: a select with the first entry containing `text` (or entry
--- number `text`), an input with `text` itself.
local function answer(sock, q, text)
  local value = text
  if q.entries and type(text) == "string" then
    for i, entry in ipairs(q.entries) do
      if H.has(entry, text) then
        value = i
        break
      end
    end
    assert(type(value) == "number", ("no entry with %q in %s"):format(text, vim.inspect(q.entries)))
  end
  -- from the event loop, like a real prompt (not inside this RPC request)
  env:lua(sock, "local v = ... vim.schedule(function() _G.answer(v) end)", value)
end

T["snacks is not loaded"] = function()
  local _, sock = attach()
  eq(env:lua(sock, "return _G.Snacks == nil and not package.loaded.snacks"), true)
  eq(env:lua(sock, 'return require("roost.ui").has_snacks()'), false)
end

T["workspace picker: pick, then open or stop"] = function()
  local _, sock = attach("a")
  env:ensure(env:mkdir("b"))
  env:lua(sock, 'require("roost").pick()')
  local q = asked(sock, 1)
  eq(q.prompt, "Workspaces")
  assert(
    vim.iter(q.entries):any(function(e)
      return H.has(e, "● a")
    end),
    vim.inspect(q.entries)
  )
  answer(sock, q, "○ b")
  -- b is not the current one: a menu of what to do with it
  q = asked(sock, 2)
  eq(q.entries, { "Open", "Stop (save its state)" })
  answer(sock, q, "Open")
  wait_for("switched to b", function()
    return vim.deep_equal(env:workspaces(), { a = "detached", b = "attached" })
  end)
end

T["rename tab and zoom"] = function()
  local ui, sock = attach()
  ui:keys("\1,")
  local q = asked(sock, 1)
  eq(q.prompt, "Tab name: ")
  answer(sock, q, "logs")
  wait_for("tab named", function()
    return env:ev(sock, "gettabvar(1, 'roost_title')") == "logs"
  end)
  -- zoom: the window gets a tab of its own, and the same key brings it back
  env:lua(sock, "vim.cmd('vsplit')")
  ui:keys("\1z")
  wait_for("zoomed", function()
    return env:ev(sock, "tabpagenr('$')") == 2 and env:ev(sock, "winnr('$')") == 1
  end)
  ui:keys("\1z")
  wait_for("unzoomed", function()
    return env:ev(sock, "tabpagenr('$')") == 1 and env:ev(sock, "winnr('$')") == 2
  end)
end

T["pane and terminal pickers"] = function()
  local _, sock = attach()
  for _, f in ipairs({ "one.txt", "two.txt" }) do
    H.write(env.work .. "/proj/" .. f, f .. "\n")
  end
  env:lua(
    sock,
    [[
    vim.cmd("edit one.txt | vsplit | terminal")
    vim.cmd("tabnew | edit two.txt")
    vim.cmd("tabnew | terminal")
    vim.g.hidden_term = vim.api.nvim_get_current_buf()
    vim.cmd("enew | tabfirst")
    ]]
  )
  env:lua(sock, 'require("roost").pick_pane()')
  local q = asked(sock, 1)
  eq(q.prompt, "Panes")
  eq(#q.entries, 5) -- 2 + 1 + 1 panes, and the hidden terminal
  answer(sock, q, "two.txt")
  wait_for("focused two.txt", function()
    return env:ev(sock, "expand('%:t')") == "two.txt"
  end)
  eq(env:ev(sock, "tabpagenr()"), 2)

  env:lua(sock, 'require("roost").pick_terminal()')
  q = asked(sock, 2)
  eq(q.prompt, "Terminals")
  eq(#q.entries, 2)
  for _, entry in ipairs(q.entries) do
    assert(vim.startswith(entry, "bash:proj"), entry)
  end
  answer(sock, q, 2) -- terminals in buffer order: the hidden one is the newer

  wait_for("hidden terminal opened", function()
    return env:lua(sock, "return vim.api.nvim_get_current_buf() == vim.g.hidden_term")
  end)
end

T["worktree picker: new branch, then remove"] = function()
  local repo = env:worktree_repo()
  local ui = env:ui(repo, { env = NO_SNACKS })
  local main = env:sock("app")
  wait_for("attached", function()
    return env:workspaces().app == "attached"
  end)
  env:lua(main, RECORDER)
  env:lua(main, 'require("roost.worktree").pick()')
  local q = asked(main, 1)
  assert(H.contains(q.entries, "+ New branch…"), vim.inspect(q.entries))
  answer(main, q, "New branch")
  q = asked(main, 2)
  eq(q.prompt, "New branch: ")
  answer(main, q, "newbr")
  -- wt runs in a plain float, then the worktree opens as a workspace
  wait_for("new worktree attached", function()
    return env:workspaces()["app@newbr"] == "attached"
  end, 20000)
  eq(env:worktrees(repo).newbr, env.work .. "/wt/newbr")

  ui:keys("\1L")
  wait_for("back on app", function()
    return env:workspaces().app == "attached"
  end)
  env:lua(main, 'require("roost.worktree").pick()')
  q = asked(main, 3)
  answer(main, q, "newbr")
  q = asked(main, 4)
  eq(q.entries, { "Open", "Remove worktree", "Merge into the default branch, then remove" })
  answer(main, q, "Remove worktree")
  wait_for("newbr removed", function()
    return env:worktrees(repo).newbr == nil
  end, 20000)
  wait_for("its workspace dropped", function()
    return env:workspaces()["app@newbr"] == nil
  end, 20000)
end

return T
