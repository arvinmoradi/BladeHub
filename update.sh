#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

ROOT_DIR="${BLADEHUB_DIR:-/opt/bladehub}"
APP_DIR="$ROOT_DIR/app"
SHARED_DIR="$ROOT_DIR/shared"
CONFIG_FILE="$SHARED_DIR/config/backend.env"
UPLOAD_DIR="$SHARED_DIR/uploads"
BACKUP_DIR="$SHARED_DIR/backups"
APP_USER="bladehub"
APP_GROUP="$(id -gn "$APP_USER" 2>/dev/null || echo bladehub)"

fail() { echo "ERROR: $* Persistent data and configuration were left in place." >&2; exit 1; }
[[ "${EUID}" -eq 0 ]] || fail "Run as root."
exec 9>/run/lock/bladehub-lifecycle.lock
flock -n 9 || fail "Another BladeHub install/update/uninstall is running."
[[ -d "$APP_DIR/.git" ]] || fail "App checkout is missing at $APP_DIR. Run install.sh to repair it."
[[ -f "$CONFIG_FILE" ]] || fail "Private config is missing at $CONFIG_FILE; refusing to generate replacement settings."
[[ -L "$APP_DIR/backend/.env" && "$(readlink -f "$APP_DIR/backend/.env")" == "$(readlink -f "$CONFIG_FILE")" ]] || fail "Backend environment link does not point to shared config."
dirty="$(git -C "$APP_DIR" status --porcelain --untracked-files=all)"
if [[ "$dirty" == '?? package-lock.json' ]]; then
  lock_backup="$SHARED_DIR/recovery/package-lock-update-$(date -u +%Y%m%dT%H%M%SZ).json"
  [[ ! -e "$lock_backup" ]] || fail "Recovery copy already exists: $lock_backup"
  mv -- "$APP_DIR/package-lock.json" "$lock_backup"
  dirty=""
fi
[[ -z "$dirty" ]] || fail "App checkout has local changes. Back them up or commit them before updating."
[[ "$(git -C "$APP_DIR" remote get-url origin)" == "https://github.com/arvinmoradi/bladehub.git" || "$(git -C "$APP_DIR" remote get-url origin)" == "git@github.com:arvinmoradi/bladehub.git" ]] || fail "Unexpected Git origin; refusing to replace source."
install -d -o "$APP_USER" -g "$APP_GROUP" -m 0750 "$UPLOAD_DIR" "$BACKUP_DIR" "$SHARED_DIR/recovery"

PORT="$(awk -F= '$1=="PORT" {sub(/^[^=]*=/,"");print;exit}' "$CONFIG_FILE")"
[[ "$PORT" =~ ^[0-9]+$ ]] || fail "PORT is invalid in shared configuration."
printf '[1/6] Checking database and saving a pre-update backup...\n'
systemctl is-active --quiet postgresql || systemctl start postgresql
sudo -u postgres psql -v ON_ERROR_STOP=1 -tAc "SELECT 1 FROM pg_database WHERE datname = 'bladehub'" | grep -q 1 || fail "Database bladehub is unavailable."
backup_file="$BACKUP_DIR/bladehub-before-update-$(date -u +%Y%m%dT%H%M%SZ).dump"
sudo -u postgres pg_dump -Fc --no-owner bladehub > "$backup_file"
chown root:root "$backup_file"
chmod 0600 "$backup_file"

printf '[2/6] Fetching the stable main branch...\n'
git -C "$APP_DIR" fetch --depth 1 origin main
[[ "$(git -C "$APP_DIR" branch --show-current)" == main ]] || fail "Checkout is not on main; refusing to switch branches during update."
git -C "$APP_DIR" merge --ff-only origin/main
chown -R "$APP_USER:$APP_GROUP" "$APP_DIR"

printf '[3/6] Installing dependencies and generating Prisma client...\n'
sudo -u "$APP_USER" npm --prefix "$APP_DIR" install --no-audit --no-fund --package-lock=false
sudo -u "$APP_USER" npm --prefix "$APP_DIR" --workspace backend run db:generate

printf '[4/6] Applying schema changes without resetting the database...\n'
if [[ -d "$APP_DIR/backend/prisma/migrations" ]] && find "$APP_DIR/backend/prisma/migrations" -mindepth 1 -maxdepth 1 -type d -print -quit | grep -q .; then
  sudo -u "$APP_USER" npm --prefix "$APP_DIR" --workspace backend run db:migrate
else
  sudo -u "$APP_USER" npm --prefix "$APP_DIR" --workspace backend run db:push
fi

printf '[5/6] Building the frontend and restarting the API...\n'
sudo -u "$APP_USER" npm --prefix "$APP_DIR" run build
nginx -t
legacy_pm2="$(command -v pm2 || true)"
if [[ -n "$legacy_pm2" ]]; then
  for legacy_pm2_home in "$ROOT_DIR/.pm2" "$SHARED_DIR/pm2"; do
    if [[ -d "$legacy_pm2_home" ]] && sudo -u "$APP_USER" env PM2_HOME="$legacy_pm2_home" pm2 describe bladehub-api >/dev/null 2>&1; then
      sudo -u "$APP_USER" env PM2_HOME="$legacy_pm2_home" pm2 delete bladehub-api
      sudo -u "$APP_USER" env PM2_HOME="$legacy_pm2_home" pm2 save
    fi
  done
fi
if [[ -f /etc/systemd/system/pm2-bladehub.service ]]; then
  systemctl disable --now pm2-bladehub.service
  cp -a -- /etc/systemd/system/pm2-bladehub.service "$SHARED_DIR/recovery/pm2-bladehub-update-$(date -u +%Y%m%dT%H%M%SZ).service"
  rm -- /etc/systemd/system/pm2-bladehub.service
fi
systemctl daemon-reload
if systemctl is-active --quiet bladehub-api.service; then systemctl restart bladehub-api.service; else systemctl start bladehub-api.service; fi

printf '[6/6] Checking application health...\n'
healthy=false
for attempt in {1..30}; do
  if curl -fsS "http://127.0.0.1:$PORT/api/v1/health" | grep -q '"database":"connected"'; then healthy=true; break; fi
  sleep 1
done
[[ "$healthy" == true ]] || fail "API health check failed. Inspect the bladehub-api systemd journal; pre-update DB backup is $backup_file."
APP_ORIGIN="$(sed -n 's/^APP_ORIGIN=//p' "$CONFIG_FILE" | head -n1)"
if [[ "$APP_ORIGIN" == https://* ]]; then
  host="${APP_ORIGIN#https://}"; host="${host%%/*}"; host="${host%%:*}"
  frontend="$(curl -fsS --max-time 10 --resolve "$host:443:127.0.0.1" "https://$host/" || true)"
else
  host="${APP_ORIGIN#http://}"; host="${host%%/*}"
  frontend="$(curl -fsS --max-time 10 -H "Host: $host" http://127.0.0.1/ || true)"
fi
[[ "$frontend" == *BladeHub* || "$frontend" == *id=\"root\"* ]] || fail "Nginx frontend check failed. Pre-update database backup is $backup_file."
echo "BladeHub update is healthy. Database backup: $backup_file"
