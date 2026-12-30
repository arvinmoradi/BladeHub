#!/usr/bin/env bash
set -Eeuo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"

if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
  echo 'SKIP: Docker Engine and the Compose plugin are required for this validation.'
  exit 0
fi

tmp="$(mktemp -d "${TMPDIR:-/tmp}/bladehub-compose-check.XXXXXX")"
trap 'rm -rf -- "$tmp"' EXIT
cp -- "$root/docker-compose.yml" "$tmp/docker-compose.yml"
cp -- "$root/.env.example" "$tmp/.env"
docker compose --project-directory "$tmp" --env-file "$tmp/.env" -f "$tmp/docker-compose.yml" config --quiet
echo 'Docker Compose configuration validation passed.'
