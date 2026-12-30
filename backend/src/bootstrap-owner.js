import 'dotenv/config';
import argon2 from 'argon2';
import { db } from './db.js';

const username = process.env.OWNER_USERNAME;
const password = process.env.OWNER_PASSWORD || (process.env.OWNER_PASSWORD_B64 ? Buffer.from(process.env.OWNER_PASSWORD_B64, 'base64').toString('utf8') : undefined);
const permissions = [
  ['dashboard.view','dashboard'], ['products.view','products'], ['products.create','products'], ['products.edit','products'], ['products.delete','products'], ['products.upload_images','products'], ['products.manage_categories','products'],
  ['admins.view','admins'], ['admins.create','admins'], ['admins.edit','admins'], ['admins.delete','admins'], ['admins.manage_permissions','admins'],
  ['certificates.view','certificates'], ['certificates.create','certificates'], ['certificates.renew','certificates'], ['certificates.delete','certificates'],
  ['settings.view','settings'], ['settings.edit','settings']
];
await db.$transaction(async tx => {
  for (const [key, section] of permissions) await tx.permission.upsert({ where: { key }, create: { key, section }, update: { section } });
  const existing = await tx.user.findFirst({ where: { isOwner: true } });
  if (existing) return;
  if (process.argv.includes('--check')) return;
  if (!username || !password || password.length < 12) throw new Error('Set OWNER_USERNAME and OWNER_PASSWORD (at least 12 characters) before bootstrapping.');
  await tx.user.create({ data: { username, passwordHash: await argon2.hash(password, { type: argon2.argon2id }), isOwner: true, displayName: 'Owner' } });
});
const owner = await db.user.findFirst({ where: { isOwner: true }, select: { username: true } });
if (process.argv.includes('--check')) console.log(owner ? 'OWNER_EXISTS' : 'OWNER_MISSING');
else console.log(`OWNER account ${owner.username} is ready.`);
await db.$disconnect();
