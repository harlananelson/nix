# Flake Architecture & Pinning Patterns

This guide covers structural flake patterns that scale from a 50-line utility shell to multi-language production repositories.

---

## 1. Multi-System Boilerplate: `flake-utils` vs Zero-Dependency `genAttrs`

### Option A: `flake-utils` (most common)

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, flake-utils }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = import nixpkgs { inherit system; };
      in {
        devShells.default = pkgs.mkShell {
          packages = [ pkgs.git pkgs.jq ];
        };
      });
}
```

### Option B: Zero extra inputs with `nixpkgs.lib.genAttrs`

If you want to avoid pulling `flake-utils` into `flake.lock`:

```nix
{
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin" ];
      forAll = f: nixpkgs.lib.genAttrs systems (s: f nixpkgs.legacyPackages.${s});
    in {
      devShells = forAll (pkgs: {
        default = pkgs.mkShell {
          packages = [
            pkgs.tmux
            pkgs.jq
          ] ++ pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux [
            pkgs.procps # `watch`, etc.
          ];
        };
      });
    };
}
```

> **Note:** Use `pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux [ ... ]` for Linux-only tools so macOS evaluations stay clean.

---

## 2. Surgical Multi-Input Pinning

Real-world flakes rarely survive on a single floating `nixpkgs` input. A clean multi-input layout separates fast-moving tools from stability-sensitive stacks:

```nix
inputs = {
  # 1. Primary rolling package set
  nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  # 2. Stable branch for CLIs that frequently break on unstable (e.g. azure-cli)
  nixpkgs-stable.url = "github:NixOS/nixpkgs/nixos-24.11";

  # 3. Exact commit SHA for a known-good package experiencing an upstream regression
  #    (e.g. a Quarto/Pandoc mismatch or broken R native build)
  nixpkgs-quarto.url = "github:NixOS/nixpkgs/<known-good-commit-sha>";

  # 4. Separate rolling input for a fast-moving CLI so you can run
  #    `nix flake lock --update-input nixpkgs-cli` without moving Python/R/Quarto
  nixpkgs-cli.url = "github:NixOS/nixpkgs/nixos-unstable";

  flake-utils.url = "github:numtide/flake-utils";
};
```

### Why this pays off

- **Targeted updates:** `nix flake lock --update-input nixpkgs-cli` bumps a single tool without triggering a 20-minute rebuild of R/Python closures.
- **Regression isolation:** When `nixos-unstable` temporarily breaks `azure-cli`, `quarto`, or an R C++ dependency, only the affected package comes from a pinned input.
- **Client/server protocol alignment:** Long-running daemons like `tmux` reject connections when a client from an older `nixpkgs` (e.g., `tmux 3.5a`) talks to a newer server (`tmux 3.6a`), dying with `"server exited unexpectedly"`. A dedicated `nixpkgs-tmux` input lets an older-branch flake match the host's running `tmux` version.

> **Caution when mixing nixpkgs revisions:** If you put libraries from a newer `nixpkgs` into `LD_LIBRARY_PATH`, binaries built from an older pinned `nixpkgs` can fail with `libm.so.6: version GLIBC_X.YY not found`. See [Cross-Revision glibc Isolation](r-and-positron.md#7-cross-revision-glibc-isolation-when-mixing-nixpkgs-pins) for the clean wrapper fix.

---

## 3. Least-Privilege Unfree Allowlisting

Prefer `allowUnfreePredicate` over blanket `config.allowUnfree = true` when you only need one or two proprietary packages:

```nix
pkgs = import nixpkgs {
  inherit system;
  config.allowUnfreePredicate = pkg:
    builtins.elem (nixpkgs.lib.getName pkg) [
      "databricks-cli"
      "msodbcsql18"
      "claude-code"
    ];
};
```

This documents *why* unfree packages are enabled and prevents accidental unfree dependencies from slipping in silently.

---

## 4. Zero-Drift `devShells` + `apps` + `checks` + `formatter`

A common operational failure mode is **interactive-vs-cron drift**: a script works when you run it inside `nix develop`, then fails at 08:00 under `cron` or CI because environment variables or `PATH` entries differ.

The fix is to define shared environment fragments once and wire them into both `devShells.default` and every `pkgs.writeShellApplication` `apps.*` entry:

```nix
let
  runtimeDeps = [ python pkgs.nodejs_22 pkgs.git pkgs.jq pkgs.util-linux ];

  sharedEnv = ''
    export APP_STATE_DIR="''${APP_STATE_DIR:-$HOME/.local/state/my-app}"
    export PYTHONDONTWRITEBYTECODE=1
  '';

  mkApp = { name, script, deps ? runtimeDeps }:
    let
      wrapped = pkgs.writeShellApplication {
        inherit name;
        runtimeInputs = deps;
        text = ''
          ${sharedEnv}
          exec ${python}/bin/python3 "${self}/${script}" "$@"
        '';
      };
    in { type = "app"; program = "${wrapped}/bin/${name}"; };
