-- Workspace persistence: save layout + terminals with :mksession, restore on start.
--
-- Terminal buffers are saved as `term://{cwd}//{pid}:{cmd}` names, and opening such a
-- name runs {cmd} in {cwd}. A SessionWritePost hook rewrites each of them into a
-- *restore* command, so every session written in a workspace (ours, and the one the
-- builtin :restart writes) brings terminals back sensibly:
--   idle shell          -> the shell, in its current directory
--   claude / opencode   -> resumed (`claude --resume <id>`, `opencode --session <id>`),
--                          then a shell when it exits if it was started from one
--   other command       -> a shell that tells what was running (never re-run blindly),
--                          whether it ran inside a shell or as the terminal's own job
--   exited terminal     -> a shell where it was
-- Scrollback is not saved; agents restore their own transcript.

local M = {}

local uv = vim.uv or vim.loop
local path = require("roost.util")

local ROOT_PREFIX = '" roost-root: '
local SHELLS = { sh = true, bash = true, zsh = true, fish = true, dash = true, nu = true }

local function read(file)
  local f = io.open(file, "r")
  if not f then
    return nil
  end
  local s = f:read("*a")
  f:close()
  return s
end

local function argv(pid)
  local s = read("/proc/" .. pid .. "/cmdline")
  if not s or s == "" then
    return nil
  end
  return vim.split(s:gsub("%z$", ""), "\0", { plain = true })
end

