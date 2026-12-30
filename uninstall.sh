#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="${BLADEHUB_DIR:-/opt/bladehub}"; APP_DIR="$ROOT_DIR/app"
[[ $EUID -eq 0 ]] || { echo 'Run as root.' >&2; exit 1; }
[[ "$ROOT_DIR" == /* && "$ROOT_DIR" != / && ! -L "$ROOT_DIR" && ! -L "$APP_DIR" ]] || { echo 'Unsafe installation path; refusing uninstall.' >&2; exit 1; }
exec 9>/run/lock/bladehub-lifecycle.lock; flock -n 9 || { echo 'Another lifecycle operation is running.' >&2; exit 1; }
[[ -f "$APP_DIR/docker-compose.yml" ]] || { echo 'BladeHub Compose project not found.' >&2; exit 1; }
cd "$APP_DIR"
read -r -p 'Remove BladeHub containers and application code, preserving database, uploads, backups and certificates? [y/N] ' answer
[[ "$answer" =~ ^[Yy]$ ]] || exit 0
docker compose down --remove-orphans
if systemctl is-enabled --quiet bladehub-api.service 2>/dev/null; then systemctl disable --now bladehub-api.service; elif systemctl is-active --quiet bladehub-api.service 2>/dev/null; then systemctl stop bladehub-api.service; fi
if [[ -L /etc/nginx/sites-enabled/bladehub ]]; then rm -- /etc/nginx/sites-enabled/bladehub; nginx -t && systemctl reload nginx; fi
read -r -p 'Delete named volumes, /opt/bladehub/.env, legacy shared files, and legacy host database/role? Type DELETE ALL DATA: ' confirm
if [[ $confirm == 'DELETE ALL DATA' ]]; then
  docker compose down --volumes --remove-orphans
  if systemctl is-active --quiet postgresql && command -v dropdb >/dev/null; then runuser -u postgres -- dropdb --if-exists bladehub; runuser -u postgres -- dropuser --if-exists bladehub; fi
  rm -f /etc/systemd/system/bladehub-api.service /etc/nginx/sites-available/bladehub
  systemctl daemon-reload
  nginx -t && systemctl reload nginx || true
  rm -rf -- "$ROOT_DIR/data" "$ROOT_DIR/shared" "$ROOT_DIR/logs" "$APP_DIR"
  rm -f -- "$ROOT_DIR/.env"
else
  echo 'Persistent volumes and host data were preserved.'
  rm -rf -- "$APP_DIR"
fi
rm -f /usr/local/bin/bladehub
echo 'BladeHub containers and application code removed.'
