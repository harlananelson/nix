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
