-- Runs the suite with mini.test:
--
--   nvim --headless --clean -u tests/minit.lua
--
-- ROOST_TEST_FILES (space-separated paths) picks files, ROOST_TEST_FILTER picks cases by
-- name: Lua patterns separated by "|" (any of them). Exits non-zero when a case fails,
-- or when nothing matches.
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
  local patterns = vim.split(vim.env.ROOST_TEST_FILTER or "", "|", { trimempty = true })
  local cases = MiniTest.collect({
    find_files = function()
      if vim.env.ROOST_TEST_FILES then
        return vim.split(vim.env.ROOST_TEST_FILES, " ", { trimempty = true })
      end
      return vim.tbl_map(function(f)
        return vim.fn.fnamemodify(f, ":.")
      end, vim.fn.globpath(tests, "test_*.lua", false, true))
    end,
    filter_cases = function(case)
      local name = table.concat(case.desc, " ")
      return #patterns == 0 or vim.iter(patterns):any(function(p)
        return name:find(p) ~= nil
      end)
    end,
  })
  if #cases == 0 then
    error("no test cases match", 0) -- mini.test would wait forever on an empty run
  end
  MiniTest.execute(cases)
end)
if not ok then
  io.stderr:write(tostring(err) .. "\n")
  vim.cmd("cquit 2")
end
