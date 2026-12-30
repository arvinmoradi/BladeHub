# Deployment security

- Keep `.env` out of Git. The installer sets it to mode `0600` and keeps generated database/JWT secrets outside the image.
- Only Caddy exposes ports. PostgreSQL and Redis have no host port mapping and are reachable only on internal Compose networks.
- Backend and frontend run as non-root, drop Linux capabilities, use read-only root filesystems, and have no Docker socket mount.
- Telegram tokens are encrypted in `ApplicationSetting` using an AES-GCM key derived from `JWT_SECRET`; API responses reveal only whether a token is configured. Keep `JWT_SECRET` stable and protect `.env` backups.
- Backup history and management routes are OWNER-only. Backup archives are not served by the frontend. Database dumps exclude role ownership and privileges.
- Caddy manages the public certificate lifecycle in its persistent data volume. The dashboard's existing certificate queue is not an ACME control plane and cannot read or return private keys.
- Do not expose Docker API, Postgres, Redis, or the backup volume publicly. Do not run `docker compose down -v` except after reading the explicit uninstall data-loss confirmation.
