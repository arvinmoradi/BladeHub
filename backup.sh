#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
ROOT_DIR="${BLADEHUB_DIR:-/opt/bladehub}"; APP_DIR="$ROOT_DIR/app"
[[ $EUID -eq 0 ]] || { echo 'Run as root.' >&2; exit 1; }
[[ -f "$APP_DIR/.env" ]] || { echo 'BladeHub installation not found.' >&2; exit 1; }
cd "$APP_DIR"
docker compose exec -T backend node src/backup-cli.js
host_backups="$ROOT_DIR/data/backups"; mkdir -p "$host_backups"; chmod 0700 "$host_backups"
if [[ "${1:-}" != --database-only ]]; then
  stamp="$(date -u +%Y%m%dT%H%M%SZ)"; tmp="/tmp/bladehub-uploads-$stamp.tar.gz"
  docker compose exec -T backend tar -czf "$tmp" -C /var/lib/bladehub/uploads .
  docker compose cp "backend:$tmp" "$host_backups/uploads-$stamp.tar.gz"
  docker compose exec -T backend rm -f "$tmp"
  tar -czf "$host_backups/config-$stamp.tar.gz" --dereference .env docker/proxy/Caddyfile
  echo "Configuration archive saved at $host_backups (protect it as a secret)."
fi
