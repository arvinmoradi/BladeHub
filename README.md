# BladeHub

BladeHub is a private product and operations workspace for knife businesses. The repository uses a modular monolith: a versioned Express API, a React/Vite client, and PostgreSQL through Prisma.

## Local development

Requirements: Node.js 20.18+ and PostgreSQL 14+.

1. Copy `.env.example` to `backend/.env`, set a PostgreSQL URL and a random `JWT_SECRET` of at least 32 characters.
2. Install dependencies with `npm install`.
3. Run `npm run db:generate`, then `npm run db:dev -- --name init` from `backend` for the first local migration.
4. Create the first owner with `OWNER_USERNAME=owner OWNER_PASSWORD='a-long-password-here' npm --workspace backend run bootstrap` (avoid putting real passwords in shell history; use the installer's hidden prompt in production).
5. Start both modules with `npm run dev`.

The web app runs on `http://localhost:5173`; API health is at `/api/v1/health` on port 4100.

On a fresh supported Ubuntu server, run `bash <(curl -fsSL https://raw.githubusercontent.com/arvinmoradi/bladehub/main/install.sh)` as root or through sudo. The installer asks for an owner password without echoing it. Reruns reuse `/opt/bladehub/app` and preserve shared uploads, database configuration, and owner state. See [installation and recovery](docs/INSTALLATION.md).

## Modules

- `frontend/`: React, React Router, TanStack Query, Tailwind CSS, Persian/English interface.
- `backend/`: Express API, auth/RBAC middleware, service modules, Prisma schema.
- `docs/`: architecture, data model, operations, security, API notes, and delivery checklist.
- `install.sh`, `update.sh`, `uninstall.sh`: Ubuntu deployment lifecycle scripts using `/opt/bladehub/app` and `/opt/bladehub/shared`.

See [INSTALLATION.md](docs/INSTALLATION.md), [API.md](docs/API.md), [ARCHITECTURE.md](docs/ARCHITECTURE.md), [DATABASE.md](docs/DATABASE.md), and [SECURITY.md](docs/SECURITY.md).

## Important deployment notes

Configure `USD_PROVIDER_URL` only for a provider whose documented response contains a positive `rate` and `quoteCurrency: "TOMAN"`. Manual rates take precedence over automatic refreshes. Certificate issuance requests are queued in the database; a restricted host agent and DNS/HTTP challenge configuration are required to complete ACME issuance. Do not expose private keys to this application API.
