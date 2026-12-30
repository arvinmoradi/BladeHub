#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="${BLADEHUB_DIR:-/opt/bladehub}"; APP_DIR="$ROOT_DIR/app"
if [[ $EUID -ne 0 ]]; then exec sudo BLADEHUB_DIR="$ROOT_DIR" "$0" "$@"; fi
cyan=$'\033[36m'; reset=$'\033[0m'
while true; do
  clear 2>/dev/null || true
  echo "${cyan}╔════════════════════════════════════════════╗"
  echo "║                   BLADEHUB                 ║"
  echo "╠════════════════════════════════════════════╣"
  echo "║ 1 Install/update    2 Status               ║"
  echo "║ 3 Start             4 Stop                 ║"
  echo "║ 5 Restart           6 Logs                 ║"
  echo "║ 7 Database backup   8 Restore backup       ║"
  echo "║ 9 Uninstall         0 Exit                 ║"
  echo "║10 Repair app files  (preserve all volumes) ║"
  echo "╚════════════════════════════════════════════╝${reset}"
  if [[ ! -d "$APP_DIR/.git" || ! -f "$APP_DIR/docker-compose.yml" || ! -f "$APP_DIR/.env" ]]; then echo "Installation incomplete or absent at $APP_DIR"; fi
  read -r -p 'Choose: ' choice
  case "$choice" in
    1) if [[ -d "$APP_DIR/.git" && -x "$APP_DIR/update.sh" ]]; then bash "$APP_DIR/update.sh"; elif [[ -f "$ROOT_DIR/.env" && -x /usr/local/libexec/bladehub-repair ]]; then /usr/local/libexec/bladehub-repair; else bash <(curl -fsSL https://raw.githubusercontent.com/arvinmoradi/bladehub/main/install.sh); fi; read -r -p 'Enter to continue...' _ ;;
    2)
      if [[ ! -d "$APP_DIR/.git" ]]; then echo 'Status: NOT INSTALLED or INCOMPLETE (valid Git checkout not found).'
      else
        echo 'Status checks:'
        git -C "$APP_DIR" rev-parse --is-inside-work-tree >/dev/null && echo '  Git checkout: valid' || echo '  Git checkout: invalid'
        [[ -s "$APP_DIR/.env" ]] && echo '  Environment: present' || echo '  Environment: missing'
        if docker info >/dev/null 2>&1; then echo '  Docker Engine: available'; else echo '  Docker Engine: unavailable'; fi
        if docker compose -f "$APP_DIR/docker-compose.yml" --env-file "$APP_DIR/.env" config -q 2>/dev/null; then echo '  Compose configuration: valid'; else echo '  Compose configuration: invalid or missing'; fi
        if docker compose version >/dev/null 2>&1; then (cd "$APP_DIR" && docker compose ps); else echo '  Compose Plugin: unavailable'; fi
        domain="$(sed -n 's/^DOMAIN=//p' "$APP_DIR/.env" | head -n1)"
        if curl -kfsS --max-time 5 https://127.0.0.1/api/v1/health -H "Host: ${domain:-localhost}" >/dev/null; then echo '  Backend and PostgreSQL health: healthy'; else echo '  Backend or PostgreSQL health: failed'; fi
        if curl -kfsS --max-time 5 https://127.0.0.1/ -H "Host: ${domain:-localhost}" | grep -q 'id="root"'; then echo '  Frontend availability: healthy'; else echo '  Frontend availability: failed'; fi
        docker volume ls --format '{{.Name}}' | grep -E 'bladehub_(postgres_data|uploads|backups|caddy_data)' || echo '  Persistent volumes: missing or differently named'
      fi
      read -r -p 'Enter to continue...' _ ;;
    3|4|5) [[ -f "$APP_DIR/docker-compose.yml" ]] || { echo 'Installation not found.'; read -r -p 'Enter...' _; continue; }; cd "$APP_DIR"; case "$choice" in 3) docker compose up -d;; 4) docker compose stop;; 5) docker compose restart;; esac; read -r -p 'Enter to continue...' _ ;;
    6) cd "$APP_DIR"; docker compose logs -f --tail=100; ;;
    7) bash "$APP_DIR/backup.sh"; read -r -p 'Enter to continue...' _ ;;
    8) read -r -p 'Backup filename in the persistent volume or local dump path: ' path; bash "$APP_DIR/restore.sh" "$path"; read -r -p 'Enter to continue...' _ ;;
    9) bash "$APP_DIR/uninstall.sh"; read -r -p 'Enter to continue...' _ ;;
    10) /usr/local/libexec/bladehub-repair; read -r -p 'Enter to continue...' _ ;;
    0) exit 0;; *) echo 'Invalid option.'; read -r -p 'Enter to continue...' _ ;;
  esac
done
