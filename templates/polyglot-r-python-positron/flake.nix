{
  description = "Polyglot R + Python data science environment (Positron, VS Code Remote-SSH, Jupyter, Quarto/Typst, ODBC Driver 18, Azure CLI)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Stable branch for CLIs that occasionally break on unstable (e.g. azure-cli)
    nixpkgs-stable.url = "github:NixOS/nixpkgs/nixos-24.11";
    # Pin Quarto + R to a known-good commit when unstable has Quarto/Pandoc or R native regressions
    nixpkgs-quarto.url = "github:NixOS/nixpkgs/b3da656039dc7a6240f27b2ef8cc6a3ef3bccae7";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, nixpkgs-stable, nixpkgs-quarto, flake-utils }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = import nixpkgs {
          inherit system;
          # Least-privilege unfree allowlist (add "databricks-cli" etc. as needed)
          config.allowUnfreePredicate = pkg:
            builtins.elem (nixpkgs.lib.getName pkg) [
              "msodbcsql18"
            ];
        };

        pkgsStable = import nixpkgs-stable {
          inherit system;
          config.allowUnfree = true;
        };

        pkgsQuarto = import nixpkgs-quarto {
          inherit system;
        };

        python = pkgs.python312;

        # Declarative R environment from the pinned revision for stability
        rWithPkgs = pkgsQuarto.rWrapper.override {
          packages = with pkgsQuarto.rPackages; [
            # Core data science
            tidyverse
            data_table
            janitor
            arrow

            # Database connectivity
            DBI
            odbc
            dbplyr

            # Reporting & tables
            gt
            gtsummary
            patchwork
            scales
            glue
            knitr
            rmarkdown
            quarto

            # Pipeline & project utilities
            targets
            tarchetypes
            here
            fs
            jsonlite
            httr2
            dotenv

            # Interactive / IDE support
            IRkernel
            languageserver
          ];
        };

        # Isolate pinned R from floating-unstable LD_LIBRARY_PATH to prevent glibc mismatches.
        # Child processes (e.g. Python invoked from R) can restore LD_LIBRARY_PATH="$NIX_LDP_SAVED".
        rWrapped = pkgs.runCommand "r-isolated-ldp" { } ''
          mkdir -p $out/bin
          for b in R Rscript; do
            {
              echo '#!${pkgs.bash}/bin/bash'
              echo 'export NIX_LDP_SAVED="''${NIX_LDP_SAVED:-$LD_LIBRARY_PATH}"'
              echo 'unset LD_LIBRARY_PATH'
              echo "exec ${rWithPkgs}/bin/$b \"\$@\""
            } > $out/bin/$b
            chmod +x $out/bin/$b
          done
        '';
      in
      {
        devShells.default = pkgs.mkShell {
          name = "polyglot-data-science";

          packages = [
            # Python + uv
            python
            pkgs.uv

            # R (isolated wrapper)
            rWrapped

            # SQL Server ODBC
            pkgs.unixODBC
            pkgs.unixODBCDrivers.msodbcsql18

            # Cloud CLI from stable
            pkgsStable.azure-cli

            # Publishing (pinned Quarto + Typst + Nix fonts)
            pkgsQuarto.quarto
            pkgs.typst
            pkgs.libertine

            # Runtime libs & developer tools
            pkgs.stdenv.cc.cc.lib
            pkgs.zlib
            pkgs.libsecret
            pkgs.git
            pkgs.jq
            pkgs.curl
            pkgs.openssh
            pkgs.tmux
          ];

          shellHook = ''
            # 1. Identity shim for enterprise AD/LDAP/SSSD Linux servers (no LD_PRELOAD)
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
            export USER="''${USER:-$(whoami 2>/dev/null || echo nixuser)}"
            export LANG=C.UTF-8
            export LC_ALL=C.UTF-8

            # 2. Prevent ambient environment pollution (azure-cli PYTHONPATH, PAM R_HOME, jemalloc LD_PRELOAD, dead VS Code askpass)
            unset PYTHONPATH
            unset LD_PRELOAD
            unset R_HOME
            unset GIT_ASKPASS VSCODE_GIT_IPC_HANDLE VSCODE_GIT_ASKPASS_NODE \
                  VSCODE_GIT_ASKPASS_MAIN VSCODE_GIT_ASKPASS_EXTRA_ARGS

            # 3. Shared libraries & project-local ODBC Driver 18 registration
            export LD_LIBRARY_PATH="${pkgs.lib.makeLibraryPath [
              pkgs.stdenv.cc.cc.lib
              pkgs.unixODBC
              pkgs.unixODBCDrivers.msodbcsql18
              pkgs.zlib
            ]}''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

            mkdir -p .odbc
            DRIVER_PATH=$(ls ${pkgs.unixODBCDrivers.msodbcsql18}/lib/libmsodbcsql*.so* 2>/dev/null | head -1)
            if [ -n "$DRIVER_PATH" ]; then
              cat > .odbc/odbcinst.ini <<EOF
