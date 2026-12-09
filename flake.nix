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

    # What the tests run with (tests/minit.lua): mini.test, a test nvim with snacks.nvim
    # and which-key for the workspaces, which loads tests/init.lua (roost itself comes
    # from the working tree), and the tools bin/roost and the tests call.
    testing = pkgs: {
      ROOST_TEST_NVIM = "${pkgs.wrapNeovim pkgs.neovim-unwrapped {
        configure = {
          customRC = "lua if vim.env.ROOST_TEST_INIT then dofile(vim.env.ROOST_TEST_INIT) end";
          packages.test.start = with pkgs.vimPlugins; [snacks-nvim which-key-nvim];
        };
      }}/bin/nvim";
      ROOST_MINI_TEST = "${pkgs.vimPlugins.mini-test}";
      tools = with pkgs; [
        neovim-unwrapped # runs the suite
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
  in {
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
      t = testing pkgs;
    in {
      default = pkgs.mkShell {
        packages = t.tools ++ (with pkgs; [zoxide shellcheck stylua alejandra]);
        inherit (t) ROOST_TEST_NVIM ROOST_MINI_TEST;
      };
    });

    checks = forAllSystems (system: let
      pkgs = nixpkgs.legacyPackages.${system};
      t = testing pkgs;
    in {
      tests =
        pkgs.runCommand "roost-tests" {
          nativeBuildInputs = t.tools;
          inherit (t) ROOST_TEST_NVIM ROOST_MINI_TEST;
        } ''
          cp -r ${self} src && chmod -R u+w src && cd src
          patchShebangs tests/bin
          export HOME=$TMPDIR
          # each case has its own time limit (tests/helpers.lua); this caps the whole run
          timeout 1800 nvim --headless --clean -u tests/minit.lua
          touch $out
        '';
      lint = pkgs.runCommand "roost-lint" {nativeBuildInputs = with pkgs; [shellcheck stylua neovim-unwrapped];} ''
        cd ${self}
        shellcheck bin/roost tests/bin/*
        stylua --check lua tests
        HOME=$TMPDIR nvim --headless --clean -l tests/helpdoc.lua
        touch $out
      '';
      # the plugin builds (helptags, require checks)
      package = self.packages.${system}.roost-nvim;
    });
  };
}
