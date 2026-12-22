#!/usr/bin/env bash
# nix-health-check.sh — Diagnostic check for a Nix flake development shell.
# Checks Nix daemon connectivity, identity/locale, common env-leakage hazards,
# Python/uv, R/Positron/VS Code wiring, Quarto, ODBC Driver 18, TLS CAs, keyring,
# and copilot-pack PATH/gitignore checks.
set -euo pipefail

PASS=0
WARN=0
FAIL=0

ok()   { printf '  [OK]   %s\n' "$*"; PASS=$((PASS + 1)); }
warn() { printf '  [WARN] %s\n' "$*"; WARN=$((WARN + 1)); }
fail() { printf '  [FAIL] %s\n' "$*"; FAIL=$((FAIL + 1)); }

echo "Nix Development Environment Health Check"
echo "========================================"

echo ""
echo "1. Nix & Daemon"
if command -v nix >/dev/null 2>&1; then
  ok "nix: $(nix --version)"
  if nix store ping >/dev/null 2>&1; then
    ok "nix-daemon reachable (nix store ping)"
  else
    warn "nix store ping failed (single-user Nix or daemon not running)"
  fi
else
  fail "nix not found on PATH"
fi

echo ""
echo "2. Identity, Locale & Host Leakage Guards"
if id -un >/dev/null 2>&1 || [ -n "${USER:-}" ]; then
  ok "USER=${USER:-$(id -un 2>/dev/null || echo unknown)} (whoami: $(whoami 2>/dev/null || echo failed))"
else
  warn "Neither id -un nor USER resolved — add the whoami identity shim to shellHook"
fi

if [ -n "${LANG:-}" ]; then
  ok "LANG=$LANG LC_ALL=${LC_ALL:-<unset>}"
else
  warn "LANG is unset (recommend LANG=C.UTF-8 LC_ALL=C.UTF-8)"
fi

if [ -n "${PYTHONPATH:-}" ]; then
  warn "PYTHONPATH is set ($PYTHONPATH) — nixpkgs Python apps (e.g. azure-cli) can break .venv/Jupyter unless you 'unset PYTHONPATH'"
else
  ok "PYTHONPATH is unset (no ambient Python leakage)"
fi

if [ -n "${LD_PRELOAD:-}" ]; then
  warn "LD_PRELOAD is set ($LD_PRELOAD) — can crash host binaries or R/Positron sessions"
else
  ok "LD_PRELOAD is unset"
fi

if [ -n "${VSCODE_GIT_IPC_HANDLE:-}" ]; then
  warn "VSCODE_GIT_IPC_HANDLE is set — git commands may fail on stale Remote-SSH askpass sockets"
else
  ok "No stale VS Code/Positron git askpass handle"
fi

echo ""
echo "3. Python"
if command -v python3 >/dev/null 2>&1; then
  ok "python3: $(python3 --version) ($(command -v python3))"
  if [ -d .venv ]; then
    if [ "${VIRTUAL_ENV:-}" = "$PWD/.venv" ]; then
      ok ".venv active ($VIRTUAL_ENV)"
    else
      warn ".venv exists in $PWD but is not activated"
    fi
  fi
else
  warn "python3 not on PATH"
fi

