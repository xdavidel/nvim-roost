-- Saving and restoring workspaces: layout, files, and what each terminal comes back as.
local H = require("helpers")
local eq, wait_for = H.eq, H.wait_for

local env ---@type roost.test.Env
local T = H.new_set(function(e)
  env = e
end)

-- The tabs, terminals and files of the current server
local SNAPSHOT = [[
local out = { tabs = vim.fn.tabpagenr("$"), terms = {}, files = {} }
for _, b in ipairs(vim.api.nvim_list_bufs()) do
  local name = vim.api.nvim_buf_get_name(b)
  if vim.bo[b].buftype == "terminal" then
    local lines = vim.tbl_filter(function(l) return l ~= "" end, vim.api.nvim_buf_get_lines(b, 0, -1, false))
    -- unwrapped: narrow terminals wrap long lines
    table.insert(out.terms, { cwd = require("roost.util").terminal_cwd(b) or "", text = table.concat(lines, "") })
  elseif name ~= "" and vim.bo[b].buflisted then
    table.insert(out.files, vim.fn.fnamemodify(name, ":t"))
  end
end
return out
]]

local function snapshot(sock)
  return env:lua(sock, SNAPSHOT)
end

--- The terminals in `snap` showing `text`.
local function terms_with(snap, text)
  return vim.tbl_filter(function(t)
    return H.has(t.text, text)
  end, snap.terms)
end

