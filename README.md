# Nix Flakes Field Guide & Template Library

A practical, battle-tested reference for building reproducible development environments, applications, and data science workflows with **Nix flakes** on Linux (and macOS).

Everything in this repository is distilled from real-world, production-tested flakes across polyglot R/Python analytics, Quarto/Typst publishing, SQL Server & cloud CLIs, Positron & VS Code Remote-SSH setups, headless Playwright automation, and enterprise Linux servers.

---

## Repository Map

### Printable PDF Reference (`reference/`)

- [**Nix Flakes Field Guide (PDF)**](reference/nix-flakes-field-guide.pdf) — Complete standalone printable handbook compiled from all topic guides and templates ([Quarto Typst source](reference/nix-flakes-field-guide.qmd)).

### Topic Guides (`docs/`)

| Guide | What It Covers |
|---|---|
| [Flake Architecture & Pinning Patterns](docs/flake-patterns.md) | Multi-input surgical pinning, least-privilege `allowUnfreePredicate`, `packages`/`apps`/`checks`/`formatter`, shared `shell.nix`, portable sibling repos, nested-flake env hygiene, `direnv`, `--pure` |
| [R, Positron & VS Code Remote-SSH](docs/r-and-positron.md) | `rWrapper` vs `renv`, `rPackages.override` fixpoint overrides, CRAN Archive & C-linker patches, targeted `meta.broken = false`, `buildRPackage`, full Positron + VS Code + Jupyter Remote-SSH setup, cross-rev glibc wrapper, `shinytest2` + Chromium |
| [Python, `uv`, Packaging & CUDA](docs/python-and-uv.md) | Declarative `withPackages` vs hybrid `uv` `.venv`, namespace-collision fixes, version-drift auto-rebuild, idempotent Bash-array convergence, `unset PYTHONPATH`, `PATH` ordering, `buildPythonApplication` + `makeWrapperArgs`, `.cuda-stubs/` without glibc clashes |
| [Quarto, Typst & LaTeX](docs/quarto-typst-latex.md) | Wiring `QUARTO_R` & `QUARTO_PYTHON`, surgical Quarto pinning for Pandoc regressions, clearing stale `.quarto/` caches, Typst Nix fonts (`TYPST_FONT_PATHS`), minimal `texlive.combine` |
| [Databases, Cloud CLIs & Enterprise TLS](docs/databases-cloud-and-tls.md) | SQL Server ODBC Driver 18 (`unixODBCDrivers.msodbcsql18`), project-local vs zero-file ODBC, headless Azure CLI / Entra ID MFA, local PySpark & Databricks Connect, Kubernetes/OpenShift, private/corporate CA TLS bundles |
| [Tooling, Automation & Editors](docs/tooling-and-automation.md) | Project-local npm prefixes (`nodejs_22` bundles `npm`), pinned Playwright + Chromium via `linkFarm`, preconfigured `tmux` apps & protocol-version pinning, isolated Emacs (`--init-directory`), Docker CLI & shell linting, `copilot-pack` knowledge packs |
| [Linux Server Ops & Troubleshooting](docs/troubleshooting-and-ops.md) | Fixing `"I have no name!"` without `LD_PRELOAD`, dead Remote-SSH git askpass sockets, PAM `R_HOME` / `LD_PRELOAD` overrides, `C.UTF-8` locales, recovering a bind-mounted `/nix` store after OS rebuilds, quick-reference troubleshooting table |

### Ready-to-Use Templates (`templates/`)

| Template | Use Case |
|---|---|
| [`polyglot-r-python-positron`](templates/polyglot-r-python-positron/flake.nix) | Full R (`rWrapper`) + Python (`uv` `.venv`) + Positron/VS Code Remote-SSH + Jupyter + Quarto/Typst + ODBC Driver 18 + Azure CLI (multi-pin) |
| [`python-uv-data`](templates/python-uv-data/flake.nix) | Lean Python + `uv` with version-drift self-healing, native wheel `LD_LIBRARY_PATH`, `.env` loader, and optional `.cuda-stubs/` GPU hook |
| [`r-package-dev`](templates/r-package-dev/flake.nix) | R package development with `buildRPackage`, `rPackages.override` fixpoint example, `devtools`/`roxygen2`/`testthat`, and `packages.default` |
| [`quarto-typst-docs`](templates/quarto-typst-docs/flake.nix) | Document authoring with pinned Quarto, Typst + Nix fonts, minimal `texlive.combine`, Pandoc, and CLI tools |
| [`playwright-automation-apps`](templates/playwright-automation-apps/flake.nix) | Pinned Playwright + Chromium via `linkFarm`, shared env across `devShells` and `writeShellApplication` `apps.*`, `checks.*`, and `formatter` |
| [`python-cli-packaging`](templates/python-cli-packaging/flake.nix) | Packaging a `pyproject.toml` CLI with `buildPythonApplication` + `makeWrapperArgs` for external binaries + `uv` editable `devShell` |
| [`general-dev-shell`](templates/general-dev-shell/flake.nix) | Everyday workspace shell (`ripgrep`, `fd`, `fzf`, `jq`, `yq-go`, `gh`, `tmux` session helper, `direnv`, project-local npm prefix) |
| [`copilot-pack`](templates/copilot-pack/flake.nix) | Isolated `uv` install of `copilot-pack`, shared `devShell`/`apps.*` wrappers, standard `copilot/pack.yaml` layout, and PHI-safe gitignore |

