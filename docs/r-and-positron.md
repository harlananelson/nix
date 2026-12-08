# R, Positron, VS Code Remote-SSH & Jupyter in Nix

This guide covers declarative R environments in Nix, overriding and fixing CRAN packages cleanly, packaging your own R libraries, and configuring **Positron**, **VS Code Remote-SSH**, and **Jupyter** without fighting system R installations.

---

## 1. Declarative `rWrapper.override` vs Bare `pkgs.R` + `renv`

Choose the model that fits the project:

| Pattern | Best For | Trade-off |
|---|---|---|
| `pkgs.rWrapper.override { packages = with pkgs.rPackages; [ ... ]; }` | Reproducible analytics, `targets` pipelines, Quarto reports, Shiny apps, team repos | 100% declarative & cached; packages not in nixpkgs require a `buildRPackage` override |
| Bare `pkgs.R` + C build headers (`pkg-config`, `openssl`, `libxml2`, `libssh2`, `zlib`, `libuv`, `icu`, `curl`, `harfbuzz`, `fribidi`, `freetype`, `libpng`, `libjpeg`, `libtiff`, `cmake`, `ninja`) | Maintaining an `renv.lock` (e.g. Rhino apps) or compiling bleeding-edge CRAN/GitHub packages into `R_LIBS_USER` | Fast iteration with `renv::restore()`, less hermetically locked than `rWrapper` |

> **Tip:** In a declarative `rWrapper` flake, list direct dependencies explicitly (even when transitively pulled in by `tidyverse` or `shinychat`). A dependency you name explicitly cannot vanish if an upstream package reorganizes its imports.

---

## 2. Fixing & Overriding R Packages Properly

### A. Package-set fixpoint overrides vs per-derivation `overrideAttrs` (Critical!)

If you need a newer CRAN version of a package (e.g. bumping `bslib` to `0.12.0` so `shinychat 0.5.0` works), **always override on the `rPackages` package set**, never on a single derivation:

```nix
rPkgs = pkgs.rPackages.override {
  overrides = {
    bslib = pkgs.rPackages.bslib.overrideAttrs (_: {
      name = "r-bslib-0.12.0";
      src = pkgs.fetchurl {
        url = "https://cran.r-project.org/src/contrib/bslib_0.12.0.tar.gz";
        sha256 = "sha256-...";
      };
    });

    shinychat = pkgs.rPackages.shinychat.overrideAttrs (old: {
      name = "r-shinychat-0.5.0";
      src = pkgs.fetchurl {
        url = "https://cran.r-project.org/src/contrib/shinychat_0.5.0.tar.gz";
        sha256 = "sha256-...";
      };
      # Add any new Imports introduced in the newer version
      propagatedBuildInputs = old.propagatedBuildInputs ++ [ pkgs.rPackages.R6 ];
      nativeBuildInputs = old.nativeBuildInputs ++ [ pkgs.rPackages.R6 ];
    });
  };
};
```

**Why this matters:**
- If you only inject a newer `bslib` into `shinychat`, other packages (`rmarkdown`, `devtools`, `shiny`) still propagate the older `bslib`. Both end up on `R_LIBS_SITE`, and the older one often wins!
- The nixpkgs R builder **does not enforce `DESCRIPTION` minimum version floors** — it exits `0` even when a package installs against an incompatible transitive version. Always verify the loaded versions explicitly:
  ```bash
  Rscript -e 'stopifnot(packageVersion("bslib") >= "0.12.0", packageVersion("shinychat") >= "0.5.0")'
  ```

### B. Fixing CRAN-Archived 404 / Hash Mismatches

When CRAN moves a package version from `src/contrib/` to `src/contrib/Archive/<pkg>/`, an older nixpkgs pin will fail with HTTP 404 or a hash mismatch. Fix it in `rPackages.override`:

```nix
vip = prev.rPackages.vip.overrideAttrs (_: {
  src = prev.fetchurl {
    url = "https://cran.r-project.org/src/contrib/Archive/vip/vip_0.4.5.tar.gz";
    sha256 = "sha256-..."; # obtain with: nix-prefetch-url <url>
  };
});
```

### C. Adding a CRAN Package Missing from `nixpkgs`

Use `prev.rPackages.buildRPackage` inside an overlay's `rPackages.override`:

```nix
overlays = [
  (final: prev: {
    rPackages = prev.rPackages.override {
      overrides = {
        pysparklyr = prev.rPackages.buildRPackage {
          name = "pysparklyr-0.1.9";
          src = prev.fetchurl {
            url = "https://cran.r-project.org/src/contrib/Archive/pysparklyr/pysparklyr_0.1.9.tar.gz";
            sha256 = "sha256-...";
          };
          propagatedBuildInputs = with prev.rPackages; [
            arrow cli DBI dplyr dbplyr fs glue httr2 magrittr
            processx purrr reticulate rlang rsconnect rstudioapi
            sparklyr tidyr tidyselect vctrs
          ];
        };
      };
    };
  })
];
```

