#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
ROOT_DIR="${BLADEHUB_DIR:-/opt/bladehub}"
APP_DIR="$ROOT_DIR/app"
CONFIG_FILE="$ROOT_DIR/.env"
REPO_URL="https://github.com/arvinmoradi/bladehub.git"
fail(){ echo "BladeHub installer: $*" >&2; exit 1; }
[[ $EUID -eq 0 ]] || fail 'Run with sudo or as root.'
[[ "$ROOT_DIR" == /* && "$ROOT_DIR" != / && ! -L "$ROOT_DIR" ]] || fail 'BLADEHUB_DIR must be an absolute, non-root, non-symlink path.'
[[ -r /etc/os-release ]] || fail 'Cannot identify Linux distribution.'
. /etc/os-release
[[ ${ID:-} == ubuntu ]] || fail 'Ubuntu 24.04 or newer is required.'
case "$VERSION_ID" in 24.04|26.04) ;; *) fail "Ubuntu 24.04 or 26.04 LTS is required (found ${VERSION_ID:-unknown})." ;; esac
mkdir -p /run/lock; exec 9>/run/lock/bladehub-lifecycle.lock; flock -n 9 || fail 'Another BladeHub lifecycle operation is running.'
read -r avail_kb _ < <(df -Pk /opt | tail -n1); (( avail_kb >= 5242880 )) || fail 'At least 5 GiB free space is required under /opt.'
mem_kb="$(awk '/MemTotal/ {print $2}' /proc/meminfo)"; (( mem_kb >= 1900000 )) || fail 'At least 2 GiB RAM is recommended.'
if ! command -v docker >/dev/null || ! docker compose version >/dev/null 2>&1; then
  apt-get update
  apt-get install -y ca-certificates curl git gnupg openssl
  install -m 0755 -d /etc/apt/keyrings
  if [[ ! -s /etc/apt/keyrings/docker.gpg ]]; then curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg; chmod a+r /etc/apt/keyrings/docker.gpg; fi
  arch="$(dpkg --print-architecture)"; codename="$(. /etc/os-release && echo "$VERSION_CODENAME")"
  echo "deb [arch=$arch signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $codename stable" >/etc/apt/sources.list.d/docker.list
  apt-get update; apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi
systemctl enable --now docker
docker info >/dev/null || fail 'Docker Engine is unavailable.'
install -d -m 0755 "$ROOT_DIR" "$ROOT_DIR/data/backups" "$ROOT_DIR/logs"
if [[ -e "$APP_DIR" ]]; then
  [[ ! -L "$APP_DIR" ]] || fail "$APP_DIR is a symbolic link. Inspect it before installing."
  if [[ -d "$APP_DIR/.git" ]] && git -C "$APP_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    [[ "$(git -C "$APP_DIR" remote get-url origin 2>/dev/null)" == "$REPO_URL" ]] || fail "Existing checkout at $APP_DIR has a different origin."
    [[ -z "$(git -C "$APP_DIR" status --porcelain)" ]] || fail "Existing checkout has local changes; preserve or commit them before installing."
  else
    if [[ -d "$APP_DIR" && -z "$(find "$APP_DIR" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]]; then rmdir "$APP_DIR"
    else
      recovery="$ROOT_DIR/data/recovery/app-incomplete-$(date -u +%Y%m%dT%H%M%SZ)"
      install -d -m 0700 "$ROOT_DIR/data/recovery"; mv -- "$APP_DIR" "$recovery"
      echo "Preserved incomplete application files at $recovery."
    fi
  fi
fi
if [[ ! -d "$APP_DIR/.git" ]]; then git clone --depth 1 --branch main "$REPO_URL" "$APP_DIR"; else git -C "$APP_DIR" fetch --depth 1 origin main; git -C "$APP_DIR" merge --ff-only origin/main; fi
cd "$APP_DIR"
if [[ -f "$APP_DIR/.env" && ! -L "$APP_DIR/.env" && ! -f "$CONFIG_FILE" ]]; then cp -p -- "$APP_DIR/.env" "$CONFIG_FILE"; chmod 0600 "$CONFIG_FILE"; fi
if [[ ! -f "$CONFIG_FILE" ]]; then
  if [[ -t 0 ]]; then read -r -p 'Domain name (blank for localhost): ' domain; read -r -p 'OWNER username: ' owner; read -r -s -p 'OWNER password (12+ chars): ' owner_password; echo; read -r -p 'OWNER email (optional): ' email; else fail 'Create .env from .env.example and rerun for non-interactive installation.'; fi
  [[ "$owner" =~ ^[a-zA-Z0-9_.-]{3,64}$ ]] || fail 'OWNER username must use 3-64 letters, numbers, dots, underscores or hyphens.'
  [[ -z "$domain" || "$domain" =~ ^([a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[A-Za-z]{2,63}$ ]] || fail 'Invalid domain name.'
  [[ -z "$email" || "$email" =~ ^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$ ]] || fail 'Invalid certificate email address.'
  [[ ${#owner_password} -ge 12 ]] || fail 'OWNER password must have at least 12 characters.'
  db_password="$(openssl rand -hex 32)"; jwt_secret="$(openssl rand -hex 48)"; owner_password_b64="$(printf %s "$owner_password" | base64 -w0)"
  app_origin="http://$(hostname -I | awk '{print $1}')"; caddy_site=':80'; cookie_secure=false
  if [[ -n "$domain" ]]; then app_origin="https://$domain"; caddy_site="$domain"; cookie_secure=true; fi
  cat >"$CONFIG_FILE" <<EOF
NODE_ENV=production
PORT=4100
DOMAIN=${domain:-localhost}
CADDY_SITE=$caddy_site
ACME_EMAIL=$email
APP_ORIGIN=$app_origin
COOKIE_SECURE=$cookie_secure
SESSION_TTL_HOURS=12
POSTGRES_DB=bladehub
POSTGRES_USER=bladehub
POSTGRES_PASSWORD=$db_password
DATABASE_URL=postgresql://bladehub:$db_password@postgres:5432/bladehub?schema=public
JWT_SECRET=$jwt_secret
OWNER_USERNAME=$owner
OWNER_PASSWORD_B64=$owner_password_b64
UPLOAD_DIR=/var/lib/bladehub/uploads
BACKUP_DIR=/var/lib/bladehub/backups
MAX_UPLOAD_MB=8
USD_PROVIDER=manual
USD_CACHE_TTL_MINUTES=30
EOF
  chmod 0600 "$CONFIG_FILE"; unset owner_password owner_password_b64 db_password jwt_secret
else echo "Keeping existing production config at $CONFIG_FILE."; fi
if [[ -L "$APP_DIR/.env" ]]; then
  if [[ "$(readlink -f "$APP_DIR/.env")" != "$(readlink -f "$CONFIG_FILE")" ]]; then
    legacy_target="$(readlink -f "$APP_DIR/.env")"
    [[ "$legacy_target" == "$ROOT_DIR/shared/config/"* ]] || fail 'App .env symlink points outside the protected configuration file.'
    install -d -m 0700 "$ROOT_DIR/data/recovery"
    mv -- "$APP_DIR/.env" "$ROOT_DIR/data/recovery/app-env-link-$(date -u +%Y%m%dT%H%M%SZ)"
    ln -s ../.env "$APP_DIR/.env"
  fi
elif [[ -e "$APP_DIR/.env" ]]; then
  install -d -m 0700 "$ROOT_DIR/data/recovery"
  mv -- "$APP_DIR/.env" "$ROOT_DIR/data/recovery/app-env-$(date -u +%Y%m%dT%H%M%SZ)"
  ln -s ../.env "$APP_DIR/.env"
else ln -s ../.env "$APP_DIR/.env"; fi
DOMAIN="$(sed -n 's/^DOMAIN=//p' "$CONFIG_FILE" | head -n1)"
APP_ORIGIN="$(sed -n 's/^APP_ORIGIN=//p' "$CONFIG_FILE" | head -n1)"
DOMAIN="${DOMAIN:-localhost}"; APP_ORIGIN="${APP_ORIGIN:-https://$DOMAIN}"
APP_SCHEME="${APP_ORIGIN%%://*}"
legacy_dump=''
legacy_marker="$ROOT_DIR/data/legacy-migration-complete"
if [[ ! -f "$legacy_marker" && ( -f "$ROOT_DIR/shared/config/backend.env" || -d "$ROOT_DIR/shared/uploads" ) ]]; then
  echo 'Legacy bare-metal data detected. Creating a PostgreSQL dump before switching to Docker.'
  if ! command -v pg_dump >/dev/null; then apt-get update; apt-get install -y postgresql-client; fi
  systemctl is-active --quiet postgresql || fail 'Legacy uploads/configuration exist but host PostgreSQL is not active. No data was changed; start/restore the old PostgreSQL service and rerun.'
  legacy_dump="$ROOT_DIR/data/backups/legacy-postgres-$(date -u +%Y%m%dT%H%M%SZ).dump"
  runuser -u postgres -- pg_dump --format=custom --no-owner --no-privileges bladehub >"$legacy_dump"
  runuser -u postgres -- pg_restore --list "$legacy_dump" >/dev/null
  chmod 0600 "$legacy_dump"
fi
if [[ -d "$ROOT_DIR/shared/backups" ]]; then cp -a -n -- "$ROOT_DIR/shared/backups/." "$ROOT_DIR/data/backups/"; fi
if systemctl is-active --quiet bladehub-api.service; then
  install -d -m 0700 "$ROOT_DIR/data/recovery"
  cp -a /etc/systemd/system/bladehub-api.service "$ROOT_DIR/data/recovery/bladehub-api-before-docker.service" 2>/dev/null || true
  systemctl disable --now bladehub-api.service
fi
if [[ -L /etc/nginx/sites-enabled/bladehub ]]; then
  install -d -m 0700 "$ROOT_DIR/data/recovery"
  cp -a /etc/nginx/sites-available/bladehub "$ROOT_DIR/data/recovery/nginx-bladehub-before-docker.conf" 2>/dev/null || true
  rm -- /etc/nginx/sites-enabled/bladehub
  nginx -t && systemctl reload nginx
fi
docker compose build
docker compose up -d postgres redis migrate
docker compose up -d backend
if [[ -n "$legacy_dump" ]]; then
  legacy_name="$(basename "$legacy_dump")"
  docker compose exec -T backend sh -c 'cat > "/var/lib/bladehub/backups/$1"' copy "$legacy_name" <"$legacy_dump"
  docker compose exec -T backend sh -c 'PGPASSWORD="$POSTGRES_PASSWORD" pg_restore --clean --if-exists --single-transaction --no-owner --no-privileges --host postgres --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" "/var/lib/bladehub/backups/$1"' restore "$legacy_name"
  if [[ -d "$ROOT_DIR/shared/uploads" ]]; then
    tar -C "$ROOT_DIR/shared/uploads" -czf - . | docker compose exec -T backend tar -xzf - -C /var/lib/bladehub/uploads
  fi
  docker compose stop backend
  docker compose run --rm migrate
  docker compose up -d backend
  touch "$legacy_marker"; chmod 0600 "$legacy_marker"
fi
docker compose exec -T backend node src/bootstrap-owner.js
sed -i '/^OWNER_PASSWORD_B64=/d' .env
docker compose up -d
ok=false; for _ in {1..60}; do
  if [[ "$APP_SCHEME" == https ]]; then
    healthy="$(curl -fsS --max-time 5 --resolve "$DOMAIN:443:127.0.0.1" "https://$DOMAIN/api/v1/health" 2>/dev/null || true)"
    http_status="$(curl -sS --max-time 5 -o /dev/null -w '%{http_code}' http://127.0.0.1/ -H "Host: $DOMAIN" 2>/dev/null || true)"
    [[ "$http_status" == 301 || "$http_status" == 308 ]] || healthy=''
  else healthy="$(curl -fsS --max-time 5 http://127.0.0.1/api/v1/health -H "Host: $DOMAIN" 2>/dev/null || true)"; fi
  if docker compose ps --status running | grep -q backend && [[ "$healthy" == *connected* ]]; then ok=true; break; fi
  sleep 2
done
[[ $ok == true ]] || { docker compose ps; docker compose logs --tail=100 backend; fail 'Backend health check did not succeed; installation is incomplete.'; }
install -m 0755 scripts/cli.sh /usr/local/bin/bladehub
install -D -m 0755 scripts/repair.sh /usr/local/libexec/bladehub-repair
printf '\nBladeHub is running. Dashboard: %s\nInstallation: %s\nPersistent named Docker volumes: postgres_data, uploads, backups, caddy_data\n' "${APP_ORIGIN:-https://localhost}" "$APP_DIR"
