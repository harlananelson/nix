# Tooling, Browser Automation, `tmux` & Editors in Nix

Beyond R and Python, Nix flakes excel at pinning fast-moving CLI tools, headless browsers, terminal multiplexers, and isolated editor setups.

---

## 1. Fast-Moving CLIs (Node/npm & Rolling Nix Inputs)

### Note on `npm` in Modern `nixpkgs`

`pkgs.nodePackages.npm` was removed from `nixpkgs`. `npm` ships bundled directly with `pkgs.nodejs_22` (or `pkgs.nodejs_20` / `pkgs.nodejs`).

### Pattern A: Project-Local npm Prefix (No Global Writes)

For rapidly updating Node CLIs (linters, coding agents, formatters) where you don't want to wait for nixpkgs bumps or pollute `~/.npm-global`:

```bash
export NPM_PREFIX="$PWD/.npm-packages"
export PATH="$NPM_PREFIX/bin:$NPM_PREFIX/node_modules/.bin:$PATH"

if [ ! -x "$NPM_PREFIX/bin/my-cli" ]; then
  mkdir -p "$NPM_PREFIX"
  npm install --prefix "$NPM_PREFIX" @scope/my-cli >/dev/null 2>&1
fi
```

Add `.npm-packages/` to `.gitignore`.

### Pattern B: Dedicated Rolling `nixpkgs` Input

When a fast-moving CLI *is* packaged in nixpkgs (for instance `claude-code` or `litellm`), give it its own flake input so you can update it independently without touching your Python/R/Quarto pins:

```nix
inputs = {
  nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  nixpkgs-cli.url = "github:NixOS/nixpkgs/nixos-unstable";
};
```

Update only that tool anytime with:

```bash
nix flake lock --update-input nixpkgs-cli
```

### Preserving User-Installed Native CLIs Without Shadowing Flake Tools

