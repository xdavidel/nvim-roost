-- The UI side: attaching, the prefix keys, pickers, which-key, tabs and panes.
local H = require("helpers")
local eq, wait_for = H.eq, H.wait_for

local env ---@type roost.test.Env
local T = H.new_set(function(e)
  env = e
end)

local WIN_FILETYPES = "map(nvim_list_wins(), 'getbufvar(winbufnr(v:val), \"&filetype\")')"
local TERMINALS_RUNNING = 'len(filter(nvim_list_chans(), \'get(v:val, "mode") == "terminal"\'))'

--- Opens a UI on a new workspace `name`; returns the UI and the workspace's socket.
local function attach(name, ui_env)
  return env:attach(name, ui_env)
end

--- Waits until `expr` evaluates to `value` on `sock`.
local function wait_ev(sock, expr, value, what, timeout)
  return wait_for(what, function()
    return env:ev(sock, expr) == value
  end, timeout)
end

local function which_key_open(sock)
  return vim.tbl_contains(env:ev(sock, WIN_FILETYPES), "wk")
end

local function picker_open(sock)
  return env:lua(sock, "return #Snacks.picker.get()") == 1
end

T["terminals, splits, tabs and modes"] = function()
  local ui, sock = attach()
  ui:keys("\1c") -- new terminal tab, typing in it
  wait_ev(sock, "tabpagenr('$')", 2, "second tab")
  eq(env:ev(sock, "&buftype"), "terminal")
  env:wait_mode(sock, "t")
  ui:keys("\1|") -- split right with a terminal
  wait_ev(sock, "winnr('$')", 2, "split")
  env:wait_mode(sock, "t")
  ui:keys("\27", 500) -- Esc goes to the program
  eq(env:mode(sock), "t")
  ui:keys("\1[") -- normal mode in a terminal
  env:wait_mode(sock, "n")
  ui:keys("\0011")
  wait_ev(sock, "tabpagenr()", 1, "tab 1")
  local tabline = env:lua(sock, 'return require("roost").tabline()')
  assert(H.has(tabline, " 1:[No Name] ") and H.has(tabline, " 2:bash:proj "), tabline)
  assert(vim.endswith(vim.trim(tabline), " proj"), tabline)
  assert(vim.endswith(env:lua(sock, 'return require("roost").statusline()'), "proj"))
end

T["window title shows the workspace and tab"] = function()
  local ui, sock = attach()
  local function titled(t)
    return H.has(table.concat(ui.output), "]0;" .. t) or H.has(table.concat(ui.output), "]2;" .. t)
  end
  wait_for("title of the first tab", function()
    return titled("proj: [No Name]")
  end)
  ui:keys("\1c")
  wait_for("title follows the terminal tab", function()
    return titled("proj: bash:proj")
  end)
  eq(env:lua(sock, 'return require("roost").title()'), "proj: bash:proj")
end

T["a terminal window comes back in the mode it was left in"] = function()
  local ui, sock = attach()
  ui:keys("\1c") -- terminal tab 2, typing in it
  env:wait_mode(sock, "t")
  ui:keys("\1[") -- Normal mode (scrolling back)
  env:wait_mode(sock, "n")
  ui:keys("\0011")
  wait_ev(sock, "tabpagenr()", 1, "tab 1")
  ui:keys("\0012")
  wait_ev(sock, "tabpagenr()", 2, "tab 2")
  ui:drain(300)
  eq(env:mode(sock), "n") -- still in Normal mode
  ui:keys("i") -- typing again
  env:wait_mode(sock, "t")
  ui:keys("\0011")
  wait_ev(sock, "tabpagenr()", 1, "tab 1")
  ui:keys("\0012")
  wait_ev(sock, "tabpagenr()", 2, "tab 2")
  env:wait_mode(sock, "t")
end

T["detach keeps terminals, and reattach by name"] = function()
  local ui, sock = attach()
  ui:keys("\1c")
  wait_ev(sock, TERMINALS_RUNNING, 1, "terminal running")
  ui:keys("\1d")
  wait_for("UI exits on detach", function()
    return ui:exited()
  end)
  eq(env:workspaces(), { proj = "detached" })
  eq(env:ev(sock, TERMINALS_RUNNING), 1)
  env:ui("proj") -- by name, from anywhere
  wait_for("reattached", function()
    return vim.deep_equal(env:workspaces(), { proj = "attached" })
  end)
  eq(env:ev(sock, "tabpagenr('$')"), 2)
