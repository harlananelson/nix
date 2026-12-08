# Linux Server Operations & Troubleshooting Guide

Hard-won fixes for running Nix on multi-user, enterprise, and headless Linux servers.

---

## 1. Fixing `"I have no name!"` on AD / LDAP / SSSD Linux Servers

### Why It Happens

On enterprise Linux servers where user accounts live in Active Directory, LDAP, or SSSD (rather than `/etc/passwd`), Nix's own `glibc` cannot load the host's NSS plugins (`libnss_sss.so`, `libnss_winbind.so`). Inside a Nix shell, `getpwuid()` returns nothing, causing Bash to show `I have no name!@host$` and breaking tools that call `whoami` or inspect `$USER`.

### Why `LD_PRELOAD` + `nss_wrapper` (and `pkgs.shadow`) Fail

- Adding `pkgs.shadow` does **not** give Nix's glibc access to the host's SSSD/AD NSS modules.
- Setting `LD_PRELOAD` with nixpkgs' `nss_wrapper` is **dangerous on non-NixOS Linux**: nixpkgs' `nss_wrapper` is linked against a newer glibc than the host OS, so preloading it crashes host binaries launched from inside the Nix shell!

### The Clean, Safe Fix (Zero `LD_PRELOAD`)

Detect missing UID resolution in `shellHook`, create a private `0700` per-shell shim directory containing a tiny `whoami` script, and set `USER`, `LOGNAME`, and `PS1`:

```bash
# Give this shell a clean identity when getpwuid has no entry for the UID.
# Avoids LD_PRELOAD/nss_wrapper, which breaks host binaries via glibc mismatch.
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
export USER="''${USER:-$(whoami 2>/dev/null || echo nixuser)}"
```

---

## 2. Fixing Dead VS Code / Positron Remote Git Askpass Sockets

When running `git push` or `git pull` inside a Nix shell spawned from a VS Code or Positron Remote-SSH terminal (especially inside a persisted `tmux` session after reconnecting), Git fails trying to connect to a stale IPC socket.

Unset those editor variables in `shellHook` so Git cleanly falls back to your SSH key or configured credential helper:

```bash
unset GIT_ASKPASS VSCODE_GIT_IPC_HANDLE VSCODE_GIT_ASKPASS_NODE \
      VSCODE_GIT_ASKPASS_MAIN VSCODE_GIT_ASKPASS_EXTRA_ARGS
```

---

## 3. Host PAM `/etc/environment` & `LD_PRELOAD` Interference

Shared servers often inject global variables in `/etc/environment` or `/etc/profile.d/`:
- `R_HOME=/usr/local/lib/R` — hijacks Nix's R wrapper and causes package load failures.
- `LD_PRELOAD=/usr/lib/.../libjemalloc.so` — can trigger `SIGABRT` in R / Positron sessions.

Always clear them in `shellHook` (and in `.Renviron` / Jupyter `kernel.json` `env` blocks):

```bash
unset R_HOME
unset LD_PRELOAD
```

---

## 4. Locales (`C.UTF-8` vs `glibcLocales`)

For maximum portability across Linux distros without needing `LOCALE_ARCHIVE` setup, use `C.UTF-8`:

```bash
export LANG=C.UTF-8
export LC_ALL=C.UTF-8
```

Only add `pkgs.glibcLocales` + `export LOCALE_ARCHIVE="${pkgs.glibcLocales}/lib/locale/locale-archive"` if a specific tool requires a regional locale such as `en_US.UTF-8`.

---

## 5. Recovering a Bind-Mounted `/nix` Store After an OS Root-FS Rebuild

On managed servers where IT periodically rebuilds or re-images the root filesystem (`/`) while preserving a separate persistent data volume (e.g., `/data/nix`, `/opt/nix`, or `/app/nix`):

### Why a Symlink Does NOT Work

If you try `ln -s /data/nix /nix`, `nix-daemon` immediately refuses with:

```text
error: the path '"/nix"' is a symlink; this is not allowed for the Nix store and its parent directories
```

`/nix` **must** be exposed via a **bind mount** (`mount --bind /data/nix /nix` + `/etc/fstab` entry).

### What an OS Rebuild Wipes vs Preserves

| Preserved (on data volume) | Wiped (on root FS) — Must Restore |
|---|---|
| `<STORE_ROOT>/store` | `/nix` bind mount + `/etc/fstab` line |
| `<STORE_ROOT>/var/nix/...` (DB, profiles, daemon units) | `/etc/systemd/system/nix-daemon.{service,socket}` |
| User home directories (`/home`) | `/etc/nix/nix.conf` (`experimental-features`, `build-users-group`) |
| | `/etc/profile.d/nix.sh` (`PATH` hook) |
| | `nixbld` group & build users (if `/etc/passwd` was reset) |

### Key Operational Details

