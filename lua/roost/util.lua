-- Terminal helpers shared by the workspace modules.

local M = {}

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

return M
