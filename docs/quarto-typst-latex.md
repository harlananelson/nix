# Quarto, Typst & LaTeX in Nix

Publishing reproducible reports, books, and PDFs with Quarto in Nix works seamlessly once you handle four specific quirks: R/Python discovery, Quarto/Pandoc version mismatches, Typst font lookup, and slim TeX Live bundles.

---

## 1. Wiring `QUARTO_R` and `QUARTO_PYTHON`

Nixpkgs' `quarto` wrapper hardcodes a fallback to a **bare R** (missing `tidyverse`, `gt`, `knitr`, etc.) and discovers whatever Python happens to be first on `PATH` — **unless** `QUARTO_R` and `QUARTO_PYTHON` are already set in the environment.

Always export both in `shellHook`:

```bash
# Point Quarto at the flake's wrapped R (not nixpkgs' bare fallback)
export QUARTO_R="${rWithPkgs}/bin/R"

# Point Quarto at the flake's Python (or project .venv)
export QUARTO_PYTHON="$(pwd)/.venv/bin/python"
# Or for declarative pythonWithPkgs:
# export QUARTO_PYTHON="${pythonWithPkgs}/bin/python3"
```

> **Required R packages for `.qmd` rendering:** Include `knitr` and `rmarkdown` in `rWrapper.override`. Without `knitr`, Quarto fails to execute R code chunks. If you invoke `quarto::quarto_render()` from R or `tarchetypes::tar_quarto()`, also include `pkgs.rPackages.quarto`.

---

## 2. Surgical Quarto Pinning (Handling Quarto/Pandoc Mismatches)

Quarto tightly couples its Lua filters to the bundled Pandoc version. On `nixpkgs-unstable`, upstream bumps occasionally pair a newer Quarto with an incompatible Pandoc (for instance, Quarto emitting a `syntax-highlighting` option that its Pandoc rejects with `Aeson exception: Unknown option "syntax-highlighting"`).

Pin Quarto cleanly to a known-good nixpkgs commit without holding back the rest of your flake:

```nix
inputs = {
  nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
  # Pin Quarto to a verified commit when unstable has a Quarto/Pandoc regression
  nixpkgs-quarto.url = "github:NixOS/nixpkgs/b3da656039dc7a6240f27b2ef8cc6a3ef3bccae7";
  flake-utils.url = "github:numtide/flake-utils";
};

outputs = { self, nixpkgs, nixpkgs-quarto, flake-utils }:
  flake-utils.lib.eachDefaultSystem (system:
    let
      pkgs = import nixpkgs { inherit system; };
      pkgsQuarto = import nixpkgs-quarto { inherit system; };
    in {
      devShells.default = pkgs.mkShell {
        packages = [
          pkgsQuarto.quarto
          pkgs.pandoc
          pkgs.typst
        ];
      };
    });
```

### Critical Gotcha: Clearing `.quarto/` Cache After Switching Versions

A broken or newer Quarto version can leave behind a `.quarto/` cache directory that an older working Quarto fails to deserialize (`RangeError: could not deserialize value`). Whenever you change Quarto versions:

```bash
rm -rf .quarto/
quarto render
```

---

## 3. Typst + Nix-Managed Fonts (`TYPST_FONT_PATHS`)

Typst is fast, modern, and far lighter than TeX Live for PDF reports. By default, Typst scans system font directories rather than the Nix store, so fonts installed via Nix (like Linux Libertine, Inter, or Noto) won't be found unless you export `TYPST_FONT_PATHS`:

```nix
packages = [
  pkgsQuarto.quarto
  pkgs.typst
  pkgs.libertine # or pkgs.noto-fonts, pkgs.inter, etc.
];

shellHook = ''
  export TYPST_FONT_PATHS="${pkgs.libertine}/share/fonts/opentype/public"
'';
```

Verify Typst sees your Nix fonts with:

```bash
typst fonts | grep -i libertine
```

---

## 4. Minimal TeX Live with `texlive.combine`

Avoid `pkgs.texlive.combined.scheme-full` (~4+ GB) unless you truly need every CTAN package. Instead, compose only the packages your templates use:

```nix
tex = pkgs.texlive.combine {
  inherit (pkgs.texlive)
    scheme-small
    fancyhdr
    geometry
    fontspec
    booktabs
    multirow
    xcolor
    ;
};
```

Add `tex` directly to `packages` alongside `pkgs.quarto`, `pkgs.pandoc`, and `pkgs.poppler-utils` (for `pdftotext` / `pdfinfo` / `pdftoppm`).
