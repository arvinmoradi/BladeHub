import { createHash } from 'node:crypto';
import { jwtVerify, SignJWT } from 'jose';
import { config } from '../config.js';
import { db } from '../db.js';
import { AppError } from '../lib/errors.js';
import { hasPermission } from '../lib/permissions.js';

const key = new TextEncoder().encode(config.JWT_SECRET);
const digest = value => createHash('sha256').update(value).digest('hex');

export async function createSession(user, req) {
  const expiresAt = new Date(Date.now() + config.SESSION_TTL_HOURS * 3600_000);
  const token = await new SignJWT({ sub: user.id, owner: user.isOwner }).setProtectedHeader({ alg: 'HS256' }).setIssuedAt().setExpirationTime(Math.floor(expiresAt.getTime() / 1000)).sign(key);
  const session = await db.session.create({ data: { userId: user.id, tokenHash: digest(token), expiresAt, ipAddress: req.ip, userAgent: req.get('user-agent') } });
  return { token, sessionId: session.id };
}

export async function requireAuth(req, res, next) {
  try {
    const token = req.cookies?.bladehub_session;
    if (!token) throw new AppError(401, 'AUTH_REQUIRED', 'Please sign in.');
    const { payload } = await jwtVerify(token, key);
    const session = await db.session.findFirst({ where: { tokenHash: digest(token), revokedAt: null, expiresAt: { gt: new Date() } }, include: { user: { include: { roles: { include: { role: { include: { permissions: { include: { permission: true } } } } } } } } } });
    if (!session || session.user.status !== 'ACTIVE' || payload.sub !== session.userId) throw new AppError(401, 'SESSION_INVALID', 'Your session is no longer valid.');
    const permissions = new Set(session.user.roles.flatMap(ur => ur.role.permissions.map(rp => rp.permission.key)));
    req.user = { id: session.user.id, username: session.user.username, displayName: session.user.displayName, isOwner: session.user.isOwner, permissions, sessionId: session.id };
    next();
  } catch (error) { next(error instanceof AppError ? error : new AppError(401, 'SESSION_INVALID', 'Your session is no longer valid.')); }
}

export const requirePermission = permission => (req, res, next) => {
  if (!req.user) return next(new AppError(401, 'AUTH_REQUIRED', 'Please sign in.'));
  if (hasPermission(req.user, permission)) return next();
  next(new AppError(403, 'FORBIDDEN', 'You do not have permission to perform this action.'));
};
export const cookieOptions = { httpOnly: true, sameSite: 'strict', secure: config.cookieSecure, path: '/', maxAge: config.SESSION_TTL_HOURS * 3600_000 };
