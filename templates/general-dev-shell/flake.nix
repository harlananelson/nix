{
  description = "General-purpose multi-language workspace dev shell with tmux helper, direnv, and project-local npm prefix";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, flake-utils }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = import nixpkgs { inherit system; };

        # Reusable tmux session launcher available as `ws-tmux` inside the shell or via `nix run .#tmux`
        wsTmux = pkgs.writeShellApplication {
          name = "ws-tmux";
          runtimeInputs = [ pkgs.tmux pkgs.git ];
          text = ''
            session="''${WS_TMUX_SESSION:-workspace}"
            root="''${WS_ROOT:-$PWD}"

            if tmux has-session -t "$session" 2>/dev/null; then
              exec tmux attach -t "$session"
            fi

            tmux new-session -d -s "$session" -c "$root" -n edit
            tmux new-window  -t "$session" -c "$root" -n shell
            tmux new-window  -t "$session" -c "$root" -n git
            tmux send-keys   -t "$session:git" 'git status -sb' C-m
            tmux select-window -t "$session:edit"
            exec tmux attach -t "$session"
          '';
        };
      in
      {
        apps.tmux = {
          type = "app";
          program = "${wsTmux}/bin/ws-tmux";
        };

        devShells.default = pkgs.mkShell {
          name = "general-workspace";

          packages = [
            # Runtimes (npm ships bundled with nodejs_22)
            pkgs.python312
            pkgs.uv
            pkgs.nodejs_22

            # VCS & GitHub
            pkgs.git
            pkgs.git-lfs
            pkgs.gh

            # Terminal & modern CLI utilities
            wsTmux
            pkgs.tmux
            pkgs.neovim
            pkgs.ripgrep
            pkgs.fd
            pkgs.fzf
            pkgs.bat
            pkgs.eza
            pkgs.tree

            # HTTP / structured data / linting
            pkgs.curl
            pkgs.jq
            pkgs.yq-go
            pkgs.httpie
            pkgs.shellcheck
            pkgs.shfmt

            # Environment helpers
            pkgs.direnv
            pkgs.nix-direnv
          ];

          LD_LIBRARY_PATH = pkgs.lib.makeLibraryPath [
            pkgs.stdenv.cc.cc.lib
            pkgs.zlib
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

            # Strip stale VS Code / Positron Remote-SSH git askpass handles
            unset GIT_ASKPASS VSCODE_GIT_IPC_HANDLE VSCODE_GIT_ASKPASS_NODE \
                  VSCODE_GIT_ASKPASS_MAIN VSCODE_GIT_ASKPASS_EXTRA_ARGS

            # Project-local npm prefix (no global writes; add .npm-packages/ to .gitignore)
            export NPM_PREFIX="$PWD/.npm-packages"
            export PATH="$NPM_PREFIX/bin:$NPM_PREFIX/node_modules/.bin:$PATH"

            # Append ~/.local/bin at the END so natively installed CLIs stay reachable
            # without shadowing flake-managed packages (gh, jq, python, etc.)
            export PATH="$PATH:$HOME/.local/bin"

            if [ -f .env ]; then
              set -o allexport
              . ./.env
              set +o allexport
              echo "Loaded .env"
            fi

            echo "Workspace shell ready:"
            echo "  Python: $(python3 --version)"
            echo "  Node:   $(node --version) (npm $(npm --version))"
            echo "  tmux:   $(tmux -V)  (run 'ws-tmux' to start/attach session)"
          '';
        };

        formatter = pkgs.nixpkgs-fmt;
      });
}
