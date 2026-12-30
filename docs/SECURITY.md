# Security notes

- Use HTTPS in production and set `COOKIE_SECURE=true`. Set `APP_ORIGIN` to the exact trusted browser origin.
- Use a unique random `JWT_SECRET` and database credentials. Keep `.env` outside source control and restrict file permissions.
- Passwords use Argon2id. Sessions are HTTP-only, SameSite=Strict cookies backed by revocable database records. Login attempts are rate limited.
- API requests validate data with Zod. Prisma parameterizes database operations. Helmet and a strict CORS origin are enabled.
- The owner account is bootstrapped once. Bootstrap refuses to replace an existing owner. Never allow an ordinary admin to set `isOwner`.
- Upload handling must verify file signatures and enforce size limits before serving uploaded files; do not expose upload directories as executable content.
- The exchange provider must explicitly identify TOMAN. Provider secrets are environment settings; manual owner rates are never overwritten by refresh.
- Certificate routes only queue validated domains. A future host agent must use fixed arguments, a dedicated restricted user, and no frontend-provided shell fragments. Private keys must remain host-side.
- Back up PostgreSQL and the persistent upload directory. Test restore procedures before relying on backups.

The initial login limiter uses in-memory storage. Use a shared rate-limit store before horizontally scaling API workers.
