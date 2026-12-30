#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
ROOT_DIR="${BLADEHUB_DIR:-/opt/bladehub}"; APP_DIR="$ROOT_DIR/app"; REPO_URL="https://github.com/arvinmoradi/bladehub.git"
[[ $EUID -eq 0 ]] || { echo 'Run as root.' >&2; exit 1; }
[[ "$ROOT_DIR" == /* && "$ROOT_DIR" != / && ! -L "$ROOT_DIR" && ! -L "$APP_DIR" ]] || { echo 'Unsafe installation path.' >&2; exit 1; }
exec 9>/run/lock/bladehub-lifecycle.lock; flock -n 9 || { echo 'Another lifecycle operation is running.' >&2; exit 1; }
[[ ! -L "$ROOT_DIR" && ! -L "$APP_DIR" ]] || { echo 'Refusing symbolic link installation paths.' >&2; exit 1; }
install -d -m 0700 "$ROOT_DIR/data/recovery"
stamp="$(date -u +%Y%m%dT%H%M%SZ)"; backup="$ROOT_DIR/data/recovery/app-before-repair-$stamp"
temp="$ROOT_DIR/.app-repair-$stamp"
if [[ -e "$APP_DIR" ]]; then echo "Repair will preserve current application files at $backup and replace only $APP_DIR."; else echo 'Repair will install application files into the missing app directory.'; fi
read -r -p 'Type REPAIR APPLICATION to continue: ' answer; [[ $answer == 'REPAIR APPLICATION' ]] || exit 0
if [[ -e "$APP_DIR" ]]; then cp -a -- "$APP_DIR" "$backup"; fi
git clone --depth 1 --branch main "$REPO_URL" "$temp"
if [[ -f "$APP_DIR/.env" ]]; then cp -p -- "$APP_DIR/.env" "$temp/.env"; chmod 0600 "$temp/.env"; fi
if [[ -e "$APP_DIR" ]]; then mv -- "$APP_DIR" "$ROOT_DIR/data/recovery/app-moved-$stamp"; fi
mv -- "$temp" "$APP_DIR"
if [[ -f "$ROOT_DIR/.env" ]]; then ln -s ../.env "$APP_DIR/.env"; fi
echo 'Application files repaired. Database, uploads, backups, environment, and certificate volumes were not changed.'
echo 'Run bladehub, inspect status, and choose update/start if required.'
