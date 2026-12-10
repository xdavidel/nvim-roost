-- New workspaces: the `User RoostNew` event and the project's trusted .roost.lua.
local H = require("helpers")
local eq, wait_for = H.eq, H.wait_for

local env ---@type roost.test.Env
local T = H.new_set(function(e)
  env = e
end)

local PROJECT_FILE = [[
local ws = ...
vim.g.hook_ctx = ws.name .. " @ " .. vim.fn.fnamemodify(ws.root, ":t")
vim.g.hook_runs = (vim.g.hook_runs or 0) + 1
vim.cmd.edit("README.md")
vim.cmd("tabnew | terminal")
]]

local function screen(ui)
  return (ui:text():gsub("%s+", " "))
end

local function wait_ev(sock, expr, value, what)
  return wait_for(what, function()
    return env:ev(sock, expr) == value
  end)
end

T["project file runs once trusted, and only for new workspaces"] = function()
  local proj = env:mkdir("proj")
  H.write(proj .. "/README.md", "hello\n")
  H.write(proj .. "/.roost.lua", PROJECT_FILE)
  local sock = env:sock("proj")

  -- first time: Neovim's trust prompt; view it, :trust it, :RoostInit
  local ui = env:ui(proj)
  wait_ev(sock, "mode()", "r", "trust prompt") -- a confirm() prompt
  assert(H.has(screen(ui), "untrusted"))
  eq(env:ev(sock, "tabpagenr('$')"), 1)
  ui:keys("v", 500)
  wait_ev(sock, "expand('%:t')", ".roost.lua", "viewing the file")
  ui:keys(":trust\r", 500)
  ui:keys(":RoostInit\r")
  wait_ev(sock, "tabpagenr('$')", 2, "layout built")
  eq(env:ev(sock, "g:hook_ctx"), "proj @ proj")

  -- trusted now: a new start (after forgetting the state) runs it without asking
  ui:close()
  env:roost("stop", "proj")
  env:roost("forget", "proj")
  ui = env:ui(proj)
  wait_ev(sock, "get(g:, 'hook_runs', 0)", 1, "ran without prompt")
  assert(not H.has(screen(ui), "untrusted"))
  eq(env:ev(sock, "tabpagenr('$')"), 2)

  -- restored from saved state: not a new workspace, the file doesn't run
  ui:close()
  env:roost("stop", "proj")
  env:ui(proj)
  wait_ev(sock, "tabpagenr('$')", 2, "restored layout")
  eq(env:ev(sock, "get(g:, 'hook_runs', 0)"), 0)
end

T["RoostNew event"] = function()
  local proj = env:mkdir("proj")
  -- a config hook, set up through the test init's ROOST_TEST_HOOK
  env:ui(proj, { env = { ROOST_TEST_HOOK = "1" } })
  local sock = env:sock("proj")
  wait_for("RoostNew fired", function()
    return env:ev(sock, "get(g:, 'roost_new', '')") ~= ""
  end)
  eq(env:ev(sock, "g:roost_new"), "proj " .. proj)
end

return T
