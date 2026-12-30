#!/usr/bin/env bash
set -Eeuo pipefail

APP_DIR="${BLADEHUB_DIR:-/opt/bladehub}"
APP_USER="bladehub"
REPO_URL="https://github.com/arvinmoradi/bladehub.git"
APP_PORT="${BLADEHUB_PORT:-4100}"
DOMAIN="${BLADEHUB_DOMAIN:-}"
OWNER_USERNAME="${BLADEHUB_OWNER_USERNAME:-}"
ADMIN_EMAIL="${BLADEHUB_EMAIL:-}"
ROLLBACK_HINT="Review the last successful step; the database and uploads remain intact. Re-run this installer after correcting the issue."
fail() { printf '\nERROR: %s\n%s\n' "$1" "$ROLLBACK_HINT" >&2; exit 1; }
trap 'fail "Installation stopped at line $LINENO."' ERR
[[ "${EUID}" -eq 0 ]] || fail "Run this installer as root: sudo bash install.sh"
[[ -f /etc/os-release ]] || fail "Cannot identify operating system."
. /etc/os-release
[[ "${ID:-}" == ubuntu ]] || fail "BladeHub installer supports Ubuntu only."
[[ "${VERSION_ID%%.*}" -ge 22 ]] || fail "Ubuntu 22.04 or newer is required."

if [[ -t 0 ]]; then
  read -r -p "Domain name (leave empty for server IP): " DOMAIN
  if [[ -n "$DOMAIN" ]]; then read -r -p "Email for Let's Encrypt renewal notices: " ADMIN_EMAIL; fi
  read -r -p "OWNER username: " OWNER_USERNAME
  read -r -p "API port [4100]: " input_port; APP_PORT="${input_port:-4100}"
  read -r -s -p "OWNER password (12+ characters): " OWNER_PASSWORD; printf '\n'
  read -r -s -p "Confirm password: " OWNER_PASSWORD_CONFIRM; printf '\n'
else
  OWNER_PASSWORD="${BLADEHUB_OWNER_PASSWORD:-}"
  OWNER_PASSWORD_CONFIRM="$OWNER_PASSWORD"
