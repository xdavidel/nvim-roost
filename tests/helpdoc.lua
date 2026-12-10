-- Checks doc/roost.txt: tags, |links|, 78 columns, :help finds it.
-- nvim --headless --clean -l tests/helpdoc.lua
local doc = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/doc/roost.txt"
local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp .. "/doc", "p")
vim.fn.writefile(vim.fn.readfile(doc), tmp .. "/doc/roost.txt")
vim.cmd("helptags " .. tmp .. "/doc") -- errors on duplicate tags

local tags = {}
for _, file in ipairs({ tmp .. "/doc/tags", vim.env.VIMRUNTIME .. "/doc/tags" }) do
  for _, line in ipairs(vim.fn.readfile(file)) do
    tags[line:match("^[^\t]+")] = true
  end
end
local problems = {}
for n, line in ipairs(vim.fn.readfile(doc)) do
  if vim.fn.strdisplaywidth(line) > 78 then
    table.insert(problems, ("line %d is wider than 78 columns"):format(n))
  end
  for link in line:gmatch("|([^|%s]+)|") do
    if not tags[link] then
      table.insert(problems, ("line %d: |%s| has no tag"):format(n, link))
    end
  end
end
vim.opt.rtp:prepend(tmp)
vim.cmd("help roost")
vim.fn.delete(tmp, "rf")
if #problems > 0 then
  io.stderr:write(table.concat(problems, "\n") .. "\n")
  os.exit(1)
end
print("doc/roost.txt: ok")
