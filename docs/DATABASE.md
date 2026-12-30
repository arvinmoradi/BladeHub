# Database model

The Prisma schema is `backend/prisma/schema.prisma`; PostgreSQL is the required production database.

- `User`, `Role`, `Permission`, `RolePermission`, and `UserRole` implement database-backed RBAC. `User.isOwner` is the non-removable top-level account marker.
- `Session` stores a hash of the signed cookie token, expiry, revocation, and client metadata.
- `Product`, `ProductImage`, and `Category` model catalog data. Product deletion is soft; image rows cascade with product deletion.
- `Product.priceToman`, `priceUsd`, and `appliedRate` are Decimal columns. Rate snapshots identify source, unit, status, and timestamp.
- `ApplicationSetting`, `ApiKey`, `AuditLog`, `Certificate`, and `Webhook` support administration and future integrations.

Development migrations are created with `npm --workspace backend run db:dev -- --name <name>`. Production deployment applies checked-in migrations using `prisma migrate deploy`. Review migration SQL and take a database backup before production upgrades.
