#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

ROOT_DIR="${BLADEHUB_DIR:-/opt/bladehub}"
APP_DIR="$ROOT_DIR/app"
SHARED_DIR="$ROOT_DIR/shared"
APP_USER="bladehub"
APP_GROUP="$(id -gn "$APP_USER" 2>/dev/null || echo bladehub)"

[[ "${EUID}" -eq 0 ]] || { echo "Run as root." >&2; exit 1; }
[[ "$ROOT_DIR" == /* && "$ROOT_DIR" != / ]] || { echo "Refusing unsafe BLADEHUB_DIR." >&2; exit 1; }
exec 9>/run/lock/bladehub-lifecycle.lock
flock -n 9 || { echo "Another BladeHub install/update/uninstall is running." >&2; exit 1; }
read -r -p "Stop BladeHub and disable its Nginx site? [y/N] " answer
[[ "$answer" =~ ^[Yy]$ ]] || { echo "Cancelled; nothing changed."; exit 0; }

read -r -p "Remove application code under $APP_DIR? Type REMOVE APP to confirm, or press Enter to keep it: " remove_app
read -r -p "Remove uploads, backups, and private config? Type REMOVE PERSISTENT DATA to confirm, or press Enter to preserve: " remove_state
read -r -p "Drop PostgreSQL database and role? Type DROP DATABASE to confirm, or press Enter to preserve: " drop_database
mkdir -p "$SHARED_DIR/recovery"

if systemctl is-active --quiet bladehub-api.service; then systemctl stop bladehub-api.service; fi
if systemctl is-enabled --quiet bladehub-api.service; then systemctl disable bladehub-api.service; fi
if id "$APP_USER" >/dev/null 2>&1 && command -v pm2 >/dev/null 2>&1; then
  for legacy_pm2_home in "$ROOT_DIR/.pm2" "$SHARED_DIR/pm2"; do
    if [[ -d "$legacy_pm2_home" ]] && sudo -u "$APP_USER" env PM2_HOME="$legacy_pm2_home" pm2 describe bladehub-api >/dev/null 2>&1; then
      sudo -u "$APP_USER" env PM2_HOME="$legacy_pm2_home" pm2 delete bladehub-api || true
      sudo -u "$APP_USER" env PM2_HOME="$legacy_pm2_home" pm2 save || true
    fi
  done
fi

if [[ -L /etc/nginx/sites-enabled/bladehub ]]; then
  if [[ "$(readlink -f /etc/nginx/sites-enabled/bladehub)" == "$(readlink -f /etc/nginx/sites-available/bladehub)" ]]; then
    rm -- /etc/nginx/sites-enabled/bladehub
  else
    mv -- /etc/nginx/sites-enabled/bladehub "$SHARED_DIR/recovery/nginx-enabled-bladehub-uninstalled-$(date -u +%Y%m%dT%H%M%SZ)"
  fi
elif [[ -e /etc/nginx/sites-enabled/bladehub ]]; then
  mkdir -p "$SHARED_DIR/recovery"
  mv -- /etc/nginx/sites-enabled/bladehub "$SHARED_DIR/recovery/nginx-enabled-bladehub-uninstalled-$(date -u +%Y%m%dT%H%M%SZ)"
fi
if [[ -f /etc/nginx/sites-available/bladehub ]]; then
  cp -a -- /etc/nginx/sites-available/bladehub "$SHARED_DIR/recovery/nginx-bladehub-uninstalled-$(date -u +%Y%m%dT%H%M%SZ).conf"
fi
if [[ -f /etc/nginx/sites-available/bladehub ]]; then rm -- /etc/nginx/sites-available/bladehub; fi
if [[ ! -e /etc/nginx/sites-enabled/default && ! -L /etc/nginx/sites-enabled/default ]]; then
  latest_default_target="$(find "$SHARED_DIR/recovery" -maxdepth 1 -type f -name 'nginx-default-*.target' -print | sort | tail -n1)"
  if [[ -n "$latest_default_target" ]]; then
    original_default="$(cat "$latest_default_target")"
    if [[ -f "$original_default" ]]; then ln -s "$original_default" /etc/nginx/sites-enabled/default; fi
  fi
fi
if [[ -f /etc/systemd/system/bladehub-api.service ]]; then
  cp -a -- /etc/systemd/system/bladehub-api.service "$SHARED_DIR/recovery/bladehub-api-uninstalled-$(date -u +%Y%m%dT%H%M%SZ).service"
  rm -- /etc/systemd/system/bladehub-api.service
  systemctl daemon-reload
fi
nginx -t && systemctl reload nginx

if [[ "$remove_app" == "REMOVE APP" ]]; then
  [[ ! -L "$APP_DIR" && "$(realpath -m "$APP_DIR")" == "$(realpath -m "$ROOT_DIR/app")" ]] || { echo "Refusing to remove unexpected app path." >&2; exit 1; }
  [[ "$APP_DIR" != "$ROOT_DIR" && -d "$APP_DIR" ]] && rm -rf -- "$APP_DIR"
else
  echo "Application code preserved at $APP_DIR"
fi

if [[ "$drop_database" == "DROP DATABASE" ]]; then
  sudo -u postgres dropdb --if-exists bladehub
  sudo -u postgres dropuser --if-exists bladehub
else
  echo "PostgreSQL database and role preserved."
fi

if [[ "$remove_state" == "REMOVE PERSISTENT DATA" ]]; then
  for target in "$SHARED_DIR/uploads" "$SHARED_DIR/backups" "$SHARED_DIR/config" "$SHARED_DIR/pm2" "$SHARED_DIR/install-state" "$ROOT_DIR/uploads" "$ROOT_DIR/backend/.env"; do
    [[ -e "$target" || -L "$target" ]] || continue
    [[ ! -L "$target" && ( "$target" == "$SHARED_DIR/"* || "$target" == "$ROOT_DIR/uploads" || "$target" == "$ROOT_DIR/backend/.env" ) ]] || { echo "Refusing unexpected persistent path: $target" >&2; exit 1; }
  done
  for target in "$SHARED_DIR/uploads" "$SHARED_DIR/backups" "$SHARED_DIR/config" "$SHARED_DIR/pm2" "$SHARED_DIR/install-state" "$ROOT_DIR/uploads" "$ROOT_DIR/backend/.env"; do
    [[ -e "$target" || -L "$target" ]] || continue
    rm -rf -- "$target"
  done
else
  echo "Uploads, backups, and configuration preserved under $SHARED_DIR"
  [[ ! -d "$ROOT_DIR/uploads" ]] || echo "Legacy upload copy preserved at $ROOT_DIR/uploads"
fi
echo "BladeHub service stopped. Linux service user and recovery files were preserved."
