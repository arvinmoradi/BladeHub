# Architecture

BladeHub starts as a modular monolith. The React client only talks to the `/api/v1` REST API. The API owns authentication, validation, permissions, pricing, and database access; integration clients do not depend on frontend code.

## Backend boundaries

- Routes translate HTTP input/output and select required permissions.
- Middleware validates browser sessions and permission scopes.
- Services own exchange-rate and pricing behavior; storage and certificate services are integration seams for future adapters.
- Prisma models define PostgreSQL relations and Decimal money values.
- Audit events record authentication, product, administrator, and rate changes.

API keys have independent hashed credentials and scopes. `backend/src/services/api-key-auth.js` is the bearer credential verifier for future integration routes. Product lifecycle webhooks are represented by the persisted Webhook model; delivery/retry workers are a future operational component.

## Runtime boundaries

Nginx serves the built Vite client from `/opt/bladehub/app/frontend/dist` and proxies `/api/` to Express. A dedicated systemd unit supervises the API. PostgreSQL is persistent state. Uploads and private environment configuration live under `/opt/bladehub/shared`, separately from the Git checkout. Redis is not required for the initial single-instance deployment; rate limits currently use process memory and need a shared store before multi-instance deployment.

## Security boundaries

The owner flag is stored on the user and grants all UI/API permissions without role mutation. Ordinary administrator creation and certificate/settings mutation paths also enforce owner-only checks. Certificate API requests create queued records only; a fixed-command host agent is required before issuance can be completed.
