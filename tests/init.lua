-- Test config: roost from the working tree (ROOST_SRC), snacks.nvim and which-key from
-- the test nvim's packpath (see flake.nix). ROOST_TEST_NO_WHICHKEY=1 hides which-key;
-- ROOST_TEST_NO_SNACKS=1 hides both. ROOST_TEST_SAVE_INTERVAL sets save_interval.
vim.opt.rtp:prepend(vim.env.ROOST_SRC)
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
  prefix = "<C-a>",
  keys = true,
  tabline = true,
  terminal_insert = true,
  save_interval = tonumber(vim.env.ROOST_TEST_SAVE_INTERVAL or "60"),
})
