# BladeHub implementation plan

## Workspace assessment

- [x] Inspected the repository: it contained only a short README and the default Node-oriented `.gitignore`.
- [x] Confirmed there are no existing application modules or local `AGENTS.md` instructions.
- [x] Chose a modular monolith: React/Vite frontend, versioned Express API, PostgreSQL/Prisma data layer, and explicit service boundaries.

## Phases

- [x] Foundation: workspace scripts, environment validation, Prisma schema, API error conventions, and application shell. Checked-in migration generation remains outstanding.
- [x] Authentication and database-driven RBAC, including owner bootstrap and audit/session records.
- [x] Product/category CRUD, secure local image storage, filters, pagination, and CSV workflows. API supports CRUD, content-sniffed image uploads, categories, and CSV import/export; product edit and image controls in the UI remain limited.
- [x] Pricing and exchange-rate provider adapter, cached/manual rates, and clear rate status.
- [ ] Dashboard, administrator management, settings, and safe certificate operations. Dashboard, admin create/activation, rate settings, and certificate queue UI exist; admin edit/delete, full settings, and host certificate agent remain.
- [ ] Versioned REST API, API-key auth, OpenAPI docs, and integration event/webhook foundation. Core routes and key-scoped product reads exist; complete OpenAPI coverage and event delivery remain.
- [x] Persian/English RTL/LTR interface, responsive styling, and operational states. Some sections and translation coverage remain incomplete.
- [x] Docker Compose production topology, Dockerfiles, Caddy TLS, container health checks, and named persistent volumes. First checked-in migration baseline and live Ubuntu validation remain outstanding.
- [x] Docker-aware install/update/uninstall and global `bladehub` management CLI.
- [x] OWNER backup settings, timezone scheduler, PostgreSQL custom dumps, local retention, Telegram notifications/delivery, and owner-only backup routes.
- [ ] Complete generated Prisma migration baseline, repair/detection UX in the CLI, and live container fault/persistence/restore testing.
- [ ] Automated tests, documentation, and final security/integration review. Unit tests are added but could not run in this workspace (Node/npm unavailable).

## Security-sensitive work

- Password/session/API-key handling, owner bootstrap, authorization boundaries, uploads, encrypted Telegram settings, and certificate operations need explicit validation and least-privilege defaults.
- Certificate issuance depends on host-level Certbot/Nginx/DNS setup; dashboard actions must call fixed server-side routines and never accept shell commands.
- Exchange-rate integrations must declare units and retain stale/manual state instead of inventing a rate.

## Working checklist

This checklist tracks shipped code, not aspirations. Mark an item complete only after its implementation and relevant verification exist.
