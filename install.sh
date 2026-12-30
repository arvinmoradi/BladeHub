#!/usr/bin/env bash
set -Eeuo pipefail
umask 027

# BladeHub keeps deployable source under app/ and persistent state under shared/.
ROOT_DIR="${BLADEHUB_DIR:-/opt/bladehub}"
APP_DIR="$ROOT_DIR/app"
SHARED_DIR="$ROOT_DIR/shared"
UPLOAD_DIR="$SHARED_DIR/uploads"
BACKUP_DIR="$SHARED_DIR/backups"
CONFIG_DIR="$SHARED_DIR/config"
RECOVERY_DIR="$SHARED_DIR/recovery"
LOG_DIR="$ROOT_DIR/logs"
CONFIG_FILE="$CONFIG_DIR/backend.env"
APP_USER="bladehub"
APP_GROUP="bladehub"
REPO_URL="https://github.com/arvinmoradi/bladehub.git"
APP_PORT="${BLADEHUB_PORT:-4100}"
DOMAIN="${BLADEHUB_DOMAIN:-}"
ADMIN_EMAIL="${BLADEHUB_EMAIL:-}"
OWNER_USERNAME="${BLADEHUB_OWNER_USERNAME:-}"
OWNER_PASSWORD="${BLADEHUB_OWNER_PASSWORD:-}"
ROLLBACK_HINT="Persistent data and configuration were preserved. Correct the reported step and rerun the same installer."

fail() { printf '\nERROR: %s\n%s\n' "$1" "$ROLLBACK_HINT" >&2; exit 1; }
on_error() { local line="$1"; printf '\nERROR: Installation stopped at line %s.\n%s\n' "$line" "$ROLLBACK_HINT" >&2; }
trap 'on_error "$LINENO"' ERR

