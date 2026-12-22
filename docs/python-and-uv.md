# Python, `uv`, Packaging & CUDA in Nix

Nix supports two complementary Python workflows. Choosing the right one — and applying a few critical environment guards — avoids 95% of Python-on-Nix pain.

---

## 1. Declarative `withPackages` vs Hybrid `uv` `.venv`

| Approach | Use When |
|---|---|
| `pkgs.python312.withPackages (ps: with ps; [ ... ])` | Small, stable dependency sets; `nix run` apps; `nix flake check` tests; CI/cron jobs; packages that must be 100% offline/hermetic |
| `pkgs.python312` + `pkgs.uv` + project-local `.venv` | Rapidly moving PyPI packages (AI SDKs, `databricks-connect`, `polars`, `deltalake`, `whisper`), exact version ranges (`pandas>=2.0,<3.0`), editable sibling checkouts |

---

## 2. Declarative Python Tips

### Fixing Namespace-Package Collisions

When two nixpkgs Python packages ship the same namespace `__pycache__/__init__*.pyc` (e.g. `databricks-sdk` and `databricks-sql-connector`), `python3.withPackages` fails with a collision error. Use `buildEnv.override` with `ignoreCollisions = true`:

```nix
python = pkgs.python3.buildEnv.override {
  ignoreCollisions = true;
  extraLibs = with pkgs.python3.pkgs; [
    databricks-sdk
    databricks-sql-connector
    pyarrow
    pandas
    duckdb
    pyyaml
    pytest
  ];
};
```

### Winning the `PATH` Race

Some nixpkgs tools (like `litellm` or certain CLI wrappers) propagate a **bare `python3`** onto `PATH` that shadows your custom `pythonWithPkgs`. Always:

1. List `pythonWithPkgs` **first** in `packages` / `buildInputs`.
2. Prepend it explicitly in `shellHook`:
   ```bash
   export PATH="${pythonWithPkgs}/bin:$PATH"
   ```

### Zero-Pollution Single-Command Python Wrappers

If your shell needs a Python-based CLI tool that uses a different Python environment (without adding a second `python3` to `PATH`), reference its private Python by store path inside `pkgs.writeShellScriptBin`:

```nix
toolPython = pkgs.python3.withPackages (ps: [ ps.pyyaml ]);
myTool = pkgs.writeShellScriptBin "my-tool" ''
  PYTHONPATH="${myToolSrc}''${PYTHONPATH:+:$PYTHONPATH}" \
    exec ${toolPython}/bin/python -m my_tool "$@"
'';
```

---

## 3. The Production `uv` `.venv` Pattern

### Auto-Rebuild on Python Version Drift + Idempotent Convergence

When `flake.lock` bumps Python from `3.12` to `3.13`, an old `.venv` silently breaks. And if `uv pip install` only runs inside `if [ ! -d .venv ]`, adding a new package to `flake.nix` won't reach developers who already have `.venv/`.

Solve both in one clean `shellHook` block:

```bash
# Always clear ambient PYTHONPATH before activating a venv (see Section 4)
unset PYTHONPATH

# Use copy mode on filesystems / Nix store boundaries where hardlinks fail
export UV_LINK_MODE=copy

NIX_PYV=$(${python}/bin/python -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")')

if [ -d .venv ]; then
  VENV_PYV=$(.venv/bin/python -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")' 2>/dev/null || echo "unknown")
  if [ "$NIX_PYV" != "$VENV_PYV" ]; then
    echo "Python version changed ($VENV_PYV -> $NIX_PYV); rebuilding .venv..."
    rm -rf .venv
  fi
fi

# Use a Bash array so version specifiers with < and > are never parsed as redirections!
PY_PKGS=(
  'pandas>=2.0,<3.0'
  pyarrow
  duckdb
  pyyaml
  pytest
)

if [ ! -d .venv ]; then
  echo "Creating Python $NIX_PYV virtual environment..."
  uv venv .venv --python ${python}/bin/python
  source .venv/bin/activate
  uv pip install "''${PY_PKGS[@]}"
else
  source .venv/bin/activate
  # Re-run quietly on every entry; uv is fast and idempotent, keeping existing venvs converged
  uv pip install --quiet "''${PY_PKGS[@]}" || \
    echo "WARNING: uv pip install failed; run: uv pip install \"''${PY_PKGS[*]}\""
fi
```