echo ""
echo "4. R, Positron & VS Code"
if command -v R >/dev/null 2>&1; then
  ok "R: $(R --version | head -1) ($(command -v R))"
  if [ -n "${R_HOME:-}" ] && [[ "$R_HOME" == /usr/* ]]; then
    fail "R_HOME points to system R ($R_HOME) — add 'unset R_HOME' in shellHook"
  fi
  if [ -f .nix-bin/R ]; then
    if [ -L .nix-bin/R ]; then
      fail ".nix-bin/R is a symlink — Positron's R Language Pack rejects symlinks"
    elif grep -q 'R_HOME_DIR=' .nix-bin/R && grep -q 'Shell wrapper for R executable.' .nix-bin/R; then
      ok ".nix-bin/R wrapper present with Positron markers"
    else
      warn ".nix-bin/R exists but is missing Positron validation markers"
    fi
  fi
  if [ -f .Renviron ]; then
    if grep -q '^R_LIBS_SITE=' .Renviron; then
      ok ".Renviron sets R_LIBS_SITE"
    else
      warn ".Renviron exists without R_LIBS_SITE"
    fi
  fi
else
  echo "  [--]   R not in this shell (skipping R checks)"
fi

echo ""
echo "5. Quarto & Typst"
if command -v quarto >/dev/null 2>&1; then
  ok "quarto: $(quarto --version) ($(command -v quarto))"
  if command -v R >/dev/null 2>&1 && [ -z "${QUARTO_R:-}" ]; then
    warn "QUARTO_R is unset — Quarto's Nix wrapper may fall back to a bare R without your packages"
  elif [ -n "${QUARTO_R:-}" ]; then
    ok "QUARTO_R=$QUARTO_R"
  fi
  [ -n "${QUARTO_PYTHON:-}" ] && ok "QUARTO_PYTHON=$QUARTO_PYTHON"
else
  echo "  [--]   quarto not in this shell (skipping Quarto checks)"
fi

echo ""
echo "6. ODBC Driver 18 (optional)"
if command -v odbcinst >/dev/null 2>&1; then
  if odbcinst -q -d 2>/dev/null | grep -q "ODBC Driver 18"; then
    ok "ODBC Driver 18 registered (ODBCSYSINI=${ODBCSYSINI:-<system>})"
  else
    warn "odbcinst is present, but 'ODBC Driver 18 for SQL Server' is not registered"
  fi
else
  echo "  [--]   unixODBC not in this shell (skipping ODBC checks)"
fi

echo ""
echo "7. TLS CA Bundle"
for var in SSL_CERT_FILE CURL_CA_BUNDLE NIX_SSL_CERT_FILE REQUESTS_CA_BUNDLE; do
  val="${!var:-}"
  if [ -n "$val" ]; then
    if [ -f "$val" ]; then
      ok "$var=$val"
    else
      fail "$var points to missing file: $val"
    fi
  fi
done

echo ""
echo "8. Python Keyring (optional)"
if command -v python3 >/dev/null 2>&1 && python3 -c 'import keyring' >/dev/null 2>&1; then
  backend=$(python3 -c 'import keyring; kr=keyring.get_keyring(); print(f"{kr.__class__.__module__}.{kr.__class__.__name__}")' 2>/dev/null || echo "error")
  if echo "$backend" | grep -qi "fail"; then
    warn "keyring backend is '$backend' (consider libsecret, pass, or Azure CLI credential cache)"
  else
    ok "keyring backend: $backend"
  fi
fi

echo ""
echo "9. copilot-pack (optional)"
if command -v copilot-pack >/dev/null 2>&1; then
  ok "copilot-pack: $(copilot-pack --version 2>/dev/null || echo installed) ($(command -v copilot-pack))"
elif [ -x .venv-copilot-pack/bin/copilot-pack ]; then
  warn "copilot-pack is installed in .venv-copilot-pack but is not on PATH"
elif [ -f copilot/pack.yaml ]; then
  warn "copilot/pack.yaml is present, but copilot-pack is not installed"
fi

if [ -f copilot/pack.yaml ]; then
  if [ -f copilot/pack.local.example.yaml ]; then
    ok "copilot/pack.local.example.yaml is present"
  else
    warn "copilot/pack.local.example.yaml is missing (copy the tracked example before using a local override)"
  fi

  if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    _cp_stem=$(awk '/^[[:space:]]*archive_stem:/{print $2; exit}' copilot/pack.yaml)
    _cp_stem=${_cp_stem:-$(basename "$PWD")-copilot-archive}
    # Probe files inside knowledge/ and _stage/, matching copilot-pack's own git check.
    for _cp_out in copilot/pack.local.yaml copilot/knowledge/.keep copilot/_stage/.keep copilot/pack-report.txt "copilot/${_cp_stem}.txt"; do
      if git check-ignore -q "$_cp_out" 2>/dev/null; then
        ok "git-ignored: $_cp_out"
      else
        fail "not git-ignored: $_cp_out (add the copilot-pack ignore block before packing)"
      fi
    done
    unset _cp_stem _cp_out
  else
    warn "not inside a Git work tree; skipping copilot-pack gitignore checks"
  fi

  if [ -f copilot/pack.local.yaml ]; then
    warn "copilot/pack.local.yaml is present — this machine may build a pack that contains PHI; never commit the override or the outputs"
  fi
elif ! command -v copilot-pack >/dev/null 2>&1 && [ ! -x .venv-copilot-pack/bin/copilot-pack ]; then
  echo "  [--]   copilot/pack.yaml not in this project (skipping copilot-pack checks)"
fi

echo ""
echo "========================================"
printf 'Summary: %d OK, %d WARN, %d FAIL\n' "$PASS" "$WARN" "$FAIL"
[ "$FAIL" -eq 0 ]
