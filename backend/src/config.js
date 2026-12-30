import 'dotenv/config';
import { z } from 'zod';

const schema = z.object({
  NODE_ENV: z.enum(['development', 'test', 'production']).default('development'),
  PORT: z.coerce.number().int().min(1).max(65535).default(4100),
  APP_ORIGIN: z.string().url().default('http://localhost:5173'),
  DATABASE_URL: z.string().min(1),
  JWT_SECRET: z.string().min(32),
  COOKIE_SECURE: z.string().default('false'),
  SESSION_TTL_HOURS: z.coerce.number().int().min(1).max(720).default(12),
  UPLOAD_DIR: z.string().default('./uploads'),
  BACKUP_DIR: z.string().default('./backups'),
  MAX_UPLOAD_MB: z.coerce.number().int().min(1).max(50).default(8),
  USD_PROVIDER: z.string().default('manual'),
  USD_PROVIDER_URL: z.string().optional(),
  USD_PROVIDER_API_KEY: z.string().optional(),
  USD_CACHE_TTL_MINUTES: z.coerce.number().int().min(1).default(30)
});

const parsed = schema.safeParse(process.env);
if (!parsed.success) {
  console.error('Invalid environment configuration:', parsed.error.flatten().fieldErrors);
  process.exit(1);
}
export const config = {
  ...parsed.data,
  cookieSecure: parsed.data.COOKIE_SECURE === 'true',
  isProduction: parsed.data.NODE_ENV === 'production'
};
