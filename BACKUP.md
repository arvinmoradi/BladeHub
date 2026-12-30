# Backups and restore

The OWNER can configure daily or weekly database backups, local retention, timezone, Telegram notifications, and optional file delivery under **Backup Management**. The scheduler is persistent in the database settings and runs after container restart. A PostgreSQL advisory lock prevents concurrent dumps. Dumps use PostgreSQL custom format, are checked with `pg_restore --list`, and live in the private `backups` volume. Upload images live in their own `uploads` volume.

Manual host backup:

```sh
sudo /opt/bladehub/app/backup.sh
```

This creates a database dump in the `backups` volume, an upload archive, and a separate configuration archive under `/opt/bladehub/data/backups`. Configuration archives contain `/opt/bladehub/.env` secrets; keep them root-only and encrypt them before moving off-host. The database dump does not include `.env` or Telegram credentials.

For Telegram document delivery, the current Bot API upload limit is 50 MB. BladeHub refuses larger files, keeps the local dump, and records failed delivery. [Telegram Bot API](https://core.telegram.org/bots/api#senddocument)

Restore is destructive to current database contents. Keep the app stopped for application writes and create a safety dump first:

```sh
sudo /opt/bladehub/app/restore.sh /path/to/bladehub-YYYY-MM-DD.dump
```

The script verifies the custom dump, asks for `RESTORE DATABASE`, makes a current safety dump, and applies the selected dump in one `pg_restore` transaction. Afterward, verify `docker compose ps`, `/api/v1/health`, owner sign-in, product counts, and image availability. Upload archives can be extracted into the `uploads` volume with `docker compose cp` or a temporary backend container. Retention deletes only older successful database dumps; failed Telegram deliveries do not trigger deletion.

The in-dashboard restore endpoint asks for an explicit confirmation and makes a safety dump before applying the selected custom dump. It does not restore `.env`, Telegram settings, or upload files.
