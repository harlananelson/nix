{
  description = "Reproducible Playwright + Chromium automation with shared env across devShell, nix run apps, and flake checks";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, flake-utils }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = import nixpkgs { inherit system; };

        # Pin playwright-core and its matching Chromium build together from the same nixpkgs rev.
        # Version mismatch between playwright-core and browsers fails at browser launch, not install.
        playwrightCore = pkgs.playwright-driver;
        playwrightBrowsers = pkgs.playwright-driver.browsers;

        # NODE_PATH expects a directory whose children are module names.
        nodeModules = pkgs.linkFarm "playwright-node-modules" [
          { name = "playwright-core"; path = playwrightCore; }
        ];

        python = pkgs.python312.withPackages (ps: [ ps.pyyaml ]);

        runtimeDeps = [
          python
          pkgs.nodejs_22
          pkgs.git
          pkgs.jq
          pkgs.util-linux # flock for non-overlapping cron invocations
        ];

        # Shared by BOTH devShells.default and every `apps.*` wrapper so cron runs
        # and interactive sessions execute identically.
        playwrightEnv = ''
          export NODE_PATH="${nodeModules}''${NODE_PATH:+:$NODE_PATH}"
          export PLAYWRIGHT_BROWSERS_PATH="${playwrightBrowsers}"
          export PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1
          export PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS=1
        '';

        # Machine-local mutable state (browser profiles, logs, .env) stays outside the Nix store.
        stateEnv = ''
          export APP_STATE_DIR="''${APP_STATE_DIR:-$HOME/.local/state/my-automation}"
        '';

        mkPythonApp = { name, script, deps ? runtimeDeps }:
          let
            wrapped = pkgs.writeShellApplication {
              inherit name;
              runtimeInputs = deps;
              text = ''
                ${playwrightEnv}
                ${stateEnv}
                unset PYTHONPATH
                exec ${python}/bin/python3 "${self}/${script}" "$@"
              '';
            };
          in { type = "app"; program = "${wrapped}/bin/${name}"; };

        mkNodeApp = { name, script, deps ? runtimeDeps }:
          let
            wrapped = pkgs.writeShellApplication {
              inherit name;
              runtimeInputs = deps;
              text = ''
                ${playwrightEnv}
                ${stateEnv}
                exec ${pkgs.nodejs_22}/bin/node "${self}/${script}" "$@"
              '';
            };
          in { type = "app"; program = "${wrapped}/bin/${name}"; };
      in
      {
        apps = {
          run-driver = mkNodeApp { name = "run-driver"; script = "bin/driver.js"; };
          check-job = mkPythonApp { name = "check-job"; script = "bin/check.py"; };
          default = self.apps.${system}.run-driver;
        };

        devShells.default = pkgs.mkShell {
          name = "playwright-automation";

          packages = runtimeDeps ++ [
            python.pkgs.pytest
            pkgs.shellcheck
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
            export PYTHONDONTWRITEBYTECODE=1
            ${playwrightEnv}
            ${stateEnv}

            echo "Playwright automation shell ready:"
            echo "  playwright-core: ${playwrightCore.version or "pinned"}"
            echo "  browsers:        $PLAYWRIGHT_BROWSERS_PATH"
            echo "  state dir:       $APP_STATE_DIR"
          '';
        };

        # `nix flake check` runs unit tests inside a clean build sandbox
        checks.unit-tests = pkgs.runCommand "automation-unit-tests"
          { buildInputs = [ python python.pkgs.pytest ]; }
          ''
            cp -r ${self}/. src && chmod -R u+w src && cd src
            export PYTHONDONTWRITEBYTECODE=1
            if [ -d tests ]; then
              pytest tests/
            fi
            touch $out
          '';

        formatter = pkgs.nixpkgs-fmt;
      });
}
