# The test suite on Neovim's master branch, built with nixpkgs' own neovim-unwrapped
# recipe (no extra flake inputs):
#
#   nix build -L --impure -f ci/nightly.nix
let
  roost = builtins.getFlake (toString ../.);
  pkgs = roost.inputs.nixpkgs.legacyPackages.${builtins.currentSystem};
  neovim-unwrapped = pkgs.neovim-unwrapped.overrideAttrs (old: {
    version = "nightly";
    src = builtins.fetchTarball "https://github.com/neovim/neovim/archive/master.tar.gz";
    # the recipe's own checks: treesitter tests expecting its release's parsers, and
    # `nvim --version` printing the version (master prints e.g. v0.13.0-dev)
    doCheck = false;
    doInstallCheck = false;
    # master installs org.neovim.nvim.desktop; nixpkgs' wrapper expects nvim.desktop
    postInstall =
      (old.postInstall or "")
      + ''
        if [ -e $out/share/applications/org.neovim.nvim.desktop ] && [ ! -e $out/share/applications/nvim.desktop ]; then
          mv $out/share/applications/org.neovim.nvim.desktop $out/share/applications/nvim.desktop
        fi
      '';
  });
in
  roost.lib.tests {inherit pkgs neovim-unwrapped;}