[[ "${EUID}" -eq 0 ]] || fail "Run this installer as root (sudo bash install.sh)."
[[ -r /etc/os-release ]] || fail "Cannot identify the operating system."
. /etc/os-release
[[ "${ID:-}" == ubuntu && "${VERSION_ID%%.*}" -ge 22 ]] || fail "Ubuntu 22.04 or newer is required."
[[ "$ROOT_DIR" == /* && "$ROOT_DIR" != / ]] || fail "BLADEHUB_DIR must be an absolute, non-root path."
command -v flock >/dev/null 2>&1 || fail "The util-linux flock command is required."
exec 9>/run/lock/bladehub-lifecycle.lock
flock -n 9 || fail "Another BladeHub install/update/uninstall is running. Wait for it to finish."

read_config() {
  local key="$1" file="$2"
  [[ -f "$file" ]] || return 0
  awk -F= -v wanted="$key" '$1 == wanted { sub(/^[^=]*=/, ""); if (substr($0,1,1)=="\"" && substr($0,length($0),1)=="\"") $0=substr($0,2,length($0)-2); else if (substr($0,1,1)=="\047" && substr($0,length($0),1)=="\047") $0=substr($0,2,length($0)-2); print; exit }' "$file"
}
write_config_value() {
  local key="$1" value="$2" tmp
  tmp="$(mktemp "$CONFIG_DIR/.backend.env.XXXXXX")"
  if [[ -f "$CONFIG_FILE" ]]; then
    awk -F= -v wanted="$key" -v replacement="$value" '
      BEGIN { found=0 }
      $1 == wanted { if (!found) print wanted "=" replacement; found=1; next }
      { print }
      END { if (!found) print wanted "=" replacement }
    ' "$CONFIG_FILE" > "$tmp"
  else
    printf '%s=%s\n' "$key" "$value" > "$tmp"
  fi
  chmod 0600 "$tmp"
  chown "$APP_USER:$APP_GROUP" "$tmp"
  mv -f -- "$tmp" "$CONFIG_FILE"
}

CONFIG_WAS_PRESENT=false
[[ -f "$CONFIG_FILE" ]] && CONFIG_WAS_PRESENT=true
LEGACY_CONFIG_SOURCE=""
if [[ "$CONFIG_WAS_PRESENT" == false ]]; then
  for candidate in "$ROOT_DIR/backend/.env" "$APP_DIR/backend/.env"; do
    if [[ -f "$candidate" ]]; then CONFIG_WAS_PRESENT=true; LEGACY_CONFIG_SOURCE="$candidate"; break; fi
  done
fi
if [[ -z "$DOMAIN" && "$CONFIG_WAS_PRESENT" == true ]]; then
  source_config="$CONFIG_FILE"
  [[ -f "$source_config" ]] || source_config="$LEGACY_CONFIG_SOURCE"
  existing_origin="$(read_config APP_ORIGIN "$source_config")"
  origin_host="${existing_origin#*://}"
  origin_host="${origin_host%%/*}"
  origin_host="${origin_host%%:*}"
  if [[ -n "$origin_host" && "$origin_host" != localhost && ! "$origin_host" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then DOMAIN="$origin_host"; fi
fi
if [[ -n "$DOMAIN" ]]; then DOMAIN="${DOMAIN,,}"; fi
if [[ "$CONFIG_WAS_PRESENT" == false && -t 0 ]]; then
  read -r -p "Domain name (leave empty to use this server's IP): " DOMAIN
  if [[ -n "$DOMAIN" ]]; then read -r -p "Email for Let's Encrypt renewal notices: " ADMIN_EMAIL; fi
  read -r -p "API port [4100]: " requested_port
  APP_PORT="${requested_port:-4100}"
fi
if [[ -n "$DOMAIN" ]]; then DOMAIN="${DOMAIN,,}"; fi
if [[ -n "$DOMAIN" ]]; then
  [[ "$DOMAIN" =~ ^([a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[A-Za-z]{2,63}$ ]] || fail "Invalid domain name."
  if [[ -z "$ADMIN_EMAIL" && ! -f "/etc/letsencrypt/live/$DOMAIN/fullchain.pem" && -t 0 ]]; then read -r -p "Email for Let's Encrypt renewal notices: " ADMIN_EMAIL; fi
  if [[ -z "$ADMIN_EMAIL" && ! -f "/etc/letsencrypt/live/$DOMAIN/fullchain.pem" ]]; then fail "Set BLADEHUB_EMAIL to request the certificate for $DOMAIN."; fi
  if [[ -n "$ADMIN_EMAIL" ]]; then [[ "$ADMIN_EMAIL" =~ ^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$ ]] || fail "Invalid certificate contact email."; fi
fi
[[ "$APP_PORT" =~ ^[0-9]+$ ]] && (( APP_PORT >= 1024 && APP_PORT <= 65535 )) || fail "Port must be between 1024 and 65535."

printf '\n[1/12] Checking dependencies and installing missing packages...\n'
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y ca-certificates curl git nginx postgresql postgresql-contrib build-essential python3 ufw certbot python3-certbot-nginx sudo openssl util-linux
node_major="$(node --version 2>/dev/null | sed -E 's/^v([0-9]+).*/\1/' || true)"
if [[ "$node_major" != 22 ]]; then
  curl -fsSL https://deb.nodesource.com/setup_22.x | bash -
  apt-get install -y nodejs
fi
command -v npm >/dev/null || fail "npm was not installed with Node.js."

printf '\n[2/12] Checking the BladeHub service account...\n'
if ! id "$APP_USER" >/dev/null 2>&1; then
  getent group "$APP_GROUP" >/dev/null 2>&1 || groupadd --system "$APP_GROUP"
  useradd --system --gid "$APP_GROUP" --home-dir "$ROOT_DIR" --no-create-home --shell /usr/sbin/nologin "$APP_USER"
fi
APP_GROUP="$(id -gn "$APP_USER")"
APP_USER_HOME="$(getent passwd "$APP_USER" | cut -d: -f6)"
[[ -n "$APP_USER_HOME" ]] || fail "Could not determine the BladeHub service account home."

printf '\n[3/12] Preparing persistent directories without replacing existing data...\n'
if [[ -L "$ROOT_DIR" ]]; then fail "$ROOT_DIR is a symbolic link; inspect it and set BLADEHUB_DIR to the intended real directory."; fi
install -d -o root -g root -m 0755 "$ROOT_DIR"
install -d -o "$APP_USER" -g "$APP_GROUP" -m 0750 "$SHARED_DIR" "$UPLOAD_DIR" "$BACKUP_DIR" "$CONFIG_DIR" "$RECOVERY_DIR" "$LOG_DIR"

# Migrate the old layout by copying state, never deleting the source copy.
if [[ ! -e "$CONFIG_FILE" && -n "$LEGACY_CONFIG_SOURCE" ]]; then
  legacy_config_tmp="$(mktemp "$CONFIG_DIR/.legacy-env.XXXXXX")"
  cp -p -- "$LEGACY_CONFIG_SOURCE" "$legacy_config_tmp"
  chmod 0600 "$legacy_config_tmp"
  chown "$APP_USER:$APP_GROUP" "$legacy_config_tmp"
  mv -- "$legacy_config_tmp" "$CONFIG_FILE"
  CONFIG_WAS_PRESENT=true
  printf 'Preserved legacy environment at %s.\n' "$CONFIG_FILE"
fi
if [[ -d "$ROOT_DIR/uploads" && ! -L "$ROOT_DIR/uploads" ]]; then
  cp -a -n -- "$ROOT_DIR/uploads/." "$UPLOAD_DIR/"
fi
if [[ -d "$APP_DIR/uploads" && ! -L "$APP_DIR/uploads" ]]; then
  cp -a -n -- "$APP_DIR/uploads/." "$UPLOAD_DIR/"
fi
chown -R "$APP_USER:$APP_GROUP" "$UPLOAD_DIR"

printf '\n[4/12] Recovering or checking the application checkout...\n'
if [[ -L "$APP_DIR" ]]; then fail "$APP_DIR is a symbolic link; refusing to replace it."; fi
if [[ -e "$APP_DIR" ]]; then
  if [[ -d "$APP_DIR/.git" ]] && git -C "$APP_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    remote="$(git -C "$APP_DIR" remote get-url origin 2>/dev/null || true)"
    [[ "$remote" == "$REPO_URL" || "$remote" == "git@github.com:arvinmoradi/bladehub.git" ]] || fail "Existing app checkout has unexpected origin '$remote'; inspect it before continuing."
    dirty="$(git -C "$APP_DIR" status --porcelain --untracked-files=all)"
    if [[ "$dirty" == '?? package-lock.json' ]]; then
      lock_backup="$RECOVERY_DIR/package-lock-$(date -u +%Y%m%dT%H%M%SZ).json"
      [[ ! -e "$lock_backup" ]] || fail "Recovery copy already exists: $lock_backup"
      mv -- "$APP_DIR/package-lock.json" "$lock_backup"
      dirty=""
    fi
    [[ -z "$dirty" ]] || fail "Existing app checkout has local changes. Back them up or commit them, then rerun."
    git -C "$APP_DIR" fetch --depth 1 origin main
    current_branch="$(git -C "$APP_DIR" branch --show-current)"
    [[ "$current_branch" == main ]] || git -C "$APP_DIR" switch main
    git -C "$APP_DIR" pull --ff-only origin main
  else
    if [[ -d "$APP_DIR" ]] && [[ -z "$(find "$APP_DIR" -mindepth 1 -maxdepth 1 -print -quit)" ]]; then
      rmdir -- "$APP_DIR"
    else
      recovery_checkout="$RECOVERY_DIR/app-$(date -u +%Y%m%dT%H%M%SZ)"
      [[ ! -e "$recovery_checkout" ]] || fail "Recovery destination already exists: $recovery_checkout"
      mv -- "$APP_DIR" "$recovery_checkout"
      printf 'Moved the non-Git/incomplete app directory intact to %s.\n' "$recovery_checkout"
    fi
    git clone --depth 1 --branch main "$REPO_URL" "$APP_DIR"
  fi
else
  git clone --depth 1 --branch main "$REPO_URL" "$APP_DIR"
fi
chown -R "$APP_USER:$APP_GROUP" "$APP_DIR"
chmod 0755 "$APP_DIR"

printf '\n[5/12] Validating private environment configuration...\n'
if [[ ! -f "$CONFIG_FILE" ]]; then
  DB_PASSWORD="$(openssl rand -hex 28)"
  sudo -u postgres psql -v ON_ERROR_STOP=1 <<SQL
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', 'bladehub', '$DB_PASSWORD') WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'bladehub') \\gexec
SELECT format('ALTER ROLE %I PASSWORD %L', 'bladehub', '$DB_PASSWORD') \\gexec
SELECT format('CREATE DATABASE %I OWNER %I', 'bladehub', 'bladehub') WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'bladehub') \\gexec
SQL
  JWT_SECRET="$(openssl rand -hex 48)"
  COOKIE_SECURE=false
  APP_ORIGIN="http://$(hostname -I | awk '{print $1}')"
  if [[ -n "$DOMAIN" ]]; then COOKIE_SECURE=true; APP_ORIGIN="https://$DOMAIN"; fi
  config_tmp="$(mktemp "$CONFIG_DIR/.backend.env.XXXXXX")"
  cat > "$config_tmp" <<EOF
NODE_ENV=production
PORT=$APP_PORT
APP_ORIGIN=$APP_ORIGIN
DATABASE_URL=postgresql://bladehub:$DB_PASSWORD@localhost:5432/bladehub?schema=public
JWT_SECRET=$JWT_SECRET
COOKIE_SECURE=$COOKIE_SECURE
SESSION_TTL_HOURS=12
UPLOAD_DIR=$UPLOAD_DIR
MAX_UPLOAD_MB=8
USD_PROVIDER=manual
USD_CACHE_TTL_MINUTES=30
EOF
  chmod 0600 "$config_tmp"
  chown "$APP_USER:$APP_GROUP" "$config_tmp"
  mv -- "$config_tmp" "$CONFIG_FILE"
  unset DB_PASSWORD JWT_SECRET
  CONFIG_WAS_PRESENT=true
else
  printf 'Keeping existing configuration at %s.\n' "$CONFIG_FILE"
fi

if [[ ! -L "$APP_DIR/backend/.env" ]]; then
  if [[ -e "$APP_DIR/backend/.env" ]]; then
    saved_env="$RECOVERY_DIR/backend-env-$(date -u +%Y%m%dT%H%M%SZ)"
    cp -a -- "$APP_DIR/backend/.env" "$saved_env"
    rm -- "$APP_DIR/backend/.env"
    printf 'Preserved prior checkout environment at %s.\n' "$saved_env"
  fi
  ln -s -- "$CONFIG_FILE" "$APP_DIR/backend/.env"
elif [[ "$(readlink -f "$APP_DIR/backend/.env")" != "$(readlink -f "$CONFIG_FILE")" ]]; then
  fail "Backend .env symlink points somewhere unexpected; configuration was not changed."
fi
for required_key in DATABASE_URL JWT_SECRET PORT APP_ORIGIN; do
  value="$(read_config "$required_key" "$CONFIG_FILE")"
  [[ -n "$value" ]] || fail "Configuration is missing $required_key in $CONFIG_FILE. Existing configuration was preserved."
done
APP_PORT="$(read_config PORT "$CONFIG_FILE")"
UPLOAD_CONFIG="$(read_config UPLOAD_DIR "$CONFIG_FILE")"
if [[ "$UPLOAD_CONFIG" == "$ROOT_DIR/uploads" ]]; then
  [[ ! -L "$ROOT_DIR/uploads" ]] || fail "Legacy uploads is a symbolic link. Inspect it and move/copy its contents explicitly before rerunning."
  [[ -d "$ROOT_DIR/uploads" ]] && cp -a -n -- "$ROOT_DIR/uploads/." "$UPLOAD_DIR/"
  write_config_value UPLOAD_DIR "$UPLOAD_DIR"
elif [[ "$UPLOAD_CONFIG" == "$APP_DIR/uploads" ]]; then
  [[ ! -L "$APP_DIR/uploads" ]] || fail "Legacy app uploads is a symbolic link. Inspect it and move/copy its contents explicitly before rerunning."
  [[ -d "$APP_DIR/uploads" ]] && cp -a -n -- "$APP_DIR/uploads/." "$UPLOAD_DIR/"
  write_config_value UPLOAD_DIR "$UPLOAD_DIR"
elif [[ -z "$UPLOAD_CONFIG" ]]; then
  write_config_value UPLOAD_DIR "$UPLOAD_DIR"
fi
APP_PORT="$(read_config PORT "$CONFIG_FILE")"
[[ "$APP_PORT" =~ ^[0-9]+$ ]] && (( APP_PORT >= 1024 && APP_PORT <= 65535 )) || fail "PORT in existing configuration must be between 1024 and 65535."
APP_ORIGIN_CONFIG="$(read_config APP_ORIGIN "$CONFIG_FILE")"
[[ "$APP_ORIGIN_CONFIG" == http://* || "$APP_ORIGIN_CONFIG" == https://* ]] || fail "APP_ORIGIN in existing configuration must be an HTTP or HTTPS origin."
configured_host="${APP_ORIGIN_CONFIG#*://}"; configured_host="${configured_host%%/*}"; configured_host="${configured_host%%:*}"
if [[ -n "${BLADEHUB_DOMAIN:-}" && -n "$configured_host" && "${BLADEHUB_DOMAIN,,}" != "${configured_host,,}" ]]; then
  fail "Existing APP_ORIGIN is authoritative. Edit $CONFIG_FILE before changing its domain."
fi
if [[ -n "${BLADEHUB_PORT:-}" && "$BLADEHUB_PORT" != "$APP_PORT" ]]; then
  fail "Existing PORT is authoritative. Edit $CONFIG_FILE before changing the API port."
fi
JWT_SECRET_CONFIG="$(read_config JWT_SECRET "$CONFIG_FILE")"
[[ ${#JWT_SECRET_CONFIG} -ge 32 ]] || fail "JWT_SECRET in existing configuration must contain at least 32 characters."
chown "$APP_USER:$APP_GROUP" "$CONFIG_FILE"
chmod 0600 "$CONFIG_FILE"

printf '\n[6/12] Starting PostgreSQL and Nginx, then checking the existing database...\n'
systemctl enable --now postgresql nginx
DATABASE_URL_VALUE="$(read_config DATABASE_URL "$CONFIG_FILE")"
[[ "$DATABASE_URL_VALUE" == postgresql://* || "$DATABASE_URL_VALUE" == postgres://* ]] || fail "DATABASE_URL must use a PostgreSQL connection URL."
sudo -u postgres psql -v ON_ERROR_STOP=1 -tAc "SELECT 1 FROM pg_database WHERE datname = 'bladehub'" | grep -q 1 || fail "Database bladehub does not exist. Configuration is preserved; create/restore the configured database before rerunning."

printf '\n[7/12] Installing backend/frontend dependencies and synchronizing the schema safely...\n'
sudo -u "$APP_USER" npm --prefix "$APP_DIR" install --no-audit --no-fund --package-lock=false
sudo -u "$APP_USER" npm --prefix "$APP_DIR" --workspace backend run db:generate
if [[ -f "$SHARED_DIR/install-state" ]] && grep -qx 'state=complete' "$SHARED_DIR/install-state"; then
  if [[ -d "$APP_DIR/backend/prisma/migrations" ]] && find "$APP_DIR/backend/prisma/migrations" -mindepth 1 -maxdepth 1 -type d -print -quit | grep -q .; then
    migration_backup="$BACKUP_DIR/bladehub-before-installer-migration-$(date -u +%Y%m%dT%H%M%SZ).dump"
    sudo -u postgres pg_dump -Fc --no-owner bladehub > "$migration_backup"
    chmod 0600 "$migration_backup"
    sudo -u "$APP_USER" npm --prefix "$APP_DIR" --workspace backend run db:migrate
  else
    printf 'Existing installation has no checked-in migration; leaving its database schema unchanged.\n'
  fi
else
  sudo -u "$APP_USER" npm --prefix "$APP_DIR" --workspace backend run db:push
fi

owner_state="$(sudo -u "$APP_USER" npm --prefix "$APP_DIR" --workspace backend run bootstrap -- --check)"
if ! grep -q OWNER_EXISTS <<< "$owner_state"; then
  if [[ -z "$OWNER_USERNAME" ]]; then
    OWNER_USERNAME="$(read_config OWNER_USERNAME "$CONFIG_FILE")"
  fi
  if [[ -z "$OWNER_USERNAME" && -t 0 ]]; then read -r -p "OWNER username: " OWNER_USERNAME; fi
  if [[ -z "$OWNER_USERNAME" ]]; then fail "Set BLADEHUB_OWNER_USERNAME to create the initial OWNER account."; fi
  [[ "$OWNER_USERNAME" =~ ^[a-zA-Z0-9_.-]{3,64}$ ]] || fail "OWNER username must be 3-64 letters, digits, dots, underscores, or hyphens."
  if [[ -z "$OWNER_PASSWORD" ]]; then OWNER_PASSWORD="$(read_config OWNER_PASSWORD "$CONFIG_FILE")"; fi
  if [[ -z "$OWNER_PASSWORD" ]]; then
    saved_password_b64="$(read_config OWNER_PASSWORD_B64 "$CONFIG_FILE")"
    if [[ -n "$saved_password_b64" ]]; then OWNER_PASSWORD="$(printf '%s' "$saved_password_b64" | base64 -d)"; fi
  fi
  if [[ -z "$OWNER_PASSWORD" && -t 0 ]]; then
    read -r -s -p "OWNER password (12+ characters): " OWNER_PASSWORD; printf '\n'
    read -r -s -p "Confirm password: " password_confirm; printf '\n'
    [[ "$OWNER_PASSWORD" == "$password_confirm" ]] || fail "OWNER passwords do not match."
    unset password_confirm
  fi
  [[ ${#OWNER_PASSWORD} -ge 12 ]] || fail "Set BLADEHUB_OWNER_PASSWORD (12+ characters) or rerun interactively to finish owner creation."
  write_config_value OWNER_USERNAME "$OWNER_USERNAME"
  OWNER_PASSWORD_B64="$(printf '%s' "$OWNER_PASSWORD" | base64 -w0)"
  write_config_value OWNER_PASSWORD_B64 "$OWNER_PASSWORD_B64"
  unset OWNER_PASSWORD
  sudo -u "$APP_USER" npm --prefix "$APP_DIR" --workspace backend run bootstrap
fi
if grep -Eq '^OWNER_PASSWORD(_B64)?=' "$CONFIG_FILE"; then
  tmp_config="$(mktemp "$CONFIG_DIR/.backend.env.XXXXXX")"
  sed -E '/^OWNER_PASSWORD(_B64)?=/d' "$CONFIG_FILE" > "$tmp_config"
  chmod 0600 "$tmp_config"; chown "$APP_USER:$APP_GROUP" "$tmp_config"; mv -f -- "$tmp_config" "$CONFIG_FILE"
fi

printf '\n[8/12] Building the production frontend...\n'
sudo -u "$APP_USER" npm --prefix "$APP_DIR" run build

printf '\n[9/12] Checking Nginx configuration without discarding existing site files...\n'
NGINX_SITE="/etc/nginx/sites-available/bladehub"
if [[ -L /etc/nginx/sites-enabled/default ]]; then
  default_stamp="$(date -u +%Y%m%dT%H%M%SZ)"
  default_target="$(readlink -f /etc/nginx/sites-enabled/default)"
  mv -- /etc/nginx/sites-enabled/default "$RECOVERY_DIR/nginx-default-$default_stamp"
  printf '%s\n' "$default_target" > "$RECOVERY_DIR/nginx-default-$default_stamp.target"
elif [[ -e /etc/nginx/sites-enabled/default ]]; then
  fail "A real /etc/nginx/sites-enabled/default file exists. Review it manually; it was left untouched."
fi
if [[ -f "$NGINX_SITE" ]] && grep -Fq "root $APP_DIR/frontend/dist;" "$NGINX_SITE" && grep -Fq "127.0.0.1:$APP_PORT" "$NGINX_SITE"; then
  printf 'Existing BladeHub Nginx configuration is compatible; preserving it.\n'
else
  if [[ -e "$NGINX_SITE" || -L "$NGINX_SITE" ]]; then
    saved_nginx="$RECOVERY_DIR/nginx-bladehub-$(date -u +%Y%m%dT%H%M%SZ).conf"
    cp -a -- "$NGINX_SITE" "$saved_nginx"
    printf 'Preserved previous Nginx site at %s.\n' "$saved_nginx"
  fi
  nginx_tmp="$(mktemp /etc/nginx/sites-available/.bladehub.XXXXXX)"
  cat > "$nginx_tmp" <<EOF
server {
  listen 80;
  server_name ${DOMAIN:-_};
  root $APP_DIR/frontend/dist;
  index index.html;
  client_max_body_size 10m;
  location /api/ {
    proxy_pass http://127.0.0.1:$APP_PORT;
    proxy_http_version 1.1;
    proxy_set_header Host \$host;
    proxy_set_header X-Real-IP \$remote_addr;
    proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto \$scheme;
  }
  location / { try_files \$uri \$uri/ /index.html; }
  location ~ /\. { deny all; }
}
EOF
  chmod 0644 "$nginx_tmp"
  mv -f -- "$nginx_tmp" "$NGINX_SITE"
fi
NGINX_ENABLED="/etc/nginx/sites-enabled/bladehub"
if [[ -e "$NGINX_ENABLED" || -L "$NGINX_ENABLED" ]]; then
  if [[ -L "$NGINX_ENABLED" && "$(readlink -f "$NGINX_ENABLED")" == "$(readlink -f "$NGINX_SITE")" ]]; then
    :
  else
    saved_enabled="$RECOVERY_DIR/nginx-enabled-bladehub-$(date -u +%Y%m%dT%H%M%SZ)"
    [[ ! -e "$saved_enabled" ]] || fail "Recovery copy already exists: $saved_enabled"
    mv -- "$NGINX_ENABLED" "$saved_enabled"
  fi
fi
ln -s -- "$NGINX_SITE" "$NGINX_ENABLED"
nginx -t
systemctl reload nginx

if [[ -n "$DOMAIN" ]] && { [[ ! -f "/etc/letsencrypt/live/$DOMAIN/fullchain.pem" ]] || ! grep -Eq 'listen[[:space:]]+443[[:space:]]+ssl' "$NGINX_SITE"; }; then
  printf '\n[10/12] Requesting HTTPS certificate...\n'
  if [[ -n "$ADMIN_EMAIL" ]]; then
    certbot --nginx --non-interactive --agree-tos --email "$ADMIN_EMAIL" -d "$DOMAIN" --redirect
  else
    certbot --nginx --non-interactive --agree-tos --register-unsafely-without-email -d "$DOMAIN" --redirect
  fi
  write_config_value APP_ORIGIN "https://$DOMAIN"
  write_config_value COOKIE_SECURE true
fi
if [[ -n "$DOMAIN" && -f "/etc/letsencrypt/live/$DOMAIN/fullchain.pem" ]] && grep -Eq 'listen[[:space:]]+443[[:space:]]+ssl' "$NGINX_SITE"; then
  systemctl enable --now certbot.timer
  if [[ "$(read_config APP_ORIGIN "$CONFIG_FILE")" != "https://$DOMAIN" || "$(read_config COOKIE_SECURE "$CONFIG_FILE")" != true ]]; then
    write_config_value APP_ORIGIN "https://$DOMAIN"
    write_config_value COOKIE_SECURE true
  fi
fi

printf '\n[11/12] Checking and starting the systemd API service...\n'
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
  cp -a -- /etc/systemd/system/pm2-bladehub.service "$RECOVERY_DIR/pm2-bladehub-$(date -u +%Y%m%dT%H%M%SZ).service"
  rm -- /etc/systemd/system/pm2-bladehub.service
  systemctl daemon-reload
fi
SERVICE_FILE="/etc/systemd/system/bladehub-api.service"
if [[ ! -f "$SERVICE_FILE" ]] || ! grep -Fq "EnvironmentFile=$CONFIG_FILE" "$SERVICE_FILE" || ! grep -Fq "WorkingDirectory=$APP_DIR/backend" "$SERVICE_FILE"; then
  if [[ -e "$SERVICE_FILE" ]]; then
    service_backup="$RECOVERY_DIR/bladehub-api.service-$(date -u +%Y%m%dT%H%M%SZ)"
    cp -a -- "$SERVICE_FILE" "$service_backup"
    printf 'Preserved previous systemd unit at %s.\n' "$service_backup"
  fi
  service_tmp="$(mktemp /etc/systemd/system/.bladehub-api.XXXXXX)"
  cat > "$service_tmp" <<EOF
[Unit]
Description=BladeHub API
After=network-online.target postgresql.service
Wants=network-online.target

[Service]
Type=simple
User=$APP_USER
Group=$APP_GROUP
WorkingDirectory=$APP_DIR/backend
EnvironmentFile=$CONFIG_FILE
ExecStart=$(command -v node) $APP_DIR/backend/src/server.js
Restart=on-failure
RestartSec=5
UMask=0027
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
ProtectHome=true
ReadWritePaths=$UPLOAD_DIR $LOG_DIR

[Install]
WantedBy=multi-user.target
EOF
  chmod 0644 "$service_tmp"
  mv -f -- "$service_tmp" "$SERVICE_FILE"
fi
systemctl daemon-reload
systemctl enable bladehub-api.service
if systemctl is-active --quiet bladehub-api.service; then systemctl restart bladehub-api.service; else systemctl start bladehub-api.service; fi

printf '\n[12/12] Applying firewall rules and verifying the API...\n'
ufw allow OpenSSH >/dev/null
ufw allow 'Nginx Full' >/dev/null
if ! ufw status | grep -q 'Status: active'; then ufw --force enable; fi
health_ok=false
for attempt in {1..30}; do
  if curl -fsS "http://127.0.0.1:$APP_PORT/api/v1/health" | grep -q '"database":"connected"'; then health_ok=true; break; fi
  sleep 1
done
[[ "$health_ok" == true ]] || fail "API health check did not confirm a connected database. Inspect with journalctl -u bladehub-api.service before retrying."
APP_ORIGIN="$(read_config APP_ORIGIN "$CONFIG_FILE")"
if [[ "$APP_ORIGIN" == https://* ]]; then
  site_url="https://${DOMAIN}/"
  frontend_response="$(curl -fsS --max-time 10 --resolve "$DOMAIN:443:127.0.0.1" "$site_url" || true)"
else
  site_host="${APP_ORIGIN#http://}"; site_host="${site_host%%/*}"
  frontend_response="$(curl -fsS --max-time 10 -H "Host: $site_host" http://127.0.0.1/ || true)"
fi
[[ "$frontend_response" == *BladeHub* || "$frontend_response" == *id=\"root\"* ]] || fail "Nginx did not serve the built frontend successfully."
state_tmp="$(mktemp "$SHARED_DIR/.install-state.XXXXXX")"
printf 'state=complete\ninstalled_at=%s\napp_dir=%s\n' "$(date -u +%FT%TZ)" "$APP_DIR" > "$state_tmp"
chown "$APP_USER:$APP_GROUP" "$state_tmp"
chmod 0640 "$state_tmp"
mv -f -- "$state_tmp" "$SHARED_DIR/install-state"
printf '\nBladeHub is operational. Dashboard: %s\n' "$APP_ORIGIN"
printf 'Source: %s | Persistent uploads: %s | Configuration: %s\n' "$APP_DIR" "$UPLOAD_DIR" "$CONFIG_FILE"
printf 'Rerunning this installer will reuse the app checkout and preserve configuration, database, and uploads.\n'
