# Backups and restore

The OWNER can configure daily or weekly backups, local retention, timezone, and Telegram delivery under **Backup Management**. Scheduled backups require Telegram file delivery. The schedule and last successful run are stored in PostgreSQL, so they survive application restarts. A PostgreSQL advisory lock prevents concurrent jobs.

Dashboard backups are compressed archives containing a verified PostgreSQL custom-format dump and a separate archive of product uploads. Both archive layers and every upload path are checked before the backup is marked successful. Telegram delivery is successful only when the Bot API accepts the document. BladeHub then removes the temporary archive. A failed delivery also removes the temporary archive and records a failed backup. When Telegram delivery is disabled, manual backups are retained in the private `backups` volume and follow the configured local retention policy.

The dashboard archive does not contain `.env`, TLS certificates, or Caddy state. Keep deployment secrets and host configuration in a separate secure backup. The encrypted Telegram bot token is stored with application settings in PostgreSQL and requires the same `JWT_SECRET` to decrypt after restore.

Manual host backup:

```sh
sudo /opt/bladehub/app/backup.sh
```

This creates a database dump in the `backups` volume, an upload archive, and a separate configuration archive under `/opt/bladehub/data/backups`. Configuration archives contain `/opt/bladehub/.env` secrets; keep them root-only and encrypt them before moving off-host. The database dump includes application settings, including the encrypted Telegram token, but does not include `.env` or the `JWT_SECRET` needed to decrypt that token.

For Telegram document delivery, the current Bot API upload limit is 50 MB. BladeHub refuses larger files, removes the temporary archive, and records failed delivery. [Telegram Bot API](https://core.telegram.org/bots/api#senddocument)

Restore is destructive to current database contents. Keep the app stopped for application writes and create a safety dump first:

```sh
sudo /opt/bladehub/app/restore.sh /path/to/bladehub-YYYY-MM-DD.dump
```

The script verifies the custom dump, asks for `RESTORE DATABASE`, makes a current safety dump, and applies the selected dump in one `pg_restore` transaction. Afterward, verify `docker compose ps`, `/api/v1/health`, owner sign-in, product counts, and image availability. Upload archives can be extracted into the `uploads` volume with `docker compose cp` or a temporary backend container. Retention deletes only older successful database dumps; failed Telegram deliveries do not trigger deletion.

The in-dashboard restore endpoint asks for explicit confirmation and makes a safety backup first. New dashboard archives restore the database and product uploads. Legacy `.dump` files restore the database only. Neither format restores `.env`, TLS certificates, or Caddy state.
