import { createHash, randomBytes } from 'node:crypto';
import { Router } from 'express';
import rateLimit from 'express-rate-limit';
import argon2 from 'argon2';
import multer from 'multer';
import { fileTypeFromBuffer } from 'file-type';
import { parse as parseCsv } from 'csv-parse/sync';
import { z } from 'zod';
import { db } from './db.js';
import { AppError, asyncRoute } from './lib/errors.js';
import { cookieOptions, createSession, requireAuth, requirePermission } from './middleware/auth.js';
import { currentRate, priceData, refreshRate, setManualRate } from './services/pricing.js';
import { localStorage } from './services/storage.js';
import { authenticateApiKey, requireApiScope } from './services/api-key-auth.js';
import { backupFile, backupStats, createBackup, deleteBackup, getSettings as getBackupSettings, publicSettings, restoreBackup, saveSettings, sendTelegramMessage } from './services/backups.js';
import { productSearchVariants } from './lib/product-search.js';

export const api = Router();
const ok = (data, meta) => ({ ok: true, data, ...(meta ? { meta } : {}) });
const loginLimit = rateLimit({ windowMs: 15 * 60_000, limit: 8, standardHeaders: 'draft-7', legacyHeaders: false, message: { ok: false, error: { code: 'LOGIN_RATE_LIMIT', message: 'Too many login attempts. Try again later.' } } });
const refreshLimit = rateLimit({ windowMs: 60_000, limit: 3, standardHeaders: 'draft-7', legacyHeaders: false, message: { ok: false, error: { code: 'RATE_REFRESH_LIMIT', message: 'Wait before refreshing the exchange rate again.' } } });
const integrationRateLimit = rateLimit({ windowMs: 60_000, limit: 120, keyGenerator: req => req.apiKey.id, standardHeaders: 'draft-7', legacyHeaders: false });
const integrations = Router();
integrations.use(authenticateApiKey);
integrations.use(integrationRateLimit);
integrations.get('/products', requireApiScope('products:read'), asyncRoute(async (req, res) => {
  const page = Math.max(1, Number(req.query.page) || 1); const pageSize = Math.min(100, Math.max(1, Number(req.query.pageSize) || 20));
  const where = { deletedAt: null, status: 'ACTIVE', ...(req.query.q ? { OR: ['nameFa', 'nameEn', 'sku', 'brand'].map(key => ({ [key]: { contains: String(req.query.q), mode: 'insensitive' } })) } : {}) };
  const [items, total] = await Promise.all([db.product.findMany({ where, orderBy: { updatedAt: 'desc' }, skip: (page - 1) * pageSize, take: pageSize, select: { id: true, nameFa: true, nameEn: true, sku: true, brand: true, pricingMode: true, priceUsd: true, priceToman: true, appliedRate: true, rateUpdatedAt: true, images: { orderBy: { position: 'asc' }, select: { id: true, position: true, isPrimary: true, mimeType: true } } } }), db.product.count({ where })]);
  res.json(ok(items.map(item => ({ ...item, images: item.images.map(image => ({ ...image, url: `/api/v1/integrations/products/${item.id}/images/${image.id}/content` })) })), { page, pageSize, total, pages: Math.ceil(total / pageSize) }));
}));
integrations.get('/products/:id', requireApiScope('products:read'), asyncRoute(async (req, res) => {
  const item = await db.product.findFirst({ where: { id: req.params.id, status: 'ACTIVE', deletedAt: null }, select: { id: true, nameFa: true, nameEn: true, sku: true, descriptionFa: true, descriptionEn: true, brand: true, pricingMode: true, priceUsd: true, priceToman: true, appliedRate: true, rateUpdatedAt: true, images: { orderBy: { position: 'asc' }, select: { id: true, position: true, isPrimary: true, mimeType: true } } } });
  if (!item) throw new AppError(404, 'NOT_FOUND', 'Product was not found.');
  res.json(ok({ ...item, images: item.images.map(image => ({ ...image, url: `/api/v1/integrations/products/${item.id}/images/${image.id}/content` })) }));
}));
integrations.get('/products/:id/images/:imageId/content', requireApiScope('products:read'), asyncRoute(async (req, res) => {
  const image = await db.productImage.findFirst({ where: { id: req.params.imageId, productId: req.params.id, product: { status: 'ACTIVE', deletedAt: null } } });
  if (!image) throw new AppError(404, 'NOT_FOUND', 'Image was not found.');
  res.setHeader('Content-Type', image.mimeType); res.setHeader('Content-Length', String(image.sizeBytes)); res.setHeader('X-Content-Type-Options', 'nosniff'); res.setHeader('Cache-Control', 'private, max-age=3600');
  const stream = localStorage.readStream(image.storageKey); stream.on('error', () => { if (!res.headersSent) res.status(404).end(); }); stream.pipe(res);
}));
const loginSchema = z.object({ username: z.string().trim().min(1).max(64), password: z.string().min(1).max(200) });
const imageUpload = multer({ storage: multer.memoryStorage(), limits: { fileSize: Number(process.env.MAX_UPLOAD_MB || 8) * 1024 * 1024, files: 1 } });
const csvUpload = multer({ storage: multer.memoryStorage(), limits: { fileSize: 2 * 1024 * 1024, files: 1 } });

