-- Runs the suite with mini.test:
--
--   nvim --headless --clean -u tests/minit.lua
--
-- ROOST_TEST_FILES (space-separated paths) picks files, ROOST_TEST_FILTER (a Lua
-- pattern) picks cases by name. Exits non-zero when a case fails.
local ok, err = pcall(function()
  for _, var in ipairs({ "ROOST_TEST_NVIM", "ROOST_MINI_TEST" }) do
    if not vim.env[var] then
      error(var .. " is not set: run the tests in `nix develop`", 0)
    end
  end
  local tests = vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p"))
  vim.opt.rtp:append(vim.env.ROOST_MINI_TEST)
  package.path = tests .. "/?.lua;" .. package.path
  vim.o.swapfile = false
  vim.o.shadafile = "NONE"

  require("mini.test").setup()
  local filter = vim.env.ROOST_TEST_FILTER
  MiniTest.run({
    collect = {
      find_files = function()
        if vim.env.ROOST_TEST_FILES then
          return vim.split(vim.env.ROOST_TEST_FILES, " ", { trimempty = true })
        end
        return vim.tbl_map(function(f)
          return vim.fn.fnamemodify(f, ":.")
        end, vim.fn.globpath(tests, "test_*.lua", false, true))
      end,
      filter_cases = function(case)
        return not filter or table.concat(case.desc, " "):find(filter) ~= nil
      end,
    },
  })
end)
if not ok then
  io.stderr:write(tostring(err) .. "\n")
  vim.cmd("cquit 2")
end
