#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="${BLADEHUB_DIR:-/opt/bladehub}"; APP_DIR="$ROOT_DIR/app"
[[ $EUID -eq 0 ]] || { echo 'Run as root.' >&2; exit 1; }
[[ "$ROOT_DIR" == /* && "$ROOT_DIR" != / && ! -L "$ROOT_DIR" && ! -L "$APP_DIR" ]] || { echo 'Unsafe installation path.' >&2; exit 1; }
file="${1:-}"; [[ -n "$file" ]] || { echo 'Usage: restore.sh /path/to/bladehub-*.dump or a dump filename from the persistent backups volume' >&2; exit 2; }
cd "$APP_DIR"; name="$(basename "$file")"; [[ "$name" == bladehub-*.dump ]] || { echo 'Invalid BladeHub database dump filename.' >&2; exit 2; }
target="/var/lib/bladehub/backups/$name"
if [[ -f "$file" ]]; then docker compose exec -T backend sh -c 'cat > "$1"' copy "$target" <"$file"; else docker compose exec -T backend test -s "$target" || { echo 'Backup file was not found in the persistent backups volume.' >&2; exit 1; }; fi
docker compose exec -T backend pg_restore --list "$target" >/dev/null || { echo 'Backup failed integrity listing.' >&2; exit 1; }
echo 'Restore overwrites the current BladeHub database. A safety backup will be made first.'
read -r -p 'Type RESTORE DATABASE to continue: ' answer; [[ $answer == 'RESTORE DATABASE' ]] || exit 0
docker compose exec -T backend node src/backup-cli.js
trap 'docker compose up -d backend >/dev/null 2>&1 || true' EXIT
docker compose stop backend
docker compose run --rm --no-deps backend sh -c 'PGPASSWORD="$POSTGRES_PASSWORD" pg_restore --clean --if-exists --single-transaction --no-owner --no-privileges --host postgres --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" "$1"' restore "$target"
docker compose up -d backend
origin="$(sed -n 's/^APP_ORIGIN=//p' .env | head -n1)"; scheme="${origin%%://*}"; domain="$(sed -n 's/^DOMAIN=//p' .env | head -n1)"
for _ in {1..60}; do if curl -kfsS --max-time 5 "$scheme://127.0.0.1/api/v1/health" -H "Host: ${domain:-localhost}" >/dev/null; then echo 'Database restore completed and backend health is ready.'; trap - EXIT; exit 0; fi; sleep 2; done
echo 'Database restore command completed but health did not recover; inspect docker compose logs.' >&2; exit 1