in {
  apps = {
    run = mkApp { name = "my-app-run"; script = "bin/run.py"; };
    default = self.apps.${system}.run;
  };

  devShells.default = pkgs.mkShell {
    packages = runtimeDeps ++ [ python.pkgs.pytest ];
    shellHook = ''
      ${sharedEnv}
    '';
  };

  # `nix flake check` runs your test suite reproducibly in the sandbox
  checks.unit-tests = pkgs.runCommand "my-app-tests"
    { buildInputs = [ python python.pkgs.pytest ]; }
    ''
      cp -r ${self}/. src && chmod -R u+w src && cd src
      export PYTHONDONTWRITEBYTECODE=1
      pytest tests/
      touch $out
    '';

  formatter = pkgs.nixpkgs-fmt;
}
```

### Handling mutable state under `nix run`

Remember that `${self}` is copied into the **read-only** Nix store. If a `nix run` app needs to write logs, caches, or act on the caller's working directory:

- Resolve the project root at runtime from `$PWD` (e.g. `export MY_PROJECT="${MY_PROJECT:-$PWD}"`), not at Nix evaluation time.
- Keep mutable state outside the store (e.g. `~/.local/state/<app>`, `~/.cache/<app>`, or `$PWD`).
- For tools that must execute scripts inside a mutable checkout, make the `nix run` app a thin wrapper that checks `$MY_APP_REPO` (defaulting to `$HOME/projects/my-app`) and `exec`s into it.

---

## 5. Sharing One Environment Between `flake.nix` and `shell.nix`

If collaborators or CI tools still use legacy `nix-shell`, put the package set and `mkShell` in `shell.nix`, expose reusable derivations via `passthru`, and import it from `flake.nix`:

```nix
# shell.nix
{ pkgs ? import <nixpkgs> { }
, extraRPackages ? [ ]
, extraPackages ? [ ]
}:
let
  rPkgs = pkgs.rPackages.override {
    overrides = { /* ... */ };
  };
  rEnv = pkgs.rWrapper.override {
    packages = (with rPkgs; [ tidyverse testthat ]) ++ extraRPackages;
  };
in
pkgs.mkShell {
  passthru = { inherit rPkgs; };
  packages = [ rEnv pkgs.git ] ++ extraPackages;
}
```

```nix
# flake.nix (excerpt)
let
  rPkgs = (import ./shell.nix { inherit pkgs; }).rPkgs;
  myPkg = rPkgs.buildRPackage {
    pname = "my-r-pkg";
    version = "0.1.0";
    src = ./.;
    propagatedBuildInputs = with rPkgs; [ cli rlang ];
  };
