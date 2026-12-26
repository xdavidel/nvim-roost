{
  description = "roost.nvim: Neovim workspaces, sessions and terminal multiplexing";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = {
    self,
    nixpkgs,
  }: let
    lib = nixpkgs.lib;
    # Linux only (/proc)
    forAllSystems = lib.genAttrs (lib.filter (lib.hasSuffix "-linux") lib.systems.flakeExposed);

    # What the tests need, for a given Neovim: mini.test, a test nvim with snacks.nvim and
    # which-key (it loads tests/init.lua), and the tools the tests call.
    testing = pkgs: neovim: {
      ROOST_TEST_NVIM = "${pkgs.wrapNeovim neovim {
        configure = {
          customRC = "lua if vim.env.ROOST_TEST_INIT then dofile(vim.env.ROOST_TEST_INIT) end";
          packages.test.start = with pkgs.vimPlugins; [snacks-nvim which-key-nvim];
        };
      }}/bin/nvim";
      ROOST_MINI_TEST = "${pkgs.vimPlugins.mini-test}";
      tools = with pkgs; [
        neovim # runs the suite
        bashInteractive
        coreutils
        procps
        gawk
        gnugrep
        gnused
        findutils
        git
        worktrunk
      ];
    };

    # M.version in lua/roost/init.lua (scripts/release sets it, and tags the commit)
    roostVersion = let
      lines = lib.splitString "\n" (builtins.readFile ./lua/roost/init.lua);
      matches = map (builtins.match ''M\.version = "([^"]+)"'') lines;
    in
      builtins.head (lib.findFirst (m: m != null) (throw "no M.version in lua/roost/init.lua") matches);

    # The test suite as a derivation (ci/nightly.nix runs it on Neovim's master branch)
    tests = {
      pkgs,
      neovim-unwrapped ? pkgs.neovim-unwrapped,
    }: let
      t = testing pkgs neovim-unwrapped;
    in
      pkgs.runCommand "roost-tests" {
        nativeBuildInputs = t.tools;
        inherit (t) ROOST_TEST_NVIM ROOST_MINI_TEST;
      } ''
        cp -r ${self} src && chmod -R u+w src && cd src
        patchShebangs tests/bin scripts .githooks
        export HOME=$TMPDIR
        nvim --version | head -1
        # each case has its own time limit (tests/helpers.lua); this caps the whole run
        timeout 1800 nvim --headless --clean -u tests/minit.lua
        touch $out
      '';
  in {
    lib.tests = tests;

    formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.alejandra);

    packages = forAllSystems (system: let
      pkgs = nixpkgs.legacyPackages.${system};
    in rec {
      # The plugin. worktrunk and notify-send are runtime dependencies: nixpkgs' Neovim
      # wrapper (wrapNeovim, home-manager's programs.neovim.plugins) puts them on PATH.
      roost-nvim = pkgs.vimUtils.buildVimPlugin {
        pname = "roost.nvim";
        version = roostVersion;
        src = self;
        runtimeDeps = [pkgs.worktrunk pkgs.libnotify];
      };
      default = roost-nvim;
    });

    # pkgs.vimPlugins.roost-nvim
    overlays.default = final: prev: {
      vimPlugins = prev.vimPlugins // {roost-nvim = self.packages.${final.stdenv.hostPlatform.system}.roost-nvim;};
    };

    devShells = forAllSystems (system: let
      pkgs = nixpkgs.legacyPackages.${system};
      t = testing pkgs pkgs.neovim-unwrapped;
    in {
      default = pkgs.mkShell {
        packages = t.tools ++ (with pkgs; [zoxide shellcheck stylua alejandra actionlint]);
        inherit (t) ROOST_TEST_NVIM ROOST_MINI_TEST;
        # this repo's hooks (.githooks/pre-push checks release tags); a no-op outside it
        shellHook = ''
          if [ -d .githooks ] && git rev-parse --git-dir >/dev/null 2>&1; then
            git config core.hooksPath .githooks
          fi
        '';
      };
    });

    checks = forAllSystems (system: let
      pkgs = nixpkgs.legacyPackages.${system};
    in {
      tests = tests {inherit pkgs;};
      lint = pkgs.runCommand "roost-lint" {nativeBuildInputs = with pkgs; [shellcheck stylua neovim-unwrapped actionlint];} ''
        cd ${self}
        shellcheck tests/bin/* scripts/* .githooks/*
        actionlint .github/workflows/*.yml
        stylua --check lua tests
        HOME=$TMPDIR nvim --headless --clean -l tests/helpdoc.lua
        touch $out
      '';
      # the plugin builds (helptags, require checks)
      package = self.packages.${system}.roost-nvim;
    });
  };
}
