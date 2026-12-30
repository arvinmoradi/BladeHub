#!/usr/bin/env bash
set -Eeuo pipefail
APP_DIR="${BLADEHUB_DIR:-/opt/bladehub}"
APP_USER="bladehub"
[[ "${EUID}" -eq 0 ]] || { echo "Run as root." >&2; exit 1; }
[[ -d "$APP_DIR/.git" ]] || { echo "BladeHub installation not found at $APP_DIR" >&2; exit 1; }
sudo -u "$APP_USER" git -C "$APP_DIR" fetch --depth 1 origin main
sudo -u "$APP_USER" git -C "$APP_DIR" reset --hard origin/main
sudo -u "$APP_USER" npm --prefix "$APP_DIR" install
sudo -u "$APP_USER" npm --prefix "$APP_DIR" --workspace backend run db:generate
if [[ -d "$APP_DIR/backend/prisma/migrations" ]] && find "$APP_DIR/backend/prisma/migrations" -mindepth 1 -maxdepth 1 -type d -print -quit | grep -q .; then
  sudo -u "$APP_USER" npm --prefix "$APP_DIR" --workspace backend run db:migrate
else
  echo "No checked-in migration found. Schema is unchanged by update; create and review a migration before deploying schema changes." >&2
fi
sudo -u "$APP_USER" npm --prefix "$APP_DIR" run build
PORT="$(sed -n 's/^PORT=//p' "$APP_DIR/backend/.env" | head -n1)"
PORT="${PORT:-4100}"
sudo -u "$APP_USER" env PM2_HOME="$APP_DIR/.pm2" pm2 restart bladehub-api --update-env
for attempt in {1..20}; do if curl -fsS "http://127.0.0.1:$PORT/api/v1/health" >/dev/null; then echo "BladeHub update is healthy."; exit 0; fi; sleep 1; done
echo "Health check failed. Inspect the bladehub-api PM2 logs and restore the previous release if needed." >&2
exit 1