1. **Copy, never symlink** the systemd units from `/nix/var/nix/profiles/default/lib/systemd/system/` into `/etc/systemd/system/` (`cp -L`), so `systemd` can read them at boot before the bind mount comes up.
2. **Restart `nix-daemon.service` only** — restarting `nix-daemon.socket` while the service is active fails with `"Socket service already active, refusing"`.
3. Use [`scripts/restore-nix-bind-mount.sh`](../scripts/restore-nix-bind-mount.sh) to automate the entire recovery idempotently:
   ```bash
   sudo STORE_ROOT=/data/nix bash scripts/restore-nix-bind-mount.sh
   ```

---

## 6. Quick-Reference Troubleshooting Table

| Symptom | Root Cause | Fix |
|---|---|---|
| `I have no name!@host$` | Nix glibc lacks host AD/SSSD NSS plugins | Add the `whoami` shim + `USER`/`LOGNAME`/`PS1` block (never `LD_PRELOAD` `nss_wrapper`) |
| `libstdc++.so.6` / `libz.so.1: cannot open shared object file` | PyPI native wheel cannot find Nix shared libs | Add `stdenv.cc.cc.lib` and `zlib` to `LD_LIBRARY_PATH` via `pkgs.lib.makeLibraryPath` |
| Jupyter kernel crashes on import (`typing_extensions` / wrong Python minor version) | `azure-cli` or another Nix Python app leaked `PYTHONPATH` | Add `unset PYTHONPATH` in `shellHook` and `"PYTHONPATH": ""` in `kernel.json` |
| `libm.so.6: version GLIBC_X.YY not found` when running R | Mixing pinned R with newer-glibc libs in `LD_LIBRARY_PATH` | Wrap `R`/`Rscript` to stash and `unset LD_LIBRARY_PATH` before `exec` |
| `quarto render` ignores Nix R packages | Quarto's Nix wrapper defaults `QUARTO_R` to bare R | `export QUARTO_R="${rWithPkgs}/bin/R"` and `export QUARTO_PYTHON=...` |
| `Unknown option "syntax-highlighting"` in Quarto | Upstream Quarto/Pandoc mismatch on `nixpkgs-unstable` | Pin `nixpkgs-quarto` to a known-good commit and `rm -rf .quarto/` |
| `RangeError: could not deserialize value` in Quarto | Stale `.quarto/` cache written by a different Quarto version | `rm -rf .quarto/` |
| Positron ignores Nix R or falls back to `/usr/local/bin/R` | Positron rejects symlinks, ignores `shellHook`, or workspace opened on parent dir | Generate `.nix-bin/R` (with `R_HOME_DIR=` marker) + `.Renviron` + `.vscode/settings.json`; open project folder directly |
| `Unable to locate the unixODBC driver manager` / driver not found | Missing `ODBCSYSINI` or `LD_LIBRARY_PATH` | Generate `.odbc/odbcinst.ini` pointing to `unixODBCDrivers.msodbcsql18` and export `ODBCSYSINI` + `LD_LIBRARY_PATH` |
| `SSL certificate problem: unable to get local issuer certificate` | Nix `curl` trusts only nixpkgs `cacert`, missing private/org root CA | Point `SSL_CERT_FILE`/`CURL_CA_BUNDLE`/`NIX_SSL_CERT_FILE`/`REQUESTS_CA_BUNDLE` at host CA bundle (or merged bundle in `~/.cache/`) |
| `tmux: server exited unexpectedly` | Flake's `tmux` version mismatches running `tmux` server | Pin `nixpkgs-tmux` to match server version, or use host `tmux` |
| `git push` hangs or fails with askpass socket error | Stale VS Code / Positron `VSCODE_GIT_IPC_HANDLE` | `unset GIT_ASKPASS VSCODE_GIT_IPC_HANDLE VSCODE_GIT_ASKPASS_*` |
| `az login` fails with "No subscriptions found" | Account has DB/workspace roles without an Azure subscription | Pass `--allow-no-subscriptions` (and `--use-device-code` on headless hosts) |
| `az` fails with pickle/MSAL cache error | Corrupt MSAL HTTP cache | `rm -f ~/.azure/msal_http_cache.bin` and re-login |
| `the path '"/nix"' is a symlink; this is not allowed` | `/nix` was symlinked after OS rebuild | Replace symlink with `mount --bind <STORE_ROOT> /nix` + `/etc/fstab` entry |
| R package install succeeds (exit 0) but loads old transitive version | `overrideAttrs` used instead of `rPackages.override` fixpoint | Use `pkgs.rPackages.override { overrides = { ... }; }` and assert `packageVersion(...)` |
| `python3.withPackages` collision on `__pycache__/__init__*.pyc` | Namespace packages (e.g. `databricks-sdk` + `databricks-sql-connector`) | Use `pkgs.python3.buildEnv.override { ignoreCollisions = true; extraLibs = ...; }` |
| `cudaSupport = true` triggers broken multi-hour build | Global CUDA rebuild in nixpkgs | Keep CPU nixpkgs, use PyPI CUDA wheels + `.cuda-stubs/` symlinks to host `libcuda.so*`/`libnvidia*.so*` |
