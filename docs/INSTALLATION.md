# Ubuntu installation and operations

## Install

On Ubuntu 22.04 or newer, run the installer as root:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/arvinmoradi/bladehub/main/install.sh)
```

In an interactive shell it asks for a domain (optional), certificate email (when using a domain), API port, and the initial OWNER credentials. The password prompts do not echo. With a domain, DNS must point to the server and inbound port 80 must be reachable so Certbot can issue HTTPS. For automation, set `BLADEHUB_DOMAIN`, `BLADEHUB_EMAIL`, `BLADEHUB_PORT`, `BLADEHUB_OWNER_USERNAME`, and `BLADEHUB_OWNER_PASSWORD` in the invoking environment.

The installer uses this layout:

```text
/opt/bladehub/
├── app/                    # Git checkout and generated frontend build
├── shared/
│   ├── uploads/            # Persistent product images
│   ├── backups/            # Pre-update PostgreSQL dumps
│   ├── config/backend.env  # Private runtime configuration (mode 0600)
│   ├── install-state       # Completion marker used by safe reruns
│   └── recovery/           # Preserved prior directories and Nginx config
└── logs/
```

`app/backend/.env` is a symlink to the private shared config. The installer creates the checkout at `app/`, never at the already-existing `/opt/bladehub` parent. It reuses a clean valid checkout, refuses to reset a dirty checkout, and moves a non-Git/incomplete `app/` aside to `shared/recovery/` before cloning. Legacy `/opt/bladehub/uploads` content is copied without overwriting files; legacy `.env` is copied to shared config only when that config does not already exist. Original legacy files are kept.

The installer is safe to rerun after interruption. It reuses existing config and database settings, does not reset a database, does not regenerate a DB password when config exists, and skips schema synchronization after its install-state marker is written unless checked-in Prisma migrations exist. It installs a dedicated systemd service and finishes only after the API and Nginx frontend health checks pass.

The original clone failure was caused by creating `/opt/bladehub` and then cloning into that same non-empty path. The corrected checkout target is `/opt/bladehub/app`; the parent is allowed to contain shared state. Invalid app directories are moved intact to `shared/recovery/`, while dirty valid checkouts are refused instead of reset.

## Update

```bash
sudo bash /opt/bladehub/app/update.sh
```

The update script requires a clean `main` checkout, fast-forwards without `git reset`, saves a PostgreSQL custom-format backup under `shared/backups/`, installs dependencies, applies migrations (or a non-destructive Prisma `db push` when no migration files exist), builds the frontend, restarts the systemd service, and verifies both API and Nginx health. It does not modify shared uploads or configuration. Keep the backup files until a later backup policy is in place.

This repository does not yet include an initial Prisma migration. The first install uses `prisma db push`; future schema migrations should be generated, reviewed, and committed before relying on `prisma migrate deploy` for upgrades.

## Installer checks

From the repository root, validate all shell files with `bash -n install.sh update.sh uninstall.sh tests/install-layout-smoke.sh` and run the temporary local Git/layout scenarios with `bash tests/install-layout-smoke.sh`. These checks cover the existing parent directory, empty app directory, incomplete checkout recovery, clean reruns, dirty checkout preservation, fast-forward update, and persistent upload/config files. They do not emulate Ubuntu package installation, PostgreSQL, systemd, Certbot, or Nginx.

## TLS and recovery

With a domain, the installer configures Certbot and its renewal timer. Verify with `sudo certbot renew --dry-run`. Without a domain, the site starts over HTTP; configure HTTPS before exposing it to users.

If an incomplete or invalid checkout exists at `/opt/bladehub/app`, the installer preserves it under `shared/recovery/` and creates a clean checkout. Existing database, configuration, and uploads remain in place. Inspect recovery copies before removing anything.

For backups, `update.sh` creates database dumps. Back up `/opt/bladehub/shared/uploads` and `/opt/bladehub/shared/config` separately to encrypted off-host storage. A basic manual database backup is `sudo -u postgres pg_dump -Fc --no-owner bladehub > bladehub.dump`.

## Uninstall

```bash
sudo bash /opt/bladehub/app/uninstall.sh
```

The script first asks whether to stop the service and disable its Nginx site. Separate exact confirmation phrases are required to remove app code, persistent uploads/backups/config, or the PostgreSQL database and role. Press Enter at any data-removal prompt to preserve that data. Recovery copies and the Linux service account are retained.
