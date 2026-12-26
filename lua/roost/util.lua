-- Terminal and process helpers shared by the workspace modules (Linux /proc).

local M = {}

M.SHELLS = { sh = true, bash = true, zsh = true, fish = true, dash = true, nu = true }

function M.read(file)
  local f = io.open(file, "r")
  if not f then
    return nil
  end
  local s = f:read("*a")
  f:close()
  return s
end

--- Command line of process `pid`, or nil.
function M.argv(pid)
  local s = M.read("/proc/" .. pid .. "/cmdline")
  if not s or s == "" then
    return nil
  end
  return vim.split(s:gsub("%z$", ""), "\0", { plain = true })
end

function M.children(pid)
  local kids = {}
  for c in (M.read(("/proc/%d/task/%d/children"):format(pid, pid)) or ""):gmatch("%d+") do
    kids[#kids + 1] = tonumber(c)
  end
  return kids
end

--- Program name from argv, without login-shell dash or nix `.foo-wrapped` naming.
function M.exe(av)
  local name = vim.fs.basename(av[1]):gsub("^%-", "")
  return (name:gsub("^%.(.*)%-wrapped$", "%1"))
end

--- Whether the job of terminal buffer `buf` is still running.
function M.terminal_running(buf)
  local job = vim.b[buf or 0].terminal_job_id
  return job ~= nil and vim.fn.jobwait({ job }, 0)[1] == -1
end

--- Current working directory of the process running in a terminal buffer (Linux only).
--- nil once the job has exited (its /proc entry is gone).
function M.terminal_cwd(buf)
  buf = buf or 0
  local pid = vim.b[buf].terminal_job_pid
  if vim.bo[buf].buftype ~= "terminal" or not pid or vim.uv.os_uname().sysname ~= "Linux" then
    return nil
  end
  if not M.terminal_running(buf) then
    return nil
  end
  return vim.fn.resolve("/proc/" .. pid .. "/cwd")
end

--- Whether terminal `buf` runs something besides an idle shell. From the shell's OSC 133
--- marks when it sends them, else /proc: a program, or a shell with a process under it.
function M.terminal_busy(buf)
  local pid = vim.b[buf].terminal_job_pid
  if not (pid and vim.bo[buf].buftype == "terminal" and M.terminal_running(buf)) then
    return false
  end
  if vim.b[buf].roost_command ~= nil then
    return vim.b[buf].roost_command
  end
  local av = M.argv(pid)
  return av ~= nil and (not M.SHELLS[M.exe(av)] or #M.children(pid) > 0)
end

--- Follows shell integration (OSC 133): C starts a command; A (prompt) and D end it.
function M.setup()
  vim.api.nvim_create_autocmd("TermRequest", {
    group = vim.api.nvim_create_augroup("roost_shell_marks", { clear = true }),
    desc = "Track commands from the shell's OSC 133 marks",
    callback = function(ev)
      local seq = type(ev.data) == "table" and ev.data.sequence or ev.data -- a string before 0.11
      local mark = type(seq) == "string" and seq:match("^\27%]133;(%a)")
      if mark == "C" or mark == "A" or mark == "D" then
        vim.b[ev.buf].roost_command = mark == "C"
      end
    end,
  })
end

--- How many terminals of this nvim are busy (see terminal_busy).
function M.busy_terminals()
  local n = 0
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if M.terminal_busy(buf) then
      n = n + 1
    end
  end
  return n
end

return M
