# Databases, Cloud CLIs & Enterprise TLS in Nix

This guide covers SQL Server ODBC Driver 18, headless Azure Entra ID (MFA) authentication, local Spark/Databricks workflows, Kubernetes/OpenShift tooling, and trusting private/corporate TLS certificate authorities inside Nix shells.

---

## 1. Microsoft SQL Server ODBC Driver 18 (`msodbcsql18`)

### Correct Nixpkgs Attribute Names

In nixpkgs, the SQL Server ODBC stack is:

- Driver manager: `pkgs.unixODBC` (alias: `pkgs.unixodbc`)
- Microsoft driver (unfree): `pkgs.unixODBCDrivers.msodbcsql18` (alias: `pkgs.unixodbcDrivers.msodbcsql18`)

Enable unfree packages (either `config.allowUnfree = true` or `allowUnfreePredicate` allowing `"msodbcsql18"`).

### Option A: Project-Local `odbcinst.ini` (Works for both `pyodbc` and R `odbc`)

Instead of editing `/etc/odbcinst.ini` (which requires root and drifts across machines), generate a project-local `.odbc/odbcinst.ini` inside `shellHook` and point `ODBCSYSINI` at it:

```nix
# In packages / buildInputs:
pkgs.unixODBC
pkgs.unixODBCDrivers.msodbcsql18
pkgs.stdenv.cc.cc.lib
pkgs.zlib
```

```bash
# In shellHook:
export LD_LIBRARY_PATH="${pkgs.lib.makeLibraryPath [
  pkgs.stdenv.cc.cc.lib
  pkgs.unixODBC
  pkgs.unixODBCDrivers.msodbcsql18
  pkgs.zlib
]}''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

mkdir -p .odbc
DRIVER_PATH=$(ls ${pkgs.unixODBCDrivers.msodbcsql18}/lib/libmsodbcsql*.so* 2>/dev/null | head -1)
if [ -n "$DRIVER_PATH" ]; then
  cat > .odbc/odbcinst.ini <<EOF
[ODBC Driver 18 for SQL Server]
Description=Microsoft ODBC Driver 18 for SQL Server
Driver=$DRIVER_PATH
UsageCount=1
EOF
  export ODBCSYSINI="$(pwd)/.odbc"
  export ODBCINI="$(pwd)/.odbc/odbc.ini"
fi
```

Verify registration anytime with:

```bash
odbcinst -q -d
```

### Option B: Zero-File Direct Driver Path (No `.odbc/` Directory Written)

If you prefer not to create a `.odbc/` directory in the working tree, export the resolved `.so` path and pass it directly as the driver string:

```bash
MSODBC_DRIVER=$(ls ${pkgs.unixODBCDrivers.msodbcsql18}/lib/libmsodbcsql*.so* 2>/dev/null | head -1)
export MSODBC_DRIVER
```

In R: `DBI::dbConnect(odbc::odbc(), driver = Sys.getenv("MSODBC_DRIVER"), ...)`
In Python: `pyodbc.connect(f"Driver={os.environ['MSODBC_DRIVER']};Server=...;...")`

---

## 2. Headless Azure CLI & Entra ID MFA

### Pin `azure-cli` from a Stable Branch

`azure-cli` has a huge Python dependency graph and frequently breaks on `nixos-unstable` (e.g., during Python minor-version transitions). Pull it from a stable nixpkgs input:

```nix
inputs = {
  nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  nixpkgs-stable.url = "github:NixOS/nixpkgs/nixos-24.11";
};
# ...
pkgs-stable = import nixpkgs-stable { inherit system; config.allowUnfree = true; };
# Include `pkgs-stable.azure-cli` in packages
```

> **Remember:** Always add `unset PYTHONPATH` in `shellHook` when `azure-cli` is in `packages`, so its bundled Python dependencies don't leak into your project's `.venv` or Jupyter kernels!

### Headless Device-Code Login

On headless Linux servers (over SSH), authenticate with:

```bash
az login --tenant <YOUR_TENANT_ID> --use-device-code --allow-no-subscriptions
```

- `--allow-no-subscriptions` is **required** for accounts that hold database/warehouse access without owning an Azure subscription (otherwise `az login` fails).
- **MSAL cache corruption fix:** If `az` fails with a pickle/MSAL cache error after a CLI update, clear the cache and re-login:
  ```bash
  rm -f ~/.azure/msal_http_cache.bin
  ```

### Passing an Entra ID Token to `pyodbc`

```python
import os
import struct
import pyodbc
from azure.identity import AzureCliCredential

credential = AzureCliCredential()
token = credential.get_token("https://database.windows.net/.default").token
token_bytes = token.encode("UTF-16-LE")
token_struct = struct.pack(f"<I{len(token_bytes)}s", len(token_bytes), token_bytes)

SQL_COPT_SS_ACCESS_TOKEN = 1256
conn = pyodbc.connect(
    f"Driver={{ODBC Driver 18 for SQL Server}};"
    f"Server={os.environ['DB_SERVER']};"
    f"Database={os.environ['DB_DATABASE']};"
    f"Encrypt=yes;TrustServerCertificate=no;",
    attrs_before={SQL_COPT_SS_ACCESS_TOKEN: token_struct},
)
```

