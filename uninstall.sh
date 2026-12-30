#!/usr/bin/env bash
set -Eeuo pipefail
APP_DIR="${BLADEHUB_DIR:-/opt/bladehub}"
APP_USER="bladehub"
[[ "${EUID}" -eq 0 ]] || { echo "Run as root." >&2; exit 1; }
read -r -p "Stop BladeHub and remove its Nginx configuration? [y/N] " answer
[[ "$answer" =~ ^[Yy]$ ]] || { echo "Cancelled."; exit 0; }
read -r -p "Remove application code and uploads? Type REMOVE FILES to confirm, or press Enter to preserve them: " files
read -r -p "Drop PostgreSQL database and role? Type DROP DATABASE to confirm, or press Enter to preserve them: " database
sudo -u "$APP_USER" env PM2_HOME="$APP_DIR/.pm2" pm2 delete bladehub-api || true
sudo -u "$APP_USER" env PM2_HOME="$APP_DIR/.pm2" pm2 save || true
rm -f /etc/nginx/sites-enabled/bladehub /etc/nginx/sites-available/bladehub
nginx -t && systemctl reload nginx
if [[ "$database" == "DROP DATABASE" ]]; then sudo -u postgres dropdb --if-exists bladehub; sudo -u postgres dropuser --if-exists bladehub; fi
if [[ "$files" == "REMOVE FILES" ]]; then
  resolved="$(realpath -m "$APP_DIR")"
  [[ "$resolved" == /opt/bladehub || "$resolved" == /opt/bladehub/* ]] || { echo "Refusing to remove unexpected path: $resolved" >&2; exit 1; }
  rm -rf -- "$resolved"
else
  echo "Application files and uploads preserved at $APP_DIR"
fi
echo "BladeHub service stopped. Data was removed only after the exact confirmation phrase."