api.get('/health', asyncRoute(async (req, res) => {
  await db.$queryRaw`SELECT 1`;
  res.json(ok({ status: 'ok', database: 'connected', version: '0.1.0' }));
}));
api.use('/integrations', integrations);

api.post('/auth/login', loginLimit, asyncRoute(async (req, res) => {
  const body = loginSchema.safeParse(req.body);
  if (!body.success) throw new AppError(400, 'VALIDATION_ERROR', 'Enter a username and password.');
  const user = await db.user.findUnique({ where: { username: body.data.username } });
  if (!user || user.status !== 'ACTIVE' || !(await argon2.verify(user.passwordHash, body.data.password))) throw new AppError(401, 'INVALID_CREDENTIALS', 'Username or password is incorrect.');
  const session = await createSession(user, req);
  await db.$transaction([
    db.user.update({ where: { id: user.id }, data: { lastLoginAt: new Date() } }),
    db.auditLog.create({ data: { actorId: user.id, action: 'auth.login', entityType: 'user', entityId: user.id, ipAddress: req.ip } })
  ]);
  res.cookie('bladehub_session', session.token, cookieOptions).json(ok({ id: user.id, username: user.username, displayName: user.displayName, isOwner: user.isOwner }));
}));
api.post('/auth/logout', requireAuth, asyncRoute(async (req, res) => {
  await db.session.update({ where: { id: req.user.sessionId }, data: { revokedAt: new Date() } });
  res.clearCookie('bladehub_session', { ...cookieOptions, maxAge: undefined }).json(ok({ loggedOut: true }));
}));
api.get('/auth/me', requireAuth, asyncRoute(async (req, res) => res.json(ok({ id: req.user.id, username: req.user.username, displayName: req.user.displayName, isOwner: req.user.isOwner, permissions: [...req.user.permissions] }))));
api.post('/auth/change-password', requireAuth, asyncRoute(async (req, res) => {
  const body = z.object({ currentPassword: z.string(), newPassword: z.string().min(12).max(200) }).safeParse(req.body);
  if (!body.success) throw new AppError(400, 'VALIDATION_ERROR', 'New password must be at least 12 characters.');
  const user = await db.user.findUniqueOrThrow({ where: { id: req.user.id } });
  if (!(await argon2.verify(user.passwordHash, body.data.currentPassword))) throw new AppError(400, 'PASSWORD_INCORRECT', 'Current password is incorrect.');
  await db.$transaction([db.user.update({ where: { id: user.id }, data: { passwordHash: await argon2.hash(body.data.newPassword, { type: argon2.argon2id }) } }), db.session.updateMany({ where: { userId: user.id, id: { not: req.user.sessionId }, revokedAt: null }, data: { revokedAt: new Date() } }), db.auditLog.create({ data: { actorId: user.id, action: 'auth.password_changed', entityType: 'user', entityId: user.id } })]);
  res.json(ok({ changed: true }));
}));

api.use(requireAuth);
api.get('/dashboard', requirePermission('dashboard.view'), asyncRoute(async (req, res) => {
  const [totalProducts, activeProducts, inactiveProducts, admins, recentProducts, activities, rate] = await Promise.all([
    db.product.count({ where: { deletedAt: null } }), db.product.count({ where: { status: 'ACTIVE', deletedAt: null } }), db.product.count({ where: { status: 'INACTIVE', deletedAt: null } }), db.user.count({ where: { isOwner: false } }),
    db.product.findMany({ where: { deletedAt: null }, orderBy: { updatedAt: 'desc' }, take: 6, select: { id: true, sku: true, nameFa: true, nameEn: true, updatedAt: true } }),
    db.auditLog.findMany({ orderBy: { createdAt: 'desc' }, take: 8, select: { id: true, action: true, entityType: true, createdAt: true, actor: { select: { username: true } } } }), currentRate()
  ]);
  res.json(ok({ stats: { totalProducts, activeProducts, inactiveProducts, admins }, recentProducts, activities, rate }));
}));

