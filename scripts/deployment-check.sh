#!/usr/bin/env bash

bladehub_compose_up_and_wait() {
  local extra_args=("$@")
  if docker compose up -d "${extra_args[@]}" --wait --wait-timeout 180 frontend caddy; then
    return 0
  fi

  printf '\nBladeHub deployment did not become healthy. Container and frontend diagnostics follow.\n' >&2
  docker compose ps -a >&2 || true
  docker compose logs --no-color --tail=200 frontend >&2 || true
  docker compose logs --no-color --tail=100 caddy >&2 || true

  local frontend_id
  frontend_id="$(docker compose ps -aq frontend 2>/dev/null | head -n1 || true)"
  if [[ -n "$frontend_id" ]]; then
    docker inspect "$frontend_id" --format 'Frontend state: {{json .State}}' >&2 || true
    docker inspect "$frontend_id" --format 'Frontend health: {{if .State.Health}}{{json .State.Health}}{{else}}not configured{{end}}' >&2 || true
    docker exec "$frontend_id" nginx -t >&2 || true
    docker exec "$frontend_id" wget -S -O /dev/null http://127.0.0.1:8080/ >&2 || true
  else
    echo 'Frontend container was not created; inspect the frontend image build output above.' >&2
  fi
  return 1
}
