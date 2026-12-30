#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="${BLADEHUB_DIR:-/opt/bladehub}"; APP_DIR="$ROOT_DIR/app"
[[ $EUID -eq 0 ]] || { echo 'Run as root.' >&2; exit 1; }
[[ "$ROOT_DIR" == /* && "$ROOT_DIR" != / && ! -L "$ROOT_DIR" && ! -L "$APP_DIR" ]] || { echo 'Unsafe installation path.' >&2; exit 1; }
[[ -d "$APP_DIR/.git" && -f "$APP_DIR/.env" ]] || { echo 'BladeHub installation is incomplete.' >&2; exit 1; }
exec 9>/run/lock/bladehub-lifecycle.lock; flock -n 9 || { echo 'Another lifecycle operation is running.' >&2; exit 1; }
cd "$APP_DIR"
"$APP_DIR/backup.sh" --database-only
source "$APP_DIR/scripts/git-sync.sh"
bladehub_sync_checkout "$ROOT_DIR" "$APP_DIR" 'https://github.com/arvinmoradi/bladehub.git' "$ROOT_DIR/.env" || { echo 'Git synchronization stopped safely. The previous application tree and persistent data are preserved.' >&2; exit 1; }
cd "$APP_DIR"
[[ -f "$ROOT_DIR/.env" ]] || { echo "Protected configuration is missing at $ROOT_DIR/.env; refusing to start the updated application." >&2; exit 1; }
if [[ ! -e "$APP_DIR/.env" && ! -L "$APP_DIR/.env" ]]; then ln -s ../.env "$APP_DIR/.env"; fi
[[ -f "$APP_DIR/.env" ]] || { echo "Application configuration is unavailable at $APP_DIR/.env; refusing to start the updated application." >&2; exit 1; }
source "$APP_DIR/scripts/deployment-check.sh"
docker compose build; docker compose up -d postgres redis; docker compose run --rm migrate
bladehub_compose_up_and_wait --remove-orphans || { echo 'Deployment did not become healthy. Review the service diagnostics above; persistent data and configuration were left in place.' >&2; exit 1; }
origin="$(sed -n 's/^APP_ORIGIN=//p' .env | head -n1)"; scheme="${origin%%://*}"; domain="$(sed -n 's/^DOMAIN=//p' .env | head -n1)"
for _ in {1..60}; do
  if [[ "$scheme" == https ]]; then
    health="$(curl -fsS --max-time 5 --resolve "${domain}:443:127.0.0.1" "https://${domain}/api/v1/health" 2>/dev/null || true)"
    page="$(curl -fsS --max-time 5 --resolve "${domain}:443:127.0.0.1" "https://${domain}/" 2>/dev/null || true)"
  else
    health="$(curl -fsS --max-time 5 http://127.0.0.1/api/v1/health -H "Host: ${domain:-localhost}" 2>/dev/null || true)"
    page="$(curl -fsS --max-time 5 http://127.0.0.1/ -H "Host: ${domain:-localhost}" 2>/dev/null || true)"
  fi
  if docker compose ps --status running | grep -q backend && [[ "$health" == *connected* && "$page" == *'id="root"'* ]]; then install -m 0755 scripts/cli.sh /usr/local/bin/bladehub; install -D -m 0755 scripts/repair.sh /usr/local/libexec/bladehub-repair; echo 'BladeHub update is healthy.'; exit 0; fi
  sleep 2
done
echo 'Update health check failed. Restore the pre-update database dump from data/backups and inspect docker compose logs.' >&2
docker compose ps; exit 1
