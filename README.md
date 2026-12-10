<p align="center">
  <img src="assets/banner.svg" alt="roost.nvim: workspaces, sessions and terminals that come home to roost" width="880">
</p>

<p align="center">
  <img alt="Neovim 0.12+" src="https://img.shields.io/badge/Neovim-0.12%2B-57A143?style=flat-square&logo=neovim&logoColor=white">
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

- 🪺 **Detach and reattach**: close the terminal window, your shells and agents keep running; `roost` brings them back.
- 🔀 **Switch workspaces in place**: jump between projects in the same window (`<prefix>s`, `<prefix>L` for the last one).
- 💾 **Sessions that survive restarts**: tabs, splits, files and terminals are saved and restored, each shell in its directory.
- 🤖 **Agents resume where they were**: Claude Code (`--resume <session>`) and opencode (`--session <id>`) come back to their conversation.
- 🛡️ **Nothing re-runs behind your back**: other commands come back as a shell that tells you what was running.
- 🌳 **Worktrees as workspaces**: create, switch, merge and remove git worktrees through [worktrunk](https://worktrunk.dev/), hooks included.
- ⌨️ **tmux-style keys in every mode**: the same `<prefix>` bindings in normal and terminal mode, shown by [which-key](https://github.com/folke/which-key.nvim) when installed.
- 🔎 **Find any pane**: search tabs, splits and hidden terminals by title, program or directory.
- 🪝 **Project setup**: a trusted `.roost.lua` builds the layout of a new workspace.

## 🧭 How it works

```mermaid
flowchart LR
  T1["terminal window"] -- "roost ~/proj" --> CLI["roost"]
  T2["another window"] -- "roost api" --> CLI
  CLI -- "starts (setsid)" --> A["nvim --headless<br/>workspace: proj"]
  CLI -- "starts (setsid)" --> B["nvim --headless<br/>workspace: api"]
  T1 -. "nvim --remote-ui" .-> A
  T2 -. "nvim --remote-ui" .-> B
  A -- ":mksession" --> S[("~/.local/state/nvim/roost")]
  B -- ":mksession" --> S
```

The UI is a plain `nvim --remote-ui`; switching workspaces is Neovim's own
`:connect`. Closing the window only detaches the UI.

## 📦 Install

Requires **Neovim 0.12+**, **bash 4+**, **Linux**, and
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
    prefix = "<C-a>",        -- press it twice to send it through
    keys = true,             -- tmux-style <prefix> bindings (normal + terminal mode)
    tabline = true,          -- workspace tab bar
    terminal_insert = true,  -- focusing a running terminal starts typing in it
    save_interval = 60,      -- seconds between periodic saves (0: off)
  },
}
```

Then put [`bin/roost`](bin/roost) on your `PATH`, under any name you like (it
names itself after it), or use the flake: `nix run github:xdavidel/nvim-roost`.

### ❄️ Nix

The flake's plugin declares worktrunk as a runtime dependency: when you add it
to nixpkgs' Neovim wrapper (`wrapNeovim`, home-manager's
`programs.neovim.plugins`), `wt` is put on Neovim's `PATH` for you. Other setups
(e.g. lazy.nvim loading it from a path) need worktrunk installed themselves.

```nix
# flake.nix
inputs.roost = {
  url = "github:xdavidel/nvim-roost";
  inputs.nixpkgs.follows = "nixpkgs";
};

# the plugin and the launcher
roost.packages.${system}.roost-nvim
roost.packages.${system}.roost

# or through the overlay: pkgs.vimPlugins.roost-nvim, pkgs.roost
nixpkgs.overlays = [ roost.overlays.default ];
```

A wrapped Neovim (Nix builds wrap it to add plugins and config) can't see its own
wrapper. Set `ROOST_NVIM` to it, so workspaces started from inside Neovim run
the wrapper too, e.g. `makeWrapper ... --set ROOST_NVIM $out/bin/nvim`.

Statusline: add `require("roost").statusline` to a lualine section.

## 🚀 Usage

```text
roost                     attach to (or create) the workspace for $PWD
roost <dir|name>          attach to a directory, a workspace, or a zoxide match
roost <file> [args...]    plain nvim (files, flags, several arguments)
roost -l                  list workspaces (attached, detached, busy, saved)
roost -k <name> [--force] stop a workspace (its saved state is kept)
roost -f <name>           forget the saved state of a stopped workspace
roost --nest <dir|name>   attach from inside a Neovim terminal anyway
```

From a terminal inside a workspace, `roost` won't nest a UI there: it tells you
you're already in that workspace, or to switch with `<prefix>s` / `:Roost`.

Inside Neovim: `:Roost [dir]` picks or opens a workspace, `:RoostInit` runs the
project's `.roost.lua`.

## ⌨️ Keys

All under the prefix (`<C-a>` above), in normal **and** terminal mode.

| Workspaces | | Panes | | Tabs | |
|---|---|---|---|---|---|
| `s` | pick a workspace | `\|` `%` | split right with a terminal | `c` | new terminal tab |
| `L` | last workspace | `-` `"` | split below with a terminal | `n` / `p` | next / previous tab |
| `d` | detach | `h` `j` `k` `l` | focus (arrows too) | `1`…`9` | go to tab |
| `w` | terminals | `o` | next window | `,` | rename tab |
| `f` | find a pane | `z` | zoom | | |
| `g` / `G` | worktrees (new from default / current branch) | `x` | close window (terminal keeps running) | | |
| | | `X` | kill pane | | |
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
and drive real workspaces: `nvim --headless` servers started by `bin/roost`,
queried over RPC, and UIs on a pseudo-terminal typing keys like you would. Each
case runs in its own temporary home, so your own workspaces are never touched.
The workspaces use a test Neovim (snacks.nvim and which-key) that loads roost
from the working tree, so there is nothing to rebuild between edits.
`ROOST_TEST_FILES=tests/test_ui.lua` runs one file, and
`ROOST_TEST_FILTER='<pattern>|<pattern>'` picks cases by name (Lua patterns).

CI runs `nix flake check` on every push and pull request. A daily job runs the
suite on Neovim's master branch (`nix build -L --impure -f ci/nightly.nix`), and
a weekly one opens a pull request updating `flake.lock` when the checks pass on
it. Pushing a `v*` tag creates a GitHub release once the checks pass.

## 📄 License

[MIT](LICENSE)