[ODBC Driver 18 for SQL Server]
Description=Microsoft ODBC Driver 18 for SQL Server
Driver=$DRIVER_PATH
UsageCount=1
EOF
              export ODBCSYSINI="$(pwd)/.odbc"
              export ODBCINI="$(pwd)/.odbc/odbc.ini"
            fi

            # 4. Python .venv via uv (auto-rebuilds on Python bump + converges on every shell entry)
            export UV_LINK_MODE=copy
            NIX_PYV=$(${python}/bin/python -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")')
            if [ -d .venv ]; then
              VENV_PYV=$(.venv/bin/python -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")' 2>/dev/null || echo "unknown")
              if [ "$NIX_PYV" != "$VENV_PYV" ]; then
                echo "Python changed ($VENV_PYV -> $NIX_PYV); rebuilding .venv..."
                rm -rf .venv
              fi
            fi

            PY_PKGS=(
              'pandas>=2.0,<3.0'
              pyarrow
              duckdb
              pyodbc
              azure-identity
              keyring
              jupyterlab
              ipykernel
            )

            if [ ! -d .venv ]; then
              echo "Creating Python $NIX_PYV virtual environment..."
              uv venv .venv --python ${python}/bin/python
              source .venv/bin/activate
              uv pip install "''${PY_PKGS[@]}"
            else
              source .venv/bin/activate
              uv pip install --quiet "''${PY_PKGS[@]}" || \
                echo "WARNING: uv pip install failed; run: uv pip install \"''${PY_PKGS[*]}\""
            fi

            # 5. Wire Quarto & Typst to this flake's runtimes and fonts
            export QUARTO_R="${rWrapped}/bin/R"
            export QUARTO_PYTHON="$(pwd)/.venv/bin/python"
            export TYPST_FONT_PATHS="${pkgs.libertine}/share/fonts/opentype/public"

            # 6. Positron & VS Code Remote-SSH R wrapper (.nix-bin/R + .Renviron + .vscode/settings.json)
            NIX_TOOL_PATH="${pkgsStable.azure-cli}/bin:${pkgs.unixODBC}/bin:${pkgsQuarto.quarto}/bin:${pkgs.git}/bin:${pkgs.jq}/bin:${pkgs.curl}/bin"

            mkdir -p .nix-bin
            cat > .nix-bin/R <<EOF
#!/usr/bin/env bash
# Shell wrapper for R executable.
R_HOME_DIR="${rWithPkgs}/lib/R"
export PATH="$NIX_TOOL_PATH:\$PATH"
exec "${rWrapped}/bin/R" "\$@"
EOF
            chmod +x .nix-bin/R

            R_LIBS_SITE_VALUE=$(${rWrapped}/bin/R --vanilla -q --slave -e 'cat(Sys.getenv("R_LIBS_SITE"))')
            cat > .Renviron <<EOF
R_LIBS_SITE=''${R_LIBS_SITE_VALUE}
R_LIBS_USER=
PATH=$NIX_TOOL_PATH:''${PATH}
ODBCSYSINI=$(pwd)/.odbc
ODBCINI=$(pwd)/.odbc/odbc.ini
LANG=C.UTF-8
LC_ALL=C.UTF-8
LD_PRELOAD=
EOF

            if [ ! -f .vscode/settings.json ]; then
              mkdir -p .vscode
              cat > .vscode/settings.json <<EOF
{
  "positron.quarto.inlineOutput.enabled": true,
  "positron.r.interpreters.default": "$(pwd)/.nix-bin/R",
  "positron.r.interpreters.override": ["$(pwd)/.nix-bin/R"],
  "positron.r.interpreters.automaticDetection": false,
  "positron.r.interpreters.startupBehavior": "manual",
  "positron.r.kernel.env": {
    "LD_PRELOAD": "",
    "LANG": "C.UTF-8"
  },
  "r.rterm.linux": "$(pwd)/.nix-bin/R",
  "r.rpath.linux": "$(pwd)/.nix-bin/R",
  "r.alwaysUseActiveTerminal": false,
  "r.bracketedPaste": true,
  "r.sessionWatcher": true
}
EOF
            fi

            # 7. Project-specific Jupyter kernels (Python + R)
            mkdir -p ~/.local/share/jupyter/kernels/project-python .ipython-clean
            cat > ~/.local/share/jupyter/kernels/project-python/kernel.json <<EOF
{
  "argv": ["$(pwd)/.venv/bin/python", "-m", "ipykernel_launcher", "-f", "{connection_file}"],
  "display_name": "Python (Project)",
  "language": "python",
  "env": {
    "IPYTHONDIR": "$(pwd)/.ipython-clean",
    "PYTHONPATH": "",
    "LD_LIBRARY_PATH": "${pkgs.lib.makeLibraryPath [ pkgs.stdenv.cc.cc.lib pkgs.unixODBC pkgs.unixODBCDrivers.msodbcsql18 pkgs.zlib ]}"
  }
}
EOF

            mkdir -p ~/.local/share/jupyter/kernels/project-r
            cat > ~/.local/share/jupyter/kernels/project-r/kernel.json <<EOF
{
  "argv": ["${rWrapped}/bin/R", "--slave", "-e", "IRkernel::main()", "--args", "{connection_file}"],
  "display_name": "R (Project)",
  "language": "R",
  "env": {
    "R_HOME": "${rWithPkgs}/lib/R",
    "PATH": "$NIX_TOOL_PATH:$PATH",
    "ODBCSYSINI": "$(pwd)/.odbc",
    "ODBCINI": "$(pwd)/.odbc/odbc.ini",
    "LD_PRELOAD": "",
    "LANG": "C.UTF-8"
  }
}
EOF

            # 8. Optional project .env (gitignored)
            if [ -f .env ]; then
              set -o allexport
              . ./.env
              set +o allexport
            fi

            echo "Polyglot dev shell ready:"
            echo "  Python: $(python --version)"
            echo "  R:      $(R --version | head -1)"
            echo "  Quarto: $(quarto --version)"
            echo "  ODBC:   $(odbcinst -q -d 2>/dev/null | head -1 || echo 'not registered')"
          '';
        };

        formatter = pkgs.nixpkgs-fmt;
      });
}