in {
  packages.default = myPkg;
  devShells.default = import ./shell.nix {
    inherit pkgs;
    extraRPackages = [ myPkg ];
  };
}
```

Both `nix develop` and `nix-shell` stay 100% in sync from a single source of truth.

---

## 6. Portable Sibling Repositories (Avoid Hardcoded `path:` Inputs)

Hardcoding a local sibling checkout as a flake input (`other.url = "path:/home/alice/projects/other"`) breaks on every other machine where that checkout is absent or at a different path.

Use one of these portable patterns instead:

1. **Public GitHub input:** `other.url = "github:org/repo";`
2. **Local-clone-wins + remote fallback (Python `uv`):**
   ```bash
   if [ -d "$HOME/projects/my-tool" ]; then
     uv pip install --quiet -e "$HOME/projects/my-tool" \
       || echo "WARNING: local my-tool install failed."
   else
     GIT_TERMINAL_PROMPT=0 uv pip install --quiet \
       "my-tool @ git+https://github.com/org/my-tool.git" 2>/dev/null \
       || echo "NOTE: my-tool not installed (no local clone and no remote access)."
   fi
   ```
   `GIT_TERMINAL_PROMPT=0` prevents `git` from hanging indefinitely waiting for credentials on headless machines.
3. **Conditional shell wrapper function:**
   ```bash
   if [ -d "$HOME/projects/my-tool" ]; then
     my-tool() { PYTHONPATH="$HOME/projects/my-tool" ${pythonWithPkgs}/bin/python -m my_tool "$@"; }
     export -f my-tool
   fi
   ```
   > **Shell gotcha:** Always reference `$HOME` (an exported env var) inside an `export -f` function body — never an unexported local variable, because Bash exports the function definition to subshells without closing over unexported variables.
4. **Local-clone-wins + Nix-pinned fallback (`writeShellScriptBin`):**
   ```nix
   myTool = pkgs.writeShellScriptBin "my-tool" ''
     src="${myToolSrc}" # pkgs.fetchFromGitHub { ... }
     clone="''${MY_TOOL_CLONE:-$HOME/projects/my-tool}"
     if [ -f "$clone/my_tool/__init__.py" ]; then src="$clone"; fi
     PYTHONPATH="$src''${PYTHONPATH:+:$PYTHONPATH}" \
       exec ${toolPython}/bin/python -m my_tool "$@"
   '';
   ```

---

## 7. Nesting & Chaining Flakes Cleanly

When a helper script inside Project A's dev shell invokes Project B's `nix develop` shell, Project A's exported variables (`QUARTO_R`, `QUARTO_PYTHON`, `LD_LIBRARY_PATH`, `ODBCSYSINI`, `PYTHONPATH`, `VIRTUAL_ENV`) can corrupt Project B.

Strip them explicitly with `env -u` before handing off:

```nix
otherTool = pkgs.writeShellScriptBin "other-tool" ''
  export TARGET_PROJECT="''${TARGET_PROJECT:-$PWD}"
  repo="''${OTHER_TOOL_REPO:-$HOME/projects/other-tool}"
  exec env \
    -u QUARTO_R -u QUARTO_PYTHON \
    -u LD_LIBRARY_PATH -u ODBCSYSINI -u ODBCINI \
    -u PYTHONPATH -u VIRTUAL_ENV \
    bash "$repo/bin/start.sh" "$@"
'';
```

---

## 8. `direnv` + `nix-direnv` and `--pure` Shells

### Automatic activation with `.envrc`

Install `direnv` and `nix-direnv` in your user profile or workspace flake, then add a one-line `.envrc` to any flake directory:

```bash
# .envrc
use flake
```

Use `use flake --impure` only when the flake reads ambient environment variables or host-specific paths at evaluation time (generally avoid `--impure` in shared repos).

### Making `nix develop --pure` actually work

Under `nix develop --pure`, standard host utilities disappear from `PATH`. If your scripts or CI must pass under `--pure`, explicitly include:

```nix
packages = [
  # ... your project tools ...
  pkgs.bashInteractive
  pkgs.coreutils
  pkgs.gnugrep
  pkgs.gnused
  pkgs.which
  pkgs.procps
  pkgs.inetutils # hostname
];
```

### Safe `.env` auto-loading in `shellHook`

```bash
if [ -f .env ]; then
  set -o allexport
  # shellcheck disable=SC1091
  . ./.env
  set +o allexport
  echo "Loaded .env"
fi
```

Never commit `.env`; commit `.env.example` with placeholders instead.

---

## 9. Flake Templates (`templates.<name>`)

A library flake can expose starter trees as top-level `templates` (not per-system). Each entry needs a `path` and a `description`; `welcomeText` is optional. `templates.default` is what `nix flake init -t <flake>` copies when no `#name` is given:

```nix
outputs = { self, nixpkgs, flake-utils }:
  (flake-utils.lib.eachDefaultSystem (system: { /* apps, devShells, ... */ }))
  // {
    templates = {
      default = self.templates.general-dev-shell;
      copilot-pack = {
        path = ./templates/copilot-pack;
        description = "Isolated uv install of copilot-pack with PHI-safe gitignore";
      };
    };
  };
```

```bash
nix flake init -t github:harlananelson/nix#copilot-pack
nix flake show github:harlananelson/nix
```
