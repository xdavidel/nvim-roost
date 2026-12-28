<p align="center">
  <img src="assets/banner.svg" alt="roost.nvim: workspaces, sessions and terminals that come home to roost" width="880">
</p>

<p align="center">
  <img alt="Neovim 0.13+" src="https://img.shields.io/badge/Neovim-0.13%2B-57A143?style=flat-square&logo=neovim&logoColor=white">
  <img alt="Lua" src="https://img.shields.io/badge/Lua-2C2D72?style=flat-square&logo=lua&logoColor=white">
  <img alt="Linux" src="https://img.shields.io/badge/Linux-only-FCC624?style=flat-square&logo=linux&logoColor=black">
  <img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-3E93D3?style=flat-square">
  <a href="https://github.com/xdavidel/nvim-roost/actions/workflows/ci.yml"><img alt="CI" src="https://img.shields.io/github/actions/workflow/status/xdavidel/nvim-roost/ci.yml?branch=master&style=flat-square&label=CI"></a>
</p>

<p align="center">
  <b>Neovim as your session manager and terminal multiplexer.</b><br>
  No tmux in between: no fighting over keys, no second set of panes.
</p>

---

Each project is a **workspace**: a detached `nvim --headless` server that keeps
running, with its terminals, agents and splits, after you close the window, and
comes back as you left it after a restart. Git worktrees are workspaces too.

## ✨ Features