end

T["switch workspaces and back"] = function()
  local ui = attach("app")
  local other = env:mkdir("other")
  ui:keys((":Roost %s\r"):format(other), 500)
  wait_for("switched", function()
    return vim.deep_equal(env:workspaces(), { app = "detached", other = "attached" })
  end)
  eq(env:ev(env:sock("other"), "getcwd()"), other)
  ui:keys("\1L")
  wait_for("back with L", function()
    return vim.deep_equal(env:workspaces(), { app = "attached", other = "detached" })
  end)
end

T["next and previous workspace, in name order"] = function()
  local ui = attach("a")
  env:ensure(env:mkdir("b"))
  env:ensure(env:mkdir("c"))
  ui:keys("\1)")
  wait_for("on b", function()
    return env:workspaces().b == "attached"
  end)
  ui:keys("\1(")
  ui:keys("\1(")
  wait_for("wrapped around to c", function()
    return env:workspaces().c == "attached"
  end)
end

T["move a tab, and a floating terminal"] = function()
  local ui, sock = attach()
  ui:keys("\1c")
  wait_ev(sock, "tabpagenr()", 2, "terminal tab")
  ui:keys("\1[")
  ui:keys("\1<")
  wait_ev(sock, "tabpagenr()", 1, "moved left")
  eq(env:ev(sock, "&buftype"), "terminal")
  ui:keys("\1<", 500) -- already first: stays, no error
  eq(env:ev(sock, "tabpagenr()"), 1)
  ui:keys("\1>")
  wait_ev(sock, "tabpagenr()", 2, "moved right")

  ui:keys("\1t")
  wait_for("float terminal", function()
    return env:lua(sock, "return vim.api.nvim_win_get_config(0).relative") == "editor"
      and env:ev(sock, "&buftype") == "terminal"
  end)
  env:wait_mode(sock, "t")
  local buf = env:ev(sock, "bufnr()")
  ui:keys("\1t")
  wait_for("float closed", function()
    return env:lua(sock, "return vim.api.nvim_win_get_config(0).relative") == ""
  end)
  ui:keys("\1t")
  wait_for("same terminal again", function()
    return env:lua(sock, "return vim.api.nvim_win_get_config(0).relative") == "editor"
      and env:ev(sock, "bufnr()") == buf
  end)
end

T["last workspace crashed keeps the UI"] = function()
  local ui, a = attach("a")
  ui:keys((":Roost %s\r"):format(env:mkdir("b")), 500)
  wait_for("on b", function()
    return env:workspaces().b == "attached"
  end)
  vim.uv.kill(env:ev(a, "getpid()"), "sigkill")
  ui:keys("\1L", 1000)
  eq(env:ev(env:sock("b"), "len(nvim_list_uis())"), 1)
  assert(not ui:exited())
end

T["prefix count and sending the prefix"] = function()
  local ui, sock = attach()
  ui:keys("i7\27")
  ui:keys("05\1\1", 500) -- 5<C-a><C-a>: increment by 5
  wait_ev(sock, "getline(1)", "12", "incremented")
  -- in a terminal <C-a><C-a> reaches the program as ^A
  ui:keys("\1c")
  env:wait_mode(sock, "t")
  ui:keys("cat -v\r", 500)
  ui:keys("\1\1")
  ui:keys("\r", 500)
  wait_for("^A in the terminal", function()
    return H.has(env:lua(sock, 'return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\\n")'), "^A")
  end)
  eq(env:mode(sock), "t")
end

T["which-key shows the bindings"] = function()
  local ui, sock = attach()
  ui:keys("\1c")
  env:wait_mode(sock, "t")
  ui:keys("\1")
  wait_for("which-key in terminal mode", function()
    return which_key_open(sock)
  end)
  ui:keys("c")
  wait_ev(sock, "tabpagenr('$')", 3, "c from the popup")
  env:wait_mode(sock, "t")
  ui:keys("\1[")
  env:wait_mode(sock, "n")
  ui:keys("\1")
  wait_for("which-key in normal mode", function()
    return which_key_open(sock)
  end)
  ui:keys("1")
  wait_ev(sock, "tabpagenr()", 1, "1 from the popup")
