{
  description = "R package development & build environment (buildRPackage + rPackages.override fixpoint pattern)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, flake-utils }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = import nixpkgs {
          inherit system;
          # Example overlay demonstrating package-set fixpoint overrides:
          #   1. Override CRAN versions cleanly across all transitive dependents
          #   2. Point archived CRAN tarballs to src/contrib/Archive/...
          #   3. Add missing C/C++ linker flags when upstream nixpkgs breaks a link
          overlays = [
            (final: prev: {
              rPackages = prev.rPackages.override {
                overrides = {
                  # Example: unbreak a single package flagged stale-broken in nixpkgs
                  # treeshap = prev.rPackages.treeshap.overrideAttrs (old: {
                  #   meta = (old.meta or { }) // { broken = false; };
                  # });

                  # Example: bump a CRAN package so every dependent resolves to the same version
                  # bslib = prev.rPackages.bslib.overrideAttrs (_: {
                  #   name = "r-bslib-0.12.0";
                  #   src = prev.fetchurl {
                  #     url = "https://cran.r-project.org/src/contrib/bslib_0.12.0.tar.gz";
                  #     sha256 = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
                  #   };
                  # });
                };
              };
            })
          ];
        };

        # Build the local R package in this repository
        myRPackage = pkgs.rPackages.buildRPackage {
          pname = "myrpkg";
          version = "0.1.0";
          src = self;
          propagatedBuildInputs = with pkgs.rPackages; [
            cli
            dplyr
            rlang
            tibble
          ];
        };

        # Interactive dev shell R with Imports + Suggests + package-dev tooling
        rWithPkgs = pkgs.rWrapper.override {
          packages = with pkgs.rPackages; [
            # Imports (DESCRIPTION)
            cli
            dplyr
            rlang
            tibble

            # Suggests
            ggplot2
            knitr
            rmarkdown
            testthat

            # Package authoring & IDE support
            devtools
            roxygen2
            withr
            pkgload
            languageserver
          ];
        };
      in
      {
        packages = {
          default = myRPackage;
          myrpkg = myRPackage;
        };

        devShells.default = pkgs.mkShell {
          name = "r-package-dev";

          packages = [
            rWithPkgs
            pkgs.git
            pkgs.pandoc
            pkgs.stdenv.cc.cc.lib
          ];

          env = {
            LD_LIBRARY_PATH = pkgs.lib.makeLibraryPath [
              pkgs.stdenv.cc.cc.lib
            ];
          };

          shellHook = ''
            if ! id -un >/dev/null 2>&1; then
              _nn_dir=$(mktemp -d "''${TMPDIR:-/tmp}/nix-name-XXXXXX")
              _nn_name=$(logname 2>/dev/null || printf '%s' "''${USER:-nixuser}")
              _nn_name=$(printf '%s' "$_nn_name" | tr -cd 'A-Za-z0-9._-')
              [ -n "$_nn_name" ] || _nn_name="nixuser"
              printf '#!/bin/sh\nprintf "%%s\\n" "%s"\n' "$_nn_name" > "$_nn_dir/whoami"
              chmod 0700 "$_nn_dir"
              chmod +x "$_nn_dir/whoami"
              export PATH="$_nn_dir:''${PATH}"
              export USER="$_nn_name"
              export LOGNAME="$_nn_name"
              export PS1="$_nn_name@\h:\w\\$ "
              unset _nn_dir _nn_name
            fi
            export LANG=C.UTF-8
            export LC_ALL=C.UTF-8
            unset R_HOME LD_PRELOAD

            echo "R package dev shell ready: $(R --version | head -1)"
            echo "  Document: Rscript -e 'devtools::document()'"
            echo "  Test:     Rscript -e 'devtools::test()'"
            echo "  Check:    Rscript -e 'devtools::check()'"
            echo "  Build:    nix build"
          '';
        };

        formatter = pkgs.nixpkgs-fmt;
      });
}