const productBody = z.object({ nameFa: z.string().trim().min(1).max(200), nameEn: z.string().trim().min(1).max(200), sku: z.string().trim().min(1).max(80), descriptionFa: z.string().optional().nullable(), descriptionEn: z.string().optional().nullable(), brand: z.string().optional().nullable(), categoryId: z.string().uuid().optional().nullable(), pricingMode: z.enum(['TOMAN', 'USD']), priceToman: z.union([z.string(), z.number()]).optional().nullable(), priceUsd: z.union([z.string(), z.number()]).optional().nullable(), status: z.enum(['ACTIVE', 'INACTIVE']).default('ACTIVE'), notes: z.string().optional().nullable() });
const productSelect = { id: true, nameFa: true, nameEn: true, sku: true, descriptionFa: true, descriptionEn: true, brand: true, categoryId: true, pricingMode: true, priceToman: true, priceUsd: true, appliedRate: true, rateUpdatedAt: true, status: true, notes: true, createdAt: true, updatedAt: true, creator: { select: { id: true, username: true } }, images: { orderBy: { position: 'asc' } } };
api.get('/categories', requirePermission('products.view'), asyncRoute(async (req, res) => res.json(ok(await db.category.findMany({ orderBy: { nameEn: 'asc' }, include: { _count: { select: { products: true } } } })))));
api.post('/categories', requirePermission('products.manage_categories'), asyncRoute(async (req, res) => {
  const input = z.object({ nameFa: z.string().trim().min(1).max(100), nameEn: z.string().trim().min(1).max(100), slug: z.string().trim().min(1).max(120).regex(/^[a-z0-9]+(?:-[a-z0-9]+)*$/) }).safeParse(req.body);
  if (!input.success) throw new AppError(400, 'VALIDATION_ERROR', 'Check category names and slug.');
  res.status(201).json(ok(await db.category.create({ data: input.data })));
}));
api.delete('/categories/:id', requirePermission('products.manage_categories'), asyncRoute(async (req, res) => {
  await db.category.delete({ where: { id: req.params.id } });
  res.json(ok({ deleted: true }));
}));
api.get('/products/export.csv', requirePermission('products.view'), asyncRoute(async (req, res) => {
  const products = await db.product.findMany({ where: { deletedAt: null }, orderBy: { createdAt: 'desc' }, select: { nameFa: true, nameEn: true, sku: true, brand: true, pricingMode: true, priceToman: true, priceUsd: true, status: true, notes: true } });
  const columns = ['nameFa','nameEn','sku','brand','pricingMode','priceToman','priceUsd','status','notes'];
  const escape = value => { const text = String(value ?? ''); const safe = /^[=+@\-\t\r]/.test(text) ? `'${text}` : text; return `"${safe.replaceAll('"', '""')}"`; };
  const csv = [columns.join(','), ...products.map(item => columns.map(key => escape(item[key])).join(','))].join('\r\n');
  res.setHeader('Content-Type', 'text/csv; charset=utf-8'); res.setHeader('Content-Disposition', 'attachment; filename="bladehub-products.csv"'); res.send(`\uFEFF${csv}`);
}));
api.post('/products/import.csv', requirePermission('products.create'), csvUpload.single('file'), asyncRoute(async (req, res) => {
  if (!req.file || !req.file.originalname.toLowerCase().endsWith('.csv')) throw new AppError(400, 'CSV_REQUIRED', 'Choose a CSV file.');
  let rows;
  try { rows = parseCsv(req.file.buffer, { columns: true, skip_empty_lines: true, bom: true, trim: true, max_record_size: 20_000, relax_column_count: false }); }
  catch { throw new AppError(400, 'CSV_INVALID', 'CSV file could not be parsed.'); }
  if (rows.length > 5000) throw new AppError(400, 'CSV_TOO_LARGE', 'Import is limited to 5,000 product rows.');
  const prepared = [];
  for (let index = 0; index < rows.length; index += 1) {
    const row = rows[index]; const parsed = productBody.safeParse({ ...row, status: row.status || 'ACTIVE' });
    if (!parsed.success) throw new AppError(400, 'CSV_ROW_INVALID', `Product row ${index + 2} has invalid or missing fields.`);
    const { pricingMode, ...data } = parsed.data;
    prepared.push({ ...data, ...await priceData({ pricingMode, ...data }), pricingMode, creatorId: req.user.id });
  }
  const created = await db.$transaction(prepared.map(data => db.product.create({ data, select: { id: true, sku: true } })));
  if (created.length) await db.auditLog.create({ data: { actorId: req.user.id, action: 'product.csv_imported', entityType: 'product', metadata: { count: created.length } } });
  res.status(201).json(ok({ imported: created.length }));
}));
api.get('/products', requirePermission('products.view'), asyncRoute(async (req, res) => {
  const page = Math.max(1, Number(req.query.page) || 1); const pageSize = Math.min(100, Math.max(1, Number(req.query.pageSize) || 20));
  const searchVariants = productSearchVariants(String(req.query.q || ''));
  const searchFields = ['nameFa', 'nameEn', 'sku', 'brand', 'descriptionFa', 'descriptionEn'];
  const where = { deletedAt: null, ...(req.query.status ? { status: req.query.status } : {}), ...(req.query.categoryId ? { categoryId: req.query.categoryId } : {}), ...(searchVariants.length ? { OR: searchVariants.flatMap(search => searchFields.map(key => ({ [key]: { contains: search, mode: 'insensitive' } }))) } : {}) };
  const [items, total] = await Promise.all([db.product.findMany({ where, orderBy: { [(['nameFa','nameEn','sku','createdAt','updatedAt'].includes(req.query.sort) ? req.query.sort : 'updatedAt')]: req.query.order === 'asc' ? 'asc' : 'desc' }, skip: (page - 1) * pageSize, take: pageSize, select: productSelect }), db.product.count({ where })]);
  res.json(ok(items, { page, pageSize, total, pages: Math.ceil(total / pageSize) }));
}));
api.get('/products/:id', requirePermission('products.view'), asyncRoute(async (req, res) => {
  const product = await db.product.findFirst({ where: { id: req.params.id, deletedAt: null }, select: productSelect });
  if (!product) throw new AppError(404, 'NOT_FOUND', 'Product was not found.');
  res.json(ok(product));
}));
api.post('/products', requirePermission('products.create'), asyncRoute(async (req, res) => {
  const parsed = productBody.safeParse(req.body); if (!parsed.success) throw new AppError(400, 'VALIDATION_ERROR', 'Check the product fields.', parsed.error.flatten());
  const { pricingMode, ...data } = parsed.data; const prices = await priceData({ pricingMode, ...data });
  const product = await db.product.create({ data: { ...data, ...prices, pricingMode, creatorId: req.user.id }, select: productSelect });
  await db.auditLog.create({ data: { actorId: req.user.id, action: 'product.created', entityType: 'product', entityId: product.id } });
  res.status(201).json(ok(product));
}));
api.put('/products/:id', requirePermission('products.edit'), asyncRoute(async (req, res) => {
  const parsed = productBody.safeParse(req.body); if (!parsed.success) throw new AppError(400, 'VALIDATION_ERROR', 'Check the product fields.', parsed.error.flatten());
  const existing = await db.product.findFirst({ where: { id: req.params.id, deletedAt: null } }); if (!existing) throw new AppError(404, 'NOT_FOUND', 'Product was not found.');
  const { pricingMode, ...data } = parsed.data; const prices = await priceData({ pricingMode, ...data });
  const product = await db.product.update({ where: { id: existing.id }, data: { ...data, ...prices, pricingMode }, select: productSelect });
  await db.auditLog.create({ data: { actorId: req.user.id, action: 'product.updated', entityType: 'product', entityId: product.id } });
  res.json(ok(product));
}));
api.patch('/products/:id', requirePermission('products.edit'), asyncRoute(async (req, res) => {
  const existing = await db.product.findFirst({ where: { id: req.params.id, deletedAt: null } }); if (!existing) throw new AppError(404, 'NOT_FOUND', 'Product was not found.');
  const merged = productBody.safeParse({ ...existing, priceToman: existing.priceToman?.toString() ?? null, priceUsd: existing.priceUsd?.toString() ?? null, ...req.body }); if (!merged.success) throw new AppError(400, 'VALIDATION_ERROR', 'Check the product fields.', merged.error.flatten());
  const { pricingMode, ...data } = merged.data; const prices = await priceData({ pricingMode, ...data });
  res.json(ok(await db.product.update({ where: { id: existing.id }, data: { ...data, ...prices, pricingMode }, select: productSelect })));
}));
api.delete('/products/:id', requirePermission('products.delete'), asyncRoute(async (req, res) => {
  const product = await db.product.findFirst({ where: { id: req.params.id, deletedAt: null } }); if (!product) throw new AppError(404, 'NOT_FOUND', 'Product was not found.');
  await db.product.update({ where: { id: product.id }, data: { deletedAt: new Date() } });
  await db.auditLog.create({ data: { actorId: req.user.id, action: 'product.deleted', entityType: 'product', entityId: product.id } });
  res.json(ok({ deleted: true }));
}));
api.post('/products/:id/images', requirePermission('products.upload_images'), imageUpload.single('image'), asyncRoute(async (req, res) => {
  const product = await db.product.findFirst({ where: { id: req.params.id, deletedAt: null } }); if (!product) throw new AppError(404, 'NOT_FOUND', 'Product was not found.');
  if (!req.file) throw new AppError(400, 'IMAGE_REQUIRED', 'Select an image to upload.');
  const detected = await fileTypeFromBuffer(req.file.buffer);
  const extByMime = { 'image/jpeg': 'jpg', 'image/png': 'png', 'image/webp': 'webp', 'image/gif': 'gif' };
  if (!detected || !extByMime[detected.mime]) throw new AppError(400, 'IMAGE_TYPE_INVALID', 'Only JPEG, PNG, WebP, or GIF image content is accepted.');
  const existingCount = await db.productImage.count({ where: { productId: product.id } });
  if (existingCount >= 20) throw new AppError(400, 'IMAGE_LIMIT', 'A product can have at most 20 images.');
  const key = await localStorage.put(req.file.buffer, extByMime[detected.mime]);
  try {
    const image = await db.productImage.create({ data: { productId: product.id, storageKey: key, mimeType: detected.mime, sizeBytes: req.file.size, position: existingCount, isPrimary: existingCount === 0 }, select: { id: true, storageKey: true, mimeType: true, sizeBytes: true, position: true, isPrimary: true } });
    res.status(201).json(ok({ ...image, url: `/api/v1/products/${product.id}/images/${image.id}/content` }));
  } catch (error) { await localStorage.remove(key); throw error; }
}));
api.delete('/products/:productId/images/:imageId', requirePermission('products.upload_images'), asyncRoute(async (req, res) => {
  const image = await db.productImage.findFirst({ where: { id: req.params.imageId, productId: req.params.productId } });
  if (!image) throw new AppError(404, 'NOT_FOUND', 'Image was not found.');
  await db.productImage.delete({ where: { id: image.id } }); await localStorage.remove(image.storageKey);
  res.json(ok({ deleted: true }));
}));
api.get('/products/:productId/images/:imageId/content', requirePermission('products.view'), asyncRoute(async (req, res) => {
  const image = await db.productImage.findFirst({ where: { id: req.params.imageId, productId: req.params.productId } });
  if (!image) throw new AppError(404, 'NOT_FOUND', 'Image was not found.');
  res.setHeader('Content-Type', image.mimeType); res.setHeader('Content-Length', String(image.sizeBytes)); res.setHeader('X-Content-Type-Options', 'nosniff'); res.setHeader('Cache-Control', 'private, max-age=3600');
  const stream = localStorage.readStream(image.storageKey);
  stream.on('error', () => { if (!res.headersSent) res.status(404).end(); });
  stream.pipe(res);
}));