*(If your project maintains a `requirements.txt` or `pyproject.toml`, replace `"''${PY_PKGS[@]}"` with `-r requirements.txt` or `-e ".[dev]"`.)*

### Isolated Secondary Tool Venvs

If you need a CLI tool whose dependencies conflict with your main `.venv` (or shouldn't block main setup if unavailable), install it into `.venv-<tool>` and append its `bin/` at the **end** of `PATH`:

```bash
if [ ! -x .venv-helper/bin/helper-cli ]; then
  uv venv --quiet .venv-helper --python ${python}/bin/python \
    && VIRTUAL_ENV="$PWD/.venv-helper" uv pip install --quiet helper-cli \
    || echo "NOTE: helper-cli not installed."
fi
[ -x .venv-helper/bin/helper-cli ] && export PATH="$PATH:$PWD/.venv-helper/bin"
```

Or use `uv tool install` with project-local directories:

```bash
UV_TOOL_DIR="$PWD/.uv-tools" UV_TOOL_BIN_DIR="$PWD/.local-tools/bin" \
  uv tool install --python ${python}/bin/python some-python-cli
```

A concrete case is `copilot-pack`: install it into `.venv-copilot-pack` so it never shares the project's main `.venv`. Prefer a local clone, then fall back to a non-interactive git install:

```bash
_cp_venv="$PWD/.venv-copilot-pack"
_cp_clone="${COPILOT_PACK_CLONE:-$HOME/projects/copilot-pack}"
if [ ! -x "$_cp_venv/bin/python" ]; then
  uv venv --quiet "$_cp_venv" --python ${python}/bin/python
fi
if [ -f "$_cp_clone/pyproject.toml" ]; then
  VIRTUAL_ENV="$_cp_venv" uv pip install --quiet -e "$_cp_clone" \
    || echo "WARNING: local copilot-pack install failed."
elif [ ! -x "$_cp_venv/bin/copilot-pack" ]; then
  GIT_TERMINAL_PROMPT=0 VIRTUAL_ENV="$_cp_venv" uv pip install --quiet \
    "copilot-pack @ ${COPILOT_PACK_GIT:-git+https://github.com/harlananelson/copilot-pack.git}" \
    || echo "NOTE: copilot-pack not installed (no local clone and no remote access)."
fi
[ -x "$_cp_venv/bin/copilot-pack" ] && export PATH="$PATH:$_cp_venv/bin"
unset _cp_venv _cp_clone
```

See [`templates/copilot-pack/flake.nix`](../templates/copilot-pack/flake.nix) and [Tooling, Automation & Editors](tooling-and-automation.md#6-microsoft-365-copilot-knowledge-packs-copilot-pack).

---

## 4. Critical Python-on-Nix Gotchas

### Gotcha 1: `unset PYTHONPATH` (The #1 Silent Killer)

Nix packages that happen to be written in Python — especially **`azure-cli`** or **`piper-tts`** — inject their own site-packages (often from a **different** Python minor version, e.g. 3.13 vs 3.12, or an older `typing_extensions`) into `PYTHONPATH` inside `nix develop`.

Your `.venv` Python reads `PYTHONPATH` **before** its own `site-packages`, causing:
- Crashed Jupyter kernels on import
- `pip`/`uv` skipping packages as "already satisfied"
- C-extension ABI errors across Python minor versions

**Fix:** Put `unset PYTHONPATH` near the top of `shellHook` (and in `apps.*` wrappers and Jupyter `kernel.json` `"env": { "PYTHONPATH": "" }`). Wrapped Nix binaries like `az` bake their own paths into their wrapper scripts and do **not** need `PYTHONPATH`.

### Gotcha 2: Native C/C++ Libraries for PyPI Wheels

Prebuilt PyPI wheels (`numpy`, `scipy`, `pyodbc`, `lxml`, `PyMuPDF`, `ctranslate2`, `soundfile`, `portaudio`) expect dynamic libraries like `libstdc++.so.6` and `libz.so.1`, which live in the Nix store rather than `/usr/lib`:

```nix
LD_LIBRARY_PATH = pkgs.lib.makeLibraryPath [
  pkgs.stdenv.cc.cc.lib # libstdc++.so.6, libgcc_s.so.1
  pkgs.zlib             # libz.so.1
  # Add domain-specific runtime libs as needed:
  # pkgs.unixODBC pkgs.unixODBCDrivers.msodbcsql18
  # pkgs.portaudio pkgs.libsndfile
];
```

> **Static wheel segfaults:** If a Python wheel bundles a static binary that segfaults on your host (for example `imageio-ffmpeg`), provide the Nix package directly (`pkgs.ffmpeg`) in `packages`.

### Gotcha 3: Clean `IPYTHONDIR` for Jupyter Kernels

User or platform IPython startup scripts in `~/.ipython` can break project Jupyter kernels. Isolate them per project:

```bash
mkdir -p ~/.local/share/jupyter/kernels/myproject-python .ipython-clean
cat > ~/.local/share/jupyter/kernels/myproject-python/kernel.json <<EOF
{
  "argv": ["$(pwd)/.venv/bin/python", "-m", "ipykernel_launcher", "-f", "{connection_file}"],
  "display_name": "Python (My Project)",
  "language": "python",
  "env": {
    "IPYTHONDIR": "$(pwd)/.ipython-clean",
    "PYTHONPATH": "",
    "LD_LIBRARY_PATH": "${pkgs.lib.makeLibraryPath [ pkgs.stdenv.cc.cc.lib pkgs.zlib ]}"
  }
}
EOF
```

---

## 5. Packaging a Python CLI (`buildPythonApplication`)

When your Python repo has a `pyproject.toml` and depends on external non-Python binaries (like `pandoc`), wrap `PATH` into the installed binary via `makeWrapperArgs`:

```nix
packages.default = pkgs.python3.pkgs.buildPythonApplication {
  pname = "my-cli";
  version = "0.1.0";
  src = self;
  format = "pyproject";

  nativeBuildInputs = with pkgs.python3.pkgs; [ setuptools wheel build ];
  propagatedBuildInputs = with pkgs.python3.pkgs; [
    requests beautifulsoup4 pyyaml pypandoc
  ];

  # Ensure external CLI dependencies are always found at runtime
  makeWrapperArgs = [ "--prefix PATH : ${pkgs.pandoc}/bin" ];

  doCheck = false;
  pythonImportsCheck = [ "my_cli" ];
};
```

---

## 6. NVIDIA CUDA & PyTorch on Non-NixOS Linux (Without Breaking glibc)

### Why global `config.cudaSupport = true` often hurts

Enabling `config.cudaSupport = true` globally in nixpkgs frequently triggers multi-hour local builds (e.g., `torch`, `ctranslate2`) that can fail on minor CUDA/compiler updates.

### The Clean `.cuda-stubs/` Symlink Pattern (for PyPI CUDA wheels)

If you install GPU wheels (`torch`, `openai-whisper`, `faster-whisper`) via `uv` into `.venv`, they need the host's NVIDIA driver libraries (`libcuda.so*`, `libnvidia*.so*`).

**Never** add `/usr/lib/x86_64-linux-gnu` directly to `LD_LIBRARY_PATH` — doing so injects the host's older `libc.so.6` and immediately crashes Nix binaries!

Instead, symlink **only** the NVIDIA driver libraries into a clean, gitignored directory:

```bash
CUDA_STUB_DIR="$PWD/.cuda-stubs"
if [ ! -d "$CUDA_STUB_DIR" ]; then
  mkdir -p "$CUDA_STUB_DIR"
  for lib in /usr/lib/x86_64-linux-gnu/libcuda.so* \
             /usr/lib/x86_64-linux-gnu/libnvidia*.so*; do
    [ -e "$lib" ] && ln -sf "$lib" "$CUDA_STUB_DIR/"
  done
fi
export LD_LIBRARY_PATH="$CUDA_STUB_DIR''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
```

> **Note:** `nvidia-smi` ships with the host NVIDIA kernel driver, not nixpkgs. Do not add it to `packages`; invoke it from the host path (e.g. `/usr/bin/nvidia-smi`).