If you also keep native binaries in `~/.local/bin`, **append** (don't prepend) it to `PATH` so flake-managed tools like `gh`, `jq`, or `python` still win:

```bash
export PATH="$PATH:$HOME/.local/bin"
```

---

## 2. Reproducible Playwright + Chromium Automation

Playwright breaks notoriously when `playwright-core` (in an `npx` cache or `node_modules`) drifts out of sync with the installed Chromium revision — failing obscurely at browser launch rather than install time.

Nixpkgs ships both halves pinned together: `pkgs.playwright-driver` and `pkgs.playwright-driver.browsers`. Wire them up with `pkgs.linkFarm` so `require('playwright-core')` works cleanly via `NODE_PATH`:

```nix
let
  playwrightCore = pkgs.playwright-driver;
  playwrightBrowsers = pkgs.playwright-driver.browsers;

  # NODE_PATH expects a parent directory whose children are module names
  nodeModules = pkgs.linkFarm "playwright-node-modules" [
    { name = "playwright-core"; path = playwrightCore; }
  ];

  playwrightEnv = ''
    export NODE_PATH="${nodeModules}''${NODE_PATH:+:$NODE_PATH}"
    export PLAYWRIGHT_BROWSERS_PATH="${playwrightBrowsers}"
    export PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1
    export PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS=1
  '';
in {
  # Reuse `playwrightEnv` in both `devShells.default` and `apps.*`!
}
```

See the complete working template in [`templates/playwright-automation-apps/flake.nix`](../templates/playwright-automation-apps/flake.nix).

---

## 3. Preconfigured `tmux` Launchers & Protocol Alignment

### Packaging a Multi-Window `tmux` Launcher as a Flake Command

Use `pkgs.writeShellApplication` to turn a project's multi-pane `tmux` layout into a reproducible command available inside `nix develop` and via `nix run .#tmux`:

```nix
projectTmux = pkgs.writeShellApplication {
  name = "project-tmux";
  runtimeInputs = [ pkgs.tmux pkgs.git ];
  text = ''
    session="''${PROJECT_TMUX_SESSION:-workspace}"
    root="''${PROJECT_ROOT:-$PWD}"

    if tmux has-session -t "$session" 2>/dev/null; then
      exec tmux attach -t "$session"
    fi

    tmux new-session -d -s "$session" -c "$root" -n edit
    tmux new-window  -t "$session" -c "$root" -n logs
    tmux new-window  -t "$session" -c "$root" -n git
    tmux send-keys   -t "$session:git" 'git status -sb' C-m
    tmux select-window -t "$session:edit"
    exec tmux attach -t "$session"
  '';
};
```

### Gotcha: `tmux` Client/Server Protocol Mismatch Across Flakes

If you run a persistent `tmux` server started from `nixos-unstable` (e.g. `tmux 3.6a`) and enter another project pinned to an older release branch (e.g. `nixos-25.05` with `tmux 3.5a`), invoking `tmux` inside that shell fails with:

```text
server exited unexpectedly
```

**Fix:** Either omit `pkgs.tmux` from the older flake (letting it use the host/user `tmux`) or pin a small `nixpkgs-tmux` input whose `tmux` version matches your server.

---

## 4. Isolated Project Emacs Configuration

Avoid mutating `~/.emacs.d` when testing a project-specific Emacs setup (Emacs 29+):

```nix
packages = [ pkgs.emacs ];
shellHook = ''
  alias pe='emacs --init-directory="'"$PWD"'/.emacs.d"'
  alias pet='emacs -nw --init-directory="'"$PWD"'/.emacs.d"'
'';
```

---

## 5. Shell Script Quality & Docker CLI Workflows

For repos heavy on Bash automation or container testing:

```nix
packages = [
  pkgs.shellcheck
  pkgs.shfmt
  pkgs.docker         # CLI only; talks to the host Docker daemon
  pkgs.docker-compose
  pkgs.util-linux     # `flock` for preventing overlapping cron runs
];
```

Check scripts in CI or `nix flake check` with:

```bash
shellcheck *.sh scripts/*.sh
shfmt -d *.sh scripts/*.sh
```

---

## 6. Microsoft 365 Copilot Knowledge Packs (`copilot-pack`)

`copilot-pack` turns a project's committed documents (and optional EDW SQL) into split `.txt` knowledge files for a Microsoft 365 Copilot agent. The control file is `copilot/pack.yaml`. The CLI is a Python package with a git dependency, so install it in an isolated `uv` tool venv.

Copy [`templates/copilot-pack/`](../templates/copilot-pack/flake.nix) into a project (`nix flake init -t github:harlananelson/nix#copilot-pack`), or paste the install snippet from [Python, `uv`, Packaging & CUDA](python-and-uv.md#isolated-secondary-tool-venvs) into an existing flake. Keep the installer in a `let`-binding reused by `devShells.default` and `apps.*` so `nix develop` and `nix run .#pack` behave the same.

The field-guide repository itself has a root [`flake.nix`](../flake.nix) with that same installer. `nix develop` at the repo root puts `copilot-pack` on `PATH`. This repo does not ship a dummy `copilot/pack.yaml`; from the root, use `copilot-pack audit`, `copilot-pack --project ~/projects/<proj>`, or `nix run .#init` if you want to scaffold a pack here.

### Portable install (local clone wins)

```bash
export COPILOT_PACK_CLONE="${COPILOT_PACK_CLONE:-$HOME/projects/copilot-pack}"
export COPILOT_PACK_GIT="${COPILOT_PACK_GIT:-git+https://github.com/harlananelson/copilot-pack.git}"
```

Override `COPILOT_PACK_GIT` when the clone lives on another remote. `GIT_TERMINAL_PROMPT=0` keeps headless installs from hanging on credentials. Append `.venv-copilot-pack/bin` at the **end** of `PATH` so the project's own `python` still wins.

### Standard project layout

| Path | Tracked? | Role |
|---|---|---|
| `copilot/pack.yaml` | yes | Control file; starts with `extends: ?~/.config/copilot-pack/user.yaml` |
| `copilot/pack.local.example.yaml` | yes | Example for a machine-local override |
| `copilot/pack.local.yaml` | no | Machine-local override; may add PHI |
| `copilot/knowledge/` | no | Split knowledge files to upload |
| `copilot/_stage/` | no | Staging directory (`--keep-stage` leaves `manifest.json`) |
| `copilot/pack-report.txt` | no | Size report against Agent Builder caps |
| `copilot/<archive_stem>.txt` | no | Unsplit archive |

Add this block to the project's `.gitignore` (the template already ships it):

```gitignore
# copilot-pack: local override (may add PHI) and build output; built where used, never committed
copilot/pack.local.yaml
copilot/knowledge/
copilot/_stage/
copilot/pack-report.txt
copilot/<archive_stem>.txt
```

`copilot-pack` refuses to write when `pack.local.yaml` is present and those paths are not ignored. Keep identity details in `~/.config/copilot-pack/user.yaml`, outside every repository. Use fictional placeholders in tracked files.

### Calling the CLI

From the project root, inside `nix develop`:

```bash
copilot-pack init --name "Example Project Knowledge"   # scaffold; never overwrites
copilot-pack --dry-run                                 # stage and report sizes
copilot-pack                                           # write knowledge files and agent texts
copilot-pack --dry-run --keep-stage                    # leave _stage/ and _stage/manifest.json
copilot-pack --no-local                                # tracked, shareable pack (ignore pack.local.yaml)
copilot-pack --project ~/projects/<proj>
copilot-pack --config path/to/pack.yaml
copilot-pack --output-dir DIR
copilot-pack audit                                     # check repos; default ~/projects
```

The same commands are available without entering the shell:

```bash
nix run .#dry-run
nix run .#pack
nix run .#init -- --name "Example Project Knowledge"
nix run .#audit
```

[`scripts/nix-health-check.sh`](../scripts/nix-health-check.sh) reports whether `copilot-pack` is on `PATH` and whether the PHI-bearing paths are git-ignored whenever `copilot/pack.yaml` is present.