fi
[[ "$APP_PORT" =~ ^[0-9]+$ ]] && (( APP_PORT >= 1024 && APP_PORT <= 65535 )) || fail "Port must be between 1024 and 65535."
[[ "$OWNER_USERNAME" =~ ^[a-zA-Z0-9_.-]{3,64}$ ]] || fail "OWNER username must be 3-64 letters, digits, dots, underscores, or hyphens."
[[ ${#OWNER_PASSWORD} -ge 12 && "$OWNER_PASSWORD" == "$OWNER_PASSWORD_CONFIRM" ]] || fail "Passwords must match and contain at least 12 characters."
if [[ -n "$DOMAIN" ]]; then [[ "$DOMAIN" =~ ^([a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[A-Za-z]{2,63}$ ]] || fail "Invalid domain name."; fi
if [[ -n "$DOMAIN" ]]; then [[ "$ADMIN_EMAIL" =~ ^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$ ]] || fail "A valid email address is required for Let's Encrypt."; fi

printf '\n[1/10] Updating Ubuntu and installing system packages...\n'
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y ca-certificates curl git nginx postgresql postgresql-contrib build-essential python3 ufw certbot python3-certbot-nginx
printf '\n[2/10] Installing Node.js 22 LTS and PM2...\n'
curl -fsSL https://deb.nodesource.com/setup_22.x | bash -
apt-get install -y nodejs
npm install --global pm2
printf '\n[3/10] Creating service account and directories...\n'
if ! id "$APP_USER" >/dev/null 2>&1; then useradd --system --create-home --home-dir "$APP_DIR" --shell /usr/sbin/nologin "$APP_USER"; fi
install -d -o "$APP_USER" -g "$APP_USER" "$APP_DIR" "$APP_DIR/uploads" "$APP_DIR/releases"
if [[ -d "$APP_DIR/.git" ]]; then git -C "$APP_DIR" fetch --depth 1 origin main; git -C "$APP_DIR" reset --hard origin/main; else git clone --depth 1 --branch main "$REPO_URL" "$APP_DIR"; fi
chown -R "$APP_USER:$APP_USER" "$APP_DIR"
printf '\n[4/10] Configuring PostgreSQL...\n'
DB_PASSWORD="$(openssl rand -hex 28)"
sudo -u postgres psql -v ON_ERROR_STOP=1 -v db=bladehub -v user=bladehub -v pass="$DB_PASSWORD" <<'SQL'
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', :'user', :'pass') WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'user') \gexec
SELECT format('ALTER ROLE %I PASSWORD %L', :'user', :'pass') \gexec
SELECT format('CREATE DATABASE %I OWNER %I', :'db', :'user') WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = :'db') \gexec
SQL
systemctl enable --now postgresql nginx
printf '\n[5/10] Writing private production environment...\n'
JWT_SECRET="$(openssl rand -hex 48)"
COOKIE_SECURE=false; [[ -n "$DOMAIN" ]] && COOKIE_SECURE=true
SERVER_IP="$(hostname -I | awk '{print $1}')"
APP_ORIGIN="http://${DOMAIN:-$SERVER_IP}"; [[ "$COOKIE_SECURE" == true ]] && APP_ORIGIN="https://$DOMAIN"
cat > "$APP_DIR/backend/.env" <<EOF
NODE_ENV=production
PORT=$APP_PORT
APP_ORIGIN=$APP_ORIGIN
DATABASE_URL=postgresql://bladehub:$DB_PASSWORD@localhost:5432/bladehub?schema=public
JWT_SECRET=$JWT_SECRET
COOKIE_SECURE=$COOKIE_SECURE
SESSION_TTL_HOURS=12
UPLOAD_DIR=$APP_DIR/uploads
MAX_UPLOAD_MB=8
USD_PROVIDER=manual
USD_CACHE_TTL_MINUTES=30
OWNER_USERNAME=$OWNER_USERNAME
OWNER_PASSWORD=$OWNER_PASSWORD
EOF
chmod 600 "$APP_DIR/backend/.env"
unset OWNER_PASSWORD OWNER_PASSWORD_CONFIRM DB_PASSWORD JWT_SECRET
chown "$APP_USER:$APP_USER" "$APP_DIR/backend/.env"
printf '\n[6/10] Installing and building modules...\n'
sudo -u "$APP_USER" npm --prefix "$APP_DIR" install
sudo -u "$APP_USER" npm --prefix "$APP_DIR" --workspace backend run db:generate
sudo -u "$APP_USER" npm --prefix "$APP_DIR" --workspace backend run db:push
sudo -u "$APP_USER" npm --prefix "$APP_DIR" --workspace backend run bootstrap
sed -i '/^OWNER_PASSWORD=/d' "$APP_DIR/backend/.env"
sudo -u "$APP_USER" npm --prefix "$APP_DIR" run build
printf '\n[7/10] Configuring Nginx...\n'
SERVER_NAME="${DOMAIN:-_}"
cat > /etc/nginx/sites-available/bladehub <<EOF
server {
  listen 80;
  server_name $SERVER_NAME;
  root $APP_DIR/frontend/dist;
  index index.html;
  client_max_body_size 10m;
  location /api/ { proxy_pass http://127.0.0.1:$APP_PORT; proxy_http_version 1.1; proxy_set_header Host \$host; proxy_set_header X-Real-IP \$remote_addr; proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for; proxy_set_header X-Forwarded-Proto \$scheme; }
  location / { try_files \$uri \$uri/ /index.html; }
  location ~ /\. { deny all; }
}
EOF
ln -sfn /etc/nginx/sites-available/bladehub /etc/nginx/sites-enabled/bladehub
rm -f /etc/nginx/sites-enabled/default
nginx -t
systemctl reload nginx
if [[ -n "$DOMAIN" ]]; then
  printf '\n[8/11] Requesting HTTPS certificate...\n'
  certbot --nginx --non-interactive --agree-tos --email "$ADMIN_EMAIL" -d "$DOMAIN" --redirect
  sed -i "s#^APP_ORIGIN=.*#APP_ORIGIN=https://$DOMAIN#; s#^COOKIE_SECURE=.*#COOKIE_SECURE=true#" "$APP_DIR/backend/.env"
  systemctl enable --now certbot.timer
fi
printf '\n[9/11] Starting API with PM2...\n'
sudo -u "$APP_USER" env PM2_HOME="$APP_DIR/.pm2" pm2 start "$APP_DIR/backend/src/server.js" --name bladehub-api --cwd "$APP_DIR/backend" --update-env || sudo -u "$APP_USER" env PM2_HOME="$APP_DIR/.pm2" pm2 restart bladehub-api --update-env
sudo -u "$APP_USER" env PM2_HOME="$APP_DIR/.pm2" pm2 save
PM2_STARTUP="$(sudo -u "$APP_USER" env PM2_HOME="$APP_DIR/.pm2" pm2 startup systemd -u "$APP_USER" --hp "$APP_DIR" | tail -n 1)"
if [[ "$PM2_STARTUP" == sudo* ]]; then bash -c "$PM2_STARTUP"; fi
printf '\n[10/11] Configuring firewall...\n'
ufw allow OpenSSH
ufw allow 'Nginx Full'
ufw --force enable
printf '\n[11/11] Verifying service...\n'
for attempt in {1..20}; do if curl -fsS "http://127.0.0.1:$APP_PORT/api/v1/health" >/dev/null; then break; fi; sleep 1; done
curl -fsS "http://127.0.0.1:$APP_PORT/api/v1/health" || fail "Health check failed."
printf '\nBladeHub is responding. Dashboard: %s\n' "$APP_ORIGIN"
if [[ -n "$DOMAIN" ]]; then printf 'Certificate renewal is enabled with the Certbot system timer.\n'; fi
printf 'Review docs/INSTALLATION.md for backups, TLS, and recovery. Owner: %s\n' "$OWNER_USERNAME"