- 🪺 **Detach and reattach**: close the terminal window, your shells and agents keep running; `nvim` brings them back.
- 🧩 **Just Neovim**: no launcher or extra command; `nvim` in a project opens its workspace, `nvim file` stays a plain editor.
- 🔀 **Switch workspaces in place**: jump between projects in the same window (`<prefix>s`, `<prefix>L` for the last one, `<prefix>(` / `)` to cycle).
- 💾 **Sessions that survive restarts**: tabs, splits, files and terminals are saved and restored, each shell in its directory.
- 🤖 **Agents resume where they were**: Claude Code (`--resume <session>`) and opencode (`--session <id>`) come back to their conversation.
- 🛡️ **Nothing re-runs behind your back**: other commands come back as a shell that tells you what was running.
- 🌳 **Worktrees as workspaces**: create, switch, merge and remove git worktrees through [worktrunk](https://worktrunk.dev/), hooks included.
- ⌨️ **tmux-style keys in every mode**: the same `<prefix>` bindings in normal and terminal mode, shown by [which-key](https://github.com/folke/which-key.nvim) when installed.
- 🔎 **Find any pane**: search tabs, splits and hidden terminals by title, program or directory.
- 🔔 **Know when work finishes**: tabs mark running, finished and failed commands, and `notify-send` tells you when one ends out of view, even in a workspace you switched away from (needs your shell's OSC 133 integration).
- 🪝 **Project setup**: a trusted `.roost.lua` builds the layout of a new workspace.

## 🧭 How it works

```mermaid
flowchart LR
  T1["terminal window: nvim ~/proj"] -- "starts (own session)" --> A["nvim --headless<br/>workspace: proj"]
  T2["another window: nvim api"] -- "starts (own session)" --> B["nvim --headless<br/>workspace: api"]
  T1 -. ":connect" .-> A
  T2 -. ":connect" .-> B
  A -- ":mksession" --> S[("~/.local/state/nvim/roost")]
  B -- ":mksession" --> S
```

The `nvim` you start finds or starts the workspace server, then hands its window
over with Neovim's own `:connect` and exits. Switching workspaces is `:connect`
too, and closing the window only detaches it.

## 📦 Install

Requires **Neovim 0.13+**, **Linux**, and
[worktrunk](https://worktrunk.dev/) (`wt` on `PATH`) for the worktree picker.

Optional:

- [snacks.nvim](https://github.com/folke/snacks.nvim): pickers with previews and
  action keys. Without it roost uses `vim.ui.select` / `vim.ui.input` (and so
  whatever picker replaces them).
- [which-key.nvim](https://github.com/folke/which-key.nvim): the bindings in a
  popup after the prefix, in terminals too.
- [zoxide](https://github.com/ajeetdsouza/zoxide): its directories in the
  workspace picker.

Check your setup with `:checkhealth roost`; the manual is `:h roost`.

```lua
-- lazy.nvim
{
  "xdavidel/nvim-roost",
  lazy = false, -- restores the workspace on startup
  dependencies = { "folke/snacks.nvim" }, -- optional
  opts = {
    auto_attach = true,      -- `nvim` / `nvim <dir|name>` opens the workspace
    prefix = "<C-a>",        -- press it twice to send it through
    keys = true,             -- tmux-style <prefix> bindings (normal + terminal mode)
    tabline = true,          -- workspace tab bar
    title = true,            -- window title "<workspace>: <tab>"
    notify = true,           -- notify-send when a command finishes out of view
    terminal_insert = true,  -- focusing a running terminal starts typing in it
    save_interval = 60,      -- seconds between periodic saves (0: off)
  },
}
```

Workspace servers run the same Neovim as the one that starts them, with its
config flags, so a wrapped Neovim (Nix, AppImage) needs nothing extra. The `nvim`
option overrides the command.

### ❄️ Nix

The flake's plugin declares worktrunk and libnotify as runtime dependencies:
when you add it to nixpkgs' Neovim wrapper (`wrapNeovim`, home-manager's
`programs.neovim.plugins`), `wt` and `notify-send` are put on Neovim's `PATH`
for you. Other setups (e.g. lazy.nvim loading it from a path) need them
installed themselves.

```nix
# flake.nix
inputs.roost = {
  url = "github:xdavidel/nvim-roost";
  inputs.nixpkgs.follows = "nixpkgs";
};

# the plugin
roost.packages.${system}.roost-nvim

# or through the overlay: pkgs.vimPlugins.roost-nvim
nixpkgs.overlays = [ roost.overlays.default ];
```

Statusline: add `require("roost").statusline` to a lualine section.

## 🚀 Usage

With `auto_attach`:

```text
nvim                      open (or create) the workspace for the current directory
nvim <dir|name>           a directory, a workspace by name, or a zoxide match
nvim <file> [args...]     a plain editor (files, flags, several arguments)
```

Inside a Neovim terminal `nvim` is always a plain editor, so a workspace never
shows up inside itself.

```text
:Roost                    pick a workspace
:Roost <dir|name>         switch to it (starting it if needed)
:Roost list               running and saved workspaces, busy terminals in each
:Roost[!] stop <name>     stop one (its state is saved); ! even with unsaved changes
:Roost[!] stop-all        stop every running one but the current one
:Roost forget <name>      forget the saved state of a stopped one
:RoostInit                run the project's .roost.lua
```

From a shell: `nvim --headless "+Roost list" +qa` (tab-separated, exit status 1
on errors).

## ⌨️ Keys

All under the prefix (`<C-a>` above), in normal **and** terminal mode.

| Workspaces | | Panes | | Tabs | |
|---|---|---|---|---|---|
| `s` | pick a workspace | `\|` `%` | split right with a terminal | `c` | new terminal tab |
| `L` | last workspace | `-` `"` | split below with a terminal | `n` / `p` | next / previous tab |
| `d` | detach | `h` `j` `k` `l` | focus (arrows too) | `1`…`9` | go to tab |
| `w` | terminals | `o` | next window | `,` | rename tab |
| `f` | find a pane | `z` | zoom | `<` / `>` | move tab left / right |
| `g` / `G` | worktrees (new from default / current branch) | `x` | close window (terminal keeps running) | `t` | floating terminal (toggle) |
| `(` / `)` | previous / next workspace | `X` | kill pane | | |
| `[` | normal mode in a terminal (copy mode) | `<prefix>` | send the prefix through | | |

<details>
<summary>Picker keys</summary>

| Picker | Key | Action |
|---|---|---|
| Workspaces (`s`) | `<C-x>` | stop a running workspace, or forget a saved one |
| Worktrees (`g` / `G`) | `<CR>` | open a worktree, or create one for a branch or a typed name |
| | `<A-CR>` | create the typed branch |
| | `<C-x>` | remove the worktree |
| | `<A-m>` | merge it, then remove it |

Without snacks.nvim, picking an item opens a menu of these actions instead, and
the worktree picker has a "New branch…" entry.

</details>

## 💾 What comes back after a restart

| Was running | Comes back as |
|---|---|
| a shell | the same shell, in its current directory |
| Claude Code | `claude --resume <session>` |
| opencode | `opencode --session <id>` |
| any other command | a shell saying `[workspace] was running: <command>` |
| a hidden terminal | listed in the pickers; opening it starts it |

An agent started from a shell drops back to that shell when it exits.

Scrollback isn't saved; agents restore their own transcript.

The state is saved when a workspace stops, soon after its layout or files
change, and every minute (`save_interval`), so a crash loses little. If a
restore fails, the state is kept as `<name>.vim.failed`.

## 🪝 New workspaces

When a workspace starts with no saved state, roost fires `User RoostNew`
(`data = { name, root }`) and runs the project's `.roost.lua`, which gets the
same table as `...`:

```lua
-- .roost.lua
local ws = ...
vim.cmd.edit("README.md")
vim.cmd("vsplit | terminal npm run dev")
vim.cmd("tabnew | terminal claude")
```

It goes through Neovim's trust check like `exrc`: view it, `:trust` it, then
`:RoostInit`. To copy files such as `.env` into new worktrees, use a worktrunk
hook instead:

```toml
# ~/.config/worktrunk/config.toml or .config/wt.toml
[pre-start]
env = "wt step copy-ignored --require-include"   # copies what .worktreeinclude lists
```

## 🛠️ Development

```sh
nix develop          # neovim, mini.test, worktrunk, shellcheck, stylua, ...
nvim --headless --clean -u tests/minit.lua    # the test suite (in the dev shell)
nix flake check      # tests, lint and the help file, in the Nix sandbox
```

The tests are written with [mini.test](https://github.com/echasnovski/mini.nvim/blob/main/readmes/mini-test.md)
and drive real workspaces: `nvim --headless` servers started by `:Roost`,
queried over RPC, and `nvim` UIs on a pseudo-terminal typing keys like you would. Each
case runs in its own temporary home, so your own workspaces are never touched.
The workspaces use a test Neovim (snacks.nvim and which-key) that loads roost
from the working tree, so there is nothing to rebuild between edits.
`ROOST_TEST_FILES=tests/test_ui.lua` runs one file, and
`ROOST_TEST_FILTER='<pattern>|<pattern>'` picks cases by name (Lua patterns).

CI runs `nix flake check` on every push and pull request. An on-demand job runs
the suite on Neovim's master branch (`nix build -L --impure -f ci/nightly.nix`),
and a weekly one opens a pull request updating `flake.lock` when the checks pass
on it. Pushing a `v*` tag creates a GitHub release once the checks pass.

### Releasing

```sh
scripts/release fix        # 0.4.2 -> 0.4.3 (also: bugfix, patch)
scripts/release feature    # 0.4.2 -> 0.5.0 (also: feat, minor)
scripts/release breaking   # 1.4.2 -> 2.0.0; before 1.0: 0.4.2 -> 0.5.0 (also: major)
scripts/release 0.6.0      # an exact version; --dry-run first shows what it would be
```

Each sets `M.version`, commits "Release v<version>" and tags `v<version>`. It
doesn't push: push the commit and the tag yourself. CI checks that the tag
matches `M.version` before it creates the GitHub release. The `pre-push` hook in
`.githooks/` refuses a mismatched tag earlier; `nix develop` turns it on
(otherwise: `git config core.hooksPath .githooks`).

## 📄 License

[MIT](LICENSE)