local function children(pid)
  local kids = {}
  for c in (read(("/proc/%d/task/%d/children"):format(pid, pid)) or ""):gmatch("%d+") do
    kids[#kids + 1] = tonumber(c)
  end
  return kids
end

--- Program name from argv, without login-shell dash or nix `.foo-wrapped` naming.
local function exe(av)
  local name = vim.fs.basename(av[1]):gsub("^%-", "")
  return (name:gsub("^%.(.*)%-wrapped$", "%1"))
end

-- Agents we know how to resume. `match(argv)`; `resume(pid, argv)` -> shell command.
M.agents = {
  claude = {
    match = function(av)
      local e = exe(av)
      return e == "claude" or ((e == "node" or e == "bun") and (av[2] or ""):match("claude") ~= nil)
    end,
    resume = function(pid)
      -- Claude Code records each running process in <config>/sessions/<pid>.json
      local dir = vim.env.CLAUDE_CONFIG_DIR or (vim.env.HOME .. "/.claude")
      local ok, data = pcall(vim.json.decode, read(dir .. "/sessions/" .. pid .. ".json") or "")
      if ok and type(data) == "table" and type(data.sessionId) == "string" then
        return "claude --resume " .. data.sessionId
      end
      return "claude --continue"
    end,
  },
  opencode = {
    match = function(av)
      return exe(av) == "opencode"
    end,
    resume = function(_, av)
      for i, a in ipairs(av) do
        if (a == "-s" or a == "--session") and av[i + 1] then
          return "opencode --session " .. av[i + 1]
        end
      end
      return "opencode --continue"
    end,
  },
}

--- Find a known agent in the process tree under `pid` (breadth first, a few levels deep).
local function find_agent(pid)
  local queue, depth = { pid }, 0
  while #queue > 0 and depth < 4 do
    local next_level = {}
    for _, p in ipairs(queue) do
      local av = argv(p)
      if av then
        for name, agent in pairs(M.agents) do
          if agent.match(av) then
            return name, p, av
          end
        end
      end
      vim.list_extend(next_level, children(p))
    end
    queue, depth = next_level, depth + 1
  end
end

--- Shell command that shows what was running (argv `av`), then starts `shell`.
local function was_running(av, shell)
  return ("echo %s; exec %s"):format(vim.fn.shellescape("[workspace] was running: " .. table.concat(av, " ")), shell)
end

--- The `term://` name that restores terminal buffer `buf`.
function M.restore_name(buf)
  local name = vim.api.nvim_buf_get_name(buf)
  local ucwd, rest = name:match("^term://(.-)//(.*)$")
  if not ucwd then
    return nil
  end
  local upid = rest:match("^(%d+):")

  local pid = vim.b[buf].terminal_job_pid
  local running = path.terminal_running(buf)
  local av = running and pid and argv(pid)
  local cwd = path.terminal_cwd(buf) or vim.fn.expand(ucwd)

  -- Never reuse the command from the buffer name: after one restore it is the restore
  -- command itself (`claude --resume X; exec zsh`), not the shell to come back to.
  local cmd
  if not av then
    cmd = vim.o.shell
  elseif not SHELLS[exe(av)] then
    local agent, apid, aav = find_agent(pid)
    cmd = agent and M.agents[agent].resume(apid, aav) or was_running(av, vim.o.shell)
  else
    -- An interactive shell comes back as itself (same program and flags); a `sh -c
    -- <cmd>` wrapper (like our own restore commands) falls back to 'shell'
    local interactive = not vim.tbl_contains(av, "-c")
    local shell = vim.o.shell
    if interactive then
      local sav = vim.deepcopy(av)
      sav[1] = sav[1]:gsub("^%-", "") -- login shells show up as "-zsh"
      shell = table.concat(vim.tbl_map(vim.fn.shellescape, sav), " ")
    end
    local agent, apid, aav = find_agent(pid)
    local fg = children(pid)[1]
    local fav = fg and argv(fg)
    if agent then
      cmd = M.agents[agent].resume(apid, aav) .. "; exec " .. shell
    elseif fav then
      cmd = was_running(fav, shell)
    elseif interactive then
      cmd = shell
    else
      cmd = was_running(av, shell)
    end
  end
  -- Keep the old pid: it keeps names unique (two shells in one directory stay two buffers)
  return ("term://%s//%s:%s"):format(cwd, upid or pid or 0, cmd)
end

local function replace_plain(s, old, new)
  local out, i = {}, 1
  while true do
    local a, b = s:find(old, i, true)
    if not a then
      break
    end
    out[#out + 1] = s:sub(i, a - 1) .. new
    i = b + 1
  end
  out[#out + 1] = s:sub(i)
  return table.concat(out)
end

--- Rewrite terminal names in a just-written session file into restore commands.
function M.rewrite(file)
  local subs = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.bo[buf].buftype == "terminal" then
      local ok, new = pcall(M.restore_name, buf)
      local old = vim.api.nvim_buf_get_name(buf)
      if ok and new and new ~= old then
        subs[#subs + 1] = { vim.fn.fnameescape(old), vim.fn.fnameescape(new) }
      end
    end
  end
  table.sort(subs, function(a, b)
    return #a[1] > #b[1]
  end)
  local lines = vim.fn.readfile(file)
  for i, line in ipairs(lines) do
    for _, s in ipairs(subs) do
      line = replace_plain(line, s[1], s[2])
    end
    lines[i] = line
  end
  if vim.env.ROOST_ROOT then
    -- idempotent: save() rewrites explicitly, SessionWritePost may run it again
    local header = ROOT_PREFIX .. vim.env.ROOST_ROOT
    if vim.startswith(lines[1] or "", ROOT_PREFIX) then
      lines[1] = header
    else
      table.insert(lines, 1, header)
    end
  end
  vim.fn.writefile(lines, file)
end

local function state_file(name)
  return vim.env.ROOST_STATE_DIR .. "/" .. name .. ".vim" -- dir chosen by bin/roost
end

local restoring = false

function M.save()
  local name = require("roost").name()
  if not name or not vim.env.ROOST_ROOT or not vim.env.ROOST_STATE_DIR or restoring then
    return
  end
  vim.fn.mkdir(vim.env.ROOST_STATE_DIR, "p")
  local prev = vim.v.this_session
  local file = state_file(name)
  -- Written next to it, then renamed over it: a save cut short (killed, power loss)
  -- never leaves a truncated state, which would look like a new workspace
  local tmp = file .. ".tmp"
  local ok, err = pcall(vim.cmd, "silent mksession! " .. vim.fn.fnameescape(tmp))
  vim.v.this_session = prev
  -- Rewrite here too: SessionWritePost doesn't fire when saving from VimLeavePre
  -- (autocommands don't nest)
  if ok then
    ok, err = pcall(M.rewrite, tmp)
  end
  if ok then
    ok, err = uv.fs_rename(tmp, file)
  end
  if not ok then
    os.remove(tmp)
    vim.notify("Workspace save failed: " .. tostring(err), vim.log.levels.WARN)
  end
end

--- Show a message once a UI is attached: a server starting headless has no screen yet.
local function notify_ui(msg, level)
  if #vim.api.nvim_list_uis() > 0 then
    return vim.notify(msg, level)
  end
  vim.api.nvim_create_autocmd("UIEnter", {
    once = true,
    callback = vim.schedule_wrap(function()
      vim.notify(msg, level)
    end),
  })
end

--- After sourcing a session, `:file` leaves unloaded buffers named after the new
--- terminal pids; opening one would start a duplicate terminal. Wipe them.
local function wipe_session_leftovers()
  local pids = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local pid = vim.b[buf].terminal_job_pid
    if pid then
      pids[tostring(pid)] = true
    end
  end
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local pid = vim.api.nvim_buf_get_name(buf):match("^term://.-//(%d+):")
    if pid and pids[pid] and not vim.api.nvim_buf_is_loaded(buf) and #vim.fn.win_findbuf(buf) == 0 then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
  end
end

--- Restore the saved state. Returns true if it did, false if there is none (a new
--- workspace), nil when restoring doesn't apply.
function M.restore()
  local name = require("roost").name()
  -- :restart restores its own (rewritten) session; explicit files mean "not this time"
  if not name or vim.v.startreason ~= "normal" or vim.fn.argc() > 0 then
    return nil
  end
  local file = state_file(name)
  if vim.fn.filereadable(file) == 0 then
    return false
  end
  -- vis-root / nvs-root: states saved under this project's earlier names
  -- (an empty file: a save was interrupted)
  local first = vim.fn.readfile(file, "", 1)[1] or ""
  local kind, root = first:match('^" (%a+)%-root: (.*)$')
  if not (kind == "roost" or kind == "vis" or kind == "nvs") then
    root = nil
  end
  if root ~= vim.env.ROOST_ROOT then
    return false
  end
  restoring = true
  local ok, err = pcall(vim.cmd, "silent source " .. vim.fn.fnameescape(file))
  restoring = false
  if not ok then
    -- the next save would overwrite it with what got restored: keep a copy
    local kept = file .. ".failed"
    uv.fs_copyfile(file, kept)
    notify_ui(
      ("Workspace restore failed (saved state kept as %s): %s"):format(
        vim.fn.fnamemodify(kept, ":t"),
        (tostring(err):gsub("%s+", " "))
      ),
      vim.log.levels.WARN
    )
  end
  return true
end

function M.setup()
  if not require("roost").name() then
    return -- plain nvim: nothing to persist
  end
  local debounce = uv.new_timer()
  local function save_soon()
    if restoring then
      return
    end
    debounce:stop()
    debounce:start(3000, 0, vim.schedule_wrap(M.save))
  end

  local group = vim.api.nvim_create_augroup("roost_session", { clear = true })
  local function au(event, desc, callback, extra)
    vim.api.nvim_create_autocmd(
      event,
      vim.tbl_extend("force", { group = group, desc = desc, callback = callback }, extra or {})
    )
  end
  au("SessionWritePost", "Turn terminal buffers in the session into restore commands", function()
    if require("roost").name() then
      M.rewrite(vim.v.this_session)
    end
  end)
  au("SessionLoadPost", "Wipe leftover terminal buffer names after loading a session", wipe_session_leftovers)
  au("VimLeavePre", "Save the workspace", M.save)
  au(
    { "TermOpen", "TermClose", "TabNew", "TabClosed", "WinNew", "WinClosed", "DirChanged", "BufWinEnter" },
    "Save the workspace soon",
    save_soon
  )

  local function restore_or_new()
    if M.restore() == false then
      require("roost").on_new()
    end
  end
  if vim.v.vim_did_enter == 1 then
    vim.schedule(restore_or_new) -- setup() ran late (lazy-loaded)
  else
    au("VimEnter", "Restore the saved workspace, or run the new-workspace hooks", function()
      vim.schedule(restore_or_new)
    end, { once = true })
  end

  -- Periodic save: catches terminals cd-ing around and agents starting, and crashes.
  local interval = (require("roost").config.save_interval or 0) * 1000
  if interval > 0 then
    local periodic = uv.new_timer()
    periodic:start(interval, interval, vim.schedule_wrap(M.save))
  end
end

return M