api.get('/exchange-rates', requirePermission('settings.view'), asyncRoute(async (req, res) => res.json(ok(await db.exchangeRate.findMany({ orderBy: { fetchedAt: 'desc' }, take: 50 })))));
api.get('/exchange-rates/current', requirePermission('products.view'), asyncRoute(async (req, res) => res.json(ok(await currentRate()))));
api.post('/exchange-rates/refresh', refreshLimit, requirePermission('settings.edit'), asyncRoute(async (req, res) => res.json(ok(await refreshRate()))));
api.put('/exchange-rates/manual', requirePermission('settings.edit'), asyncRoute(async (req, res) => {
  if (!req.user.isOwner) throw new AppError(403, 'OWNER_REQUIRED', 'Only the owner can override the exchange rate.');
  const input = z.object({ rate: z.union([z.string(), z.number()]) }).safeParse(req.body); if (!input.success) throw new AppError(400, 'VALIDATION_ERROR', 'Provide a valid rate.');
  res.json(ok(await setManualRate(input.data.rate, req.user.id)));
}));

api.get('/admins', requirePermission('admins.view'), asyncRoute(async (req, res) => res.json(ok(await db.user.findMany({ where: { isOwner: false }, select: { id: true, username: true, displayName: true, status: true, lastLoginAt: true, createdAt: true, roles: { include: { role: { select: { id: true, name: true, permissions: { include: { permission: true } } } } } } } })))));
api.post('/admins', requirePermission('admins.create'), asyncRoute(async (req, res) => {
  if (!req.user.isOwner) throw new AppError(403, 'OWNER_REQUIRED', 'Only the owner can create administrators.');
  const input = z.object({ username: z.string().trim().min(3).max(64), password: z.string().min(12).max(200), displayName: z.string().max(100).optional(), permissionKeys: z.array(z.string()).default([]) }).safeParse(req.body);
  if (!input.success) throw new AppError(400, 'VALIDATION_ERROR', 'Check administrator details and password.');
  const keys = [...new Set(input.data.permissionKeys)];
  const permissions = await db.permission.findMany({ where: { key: { in: keys } } });
  if (permissions.length !== keys.length) throw new AppError(400, 'PERMISSION_UNKNOWN', 'One or more requested permissions are not defined.');
  const role = await db.role.create({ data: { name: `admin-${input.data.username}-${randomBytes(3).toString('hex')}`, description: 'Administrator permissions', permissions: { create: permissions.map(p => ({ permissionId: p.id })) } } });
  const user = await db.user.create({ data: { username: input.data.username, displayName: input.data.displayName, passwordHash: await argon2.hash(input.data.password, { type: argon2.argon2id }), roles: { create: { roleId: role.id } } }, select: { id: true, username: true, displayName: true, status: true, createdAt: true } });
  await db.auditLog.create({ data: { actorId: req.user.id, action: 'admin.created', entityType: 'user', entityId: user.id } });
  res.status(201).json(ok(user));
}));
api.patch('/admins/:id', requirePermission('admins.edit'), asyncRoute(async (req, res) => {
  if (!req.user.isOwner) throw new AppError(403, 'OWNER_REQUIRED', 'Only the owner can edit administrators.');
  const target = await db.user.findUnique({ where: { id: req.params.id } }); if (!target || target.isOwner) throw new AppError(404, 'NOT_FOUND', 'Administrator was not found.');
  const input = z.object({ username: z.string().trim().min(3).max(64).optional(), displayName: z.string().max(100).nullable().optional(), status: z.enum(['ACTIVE', 'DISABLED']).optional(), password: z.string().min(12).max(200).optional(), permissionKeys: z.array(z.string()).optional() }).safeParse(req.body);
  if (!input.success) throw new AppError(400, 'VALIDATION_ERROR', 'Check administrator details.');
  const { permissionKeys, password, ...fields } = input.data;
  const updated = await db.user.update({ where: { id: target.id }, data: { ...fields, ...(password ? { passwordHash: await argon2.hash(password, { type: argon2.argon2id }) } : {}) }, select: { id: true, username: true, displayName: true, status: true, lastLoginAt: true, createdAt: true } });
  if (input.data.status === 'DISABLED' || password) await db.session.updateMany({ where: { userId: target.id, revokedAt: null }, data: { revokedAt: new Date() } });
  if (permissionKeys) {
    const ur = await db.userRole.findFirst({ where: { userId: target.id } });
    if (ur) { const allowed = await db.permission.findMany({ where: { key: { in: permissionKeys } }, select: { id: true } }); await db.rolePermission.deleteMany({ where: { roleId: ur.roleId } }); if (allowed.length) await db.rolePermission.createMany({ data: allowed.map(permission => ({ roleId: ur.roleId, permissionId: permission.id })) }); }
  }
  await db.auditLog.create({ data: { actorId: req.user.id, action: 'admin.updated', entityType: 'user', entityId: target.id } });
  res.json(ok(updated));
}));
api.delete('/admins/:id', requirePermission('admins.delete'), asyncRoute(async (req, res) => {
  if (!req.user.isOwner) throw new AppError(403, 'OWNER_REQUIRED', 'Only the owner can delete administrators.');
  const target = await db.user.findUnique({ where: { id: req.params.id } }); if (!target || target.isOwner) throw new AppError(404, 'NOT_FOUND', 'Administrator was not found.');
  await db.user.delete({ where: { id: target.id } });
  await db.auditLog.create({ data: { actorId: req.user.id, action: 'admin.deleted', entityType: 'user', entityId: target.id } });
  res.json(ok({ deleted: true }));
}));