*(Base R packages like `methods`, `stats`, and `utils` are built into R and do not go in `propagatedBuildInputs`.)*

### D. Patching Broken C/C++ Linker Flags (e.g. `V8` + `icu`)

Occasionally an upstream `nixpkgs-unstable` bump omits a required C/C++ library link (for example, `rPackages.V8` linking against static `libv8.a` that references ICU symbols, which cascades and breaks `juicyjuice -> gt -> gtsummary`). Patch it in the `rPackages` fixpoint so every downstream package rebuilds against the fixed library:

```nix
overlays = [
  (final: prev: {
    rPackages = prev.rPackages.override {
      overrides = {
        V8 = prev.rPackages.V8.overrideAttrs (old: {
          buildInputs = (old.buildInputs or [ ]) ++ [ prev.icu78 ];
          NIX_LDFLAGS = (old.NIX_LDFLAGS or "")
            + " -licui18n -licuuc -licudata";
        });
      };
    };
  })
];
```

### E. Targeted Unbreaking of a Single `meta.broken` Package

If a single R package has a stale `broken = true` flag in nixpkgs metadata even though it builds cleanly, unbreak **only that package** rather than setting `config.allowBroken = true` globally:

```nix
treeshap = pkgs.rPackages.treeshap.overrideAttrs (old: {
  meta = (old.meta or { }) // { broken = false; };
});
```

---

## 3. Packaging Your Own Local R Package

Export your R package as `packages.default` so other flakes can consume it directly:

```nix
myRPackage = pkgs.rPackages.buildRPackage {
  pname = "myrpkg";
  version = "0.1.0";
  src = self;
  propagatedBuildInputs = with pkgs.rPackages; [
    cli dplyr rlang tibble
  ];
};
```

In your development shell, include `devtools`, `roxygen2`, `testthat`, `knitr`, `rmarkdown`, and `languageserver` alongside your package's `Imports` and `Suggests`.

---

## 4. Positron & VS Code Remote-SSH Integration (Battle-Tested)

On remote Linux servers, editors launched over Remote-SSH **do not run your `shellHook`**. Worse, many servers have a system R in `/usr/local/bin/R` or set `R_HOME=/usr/local/lib/R` in `/etc/environment` (via PAM).

Here is the complete, reliable pattern that makes **Positron (Ark console)**, **VS Code's R extension (`REditorSupport`)**, and **Jupyter notebook editors** all run your exact Nix R environment:

### Step 1: Generate `.nix-bin/R` (Not a Symlink!)

Positron's R Language Pack **rejects symlinks** and inspects the wrapper script for two specific markers (`# Shell wrapper for R executable.` and `R_HOME_DIR=...`), then launches the inner binary directly.

Generate `.nix-bin/R` in `shellHook` (add `.nix-bin/` to `.gitignore`):

```bash
# Binaries that R scripts shell out to (system2("az", ...), odbcinst, quarto).
# An editor-launched R inherits the LOGIN PATH, not the devShell PATH.
NIX_TOOL_PATH="${pkgs-stable.azure-cli}/bin:${pkgs.unixODBC}/bin:${pkgs.quarto}/bin:${pkgs.git}/bin:${pkgs.jq}/bin:${pkgs.curl}/bin"

mkdir -p .nix-bin
cat > .nix-bin/R <<EOF
#!/usr/bin/env bash
# Shell wrapper for R executable.
R_HOME_DIR="${rWithPkgs}/lib/R"
export PATH="$NIX_TOOL_PATH:\$PATH"
exec "${rWithPkgs}/bin/R" "\$@"
EOF
chmod +x .nix-bin/R
```

### Step 2: Generate `.Renviron` with `--vanilla`

Because Positron launches the inner R binary directly after parsing `R_HOME_DIR`, `R_LIBS_SITE` and other shell exports must be delivered via `.Renviron` (also gitignored, regenerated on every `nix develop` so `flake.lock` bumps update it automatically):

```bash
# --vanilla prevents R from reading a stale .Renviron while computing R_LIBS_SITE
R_LIBS_SITE_VALUE=$(${rWithPkgs}/bin/R --vanilla -q --slave -e 'cat(Sys.getenv("R_LIBS_SITE"))')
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
```

**Why each line matters:**
- `R_LIBS_USER=` (empty): prevents stale user-installed packages in `~/R/` from shadowing Nix packages.
- `PATH=$NIX_TOOL_PATH:...`: ensures `system2("az", ...)`, `odbcinst`, and `quarto` work inside editor sessions.
- `LD_PRELOAD=` (empty): prevents host-injected preloads (such as `jemalloc`) from causing `SIGABRT` in Positron R sessions.

### Step 3: Write `.vscode/settings.json` for BOTH Positron and VS Code

