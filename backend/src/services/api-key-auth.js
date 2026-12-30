import { createHash, timingSafeEqual } from 'node:crypto';
import { db } from '../db.js';
import { AppError } from '../lib/errors.js';

export async function authenticateApiKey(req, res, next) {
  try {
    const header = req.get('authorization') || '';
    if (!header.startsWith('Bearer ')) throw new AppError(401, 'API_KEY_REQUIRED', 'A bearer API key is required.');
    const [prefix, secret, extra] = header.slice(7).split('.');
    if (!prefix || !secret || extra) throw new AppError(401, 'API_KEY_INVALID', 'API key is invalid.');
    const key = await db.apiKey.findUnique({ where: { prefix } });
    const presented = createHash('sha256').update(secret).digest();
    const expected = key ? Buffer.from(key.secretHash, 'hex') : Buffer.alloc(32);
    if (!key || presented.length !== expected.length || !timingSafeEqual(presented, expected) || key.revokedAt || (key.expiresAt && key.expiresAt <= new Date())) throw new AppError(401, 'API_KEY_INVALID', 'API key is invalid or expired.');
    await db.apiKey.update({ where: { id: key.id }, data: { lastUsedAt: new Date() } });
    req.apiKey = { id: key.id, scopes: key.scopes };
    next();
  } catch (error) { next(error); }
}

export const requireApiScope = scope => (req, res, next) => req.apiKey?.scopes.includes(scope) ? next() : next(new AppError(403, 'API_SCOPE_REQUIRED', 'This API key does not have the required scope.'));