api.get('/permissions', requirePermission('admins.manage_permissions'), asyncRoute(async (req, res) => res.json(ok(await db.permission.findMany({ orderBy: [{ section: 'asc' }, { key: 'asc' }] })))));
api.get('/settings', requirePermission('settings.view'), asyncRoute(async (req, res) => {
  const settings = await db.applicationSetting.findMany();
  res.json(ok(Object.fromEntries(settings.map(item => [item.key, item.secret ? '••••••••' : item.value]))));
}));
api.put('/settings', requirePermission('settings.edit'), asyncRoute(async (req, res) => {
  if (!req.user.isOwner) throw new AppError(403, 'OWNER_REQUIRED', 'Only the owner can change settings.');
  const allowed = z.object({ appName: z.string().min(1).max(80).optional(), language: z.enum(['fa', 'en']).optional(), timezone: z.string().max(80).optional(), provider: z.string().max(80).optional(), cacheTtlMinutes: z.number().int().min(1).max(1440).optional() }).strict().safeParse(req.body);
  if (!allowed.success) throw new AppError(400, 'VALIDATION_ERROR', 'One or more setting values are invalid.');
  await db.$transaction(Object.entries(allowed.data).map(([key, value]) => db.applicationSetting.upsert({ where: { key }, create: { key, value, updatedBy: req.user.id }, update: { value, updatedBy: req.user.id } })));
  res.json(ok(allowed.data));
}));

