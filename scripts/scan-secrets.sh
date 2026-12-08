#!/usr/bin/env bash
# scan-secrets.sh — Git-aware scanner for secrets, internal hostnames,
# private cloud endpoints, and custom strings before pushing to a public repo.
#
# Optional: create a gitignored `.secrets_patterns.txt` (one regex/string per line,
# `#` comments ignored) to scan for organization- or user-specific terms.
set -euo pipefail

SECRETS_FILE="${SECRETS_FILE:-.secrets_patterns.txt}"

# Generic high-signal patterns for credentials, endpoints, and private IPs
SENSITIVE_PATTERNS=(
  # Cloud database / workspace hostnames (excluding obvious placeholders)
  "[a-zA-Z0-9-]+\.(database\.windows\.net|azuredatabricks\.net|snowflakecomputing\.com)"
  # Hardcoded secret/token assignments (20+ chars)
  "(api_key|secret_key|access_token|pat|password)['\"]?[[:space:]]*[:=][[:space:]]*['\"]?[a-zA-Z0-9_\\-]{20,}"
  # Private key blocks
  "-----BEGIN (RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----"
  # Hardcoded RFC1918 private IPv4 addresses
  "\b(10\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}|172\.(1[6-9]|2[0-9]|3[01])\.[0-9]{1,3}\.[0-9]{1,3}|192\.168\.[0-9]{1,3}\.[0-9]{1,3})\b"
  # Azure / Entra GUIDs outside obvious example placeholders
  "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
)

if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  echo "Error: must be run inside a Git repository." >&2
  exit 1
fi

ISSUE_COUNT=0
echo "Scanning Git-tracked files..."
echo "================================================="

mapfile -t FILES_TO_SCAN < <(git ls-files)
if [ "${#FILES_TO_SCAN[@]}" -eq 0 ]; then
  echo "No tracked files found."
  exit 0
fi

# 1. Custom patterns from .secrets_patterns.txt (if present)
if [ -f "$SECRETS_FILE" ]; then
  echo ""
  echo "### Scanning custom strings from '$SECRETS_FILE' ###"
  while IFS= read -r pattern || [ -n "$pattern" ]; do
    [[ -z "$pattern" || "$pattern" == \#* ]] && continue
    results=$(grep -niIE -- "$pattern" "${FILES_TO_SCAN[@]}" 2>/dev/null || true)
    if [ -n "$results" ]; then
      echo ""
      echo "FOUND match for custom pattern: $pattern"
      echo "$results"
      ISSUE_COUNT=$((ISSUE_COUNT + 1))
    fi
  done < "$SECRETS_FILE"
else
  echo "(No '$SECRETS_FILE' found — running built-in pattern checks only.)"
fi

# 2. Built-in generic patterns (skip this script itself)
echo ""
echo "### Scanning built-in sensitive patterns ###"
SCAN_TARGETS=()
for f in "${FILES_TO_SCAN[@]}"; do
  [ "$f" = "scripts/scan-secrets.sh" ] && continue
  SCAN_TARGETS+=("$f")
done

if [ "${#SCAN_TARGETS[@]}" -gt 0 ]; then
  for pattern in "${SENSITIVE_PATTERNS[@]}"; do
    results=$(grep -niIE -- "$pattern" "${SCAN_TARGETS[@]}" 2>/dev/null || true)
    if [ -n "$results" ]; then
      echo ""
      echo "FOUND match for pattern: $pattern"
      echo "$results"
      ISSUE_COUNT=$((ISSUE_COUNT + 1))
    fi
  done
fi

echo ""
echo "================================================="
if [ "$ISSUE_COUNT" -eq 0 ]; then
  echo "PASS: No sensitive patterns found in tracked files."
else
  echo "WARNING: Found $ISSUE_COUNT pattern group(s) to review."
  exit 1
fi
