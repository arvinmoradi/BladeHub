# Ubuntu installation and operations

The root installer supports Ubuntu 22.04+ and installs Node.js 22, PostgreSQL, Nginx, PM2, the application, and a one-time owner. Run `sudo bash install.sh`; it asks for a domain, username, and hidden password. If installing from GitHub, use the documented repository URL. Point the domain's DNS A/AAAA records to the server before enabling TLS.

The installer stores production settings in `/opt/bladehub/backend/.env` with mode 0600. It creates the schema with Prisma `db push` on first install because this repository does not yet contain a generated baseline migration. For later changes, check in Prisma migrations and use `update.sh`, which runs `prisma migrate deploy`. Do not remove or recreate the database during updates.

## TLS

When a domain is provided, the installer requests a Let's Encrypt certificate and enables the Certbot renewal timer. DNS must already resolve to the host and inbound port 80 must be reachable. Verify renewal with `sudo certbot renew --dry-run`. Without a domain, the dashboard uses HTTP until TLS is configured. The dashboard certificate endpoints only queue requests; there is no host agent yet.

## Backup and recovery

Back up PostgreSQL with `pg_dump -Fc bladehub > bladehub.dump` and archive `/opt/bladehub/uploads` separately. Keep copies encrypted and off-host. Restore using `createdb bladehub`, `pg_restore -d bladehub bladehub.dump`, and restore uploads with owner `bladehub`. Keep the prior release and a database backup before schema changes.

Run `sudo bash update.sh` for updates. `sudo bash uninstall.sh` stops the service; removal of files/uploads and database each requires a distinct exact confirmation phrase. Set `BLADEHUB_DIR` only when the install path was intentionally changed.
