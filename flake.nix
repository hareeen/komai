{
  description = "komai — Qt6/C++/Rust Matrix client";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";
    fenix = {
      url = "github:nix-community/fenix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = inputs @ {
    flake-parts,
    fenix,
    ...
  }:
    flake-parts.lib.mkFlake {inherit inputs;} {
      systems = [
        "aarch64-darwin"
        "x86_64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];

      perSystem = {
        pkgs,
        system,
        ...
      }: let
        rustToolchain = fenix.packages.${system}.fromToolchainFile {
          file = ./rust-toolchain.toml;
          sha256 = "sha256-gh/xTkxKHL4eiRXzWv8KP7vfjSk61Iq48x47BEDFgfk=";
        };

        komai = pkgs.callPackage ./nix/komai.nix {
          inherit rustToolchain;
        };
      in {
        packages.default = komai;
        packages.komai = komai;

        devShells.default = pkgs.mkShell {
          name = "komai-dev";
          inputsFrom = [komai];

          packages = with pkgs; [just];

          # inputsFrom inherits buildInputs but not env attrs, so duplicate the two settings `just build` inside the shell needs to match nix build's configure. See nix/komai.nix for why each is needed.
          CPM_USE_LOCAL_PACKAGES = "ON";
          QT_PLUGIN_PATH = "${pkgs.qt6.qtimageformats}/lib/qt-6/plugins";

          shellHook = ''
            export CPM_SOURCE_CACHE="''${CPM_SOURCE_CACHE:-$HOME/.cache/CPM}"
            echo "komai dev shell ready"
            echo "  qt:    $(qmake6 -query QT_VERSION 2>/dev/null || echo unknown)"
            echo "  rustc: $(rustc --version 2>/dev/null | awk '{print $2}')"
            echo "build with: just build  (or nix build .#komai)"
          '';
        };
      };
    };
}