end

T["prefix works without which-key"] = function()
  local ui, sock = attach(nil, { ROOST_TEST_NO_WHICHKEY = "1" })
  eq(env:lua(sock, 'return (pcall(require, "which-key"))'), false)
  ui:keys(":terminal\r")
  env:wait_mode(sock, "t")
  ui:keys("\1c")
  wait_ev(sock, "tabpagenr('$')", 2, "c without which-key")
  env:wait_mode(sock, "t")
  ui:keys("\1|")
  wait_ev(sock, "winnr('$')", 2, "| without which-key")
  ui:keys("\1[")
  env:wait_mode(sock, "n")
end

T["pickers open"] = function()
  local ui, sock = attach()
  ui:keys("\1c")
  env:wait_mode(sock, "t")
  ui:keys("\1s")
  wait_ev(sock, "&filetype", "snacks_picker_input", "workspace picker")
  local names =
    env:lua(sock, "return vim.tbl_map(function(i) return i.name or i.root end, Snacks.picker.get()[1]:items())")
  assert(vim.tbl_contains(names, "proj"), vim.inspect(names))
  ui:keys("\27") -- one at a time: together they'd be Alt+Esc
  ui:keys("\27")
  ui:keys("\1w")
  wait_ev(sock, "&filetype", "snacks_picker_input", "terminal picker")
  eq(env:lua(sock, "return #Snacks.picker.get()[1]:items()"), 1)
end

T["the workspace picker lists the most recently used first, the current one last"] = function()
  local ui = attach("a")
  env:ensure(env:mkdir("b"))
  env:ensure(env:mkdir("c")) -- started after b: newer, though neither has had a key
  ui:keys((":Roost %s\r"):format(env:mkdir("b")), 500) -- typed in a: newer than both
  local b = env:sock("b")
  wait_for("on b", function()
    return env:workspaces().b == "attached"
  end)
  ui:keys("\1s")
  wait_ev(b, "&filetype", "snacks_picker_input", "workspace picker")
  local names = env:lua(
    b,
    "return vim.tbl_map(function(i) return i.name end, vim.tbl_filter(function(i) return i.name end, Snacks.picker.get()[1]:items()))"
  )
  eq(names, { "a", "c", "b" })
end

T["rename tab starts typing"] = function()
  local ui, sock = attach()
  ui:keys("\1,")
  wait_ev(sock, "&filetype", "snacks_input", "rename prompt")
  eq(env:mode(sock), "i")
  ui:keys("\27")
  ui:keys("\27")
  ui:keys("\1c")
  env:wait_mode(sock, "t")
  ui:keys("\1,") -- from a terminal too
  wait_ev(sock, "&filetype", "snacks_input", "rename prompt from a terminal")
  env:wait_mode(sock, "i")
  ui:keys("logs")
  wait_ev(sock, "getline(1)", "logs", "typed into the prompt")
  ui:keys("\r", 500)
  wait_ev(sock, "gettabvar(tabpagenr(), 'roost_title')", "logs", "tab named")
  assert(H.has(env:lua(sock, 'return require("roost").tabline()'), " 2:logs "))
end

T["kill pane asks before dropping edits"] = function()
  local ui, sock = attach()
  ui:keys(":edit f.txt\r")
  ui:keys("ihello\27")
  ui:keys("\1X", 500)
  wait_for("save prompt", function()
    return env:mode(sock) == "c" or H.has(ui:text(), "Save changes")
  end)
  ui:keys("c", 500) -- Cancel
  eq(env:ev(sock, "&modified"), 1)
  eq(env:ev(sock, "getline(1)"), "hello")
  ui:keys("\1X", 500)
  ui:keys("n", 500) -- No: don't save, close
  wait_ev(sock, "buflisted(bufnr('f.txt'))", 0, "buffer closed")
  assert(not H.exists(env.work .. "/proj/f.txt"))
end

