import express from 'express';
import helmet from 'helmet';
import cors from 'cors';
import cookieParser from 'cookie-parser';
import { config } from './config.js';
import { api } from './routes.js';
import { AppError, errorHandler } from './lib/errors.js';
import { db } from './db.js';
import { isRestoring, startBackupScheduler } from './services/backups.js';

process.umask(0o077);

const app = express();
app.disable('x-powered-by');
app.set('trust proxy', 1);
app.use(helmet({ crossOriginResourcePolicy: { policy: 'cross-origin' } }));
app.use(cors({ origin: config.APP_ORIGIN, credentials: true, methods: ['GET','POST','PUT','PATCH','DELETE','OPTIONS'], allowedHeaders: ['Content-Type','Authorization','X-Request-Id'] }));
app.use(express.json({ limit: '1mb' }));
app.use(cookieParser());
app.use((req, res, next) => {
  if (isRestoring() && ['POST', 'PUT', 'PATCH', 'DELETE'].includes(req.method)) return res.status(503).json({ ok: false, error: { code: 'DATABASE_RESTORE', message: 'Database restore is in progress. Try again after service recovery.' } });
  next();
});
app.use((req, res, next) => {
  if (['POST', 'PUT', 'PATCH', 'DELETE'].includes(req.method) && req.get('origin') && req.get('origin') !== config.APP_ORIGIN) return next(new AppError(403, 'ORIGIN_FORBIDDEN', 'Request origin is not allowed.'));
  next();
});
app.use('/api/v1', api);
app.use((req, res) => res.status(404).json({ ok: false, error: { code: 'NOT_FOUND', message: 'Endpoint was not found.' } }));
app.use(errorHandler);

const server = app.listen(config.PORT, '0.0.0.0', () => console.log(`BladeHub API listening on ${config.PORT}`));
const stopScheduler = startBackupScheduler();
async function shutdown() { stopScheduler(); server.close(async () => { await db.$disconnect(); process.exit(0); }); setTimeout(() => process.exit(1), 10_000).unref(); }
process.on('SIGTERM', shutdown); process.on('SIGINT', shutdown);
