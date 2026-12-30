# BladeHub

BladeHub is a private product and operations workspace built as a React/Vite frontend, versioned Express API, and PostgreSQL/Prisma data layer.

## Production deployment

The supported production path is Docker Compose on Ubuntu 24.04 or newer:

```sh
bash <(curl -fsSL https://raw.githubusercontent.com/arvinmoradi/bladehub/main/install.sh)
```

The stack includes frontend Nginx, backend Node.js 22, PostgreSQL, Redis, and Caddy for HTTPS. Only ports 80 and 443 are public. The installer creates an OWNER account securely, keeps existing production configuration, and preserves named volumes during updates. Type `bladehub` after installation to open the global management menu.

Read [DOCKER.md](DOCKER.md), [INSTALLATION.md](INSTALLATION.md), [BACKUP.md](BACKUP.md), and [SECURITY.md](SECURITY.md) before production deployment.

## Local development

Requirements: Node.js 22 and PostgreSQL. Copy `.env.example` to `backend/.env`, set `DATABASE_URL` and a random `JWT_SECRET` of at least 32 characters, then run `npm install`, `npm run db:generate`, and `npm run dev`. The web app is served by Vite and the API health endpoint is `/api/v1/health`.

The OWNER dashboard includes product management, settings, certificate request status, and database backup scheduling with optional Telegram delivery. Caddy owns site certificates in production; the certificate dashboard does not receive proxy or Docker daemon access.
