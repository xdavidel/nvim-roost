{
  description = "roost.nvim: Neovim workspaces, sessions and terminal multiplexing";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = {
    self,
    nixpkgs,
  }: let
    lib = nixpkgs.lib;
    # Linux only (/proc, setsid, flock)
    forAllSystems = lib.genAttrs (lib.filter (lib.hasSuffix "-linux") lib.systems.flakeExposed);

    # What the tests run with (tests/minit.lua), for a given Neovim: mini.test, a test nvim
    # with snacks.nvim and which-key for the workspaces, which loads tests/init.lua (roost
    # itself comes from the working tree), and the tools bin/roost and the tests call.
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
        util-linux
        procps
        gawk
        gnugrep
        gnused
        findutils
        git
        worktrunk
      ];
    };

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
        patchShebangs tests/bin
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
      # The plugin. worktrunk is a runtime dependency: nixpkgs' Neovim wrapper (wrapNeovim,
      # home-manager's programs.neovim.plugins) puts plugins' runtimeDeps on PATH.
      roost-nvim = pkgs.vimUtils.buildVimPlugin {
        pname = "roost.nvim";
        version = self.shortRev or self.dirtyShortRev or "dev";
        src = self;
        runtimeDeps = [pkgs.worktrunk];
      };

      # The `roost` launcher with a plain nvim. Configs that wrap nvim (plugins, init)
      # build their own: prepend `ROOST_NVIM=<their nvim>` to bin/roost.
      roost = pkgs.writeShellApplication {
        name = "roost";
        runtimeInputs = [pkgs.neovim pkgs.util-linux pkgs.coreutils pkgs.git];
        text = "ROOST_NVIM=${pkgs.neovim}/bin/nvim\n" + builtins.readFile ./bin/roost;
      };
      default = roost;
    });

    # pkgs.vimPlugins.roost-nvim and pkgs.roost
    overlays.default = final: prev: {
      vimPlugins = prev.vimPlugins // {roost-nvim = self.packages.${final.stdenv.hostPlatform.system}.roost-nvim;};
      roost = self.packages.${final.stdenv.hostPlatform.system}.roost;
    };

    devShells = forAllSystems (system: let
      pkgs = nixpkgs.legacyPackages.${system};
      t = testing pkgs pkgs.neovim-unwrapped;
    in {
      default = pkgs.mkShell {
        packages = t.tools ++ (with pkgs; [zoxide shellcheck stylua alejandra actionlint]);
        inherit (t) ROOST_TEST_NVIM ROOST_MINI_TEST;
      };
    });

    checks = forAllSystems (system: let
      pkgs = nixpkgs.legacyPackages.${system};
    in {
      tests = tests {inherit pkgs;};
      lint = pkgs.runCommand "roost-lint" {nativeBuildInputs = with pkgs; [shellcheck stylua neovim-unwrapped actionlint];} ''
        cd ${self}
        shellcheck bin/roost tests/bin/*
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
