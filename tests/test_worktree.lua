-- Git worktrees as workspaces, through worktrunk (`wt`).
local H = require("helpers")
local eq, wait_for = H.eq, H.wait_for

local env ---@type roost.test.Env
local T = H.new_set(function(e)
  env = e
end)

local function open_picker(ui, sock)
  ui:keys("\1g")
  wait_for("worktree picker", function()
    return env:ev(sock, "&filetype") == "snacks_picker_input"
  end)
  wait_for("worktree items", function()
    return env:lua(sock, "return #Snacks.picker.get()[1]:items()") > 0
  end)
end

--- Types `text` and waits for the picker to filter (selected: `want`, nil for none);
--- keys pressed earlier would act on the old selection.
local function search(ui, sock, text, want)
  ui:keys(text)
  wait_for("picker filtered to " .. text, function()
    local state = env:lua(
      sock,
      [[local p = Snacks.picker.get()[1]
      local it = p:current()
      return { query = p.input:get(), busy = p:is_active(), label = it and it.label or "" }]]
    )
    return state.query == text and not state.busy and state.label == (want or "")
  end)
end

local function wait_state(name, state, what, timeout)
  wait_for(what, function()
    return env:workspaces()[name] == state
  end, timeout)
end

T["create, switch, remove and merge"] = function()
  local repo = env:worktree_repo()
  local ui = env:ui(repo)
  local main = env:sock("app")
  wait_state("app", "attached", "attached")

  -- the picker lists the detached worktree by its commit
  open_picker(ui, main)
  local labels = env:lua(main, "return vim.tbl_map(function(i) return i.label end, Snacks.picker.get()[1]:items())")
  local sha = env:git(repo, "rev-parse", "--short", "HEAD")
  for _, label in ipairs({ ("(detached %s)"):format(sha), "main", "feature" }) do
    assert(vim.tbl_contains(labels, label), vim.inspect(labels))
  end

  -- a typed new name: wt creates the branch and worktree, and it opens as a workspace
  search(ui, main, "newbr", nil)
  ui:keys("\r")
  wait_state("app@newbr", "attached", "new worktree attached", 20000)
  eq(env:worktrees(repo).newbr, env.work .. "/wt/newbr")
  eq(env:ev(env:sock("app@newbr"), "getcwd()"), env.work .. "/wt/newbr")
  ui:keys("\1L")
  wait_state("app", "attached", "back on app")

  -- an existing branch: wt creates its worktree
  open_picker(ui, main)
  search(ui, main, "feature", "feature")
  ui:keys("\r")
  wait_state("app@feature", "attached", "feature attached", 20000)
  ui:keys("\1L")
  wait_state("app", "attached", "back on app")

  -- <C-x>: remove the worktree, and stop and forget its workspace
  open_picker(ui, main)
  search(ui, main, "newbr", "newbr")
  ui:keys("\24")
  wait_for("newbr removed", function()
    return env:worktrees(repo).newbr == nil
  end, 20000)
  wait_state("app@newbr", nil, "its workspace dropped", 20000) -- stopped in the background

  -- <A-m>: merge feature into main, then remove it
  env:git(env:worktrees(repo).feature, "commit", "--allow-empty", "-qm", "feature work")
  open_picker(ui, main)
  search(ui, main, "feature", "feature")
  ui:keys("\27m")
  wait_for("feature merged and removed", function()
    return env:worktrees(repo).feature == nil
  end, 30000)
  assert(H.has(env:git(repo, "log", "--oneline", "-3", "main"), "feature work"))
  wait_state("app@feature", nil, "its workspace dropped", 20000)
  eq(env:ev(main, "v:errmsg"), "")
end

T["the picker opens before the status checks finish"] = function()
  local repo = env:worktree_repo()
  vim.fn.writefile({ "x" }, repo .. "/untracked.txt") -- a status symbol for main
  local ui = env:ui(repo, { env = { ROOST_TEST_WT_DELAY = "4" } })
  local main = env:sock("app")
  wait_state("app", "attached", "attached")
  local function symbols()
    return env:lua(
      main,
      [[for _, i in ipairs(Snacks.picker.get()[1]:items()) do
        if i.label == "main" then return i.symbols end
      end]]
    )
  end

  local start = vim.uv.hrtime()
  open_picker(ui, main)
  assert((vim.uv.hrtime() - start) / 1e9 < 3, "the picker waited for the full wt list")
  assert(not symbols():find("?", 1, true), "untracked shown before the full wt list")
  wait_for("status symbols", function()
    return symbols():find("?", 1, true) ~= nil
  end, 15000)
end

T["closing the picker stops the full wt list"] = function()
  local repo = env:worktree_repo()
  local log = vim.fn.tempname()
  local ui = env:ui(repo, { env = { ROOST_TEST_WT_DELAY = "3", ROOST_TEST_WT_LOG = log } })
  local main = env:sock("app")
  wait_state("app", "attached", "attached")
  open_picker(ui, main)
  env:lua(main, "Snacks.picker.get()[1]:close()")
  vim.wait(5000) -- past the delay: a full list still running would have reached wt by now
  local runs = vim.fn.readfile(log)
  eq(#runs, 1, "only the quick run: " .. vim.inspect(runs))
  assert(runs[1]:find("timeout-ms", 1, true), runs[1])
end

T["the current and main worktrees are not removed"] = function()
  local repo = env:worktree_repo()
  local ui = env:ui(repo)
  local main = env:sock("app")
  wait_state("app", "attached", "attached")
  open_picker(ui, main)
  search(ui, main, "main", "main")
  ui:keys("\24", 1000)
  assert(env:worktrees(repo).main)
  assert(
    H.has(env:ev(main, "execute('messages')"), "Can't remove the main worktree") or H.has(ui:text(), "main worktree")
  )
end

return T