Positron reads `positron.r.*` and `positron.quarto.*`; VS Code's R extension reads `r.rterm.linux` and `r.rpath.linux`. Use **absolute paths** (`${workspaceFolder}` does not expand reliably in all remote hosts):

```bash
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
```

**Why these Positron settings matter:**
- `positron.r.interpreters.override`: locks Positron's interpreter picker exclusively to your flake's `.nix-bin/R` so neither the Console nor per-document `.qmd` sessions can accidentally fall back to `/usr/bin/R` or `/usr/local/bin/R`.
- `positron.r.kernel.env`: passes clean environment overrides directly to the Ark R kernel process at launch.
- `positron.quarto.inlineOutput.enabled`: enables notebook-style inline output directly beneath `{r}` and `{python}` chunks inside `.qmd` files (see Section 4.1 below).

> **Important:** Open **this project directory itself** as the workspace root (`File > Open Folder`). Opening a parent directory causes the editor to ignore `.vscode/settings.json` and `.Renviron` and fall back to system R.
>
> After updating Positron settings on a remote host, restart the remote server (`pkill -f .positron-server`) and reconnect.

### Step 4: Guard Against PAM `R_HOME` and `LD_PRELOAD` in `shellHook`

```bash
unset LD_PRELOAD
unset R_HOME
```

### 4.1 Inline `.qmd` Chunk Output & Visual Mode vs. Source Mode in Positron

Recent Positron releases (e.g., `2026.11+`; older builds like `2026.03` do not include this setting) support rendering `.qmd` code-chunk outputs (text, tables, plots) **directly beneath each chunk** when executing blocks one at a time via:

```json
"positron.quarto.inlineOutput.enabled": true
```

**How it interacts with Nix R and Editor Modes:**

| Capability | RStudio | Positron (modern builds) |
|---|---|---|
| Nix-managed R runtime | Yes (`rstudioWrapper` or `RSTUDIO_WHICH_R` + `.Renviron`) | Yes — Ark R via `.nix-bin/R` + `.Renviron` + `positron.r.interpreters.*` |
| Run `.qmd` chunks one-by-one with **inline output in Source Mode** | Yes | **Yes** (`positron.quarto.inlineOutput.enabled: true` spins up an isolated per-document Ark session bound to the `.qmd` file) |
| **Visual Mode** for prose, tables, citations | Yes | Yes (via the Quarto extension) |
| **Run chunks with inline output *inside* Visual Mode** | **Yes** | **Limited** — inline output targets **Source Mode**; Posit recommends Source Mode for interactive chunk execution and Visual Mode for prose/formatting |

**Ark R vs. Jupyter `IRkernel`:**
- `.qmd` inline output and the Positron Console use **Positron's Ark R** runtime (configured via `.nix-bin/R` + `.Renviron` + `positron.r.*`), **not** Jupyter's `IRkernel`.
- `.ipynb` notebooks (or `quarto convert file.qmd` workflows) use your flake's registered **Jupyter `IRkernel`** (`kernel.json`, Section 5 below). Both coexist cleanly in one `flake.nix`.

---

## 5. Project-Specific Jupyter R Kernel (`IRkernel`)

An SSH-spawned Jupyter server bypasses `shellHook`, so pass the Nix store paths and clean env overrides directly in `kernel.json`:

```bash
mkdir -p ~/.local/share/jupyter/kernels/myproject-r
cat > ~/.local/share/jupyter/kernels/myproject-r/kernel.json <<EOF
{
  "argv": ["${rWithPkgs}/bin/R", "--slave", "-e", "IRkernel::main()", "--args", "{connection_file}"],
  "display_name": "R (My Project)",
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
```

---

## 6. Headless Shiny Testing (`shinytest2` + `chromote` + Chromium)

Nix makes browser-based Shiny UI testing completely reproducible:

```nix
packages = [
  (pkgs.rWrapper.override {
    packages = with pkgs.rPackages; [
      shiny bslib testthat shinytest2 chromote
    ];
  })
  pkgs.chromium
];
```

---

## 7. Cross-Revision glibc Isolation When Mixing `nixpkgs` Pins

Suppose your flake pins R to an older `nixpkgs` commit (for stability) while pulling Python and ODBC libraries from floating `nixpkgs-unstable` into `LD_LIBRARY_PATH`. On machines where `nixpkgs-unstable` uses a newer glibc than the pinned R, running `R` fails with:

```text
libm.so.6: version `GLIBC_2.44' not found
```

Because Nix-built R and its packages find their own shared libraries via `RPATH` (without `LD_LIBRARY_PATH`), wrap `R` and `Rscript` to stash and unset `LD_LIBRARY_PATH` before `exec`:

```nix
rWrapped = pkgs.runCommand "r-without-ld-library-path" { } ''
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
```

Child processes (such as Python scripts invoked from R) can restore `LD_LIBRARY_PATH="$NIX_LDP_SAVED"` when needed.