api.get('/certificates', requirePermission('certificates.view'), asyncRoute(async (req, res) => res.json(ok(await db.certificate.findMany({ orderBy: { createdAt: 'desc' } })))));

const ownerOnly = (req, res, next) => req.user?.isOwner ? next() : next(new AppError(403, 'OWNER_REQUIRED', 'Only the owner can manage backups.'));
api.get('/backups', ownerOnly, asyncRoute(async (req, res) => {
  const [items, settings, stats] = await Promise.all([db.backupHistory.findMany({ orderBy: { startedAt: 'desc' }, take: 100 }), publicSettings(), backupStats()]);
  res.json(ok({ items: items.map(x => ({ ...x, sizeBytes: x.sizeBytes?.toString() || null })), settings, stats: { ...stats, last: stats.last ? { ...stats.last, sizeBytes: stats.last.sizeBytes?.toString() || null } : null } }));
}));
api.get('/backups/settings', ownerOnly, asyncRoute(async (req, res) => res.json(ok(await publicSettings()))));
api.put('/backups/settings', ownerOnly, asyncRoute(async (req, res) => {
  const input = z.object({ enabled: z.boolean(), frequency: z.enum(['daily', 'weekly']), time: z.string().regex(/^([01]\d|2[0-3]):[0-5]\d$/), timezone: z.string().min(1).max(80), retention: z.number().int().min(1).max(365), maxStorageMb: z.number().int().min(256).max(1048576), telegramEnabled: z.boolean(), deliverFiles: z.boolean(), telegramToken: z.string().max(200).optional(), removeToken: z.boolean().optional(), chatId: z.string().max(100).optional().nullable() }).strict().safeParse(req.body);
  if (!input.success) throw new AppError(400, 'VALIDATION_ERROR', 'Check backup schedule and Telegram settings.');
  try { new Intl.DateTimeFormat('en', { timeZone: input.data.timezone }); } catch { throw new AppError(400, 'TIMEZONE_INVALID', 'Timezone must be a valid IANA timezone.'); }
  try { res.json(ok(await saveSettings(input.data, req.user.id))); } catch (e) { throw new AppError(400, 'BACKUP_SETTINGS_INVALID', e.message); }
}));
api.post('/backups', ownerOnly, asyncRoute(async (req, res) => {
  const input = z.object({ type: z.enum(['MANUAL', 'SCHEDULED']).default('MANUAL') }).safeParse(req.body || {}); if (!input.success) throw new AppError(400, 'VALIDATION_ERROR', 'Invalid backup type.');
  try { const result = await createBackup(input.data.type, req.user.id); if (result.status !== 'SUCCESS') throw new Error(result.error || 'Backup did not complete.'); res.status(201).json(ok({ ...result, sizeBytes: String(result.sizeBytes) })); } catch (e) { throw new AppError(500, 'BACKUP_FAILED', e.message); }
}));
api.post('/backups/test-telegram', ownerOnly, asyncRoute(async (req, res) => { try { await sendTelegramMessage('BladeHub Telegram connection test succeeded.'); res.json(ok({ sent: true })); } catch (e) { throw new AppError(400, 'TELEGRAM_FAILED', e.message); } }));
api.post('/backups/test-delivery', ownerOnly, asyncRoute(async (req, res) => { try { const s = await getBackupSettings(); if (!s.telegramEnabled || !s.deliverFiles) throw new Error('Enable Telegram backup file delivery first.'); const result = await createBackup('MANUAL', req.user.id); if (result.status !== 'SUCCESS' || result.deliveryStatus !== 'SUCCESS') throw new Error(result.error || 'Telegram delivery failed. The temporary backup file was removed.'); res.json(ok({ delivered: true, temporaryFileRemoved: true })); } catch (e) { throw new AppError(400, 'DELIVERY_FAILED', e.message); } }));
api.post('/backups/:id/restore', ownerOnly, asyncRoute(async (req, res) => { if (req.body?.confirm !== true) throw new AppError(400, 'CONFIRMATION_REQUIRED', 'Explicit restore confirmation is required.'); try { const result = await restoreBackup(req.params.id); await db.auditLog.create({ data: { actorId: req.user.id, action: 'backup.restored', entityType: 'backup', entityId: req.params.id } }).catch(() => {}); res.json(ok(result)); } catch (e) { throw new AppError(400, 'RESTORE_UNAVAILABLE', e.message); } }));
api.delete('/backups/:id', ownerOnly, asyncRoute(async (req, res) => { if (req.body?.confirm !== true) throw new AppError(400, 'CONFIRMATION_REQUIRED', 'Explicit deletion confirmation is required.'); try { await deleteBackup(req.params.id); res.json(ok({ deleted: true })); } catch (e) { throw new AppError(404, 'BACKUP_NOT_FOUND', e.message); } }));

