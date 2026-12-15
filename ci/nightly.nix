# The test suite on Neovim's master branch, with nixpkgs' own neovim-unwrapped recipe.
#   nix build -L --impure -f ci/nightly.nix
let
  roost = builtins.getFlake (toString ../.);
  pkgs = roost.inputs.nixpkgs.legacyPackages.${builtins.currentSystem};
  inherit (pkgs) lib;
  src = builtins.fetchTarball "https://github.com/neovim/neovim/archive/master.tar.gz";

  # master's :terminal needs the libghostty-vt release pinned in cmake.deps/deps.txt
  deps = lib.listToAttrs (map (l: let
    kv = lib.splitString " " l;
  in lib.nameValuePair (lib.head kv) (lib.last kv))
  (lib.filter (l: builtins.match "[A-Z0-9_]+ .+" l != null)
    (lib.splitString "\n" (builtins.readFile "${src}/cmake.deps/deps.txt"))));
  libghostty-vt = pkgs.libghostty-vt.overrideAttrs (old: {
    version = builtins.head (builtins.match ".*/libghostty-vt-(.*)\\.tar\\.gz" deps.GHOSTTY_URL);
    src = pkgs.fetchurl {
      url = deps.GHOSTTY_URL;
      sha256 = deps.GHOSTTY_SHA256;
    };
    # the release's prefetched Zig packages, the layout `zig build --system` reads
    deps = builtins.fetchTarball (lib.removeSuffix ".tar.gz" deps.GHOSTTY_URL + "-deps.tar.gz");
    nativeBuildInputs =
      lib.filter (p: lib.getName p != "zig") old.nativeBuildInputs ++ [pkgs.zig_0_17];
    # patched a share/pkgconfig file; releases install lib/pkgconfig, which fixup handles
    postFixup = "";
  });

  neovim-unwrapped = pkgs.neovim-unwrapped.overrideAttrs (old: {
    version = "nightly";
    inherit src;
    # the recipe's own checks: treesitter tests expecting its release's parsers, and
    # `nvim --version` printing the version (master prints e.g. v0.13.0-dev)
    doCheck = false;
    doInstallCheck = false;
    buildInputs = old.buildInputs ++ [libghostty-vt];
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
