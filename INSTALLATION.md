# Installation and upgrades

Install on a fresh Ubuntu 24.04 or 26.04 LTS host:

```sh
bash <(curl -fsSL https://raw.githubusercontent.com/arvinmoradi/bladehub/main/install.sh)
```

The installer checks disk and memory, installs Docker Engine and Compose Plugin when missing, preserves a valid existing checkout, and refuses to overwrite an existing production `.env`. The private configuration is `/opt/bladehub/.env`; `app/.env` is a symlink so removing application code can preserve credentials. An incomplete non-Git `app/` folder is moved intact into `data/recovery/` before cloning. Product images and database state are stored in named Docker volumes, separate from checkout files.

The interactive installer asks for domain, OWNER username, hidden OWNER password, and optional email. Enter a public domain to use HTTPS; leave it blank for HTTP at the server IP. Public HTTPS needs DNS pointed at the server and ports 80 and 443 open. The OWNER is only created when one does not already exist. Re-running the owner bootstrap does not change existing credentials. When it detects the earlier host PostgreSQL plus `/opt/bladehub/shared` layout, it validates a custom-format dump, imports the database into the PostgreSQL volume, and copies legacy uploads without deleting the old copies. Existing OWNER credentials from that database remain active.

Before database backup/import, service cutover, image builds, or container startup, the installer runs `docker compose config --quiet` against the installation's Compose file and private environment. A YAML/interpolation error stops the installer with the Compose diagnostic; existing databases and persistent volumes are not touched.

The global `bladehub` command opens the server management menu. Updates create a database dump first, fetch the fast-forward `main` branch, rebuild images, run migrations, restart the project, and wait for health. On a failed update, inspect `docker compose ps` and `docker compose logs`; keep the pre-update backup and follow [BACKUP.md](BACKUP.md) before restoring.

The installer has not been run against a live Ubuntu host as part of this change. The current workstation does not have Docker or Node/npm, so container builds and live service checks still need to be run on an Ubuntu test host.
