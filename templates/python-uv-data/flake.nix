{
  description = "Python + uv data engineering / ML environment with auto-healing venv and optional host CUDA stubs";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, flake-utils }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = import nixpkgs { inherit system; };
        python = pkgs.python312;
      in
      {
        devShells.default = pkgs.mkShell {
          name = "python-uv-data";

          packages = [
            python
            pkgs.uv
            pkgs.duckdb
            pkgs.git
            pkgs.jq
            pkgs.curl
            pkgs.ripgrep
            pkgs.stdenv.cc.cc.lib
            pkgs.zlib
          ];

          shellHook = ''
            # Clean identity on AD/LDAP/SSSD Linux servers (no LD_PRELOAD)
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

            # Native shared libs for PyPI wheels (numpy, polars, pyarrow, lxml, PyMuPDF, etc.)
            export LD_LIBRARY_PATH="${pkgs.lib.makeLibraryPath [
              pkgs.stdenv.cc.cc.lib
              pkgs.zlib
            ]}''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

            # Optional: expose ONLY host NVIDIA driver libraries to PyPI CUDA wheels
            # without polluting LD_LIBRARY_PATH with host glibc (/usr/lib/x86_64-linux-gnu).
            if [ -e /usr/lib/x86_64-linux-gnu/libcuda.so.1 ]; then
              CUDA_STUB_DIR="$PWD/.cuda-stubs"
              if [ ! -d "$CUDA_STUB_DIR" ]; then
                mkdir -p "$CUDA_STUB_DIR"
                for lib in /usr/lib/x86_64-linux-gnu/libcuda.so* \
                           /usr/lib/x86_64-linux-gnu/libnvidia*.so*; do
                  [ -e "$lib" ] && ln -sf "$lib" "$CUDA_STUB_DIR/"
                done
              fi
              export LD_LIBRARY_PATH="$CUDA_STUB_DIR:$LD_LIBRARY_PATH"
            fi

            # Auto-healing uv venv
            export UV_LINK_MODE=copy
            NIX_PYV=$(${python}/bin/python -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")')
            if [ -d .venv ]; then
              VENV_PYV=$(.venv/bin/python -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")' 2>/dev/null || echo "unknown")
              [ "$NIX_PYV" != "$VENV_PYV" ] && { echo "Python $VENV_PYV -> $NIX_PYV; rebuilding .venv"; rm -rf .venv; }
            fi

            if [ ! -d .venv ]; then
              uv venv .venv --python ${python}/bin/python
            fi
            source .venv/bin/activate

            if [ -f pyproject.toml ]; then
              uv pip install --quiet -e ".[dev]" || true
            elif [ -f requirements.txt ]; then
              uv pip install --quiet -r requirements.txt || true
            fi

            if [ -f .env ]; then
              set -o allexport
              . ./.env
              set +o allexport
              echo "Loaded .env"
            fi

            echo "python-uv-data ready: $(python --version) | uv $(uv --version)"
          '';
        };

        formatter = pkgs.nixpkgs-fmt;
      });
}
