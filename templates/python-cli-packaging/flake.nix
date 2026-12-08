{
  description = "Packaging a pyproject.toml Python CLI with external binary wrapping + uv editable devShell";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, flake-utils }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = import nixpkgs { inherit system; };
        pythonPackages = pkgs.python312Packages;
      in
      {
        packages.default = pythonPackages.buildPythonApplication {
          pname = "my-python-cli";
          version = "0.1.0";
          src = self;
          format = "pyproject";

          # Build-time tools
          nativeBuildInputs = with pythonPackages; [
            setuptools
            wheel
            build
          ];

          # Runtime Python dependencies (mirror pyproject.toml)
          propagatedBuildInputs = with pythonPackages; [
            requests
            pyyaml
            pypandoc
            beautifulsoup4
          ];

          # Bundle external CLI binaries into the installed wrapper's PATH
          makeWrapperArgs = [
            "--prefix PATH : ${pkgs.pandoc}/bin"
          ];

          doCheck = false;
          pythonImportsCheck = [ "my_python_cli" ];
        };

        devShells.default = pkgs.mkShell {
          name = "my-python-cli-dev";

          packages = [
            pkgs.python312
            pkgs.uv
            pkgs.pandoc # Required at runtime by pypandoc
            pkgs.git
            pkgs.jq
          ];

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
            unset PYTHONPATH

            # Copy mode avoids hardlink errors across Nix store / filesystem boundaries
            export UV_LINK_MODE=copy

            if [ ! -d .venv ]; then
              uv venv .venv --python ${pkgs.python312}/bin/python
            fi
            source .venv/bin/activate

            if [ -f pyproject.toml ]; then
              uv pip install --quiet -e ".[dev]" || true
            fi

            echo "my-python-cli dev shell ready:"
            echo "  Python: $(python --version)"
            echo "  Pandoc: $(pandoc --version | head -1)"
            echo "  Build package: nix build"
          '';
        };

        formatter = pkgs.nixpkgs-fmt;
      });
}
