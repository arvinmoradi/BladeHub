# BladeHub Docker deployment

Production uses one Compose project with Caddy, the static React build, Express, PostgreSQL, and Redis. Caddy is the only public reverse proxy and owns HTTPS and ACME renewal. The dashboard does not write proxy files, execute shell commands, or access the Docker socket. The existing Certificates page remains an application-side request queue; with this deployment, configure the domain in `.env` and let Caddy issue and renew the site certificate. It cannot issue certificates for unrelated domains from the dashboard.

## Services and data

Only Caddy publishes ports 80 and 443. Frontend, backend, PostgreSQL, and Redis use private Compose networks. PostgreSQL, Redis, uploads, backups, and Caddy state use named volumes (`postgres_data`, `redis_data`, `uploads`, `backups`, `caddy_data`, `caddy_config`). Normal updates and restarts never remove volumes. PostgreSQL and Redis have health checks; migrations complete before backend startup. Backend and frontend run as non-root users.

## Useful operations

Run these from `/opt/bladehub/app`:

```sh
docker compose config
docker compose ps
docker compose logs -f
docker compose logs -f backend
docker compose logs -f frontend
docker compose logs -f postgres
docker compose restart
docker system df
```

The backend health endpoint is `/api/v1/health`. Compose runs Prisma migrations as a one-shot service before starting the backend. Because the repository had no migration history at the time this deployment was introduced, the first empty database uses Prisma `db push`; once migration directories are checked in, normal startup uses `prisma migrate deploy`. Never use `migrate reset` against production.

## Limits and follow-up

The initial installer supports Ubuntu 24.04 and 26.04 LTS, 2 GiB RAM, and 5 GiB free disk. Entering a public domain selects automatic HTTPS; leave it blank to serve HTTP at the server's IP. Caddy's automatic HTTPS needs public DNS pointing to the server and inbound TCP 80/443 (UDP 443 is optional for HTTP/3). `ACME_EMAIL` is retained in configuration for contact documentation; Caddy can issue without a configured email.

Redis is included for future jobs; the current scheduler runs inside the backend and uses a PostgreSQL advisory lock so multiple backend replicas cannot run simultaneous dumps. Telegram delivery retries transient errors; Telegram does not provide an idempotency key for document uploads, so a network timeout after Telegram accepted an upload can still produce a duplicate on retry.
