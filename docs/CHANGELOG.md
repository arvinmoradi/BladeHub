# Changelog

## 0.1.0 — Initial foundation

- Added modular frontend/backend workspace, Prisma PostgreSQL schema, session auth, RBAC middleware, product and rate APIs, bilingual admin shell, and Ubuntu deployment scripts.
- Certificate endpoints persist queued requests; host-side ACME agent remains an infrastructure integration requirement.
- Reworked installer lifecycle paths to `/opt/bladehub/app` and `/opt/bladehub/shared`, added safe recovery/idempotency checks, and moved API supervision to systemd.