---

## 3. Spark, Databricks, DuckDB & Local Replicas

### Local PySpark & Databricks Connect

- **Java runtime:** Add `pkgs.openjdk17` (or `pkgs.jdk17_headless`) to `packages` and export `export JAVA_HOME="${pkgs.openjdk17}"` in `shellHook` so local `pyspark` unit tests work offline.
- **Databricks CLI:** `pkgs.databricks-cli` (unfree — allow via `allowUnfreePredicate`).
- **Python client packages:** In a `uv` `.venv`, pin `databricks-connect` to match your remote runtime (e.g. `'databricks-connect~=16.4'`), alongside `databricks-sdk`, `'databricks-sql-connector[pyarrow]'`, `deltalake`, `polars`, and `duckdb`.
- **R + Databricks Connect:** Combine `sparklyr` + `pysparklyr` + `reticulate` in `rWrapper.override`.
- **Docker-backed local database/Spark replicas:** Pair Nix's client tools (`pkgs.docker`, `pkgs.docker-compose`, `pkgs.sqlcmd`, `pkgs.duckdb`, `pkgs.sqlite`) with a `docker-compose.yml` running a local SQL Server or Spark+Delta container. Nix provides the CLI; the host OS runs the Docker daemon.

---

## 4. Kubernetes & OpenShift Tooling

```nix
packages = [
  pkgs.openshift       # `oc` CLI
  pkgs.kubectl
  pkgs.kubernetes-helm # `helm`
  pkgs.jq
  pkgs.yq-go           # YAML editing for pod/deployment specs
  pkgs.curl
  pkgs.openssl
];
```

---

## 5. Trusting Corporate / Private TLS CAs in Nix Shells

**The Problem:** Nix-built `curl`, Python `requests`/`httpx`, and R `httr2` trust `NIX_SSL_CERT_FILE`, which points to nixpkgs' `cacert` bundle. That bundle contains public CAs only — it does **not** include your organization's internal root CA or TLS-inspecting proxy certificate.

**Never** work around this by disabling TLS verification (`-k`, `verify=False`). Instead, point TLS consumers at the host CA bundle — and optionally merge a custom internal root PEM into an atomic bundle under `~/.cache/`:

```bash
# Preserve any CURL_CA_BUNDLE explicitly passed by the caller
_caller_ca="''${CURL_CA_BUNDLE:-}"

# Detect the host OS CA bundle (RHEL/Fedora vs Debian/Ubuntu)
_ca=""
for _ca_candidate in /etc/pki/tls/certs/ca-bundle.crt /etc/ssl/certs/ca-certificates.crt; do
  if [ -f "$_ca_candidate" ]; then
    _ca="$_ca_candidate"
    break
  fi
done

if [ -n "$_ca" ]; then
  export SSL_CERT_FILE="$_ca"
  export CURL_CA_BUNDLE="$_ca"
  export NIX_SSL_CERT_FILE="$_ca"
  export REQUESTS_CA_BUNDLE="$_ca"
fi

if [ -n "$_caller_ca" ]; then
  export CURL_CA_BUNDLE="$_caller_ca"
else
  # Optional: merge a custom internal root CA PEM with the host bundle
  _custom_ca="''${CUSTOM_CA_FILE:-$HOME/certs/internal-root-ca.pem}"
  if [ -f "$_custom_ca" ]; then
    _cdir="''${XDG_CACHE_HOME:-$HOME/.cache}/nix-tls"
    if mkdir -p "$_cdir" 2>/dev/null; then
      _combined="$_cdir/ca-bundle-combined.pem"
      _tmp=$(mktemp "$_cdir/ca-bundle.XXXXXX")
      { [ -n "$_ca" ] && cat "$_ca"; printf '\n'; cat "$_custom_ca"; } > "$_tmp" \
        && mv "$_tmp" "$_combined" \
        && export SSL_CERT_FILE="$_combined" \
        && export CURL_CA_BUNDLE="$_combined" \
        && export NIX_SSL_CERT_FILE="$_combined" \
        && export REQUESTS_CA_BUNDLE="$_combined"
      rm -f "$_tmp" 2>/dev/null || true
      unset _tmp
    fi
    unset _cdir _combined
  fi
  unset _custom_ca
fi
unset _ca _ca_candidate _caller_ca
```

> **Note for R (`httr2` / `libcurl`):** Some `libcurl` builds do not read `CURL_CA_BUNDLE` automatically — pass `cainfo = Sys.getenv("CURL_CA_BUNDLE")` explicitly in `httr2::req_options()` if needed.
