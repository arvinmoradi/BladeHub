# API

Base path: `/api/v1`. JSON responses use `{ "ok": true, "data": ..., "meta": ... }`; errors use `{ "ok": false, "error": { "code": "...", "message": "..." } }`. Lists accept `page`, `pageSize` (maximum 100), `q`, `status`, and `categoryId` where applicable.

## Browser session endpoints

- `POST /auth/login` `{ username, password }`; sets an HTTP-only, SameSite=Strict cookie.
- `POST /auth/logout`, `GET /auth/me`, `POST /auth/change-password`.
- `GET /dashboard`.
- `GET|POST /products`, `GET|PUT|PATCH|DELETE /products/:id`.
- `GET /admins`, `POST /admins`, `PATCH|DELETE /admins/:id`, `GET /permissions`.
- `GET /exchange-rates`, `GET /exchange-rates/current`, `POST /exchange-rates/refresh`, `PUT /exchange-rates/manual`.
- `GET|PUT /settings`.
- `GET /certificates`, `POST /certificates/issue`, `POST /certificates/renew`.
- OWNER-only `GET /backups`, `GET|PUT /backups/settings`, `POST /backups`, `POST /backups/test-telegram`, `POST /backups/test-delivery`, `POST /backups/:id/restore`, and `DELETE /backups/:id`.
- `POST /api-keys`, `POST /api-keys/:id/revoke`.

Endpoints check server-side permissions and return 403 when the authenticated user lacks the required permission. The owner receives all permissions and cannot be changed through administrator routes.

Integration keys are returned once as `prefix.secret`. Store only the returned value securely. Keys are hashed at rest, carry scope names, support revocation and expiry, and have a last-used timestamp. The verifier is available for integration routes; production integration endpoints should be added with explicit scope and rate-limit policy.

Integration routes use bearer keys independently from browser sessions: `GET /integrations/products` and `GET /integrations/products/:id` require the `products:read` scope. They return active products and authenticated image URLs. Requests are limited per key in the initial single-process deployment.

An OpenAPI source is provided at `openapi.yaml`. Keep it synchronized when endpoints change.