Scaffold any of these from the root flake:

```bash
nix flake init -t github:harlananelson/nix#copilot-pack
nix flake init -t github:harlananelson/nix#general-dev-shell
# `templates.default` is `general-dev-shell`
nix flake init -t github:harlananelson/nix
```

### Operational Scripts (`scripts/`)

| Script | Purpose |
|---|---|
| [`scripts/nix-health-check.sh`](scripts/nix-health-check.sh) | Diagnostics for Nix daemon, identity/locale, `PYTHONPATH`/`LD_PRELOAD`/`R_HOME` hazards, ODBC Driver 18, Positron `.nix-bin/R` & `.Renviron`, `QUARTO_R`/`QUARTO_PYTHON`, TLS CA bundle, keyring, and `copilot-pack` gitignore/PATH checks |
| [`scripts/restore-nix-bind-mount.sh`](scripts/restore-nix-bind-mount.sh) | Re-attaches a persistent `/nix` store (bind mount, `/etc/fstab`, systemd units, `nixbld` users, `nix.conf`, `PATH`) after an OS root-filesystem rebuild |
| [`scripts/scan-secrets.sh`](scripts/scan-secrets.sh) | Git-aware scanner for leaked hostnames, tokens, and custom private patterns before pushing to a public repo |

---

## Core Design Principles

1. **Pin surgically, not monolithically.** Follow `nixpkgs-unstable` for everyday tools, pull fragile CLIs (like `azure-cli`) from a stable branch, and pin specific commits for packages with upstream regressions (like Quarto/Pandoc or R `V8`) or client/server protocol constraints (like `tmux`).
2. **Keep Nix pure for system/R/binary deps; pair with `uv` for fast-moving Python ecosystems.** Declarative `python3.withPackages` is ideal for small, stable CLIs and `apps.*`; `pkgs.uv` + auto-healing `.venv` excels when you need PyPI wheels, editable sibling packages, or version pins not in nixpkgs.
3. **Always guard against host & nixpkgs environment leakage.** `unset PYTHONPATH`, `unset LD_PRELOAD`, `unset R_HOME`, and stripping `VSCODE_GIT_*` / `GIT_ASKPASS` eliminate the most baffling cross-environment failures.
4. **Never use `LD_PRELOAD` with nixpkgs `nss_wrapper` on non-NixOS Linux.** Its newer glibc breaks host binaries launched from your shell. Use a lightweight `whoami` + `USER`/`PS1` shim when NSS cannot resolve your UID.
5. **Share one environment definition between interactive shells and automation.** Put `env` fragments into a `let`-binding reused by both `devShells.default` and `pkgs.writeShellApplication` `apps.*` so cron/CI runs match interactive sessions byte-for-byte.
6. **Commit `flake.lock` for reproducibility — and design gracefully when you cannot.** Keep generated files (`.venv/`, `.odbc/`, `.nix-bin/`, `.Renviron`, `.env`, `copilot/knowledge/`, `copilot/pack.local.yaml`) out of git and regenerate them idempotently in `shellHook`.

---

## Quick Start

This repository has a root [`flake.nix`](flake.nix) (and committed `flake.lock`) so `nix develop` and `nix run` work from the checkout itself. The same isolated `.venv-copilot-pack` installer as [`templates/copilot-pack/`](templates/copilot-pack/flake.nix) puts `copilot-pack` on `PATH`.

This field guide does **not** ship a dummy `copilot/pack.yaml`. From the repo root you can still install the CLI, audit other projects, pack another tree with `--project`, or scaffold a pack here with `init` if you want one:

```bash
# Enter this repository's development shell (installs copilot-pack into .venv-copilot-pack)
nix develop

# copilot-pack from the repo root, without packing this field guide
copilot-pack audit
copilot-pack --project ~/projects/<proj> --dry-run
nix run .#audit
nix run .#init -- --name "Nix Flakes Field Guide"   # optional scaffold; never overwrites

# Enter a project's development shell
nix develop

# Enter a strict, clean-environment shell (verifies no ambient host deps)
nix develop --pure

# Run a flake app from anywhere
nix run .#dry-run
nix run .#pack
nix run .#my-app -- --help

# Run flake checks (tests, linters, package builds)
nix flake check

# Update a single pinned input without moving everything else
nix flake lock --update-input nixpkgs-cli

# Auto-activate on `cd` with direnv + nix-direnv
echo "use flake" > .envrc && direnv allow
```

Override the installer with `COPILOT_PACK_CLONE` (default `$HOME/projects/copilot-pack`) or `COPILOT_PACK_GIT`. `.venv-copilot-pack/` is git-ignored.
