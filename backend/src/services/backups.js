import { createCipheriv, createDecipheriv, createHash, randomBytes, randomUUID } from 'node:crypto';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { mkdir, stat, unlink, readdir } from 'node:fs/promises';
import { chmod } from 'node:fs/promises';
import path from 'node:path';
import { db } from '../db.js';
import { config } from '../config.js';

const exec = promisify(execFile);
process.umask(0o077);
const root = path.resolve(config.BACKUP_DIR);
const settingKey = 'backupManagement';
let restoring = false;
const defaults = { enabled: false, frequency: 'daily', time: '03:30', timezone: 'UTC', retention: 14, maxStorageMb: 10240, telegramEnabled: false, deliverFiles: false, tokenCipher: null, chatId: null, lastScheduledDate: null };
const key = createHash('sha256').update(config.JWT_SECRET).digest();
function encrypt(value) { const iv = randomBytes(12); const c = createCipheriv('aes-256-gcm', key, iv); const data = Buffer.concat([c.update(value, 'utf8'), c.final()]); return Buffer.concat([iv, c.getAuthTag(), data]).toString('base64'); }
function decrypt(value) { const b = Buffer.from(value, 'base64'); const d = createDecipheriv('aes-256-gcm', key, b.subarray(0, 12)); d.setAuthTag(b.subarray(12, 28)); return Buffer.concat([d.update(b.subarray(28)), d.final()]).toString(); }
function pgConnection() {
  const u = new URL(config.DATABASE_URL);
  return { args: ['--host', u.hostname, '--port', u.port || '5432', '--username', decodeURIComponent(u.username), '--dbname', decodeURIComponent(u.pathname.slice(1))], env: { ...process.env, PGPASSWORD: decodeURIComponent(u.password) } };
}
export async function getSettings() { const row = await db.applicationSetting.findUnique({ where: { key: settingKey } }); return { ...defaults, ...(row?.value || {}) }; }
export async function publicSettings() { const s = await getSettings(); return { enabled: s.enabled, frequency: s.frequency, time: s.time, timezone: s.timezone, retention: s.retention, maxStorageMb: s.maxStorageMb, telegramEnabled: s.telegramEnabled, deliverFiles: s.deliverFiles, tokenConfigured: !!s.tokenCipher, chatId: s.chatId, lastScheduledDate: s.lastScheduledDate }; }
export async function saveSettings(input, userId) {
  const s = await getSettings();
  if (input.telegramEnabled && !(input.telegramToken || (s.tokenCipher && !input.removeToken)) ) throw new Error('Telegram notifications need a configured bot token.');
  if (input.telegramEnabled && !input.chatId) throw new Error('Telegram notifications need a chat ID.');
  const next = { ...s, enabled: input.enabled, frequency: input.frequency, time: input.time, timezone: input.timezone, retention: input.retention, maxStorageMb: input.maxStorageMb, telegramEnabled: input.telegramEnabled, deliverFiles: input.deliverFiles, chatId: input.chatId || null };
  if (input.removeToken) next.tokenCipher = null; else if (input.telegramToken) next.tokenCipher = encrypt(input.telegramToken);
  await db.applicationSetting.upsert({ where: { key: settingKey }, create: { key: settingKey, value: next, secret: true, updatedBy: userId }, update: { value: next, secret: true, updatedBy: userId } });
  return publicSettings();
}
export async function sendTelegramMessage(message) {
  const s = await getSettings(); if (!s.tokenCipher || !s.chatId) throw new Error('Telegram bot token and chat ID are required.');
  const token = decrypt(s.tokenCipher);
  let last;
  for (let i = 0; i < 3; i++) {
    try {
      const response = await fetch(`https://api.telegram.org/bot${token}/sendMessage`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ chat_id: s.chatId, text: message }), signal: AbortSignal.timeout(20_000) });
      const data = await response.json(); if (response.ok && data.ok) return;
      last = new Error(`Telegram message failed (HTTP ${response.status}).`); if (response.status < 500 && response.status !== 429) break;
    } catch (e) { last = e; }
    await new Promise(resolve => setTimeout(resolve, 1000 * 2 ** i));
  }
  throw last;
}
export async function createBackup(type = 'MANUAL', createdBy = null) {
  const s = await getSettings();
  return db.$transaction(async tx => {
  const lock = await tx.$queryRaw`SELECT pg_try_advisory_xact_lock(721984321) AS locked`;
  if (!lock[0]?.locked) throw new Error('A backup is already running.');
  const job = await tx.backupHistory.create({ data: { type, status: 'RUNNING', createdBy } });
  let fullPath;
  try {
    await mkdir(root, { recursive: true, mode: 0o700 });
    await chmod(root, 0o700);
    const stamp = `${new Date().toISOString().replaceAll(':', '-').replaceAll('.', '-')}-${randomUUID().slice(0, 8)}`;
    const fileName = `bladehub-${stamp}.dump`; fullPath = path.join(root, fileName);
    const pg = pgConnection();
    await exec('pg_dump', ['--format=custom', '--no-owner', '--no-privileges', '--file', fullPath, ...pg.args], { timeout: 30 * 60_000, env: pg.env });
    await exec('pg_restore', ['--list', fullPath], { timeout: 30_000, maxBuffer: 10 * 1024 * 1024 });
    const info = await stat(fullPath); if (!info.size) throw new Error('Database dump is empty.');
    const updated = await tx.backupHistory.update({ where: { id: job.id }, data: { status: 'SUCCESS', integrityStatus: 'PASSED', fileName, sizeBytes: BigInt(info.size), completedAt: new Date() } });
    if (type === 'SCHEDULED') { const p = localDateParts(new Date(), s.timezone); await tx.applicationSetting.update({ where: { key: settingKey }, data: { value: { ...s, lastScheduledDate: `${p.year}-${p.month}-${p.day}` } } }); }
    if (s.telegramEnabled && s.deliverFiles) await deliverBackup(fullPath, fileName, info.size).then(() => tx.backupHistory.update({ where: { id: job.id }, data: { deliveryStatus: 'SUCCESS' } })).catch(async error => { await tx.backupHistory.update({ where: { id: job.id }, data: { deliveryStatus: 'FAILED', error: error.message.slice(0, 1000) } }); });
    else if (s.telegramEnabled) {
      try { await sendTelegramMessage(`BladeHub database backup succeeded (${(info.size / 1048576).toFixed(1)} MiB).`); await tx.backupHistory.update({ where: { id: job.id }, data: { deliveryStatus: 'SUCCESS' } }); }
      catch (error) { await tx.backupHistory.update({ where: { id: job.id }, data: { deliveryStatus: 'FAILED', error: error.message.slice(0, 1000) } }); }
    }
    if (type !== 'PRE_RESTORE') await prune(s.retention, s.maxStorageMb, tx);
    const final = await tx.backupHistory.findUnique({ where: { id: job.id } });
    return { ...final, sizeBytes: info.size };
  } catch (error) {
    if (fullPath) await unlink(fullPath).catch(() => {});
    await tx.backupHistory.update({ where: { id: job.id }, data: { status: 'FAILED', error: error.message.slice(0, 1000), completedAt: new Date() } }).catch(() => {});
    throw error;
  }
  }, { maxWait: 10_000, timeout: 35 * 60_000 });
}
async function deliverBackup(filePath, fileName, size) {
  if (size > 50_000_000) throw new Error('Backup exceeds Telegram’s 50 MB document upload limit; local backup was retained.');
  const s = await getSettings(); const token = decrypt(s.tokenCipher); const form = new FormData();
  form.set('chat_id', s.chatId); form.set('caption', `BladeHub database backup\nStatus: SUCCESS\nSize: ${(size / 1048576).toFixed(1)} MiB\nIntegrity: Passed`);
  const { readFile } = await import('node:fs/promises'); form.set('document', new Blob([await readFile(filePath)]), fileName);
  let last; for (let i = 0; i < 3; i++) { try { const r = await fetch(`https://api.telegram.org/bot${token}/sendDocument`, { method: 'POST', body: form, signal: AbortSignal.timeout(60_000) }); const data = await r.json(); if (r.ok && data.ok) return; last = new Error(`Telegram file delivery failed (HTTP ${r.status}).`); if (r.status < 500 && r.status !== 429) break; } catch (e) { last = e; } await new Promise(r => setTimeout(r, 1000 * 2 ** i)); }
  throw last;
}
async function prune(retention, maxStorageMb, tx = db) {
  const successful = await tx.backupHistory.findMany({ where: { status: 'SUCCESS', type: { not: 'PRE_RESTORE' }, deliveryStatus: { not: 'FAILED' }, fileName: { not: null } }, orderBy: { completedAt: 'desc' }, select: { id: true, fileName: true, sizeBytes: true } });
  let total = successful.reduce((sum, row) => sum + Number(row.sizeBytes || 0), 0); let kept = 0; const limit = Math.max(256, maxStorageMb || 10240) * 1024 * 1024;
  for (const row of successful) {
    const size = Number(row.sizeBytes || 0); kept++;
    if (kept === 1 || (kept <= Math.max(1, retention) && total <= limit)) continue;
    await unlink(path.join(root, path.basename(row.fileName))).catch(() => {}); await tx.backupHistory.update({ where: { id: row.id }, data: { fileName: null } }); total -= size; kept--;
  }
}
function localDateParts(date, timezone) { const p = new Intl.DateTimeFormat('en-CA', { timeZone: timezone, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', weekday: 'short', hourCycle: 'h23' }).formatToParts(date); return Object.fromEntries(p.map(x => [x.type, x.value])); }
export function startBackupScheduler() {
  let running = false;
  const tick = async () => { if (running) return; running = true; try { const s = await getSettings(); if (!s.enabled) return; const now = localDateParts(new Date(), s.timezone); const date = `${now.year}-${now.month}-${now.day}`; const currentMinutes = Number(now.hour) * 60 + Number(now.minute); const [targetHour, targetMinute] = s.time.split(':').map(Number); if (currentMinutes < targetHour * 60 + targetMinute || s.lastScheduledDate === date || (s.frequency === 'weekly' && now.weekday !== 'Sun')) return; await createBackup('SCHEDULED'); } catch (e) { console.error('Scheduled backup failed:', e.message); } finally { running = false; } };
  const timer = setInterval(tick, 30_000); timer.unref(); return () => clearInterval(timer);
}
export async function backupFile(id) { const row = await db.backupHistory.findUnique({ where: { id } }); if (!row?.fileName) return null; const full = path.join(root, path.basename(row.fileName)); await stat(full); return { row, full }; }
export async function deleteBackup(id) { const item = await backupFile(id); if (!item) throw new Error('Backup file does not exist.'); await unlink(item.full); return db.backupHistory.update({ where: { id }, data: { fileName: null } }); }
export async function restoreBackup(id) {
  const item = await backupFile(id); if (!item) throw new Error('Backup file does not exist.');
  await exec('pg_restore', ['--list', item.full], { timeout: 30_000, maxBuffer: 10 * 1024 * 1024 });
  await createBackup('PRE_RESTORE');
  return db.$transaction(async tx => {
  const lock = await tx.$queryRaw`SELECT pg_try_advisory_xact_lock(721984322) AS locked`;
  if (!lock[0]?.locked) throw new Error('Another restore is already running.');
    restoring = true;
    try {
      const pg = pgConnection();
      await exec('pg_restore', ['--clean', '--if-exists', '--single-transaction', '--no-owner', '--no-privileges', ...pg.args, item.full], { timeout: 30 * 60_000, env: pg.env });
      await tx.$queryRaw`SELECT 1`;
      return { restored: true, safetyBackupCreated: true };
    } finally { restoring = false; }
  }, { maxWait: 10_000, timeout: 35 * 60_000 });
}
export function isRestoring() { return restoring; }
export async function backupStats() { const [last, count] = await Promise.all([db.backupHistory.findFirst({ where: { status: 'SUCCESS' }, orderBy: { completedAt: 'desc' } }), db.backupHistory.count()]); return { last, count, availableFiles: (await readdir(root).catch(() => [])).length }; }