const domainSchema = z.string().max(253).regex(/^(?=.{1,253}$)(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[A-Za-z]{2,63}$/, 'Enter a valid public domain name.');
api.post('/certificates/issue', requirePermission('certificates.create'), asyncRoute(async (req, res) => {
  if (!req.user.isOwner) throw new AppError(403, 'OWNER_REQUIRED', 'Only the owner can manage certificates.');
  const input = z.object({ domain: domainSchema }).safeParse(req.body); if (!input.success) throw new AppError(400, 'VALIDATION_ERROR', 'Enter a valid domain name.');
  // Persist a request for a separately permissioned host agent. API handlers never execute shell input.
  const record = await db.certificate.upsert({ where: { domain: input.data.domain.toLowerCase() }, create: { domain: input.data.domain.toLowerCase(), status: 'PENDING' }, update: { status: 'PENDING', lastError: null } });
  res.status(202).json(ok({ ...record, message: 'Queued for the host certificate agent. Configure the agent before issuance.' }));
}));
api.post('/certificates/renew', requirePermission('certificates.renew'), asyncRoute(async (req, res) => {
  if (!req.user.isOwner) throw new AppError(403, 'OWNER_REQUIRED', 'Only the owner can manage certificates.');
  const input = z.object({ id: z.string().uuid() }).safeParse(req.body); if (!input.success) throw new AppError(400, 'VALIDATION_ERROR', 'Provide a certificate id.');
  const record = await db.certificate.update({ where: { id: input.data.id }, data: { status: 'PENDING', lastError: null } });
  res.status(202).json(ok({ ...record, message: 'Renewal queued for the host certificate agent.' }));
}));

api.post('/api-keys', requirePermission('settings.edit'), asyncRoute(async (req, res) => {
  if (!req.user.isOwner) throw new AppError(403, 'OWNER_REQUIRED', 'Only the owner can manage API credentials.');
  const input = z.object({ name: z.string().min(1).max(80), scopes: z.array(z.string()).min(1), expiresAt: z.string().datetime().optional() }).safeParse(req.body); if (!input.success) throw new AppError(400, 'VALIDATION_ERROR', 'Check API key details.');
  const secret = randomBytes(32).toString('base64url'); const prefix = randomBytes(6).toString('hex'); const secretHash = createHash('sha256').update(secret).digest('hex');
  const key = await db.apiKey.create({ data: { name: input.data.name, prefix, secretHash, scopes: input.data.scopes, expiresAt: input.data.expiresAt ? new Date(input.data.expiresAt) : null, createdBy: req.user.id } });
  res.status(201).json(ok({ id: key.id, name: key.name, prefix, secret: `${prefix}.${secret}`, scopes: key.scopes, expiresAt: key.expiresAt, warning: 'Copy this secret now. It cannot be shown again.' }));
}));
api.post('/api-keys/:id/revoke', requirePermission('settings.edit'), asyncRoute(async (req, res) => {
  if (!req.user.isOwner) throw new AppError(403, 'OWNER_REQUIRED', 'Only the owner can manage API credentials.');
  res.json(ok(await db.apiKey.update({ where: { id: req.params.id }, data: { revokedAt: new Date() }, select: { id: true, name: true, prefix: true, revokedAt: true } })));
}));
