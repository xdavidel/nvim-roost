-- Test config: roost from ROOST_SRC; ROOST_TEST_NO_WHICHKEY/NO_SNACKS hide plugins,
-- ROOST_TEST_SAVE_INTERVAL/SERVER_NVIM/SLOW_START tune the servers.
vim.opt.rtp:prepend(vim.env.ROOST_SRC)

-- a workspace server that is slow to start: listening, but busy (like a big restore)
if vim.env.ROOST_TEST_SLOW_START and vim.g.roost then
  vim.uv.sleep(tonumber(vim.env.ROOST_TEST_SLOW_START) * 1000)
end
vim.o.swapfile = false
vim.o.shadafile = "NONE"

--- Make `require(mod)` fail like when the plugin isn't installed.
local function hide(mod)
  package.preload[mod] = function()
    error("module '" .. mod .. "' not found")
  end
end

local no_snacks = vim.env.ROOST_TEST_NO_SNACKS == "1"
if no_snacks or vim.env.ROOST_TEST_NO_WHICHKEY == "1" then
  -- plugins' plugin/ scripts set them up on their own: skip those scripts
  vim.o.loadplugins = false
  hide("which-key")
else
  require("which-key").setup({})
end
if no_snacks then
  hide("snacks")
else
  require("snacks").setup({ picker = { enabled = true }, input = { enabled = true }, notifier = { enabled = true } })
end

if vim.env.ROOST_TEST_HOOK == "1" then
  vim.api.nvim_create_autocmd("User", {
    pattern = "RoostNew",
    callback = function(ev)
      vim.g.roost_new = ev.data.name .. " " .. ev.data.root
    end,
  })
end

require("roost").setup({
  auto_attach = true,
  prefix = "<C-a>",
  keys = true,
  tabline = true,
  title = true,
  notify = true,
  terminal_insert = true,
  save_interval = tonumber(vim.env.ROOST_TEST_SAVE_INTERVAL or "60"),
  nvim = vim.env.ROOST_TEST_SERVER_NVIM, -- default: this nvim
})