local function term_with(snap, text)
  local matches = terms_with(snap, text)
  assert(#matches > 0, ("no terminal showing %q in %s"):format(text, vim.inspect(snap.terms)))
  return matches[1]
end

--- A workspace with a file, a shell cd'd to sub/, claude started from a shell, opencode
--- as the terminal's own job, and `sleep` running in a shell.
local function build_workspace()
  local proj = env:mkdir("proj")
  vim.fn.mkdir(proj .. "/sub")
  H.write(proj .. "/notes.txt", "hello\n")
  local ui = env:ui(proj)
  local sock = env:sock("proj")
  wait_for("attached", function()
    return env:workspaces().proj == "attached"
  end)
  wait_for("started", function()
    return env:ev(sock, "v:vim_did_enter") == 1
  end)
  env:lua(
    sock,
    [[
    vim.cmd("edit notes.txt")
    vim.cmd("tabnew | terminal"); vim.fn.chansend(vim.b.terminal_job_id, "cd sub\n")
    vim.cmd("tabnew | terminal"); vim.fn.chansend(vim.b.terminal_job_id, "claude\n")
    vim.cmd("vsplit | terminal opencode -s ses_abc")
    vim.cmd("tabnew | terminal"); vim.fn.chansend(vim.b.terminal_job_id, "sleep 999\n")
    ]]
  )
  wait_for("claude running", function()
    return #terms_with(snapshot(sock), "FAKE-CLAUDE") > 0
  end)
  wait_for("shell in sub/", function()
    return vim.iter(snapshot(sock).terms):any(function(t)
      return t.cwd == proj .. "/sub"
    end)
  end)
  return ui, sock, proj
end

--- Waits for the four terminals of build_workspace() to be back, with claude resumed.
local function wait_restored(sock, what)
  return wait_for(what, function()
    local snap = snapshot(sock)
    return #snap.terms == 4 and #terms_with(snap, "FAKE-CLAUDE args: --resume") > 0 and snap
  end, 10000)
end

local function check_restored(sock, proj)
  local snap = wait_restored(sock, "terminals restored")
  -- every terminal's output in (a slow machine prints them one by one), then check
  pcall(wait_for, "every restored terminal's output", function()
    snap = snapshot(sock)
    return #terms_with(snap, "FAKE-OPENCODE") > 0 and #terms_with(snap, "was running: sleep") > 0
  end, 15000)
  eq(snap.tabs, 4)
  eq(snap.files, { "notes.txt" })
  eq(term_with(snap, "FAKE-CLAUDE args: --resume 11111111-2222-3333-4444-").cwd, proj)
  term_with(snap, "FAKE-OPENCODE args: --session ses_abc")
  term_with(snap, "[workspace] was running: sleep 999")
  local shells = vim.tbl_filter(function(t)
    return t.cwd == proj .. "/sub"
  end, snap.terms)
  eq(#shells, 1) -- the shell came back in its directory
  return snap
end

T["restart restores everything"] = function()
  local ui, sock, proj = build_workspace()
  ui:keys("\1[")
  ui:keys(":restart\r", 1000)
  wait_for(":restart", function()
    return env:ev(sock, "v:startreason") == "restart"
  end, 15000)
  check_restored(sock, proj)
  -- no stale, unloaded copies of the restored terminals
  local leftovers = env:lua(
    sock,
    [[return #vim.tbl_filter(function(b)
      return vim.api.nvim_buf_get_name(b):match("^term://") and not vim.api.nvim_buf_is_loaded(b)
    end, vim.api.nvim_list_bufs())]]
  )
  eq(leftovers, 0)
end

T["stop and start restores everything"] = function()
  local ui, sock, proj = build_workspace()
  eq(env:roost("stop", "proj").code, 0)
  wait_for("UI closed with its server", function()
    return ui:exited()
  end)
  eq(env:workspaces(), { proj = "saved" })
  env:ui("proj") -- by name
  wait_for("started again", function()
    return env:workspaces().proj == "attached"
  end)
  eq(env:ev(sock, "v:startreason"), "normal")
  check_restored(sock, proj)
  eq(env:ev(sock, "v:errmsg"), "")
  -- A second generation: agents resume again; the `sleep` terminal is an idle shell by
  -- now, so it comes back as a plain shell and nothing re-runs `sleep`.
  env:roost("stop", "proj")
  env:ensure(proj)
  local snap = wait_restored(sock, "second restore")
  term_with(snap, "FAKE-OPENCODE args: --session ses_abc")
  -- directories of the shells at their prompt (a slow machine may not show both yet)
  local function shells(sn)
    local dirs = vim.tbl_map(
      function(t)
        return t.cwd
      end,
      vim.tbl_filter(function(t)
        return t.text == "bash-5.3$ "
      end, sn.terms)
    )
    table.sort(dirs)
    return dirs
  end
  local want = { proj, proj .. "/sub" }
  pcall(wait_for, "both shells at their prompt", function()
    snap = snapshot(sock)
    return vim.deep_equal(shells(snap), want)
  end, 15000)
  eq(shells(snap), want)
  eq(#terms_with(snap, "sleep 999"), 0)
end

--- What the terminal made by `setup` (Lua) would be saved as (its term:// command).
local function restore_cmd(sock, setup)
  env:lua(sock, setup)
  return env:lua(
    sock,
    [[local name = require("roost.session").restore_name(vim.api.nvim_get_current_buf())
    return (name:gsub("^term://.-//%d+:", ""))]]
  )
end

T["what terminals are saved as"] = function()
  local proj = env:mkdir("proj")
  local sock = env:ensure(proj)
  local shell = env:ev(sock, "&shell")
  -- an idle interactive shell comes back as itself, flags included
  eq(restore_cmd(sock, 'vim.cmd("terminal bash -i"); vim.wait(300)'), "'bash' '-i'")
  -- a command that isn't a shell is never re-run
  eq(
    restore_cmd(sock, 'vim.cmd("tabnew | terminal sleep 1000"); vim.wait(300)'),
    "echo '[workspace] was running: sleep 1000'; exec " .. shell
  )
  -- a restore wrapper that is still running a command: report it, then a shell
  eq(
    restore_cmd(sock, ('vim.cmd("tabnew | edit term://%s//1:sleep 300; exec bash"); vim.wait(300)'):format(proj)),
    "echo '[workspace] was running: sleep 300'; exec " .. shell
  )
  -- an agent that has exited and left an idle shell: that shell, not the old agent
  eq(restore_cmd(sock, ('vim.cmd("tabnew | edit term://%s//2:true; exec bash"); vim.wait(300)'):format(proj)), "'bash'")
  -- an exited terminal comes back as a shell
  eq(restore_cmd(sock, 'vim.cmd("tabnew | terminal true"); vim.wait(300)'), shell)
end

T["hidden terminal survives a restart"] = function()
  local proj = env:mkdir("proj")
  local sock = env:ensure(proj)
  env:lua(sock, 'vim.cmd("tabnew | terminal"); vim.cmd("close")')
  env:roost("stop", "proj")
  sock = env:ensure(proj)
  wait_for("started", function()
    return env:ev(sock, "v:vim_did_enter") == 1
  end)
  env:lua(sock, 'require("roost").pick_pane()')
  wait_for("pane picker", function()
    return env:lua(sock, "return #Snacks.picker.get()") == 1
  end)
  local hidden = env:lua(
    sock,
    [[return vim.tbl_map(function(i) return i.location end,
      vim.tbl_filter(function(i) return not i.tab end, Snacks.picker.get()[1]:items()))]]
  )
  eq(hidden, { proj })
end

local function saved(name)
  local f = env:state_dir() .. "/" .. (name or "proj") .. ".vim"
  return H.exists(f) and H.read(f) or ""
end

T["opening another file in a window is saved soon"] = function()
  local proj = env:mkdir("proj")
  H.write(proj .. "/a.txt", "a\n")
  H.write(proj .. "/b.txt", "b\n")
  local sock = env:ensure(proj)
  env:lua(sock, 'vim.cmd("edit a.txt")')
  wait_for("a.txt saved", function()
    return H.has(saved(), "a.txt")
  end)
  env:lua(sock, 'vim.cmd("edit b.txt")') -- no layout change: just BufWinEnter
  wait_for("b.txt saved", function()
    return H.has(saved(), "b.txt")
  end)
  assert(not H.exists(env:state_dir() .. "/proj.vim.tmp"), "the temp file is renamed into place")
end

T["the periodic save catches a shell changing directory"] = function()
  local proj = env:mkdir("proj")
  vim.fn.mkdir(proj .. "/sub")
  local r = env:roost("ensure", proj, { env = { ROOST_TEST_SAVE_INTERVAL = "1" } })
  local sock = vim.trim(r.stdout)
  env:lua(sock, 'vim.cmd("terminal"); vim.fn.chansend(vim.b.terminal_job_id, "cd sub\\n")')
  wait_for("the shell's new directory saved", function()
    return H.has(saved(), "term://" .. proj .. "/sub//")
  end)
end

T["a failed restore keeps the saved state and says so"] = function()
  local proj = env:mkdir("proj")
  H.write(proj .. "/f.txt", "hi\n")
  local sock = env:ensure(proj)
  env:lua(sock, 'vim.cmd("edit f.txt")')
  env:roost("stop", "proj")
  local file = env:state_dir() .. "/proj.vim"
  H.write(file, H.read(file) .. "call RoostNoSuchFunction()\n")
  -- without snacks, vim.notify echoes it (and may wait for Enter on a narrow screen)
  local ui = env:ui(proj, { env = { ROOST_TEST_NO_SNACKS = "1" } })
  wait_for("the warning, once a UI is attached", function()
    return H.has(ui:text():gsub("%s+", " "), "Workspace restore failed")
  end, 15000)
  ui:keys("\r")
  local messages = env:ev(sock, "execute('messages')")
  assert(H.has(messages, "saved state kept as proj.vim.failed"), messages)
  assert(H.has(H.read(file .. ".failed"), "RoostNoSuchFunction"), "the copy is the state as it was")
end
return T
