#!/usr/bin/env bash
set -Eeuo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
compose="$root/docker-compose.yml"
for service in frontend backend postgres redis caddy; do
  grep -Eq "^  ${service}:$" "$compose" || { echo "Missing Compose service: $service" >&2; exit 1; }
done
grep -q 'postgres_data:/var/lib/postgresql/data' "$compose"
grep -q 'uploads:/var/lib/bladehub/uploads' "$compose"
grep -q 'backups:/var/lib/bladehub/backups' "$compose"
grep -q 'caddy_data:/data' "$compose"
! grep -Eq '^[[:space:]]*-[[:space:]]*"?(5432|6379):' "$compose"
grep -q 'service_healthy' "$compose"
grep -q 'service_completed_successfully' "$compose"
grep -q 'DATABASE_URL: "\${DATABASE_URL:?set DATABASE_URL}"' "$compose"
! grep -Eq 'environment:[[:space:]]*\{[^}]*\$\{' "$compose"
grep -q 'config --quiet' "$root/install.sh"
grep -q 'bladehub_sync_checkout' "$root/install.sh"
grep -q 'bladehub_sync_checkout' "$root/update.sh"
grep -q 'ln -s ../.env' "$root/update.sh"
grep -q 'merge --ff-only' "$root/scripts/git-sync.sh"
! grep -Eq 'git[[:space:]]+pull|allow-unrelated-histories|reset --hard|clean -fd' "$root/install.sh" "$root/update.sh" "$root/scripts/git-sync.sh"
validation_line="$(grep -n 'config --quiet' "$root/install.sh" | head -n1 | cut -d: -f1)"
legacy_line="$(grep -n '^legacy_dump=' "$root/install.sh" | head -n1 | cut -d: -f1)"
build_line="$(grep -n '^docker compose build' "$root/install.sh" | head -n1 | cut -d: -f1)"
[[ "$validation_line" -lt "$legacy_line" && "$validation_line" -lt "$build_line" ]]
grep -q '^USER bladehub$' "$root/Dockerfile.backend"
grep -q '^USER nginx$' "$root/Dockerfile.frontend"
grep -q 'DATABASE_URL' "$root/.env.example"
! grep -q 'docker compose down -v' "$root/install.sh" "$root/update.sh"
grep -q 'bladehub-repair' "$root/scripts/cli.sh"
grep -q 'pg_try_advisory_xact_lock' "$root/backend/src/services/backups.js"
grep -q '50_000_000' "$root/backend/src/services/backups.js"
echo 'Static Docker/install layout smoke checks passed.'
