#!/usr/bin/env bash
# restore-nix-bind-mount.sh — Restore a multi-user Nix installation after an OS
# root-filesystem rebuild when the Nix store lives on a persistent data volume.
#
# Background:
#   When a server's root filesystem is re-imaged while a persistent data disk
#   (e.g. /data/nix, /opt/nix, or /app/nix) is preserved, the rebuild wipes:
#     1. the /nix bind mount and its /etc/fstab entry
#     2. the nix-daemon systemd unit files in /etc/systemd/system
#     3. /etc/nix/nix.conf (experimental-features + build-users-group)
#     4. /etc/profile.d/nix.sh (PATH hook)
#     5. optionally the nixbld group/users if /etc/passwd was reset
#
#   IMPORTANT: /nix MUST be a bind mount, NEVER a symlink. The nix-daemon
#   refuses to run if /nix is a symlink:
#     "error: the path '"/nix"' is a symlink; this is not allowed for the Nix store"
#
# Usage:
#   sudo STORE_ROOT=/data/nix bash scripts/restore-nix-bind-mount.sh
#
# Environment variables:
#   STORE_ROOT     Persistent Nix directory containing store/ and var/ (default: /data/nix)
#   NIXBLD_COUNT   Number of nixbld build users to ensure exist (default: 32)
set -euo pipefail

STORE_ROOT="${STORE_ROOT:-/data/nix}"
NIXBLD_COUNT="${NIXBLD_COUNT:-32}"
SYS_PROFILE="/nix/var/nix/profiles/default"

if [ "$(id -u)" -ne 0 ]; then
  echo "Error: run with sudo (e.g. sudo STORE_ROOT=$STORE_ROOT bash $0)" >&2
  exit 1
fi

if [ ! -d "$STORE_ROOT/store" ]; then
  echo "Error: no Nix store found at '$STORE_ROOT/store'." >&2
  echo "Set STORE_ROOT to the persistent directory holding store/ and var/." >&2
  exit 1
fi

# 1. /nix bind mount (replace any symlink or stale empty directory)
if [ -L /nix ]; then
  rm /nix
fi
mkdir -p /nix
if ! mountpoint -q /nix; then
  mount --bind "$STORE_ROOT" /nix
  echo "Mounted $STORE_ROOT on /nix"
fi
if ! grep -qE '^\S+\s+/nix\s' /etc/fstab; then
  echo "$STORE_ROOT /nix none bind 0 0" >> /etc/fstab
  echo "Added /nix bind mount to /etc/fstab"
fi

# 2. nix-daemon systemd units — COPY (not symlink) so systemd can read them
#    during early boot before the /nix bind mount is mounted.
cp -L "$SYS_PROFILE/lib/systemd/system/nix-daemon.service" /etc/systemd/system/
cp -L "$SYS_PROFILE/lib/systemd/system/nix-daemon.socket" /etc/systemd/system/
systemctl daemon-reload
systemctl enable nix-daemon.socket nix-daemon.service >/dev/null
echo "Installed and enabled nix-daemon systemd units"

# 3. nixbld build group and users
if ! getent group nixbld >/dev/null; then
  groupadd -r nixbld
  for i in $(seq 1 "$NIXBLD_COUNT"); do
    useradd -r -g nixbld -G nixbld -d /var/empty -s /usr/sbin/nologin "nixbld$i"
  done
  echo "Recreated nixbld group and $NIXBLD_COUNT build users"
fi

# 4. /etc/nix/nix.conf
mkdir -p /etc/nix
if [ ! -f /etc/nix/nix.conf ]; then
  printf 'experimental-features = nix-command flakes\nbuild-users-group = nixbld\n' > /etc/nix/nix.conf
  echo "Recreated /etc/nix/nix.conf"
fi

# 5. System-wide PATH hook
if [ ! -f /etc/profile.d/nix.sh ]; then
  echo 'export PATH=/nix/var/nix/profiles/default/bin:$HOME/.nix-profile/bin:$PATH' > /etc/profile.d/nix.sh
  echo "Recreated /etc/profile.d/nix.sh"
fi

# 6. Restart nix-daemon.service (do NOT restart nix-daemon.socket while the
#    service is active; systemd refuses with "Socket service already active").
systemctl restart nix-daemon.service

# 7. Verify
export PATH="$SYS_PROFILE/bin:$PATH"
nix --version
nix store ping
echo "OK — open a new login shell (to pick up /etc/profile.d/nix.sh) and run: nix develop"