T["find pane"] = function()
  local _, sock = attach()
  for _, f in ipairs({ "one.txt", "two.txt" }) do
    H.write(env.work .. "/proj/" .. f, f .. "\n")
  end
  env:lua(
    sock,
    [[
    vim.cmd("edit one.txt | vsplit | terminal")
    vim.cmd("tabnew | edit two.txt")
    vim.t.roost_title = "build"
    vim.cmd("tabnew | terminal")
    vim.g.hidden_term = vim.api.nvim_get_current_buf()
    vim.cmd("enew | tabfirst")
    ]]
  )
  env:lua(sock, 'require("roost").pick_pane()')
  wait_for("pane picker", function()
    return picker_open(sock)
  end)
  local items = env:lua(
    sock,
    "return vim.tbl_map(function(i) return (i.tab or 0) .. ':' .. i.label end, Snacks.picker.get()[1]:items())"
  )
  for _, item in ipairs({ "1:one.txt", "2:two.txt", "3:[No Name]" }) do
    assert(vim.tbl_contains(items, item), vim.inspect(items))
  end
  local hidden = vim.tbl_filter(function(i)
    return vim.startswith(i, "0:")
  end, items)
  eq(#hidden, 1) -- the hidden terminal

  local function pick(match)
    env:lua(
      sock,
      "local p = Snacks.picker.get()[1] for i, it in ipairs(p:items()) do if "
        .. match
        .. " then p.list:move(i, true) end end p:action('confirm')"
    )
  end

  pick('it.label == "two.txt"')
  wait_ev(sock, "expand('%:t')", "two.txt", "focused two.txt")
  eq(env:ev(sock, "tabpagenr()"), 2)
  env:lua(sock, 'require("roost").pick_pane()')
  wait_for("pane picker again", function()
    return picker_open(sock)
  end)
  pick("not it.tab")
  wait_for("hidden terminal opened", function()
    return env:lua(sock, "return vim.api.nvim_get_current_buf() == vim.g.hidden_term")
  end)
end

T["workspace from a plain nvim"] = function()
  local d = env:mkdir("a")
  local ui = env:ui({ argv = { H.TEST_NVIM, "notes.txt" } }) -- a file: a plain editor
  ui:drain(1500)
  ui:keys((":Roost %s\r"):format(d), 500)
  local sock = env:sock("a")
  wait_for("workspace from a plain nvim", function()
    return env:workspaces().a == "attached"
  end)
  eq(env:lua(sock, 'return require("roost").name()'), "a")
  eq(env:lua(sock, "return package.loaded.snacks ~= nil"), true)
end

T["a nested nvim is not the workspace"] = function()
  local sock = env:ensure(env:mkdir("a"))
  -- what a workspace terminal passes on: its address, not its identity
  local r = env:run(
    { H.TEST_NVIM, "--headless", "-c", "lua io.stdout:write(tostring(require('roost').name()))", "-c", "qa!" },
    { env = { NVIM = sock } }
  )
  eq(r.stdout, "nil")
end

T["typing nvim in a workspace terminal doesn't nest the workspace in itself"] = function()
  local ui, sock = attach()
  ui:keys("\1c")
  env:wait_mode(sock, "t")
  -- a plain nvim starts in the terminal instead
  ui:keys('"$ROOST_TEST_NVIM" -c "set ft=nested-editor"\r', 1500)
  wait_for("a nested editor in the terminal", function()
    local job = env:ev(sock, "jobpid(&channel)")
    return H.has(env:run({ "pgrep", "-af", "-P", tostring(job) }).stdout, "nested-editor")
  end)
  eq(env:ev(sock, "len(nvim_list_uis())"), 1)
  eq(env:workspaces(), { proj = "attached" })
end
T["text piped into nvim keeps it a plain editor"] = function()
  local proj = env:mkdir("proj")
  local ui = env:ui({ argv = { "sh", "-c", 'echo piped-text | exec "$ROOST_TEST_NVIM"' }, cwd = proj })
  wait_for("the piped text shown", function()
    return H.has(ui:text(), "piped-text")
  end)
  ui:drain(1000)
  assert(not ui:exited(), "it is still a running editor")
  eq(env:workspaces(), {})
end
return T
