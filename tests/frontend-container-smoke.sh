#!/usr/bin/env bash
set -Eeuo pipefail

command -v docker >/dev/null 2>&1 || { echo 'SKIP: Docker Engine is required for the frontend container smoke test.'; exit 0; }
docker info >/dev/null 2>&1 || { echo 'SKIP: Docker Engine is unavailable.'; exit 0; }

suffix="$(date +%s)-$$"
image="bladehub-frontend-smoke:$suffix"
container="bladehub-frontend-smoke-$suffix"
cleanup() { docker rm -f "$container" >/dev/null 2>&1 || true; }
trap cleanup EXIT

docker build -f Dockerfile.frontend -t "$image" .
docker run -d --name "$container" "$image" >/dev/null

status='starting'
for _ in {1..60}; do
  status="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$container")"
  [[ "$status" == healthy ]] && break
  [[ "$status" != unhealthy ]] || { docker logs "$container" >&2; docker inspect --format '{{json .State.Health}}' "$container" >&2; exit 1; }
  sleep 2
done
[[ "$status" == healthy ]] || { docker logs "$container" >&2; docker inspect --format '{{json .State.Health}}' "$container" >&2; echo "Frontend did not become healthy (state: $status)." >&2; exit 1; }

html="$(docker exec "$container" wget -q -O - http://127.0.0.1:8080/)"
asset="$(sed -n 's/.*src="\([^"]*\.js\)".*/\1/p' <<<"$html" | head -n1)"
[[ "$html" == *'<div id="root"'* && "$asset" == /assets/* ]] || { echo 'Frontend served an invalid production index.html.' >&2; exit 1; }
docker exec "$container" wget -q -O /dev/null "http://127.0.0.1:8080$asset"
echo 'Frontend production image, health check, HTML, and JavaScript asset smoke checks passed.'
