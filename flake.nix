{
  description = "Nix Flakes Field Guide: copilot-pack CLI, shared apps, and flake templates";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, flake-utils }:
    (flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = import nixpkgs { inherit system; };
        python = pkgs.python312;

        runtimeDeps = [
          python
          pkgs.uv
          pkgs.git
          pkgs.jq
          pkgs.yq-go
        ];

        # Shared by BOTH devShells.default and every `apps.*` wrapper so cron/CI
        # runs and interactive sessions install and invoke copilot-pack identically.
        # Mutable project state stays in $PWD (or $COPILOT_PACK_PROJECT), never in the Nix store.
        copilotPackEnv = ''
          unset PYTHONPATH
          export UV_LINK_MODE=copy
          export COPILOT_PACK_PROJECT="''${COPILOT_PACK_PROJECT:-$PWD}"
          export COPILOT_PACK_CLONE="''${COPILOT_PACK_CLONE:-$HOME/projects/copilot-pack}"
          export COPILOT_PACK_GIT="''${COPILOT_PACK_GIT:-git+https://github.com/harlananelson/copilot-pack.git}"
        '';

        # Isolated secondary venv: keeps copilot-pack off any project .venv.
        # Local clone wins; otherwise a non-interactive git install. Failure is non-fatal
        # so the rest of the shell still comes up.
        ensureCopilotPack = ''
          _cp_root="''${COPILOT_PACK_PROJECT:-$PWD}"
          _cp_venv="$_cp_root/.venv-copilot-pack"
          _cp_clone="''${COPILOT_PACK_CLONE:-$HOME/projects/copilot-pack}"
          _cp_git="''${COPILOT_PACK_GIT:-git+https://github.com/harlananelson/copilot-pack.git}"

          if [ ! -x "$_cp_venv/bin/python" ]; then
            uv venv --quiet "$_cp_venv" --python ${python}/bin/python \
              || echo "NOTE: could not create $_cp_venv"
          fi

          if [ -x "$_cp_venv/bin/python" ]; then
            if [ -f "$_cp_clone/pyproject.toml" ]; then
              VIRTUAL_ENV="$_cp_venv" uv pip install --quiet -e "$_cp_clone" \
                || echo "WARNING: local copilot-pack install failed."
            elif [ ! -x "$_cp_venv/bin/copilot-pack" ]; then
              GIT_TERMINAL_PROMPT=0 VIRTUAL_ENV="$_cp_venv" uv pip install --quiet \
                "copilot-pack @ $_cp_git" \
                || echo "NOTE: copilot-pack not installed (no local clone and no remote access)."
            fi
          fi

          if [ -x "$_cp_venv/bin/copilot-pack" ]; then
            export PATH="$PATH:$_cp_venv/bin"
          fi
          unset _cp_root _cp_venv _cp_clone _cp_git
        '';

        mkPackApp = { name, args }:
          let
            wrapped = pkgs.writeShellApplication {
              inherit name;
              runtimeInputs = runtimeDeps;
              text = ''
                ${copilotPackEnv}
                ${ensureCopilotPack}
                if ! command -v copilot-pack >/dev/null 2>&1; then
                  echo "ERROR: copilot-pack is not installed. Clone it to $COPILOT_PACK_CLONE or set $COPILOT_PACK_GIT." >&2
                  exit 1
                fi
                exec copilot-pack ${args} "$@"
              '';
            };
          in
          { type = "app"; program = "${wrapped}/bin/${name}"; };
      in
      {
        apps = {
          pack = mkPackApp { name = "copilot-pack-run"; args = ""; };
          dry-run = mkPackApp { name = "copilot-pack-dry-run"; args = "--dry-run"; };
          init = mkPackApp { name = "copilot-pack-init"; args = "init"; };
          audit = mkPackApp { name = "copilot-pack-audit"; args = "audit"; };
          default = self.apps.${system}.pack;
        };

        devShells.default = pkgs.mkShell {
          name = "nix-field-guide";

          packages = runtimeDeps ++ [
            pkgs.ripgrep
            pkgs.shellcheck
            pkgs.nixpkgs-fmt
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
            unset GIT_ASKPASS VSCODE_GIT_IPC_HANDLE VSCODE_GIT_ASKPASS_NODE \
                  VSCODE_GIT_ASKPASS_MAIN VSCODE_GIT_ASKPASS_EXTRA_ARGS

            ${copilotPackEnv}
            ${ensureCopilotPack}

            # PHI-safe by default: warn when a local override is present and outputs are not ignored.
            if [ -f copilot/pack.local.yaml ] && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
              for _cp_out in copilot/pack.local.yaml copilot/knowledge/.keep copilot/_stage/.keep copilot/pack-report.txt; do
                if ! git check-ignore -q "$_cp_out" 2>/dev/null; then
                  echo "WARNING: $_cp_out is not git-ignored. Add the copilot-pack ignore block before packing."
                fi
              done
              unset _cp_out
            fi

            echo "Nix field-guide shell ready:"
            if command -v copilot-pack >/dev/null 2>&1; then
              echo "  copilot-pack: $(copilot-pack --version 2>/dev/null || echo installed)"
            else
              echo "  copilot-pack: not installed (clone to $COPILOT_PACK_CLONE or set $COPILOT_PACK_GIT)"
            fi
            if [ -f copilot/pack.yaml ]; then
              echo "  Dry run:  copilot-pack --dry-run"
              echo "  Pack:     copilot-pack"
              echo "  Init:     copilot-pack init --name \"Example Project Knowledge\""
              echo "  Audit:    copilot-pack audit"
            else
              echo "  This repo has no copilot/pack.yaml (field guide, not a knowledge pack)."
              echo "  Audit:    copilot-pack audit"
              echo "  Other:    copilot-pack --project ~/projects/<proj>"
              echo "  Scaffold: copilot-pack init --name \"Nix Flakes Field Guide\""
            fi
          '';
        };

        formatter = pkgs.nixpkgs-fmt;
      }))
    // {
      # Top-level (not per-system) so `nix flake init -t github:harlananelson/nix#copilot-pack` works.
      templates = {
        default = self.templates.general-dev-shell;

        copilot-pack = {
          path = ./templates/copilot-pack;
          description = "Isolated uv install of copilot-pack, shared devShell/apps wrappers, pack.yaml layout, and PHI-safe gitignore";
          welcomeText = ''
            # copilot-pack

            From the project root:

            ```bash
            nix develop
            copilot-pack --dry-run
            copilot-pack
            # or: nix run .#dry-run / nix run .#pack / nix run .#init / nix run .#audit
            ```

            Keep identity details in ~/.config/copilot-pack/user.yaml.
            Copy copilot/pack.local.example.yaml to copilot/pack.local.yaml only on a machine approved for PHI.
          '';
        };

        general-dev-shell = {
          path = ./templates/general-dev-shell;
          description = "Everyday workspace shell (ripgrep, fd, fzf, jq, yq-go, gh, tmux helper, direnv, project-local npm prefix)";
        };

        playwright-automation-apps = {
          path = ./templates/playwright-automation-apps;
          description = "Pinned Playwright + Chromium via linkFarm, shared env across devShells and writeShellApplication apps";
        };

        polyglot-r-python-positron = {
          path = ./templates/polyglot-r-python-positron;
          description = "Full R (rWrapper) + Python (uv .venv) + Positron/VS Code Remote-SSH + Jupyter + Quarto/Typst + ODBC Driver 18 + Azure CLI";
        };

        python-cli-packaging = {
          path = ./templates/python-cli-packaging;
          description = "Packaging a pyproject.toml CLI with buildPythonApplication + makeWrapperArgs and a uv editable devShell";
        };

        python-uv-data = {
          path = ./templates/python-uv-data;
          description = "Lean Python + uv with version-drift self-healing, native wheel LD_LIBRARY_PATH, .env loader, and optional CUDA stubs";
        };

        quarto-typst-docs = {
          path = ./templates/quarto-typst-docs;
          description = "Document authoring with pinned Quarto, Typst + Nix fonts, minimal texlive.combine, Pandoc, and CLI tools";
        };

        r-package-dev = {
          path = ./templates/r-package-dev;
          description = "R package development with buildRPackage, rPackages.override fixpoint example, and packages.default";
        };
      };
    };
}
