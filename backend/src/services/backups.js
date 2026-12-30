import { createCipheriv, createDecipheriv, createHash, randomBytes, randomUUID } from 'node:crypto';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { mkdir, mkdtemp, stat, lstat, unlink, readdir, rm, rename, copyFile } from 'node:fs/promises';
import { chmod } from 'node:fs/promises';
import path from 'node:path';
import { db } from '../db.js';
import { config } from '../config.js';
import { backupSettingsError, isValidBackupArchive, isValidUploadsArchive } from '../lib/backup-archive.js';

const exec = promisify(execFile);
process.umask(0o077);
const root = path.resolve(config.BACKUP_DIR);
const uploadsRoot = path.resolve(config.UPLOAD_DIR);
const settingKey = 'backupManagement';
let restoring = false;
const defaults = { enabled: false, frequency: 'daily', time: '03:30', timezone: 'UTC', retention: 14, maxStorageMb: 10240, telegramEnabled: false, deliverFiles: false, tokenCipher: null, chatId: null, lastScheduledDate: null, lastAttemptAt: null };
const key = createHash('sha256').update(config.JWT_SECRET).digest();
function encrypt(value) { const iv = randomBytes(12); const c = createCipheriv('aes-256-gcm', key, iv); const data = Buffer.concat([c.update(value, 'utf8'), c.final()]); return Buffer.concat([iv, c.getAuthTag(), data]).toString('base64'); }
function decrypt(value) { const b = Buffer.from(value, 'base64'); const d = createDecipheriv('aes-256-gcm', key, b.subarray(0, 12)); d.setAuthTag(b.subarray(12, 28)); return Buffer.concat([d.update(b.subarray(28)), d.final()]).toString(); }
function pgConnection() {
  const u = new URL(config.DATABASE_URL);
  return { args: ['--host', u.hostname, '--port', u.port || '5432', '--username', decodeURIComponent(u.username), '--dbname', decodeURIComponent(u.pathname.slice(1))], env: { ...process.env, PGPASSWORD: decodeURIComponent(u.password) } };
}
async function cleanupStaleWorkdirs() {
  const entries = await readdir(root, { withFileTypes: true }).catch(() => []);
  const cutoff = Date.now() - 24 * 60 * 60_000;
  for (const entry of entries) {
    if (!entry.isDirectory() || !/^\.bladehub-(work|restore)-[A-Za-z0-9_-]+$/.test(entry.name)) continue;
    const full = path.join(root, entry.name);
    const info = await stat(full).catch(() => null);
    if (info && info.mtimeMs < cutoff) await rm(full, { recursive: true, force: true }).catch(() => {});
  }
}
export async function getSettings() { const row = await db.applicationSetting.findUnique({ where: { key: settingKey } }); return { ...defaults, ...(row?.value || {}) }; }
export async function publicSettings() { const s = await getSettings(); return { enabled: s.enabled, frequency: s.frequency, time: s.time, timezone: s.timezone, retention: s.retention, maxStorageMb: s.maxStorageMb, telegramEnabled: s.telegramEnabled, deliverFiles: s.deliverFiles, tokenConfigured: !!s.tokenCipher, chatId: s.chatId, lastScheduledDate: s.lastScheduledDate }; }
export async function saveSettings(input, userId) {
  const s = await getSettings();
  const validationError = backupSettingsError({ ...input, telegramToken: input.telegramToken?.trim() }, Boolean(s.tokenCipher));
  if (validationError) throw new Error(validationError);
  const telegramToken = input.telegramToken?.trim();
  if (telegramToken && !/^\d+:[A-Za-z0-9_-]{20,}$/.test(telegramToken)) throw new Error('Telegram bot token format is invalid.');
  const chatId = input.chatId?.trim() || null;
  if (input.telegramEnabled && !chatId) throw new Error('Telegram notifications need a chat ID.');
  if (input.telegramEnabled && chatId && !/^(?:-?\d{1,20}|@[A-Za-z0-9_]{5,32})$/.test(chatId)) throw new Error('Telegram chat ID must be a numeric ID or a public channel name.');
  const next = { ...s, enabled: input.enabled, frequency: input.frequency, time: input.time, timezone: input.timezone, retention: input.retention, maxStorageMb: input.maxStorageMb, telegramEnabled: input.telegramEnabled, deliverFiles: input.deliverFiles, chatId };
  if (input.removeToken) next.tokenCipher = null; else if (telegramToken) next.tokenCipher = encrypt(telegramToken);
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
  // Fetch errors can contain the request URL, which includes the bot token.
  throw new Error(last instanceof Error && /HTTP \d+/.test(last.message) ? last.message : 'Telegram message delivery failed. Check the bot token, chat ID, and network connection.');
}
export async function createBackup(type = 'MANUAL', createdBy = null) {
  const s = await getSettings();
  if (s.telegramEnabled && !s.deliverFiles) throw new Error('Telegram backup mode requires file delivery. Update the backup settings first.');
  await mkdir(root, { recursive: true, mode: 0o700 });
  await chmod(root, 0o700);
  await cleanupStaleWorkdirs();
  const workDir = await mkdtemp(path.join(root, '.bladehub-work-'));
  const stamp = `${new Date().toISOString().replaceAll(':', '-').replaceAll('.', '-')}-${randomUUID().slice(0, 8)}`;
  const fileName = `bladehub-${stamp}.tar.gz`;
  const tempArchive = path.join(workDir, fileName);
  try { return await db.$transaction(async tx => {
  const lock = await tx.$queryRaw`SELECT pg_try_advisory_xact_lock(721984321) AS locked`;
  if (!lock[0]?.locked) throw new Error('A backup is already running.');
  const job = await tx.backupHistory.create({ data: { type, status: 'RUNNING', createdBy } });
  let fullPath;
  try {
    const dumpPath = path.join(workDir, 'database.dump');
    const uploadsArchive = path.join(workDir, 'uploads.tar.gz');
    fullPath = tempArchive;
    const pg = pgConnection();
    await exec('pg_dump', ['--format=custom', '--no-owner', '--no-privileges', '--file', dumpPath, ...pg.args], { timeout: 30 * 60_000, env: pg.env });
    await exec('pg_restore', ['--list', dumpPath], { timeout: 30_000, maxBuffer: 10 * 1024 * 1024 });
    await mkdir(uploadsRoot, { recursive: true, mode: 0o750 });
    await exec('tar', ['-czf', uploadsArchive, '-C', uploadsRoot, '.'], { timeout: 30 * 60_000, maxBuffer: 10 * 1024 * 1024 });
    await exec('tar', ['-czf', tempArchive, '-C', workDir, 'database.dump', 'uploads.tar.gz'], { timeout: 30 * 60_000, maxBuffer: 10 * 1024 * 1024 });
    const { stdout: entries } = await exec('tar', ['-tzf', tempArchive], { timeout: 30_000, maxBuffer: 10 * 1024 * 1024 });
    if (!isValidBackupArchive(entries)) throw new Error('Backup archive contains unexpected entries.');
    const { stdout: uploadEntries } = await exec('tar', ['-tzf', uploadsArchive], { timeout: 30_000, maxBuffer: 10 * 1024 * 1024 });
    if (!isValidUploadsArchive(uploadEntries)) throw new Error('Upload storage contains an unexpected file name; backup was stopped.');
    for (const entry of uploadEntries.split(/\r?\n/).filter(name => name.startsWith('./') && name !== './')) {
      if (!(await lstat(path.join(uploadsRoot, entry.slice(2))).catch(() => null))?.isFile()) throw new Error('Upload storage contains a non-file entry; backup was stopped.');
    }
    const info = await stat(fullPath); if (!info.size) throw new Error('Database dump is empty.');
    let storedFileName = fileName;
    let deliveryError = null;
    if (s.telegramEnabled && s.deliverFiles) {
      try {
        await deliverBackup(fullPath, fileName, info.size);
        await unlink(fullPath);
        fullPath = null;
        storedFileName = null;
      } catch (error) {
        await unlink(fullPath).catch(() => {});
        fullPath = null;
        await tx.backupHistory.update({ where: { id: job.id }, data: { status: 'FAILED', deliveryStatus: 'FAILED', integrityStatus: 'PASSED', sizeBytes: BigInt(info.size), error: error.message.slice(0, 1000), completedAt: new Date() } });
        deliveryError = error;
      }
    }
    if (deliveryError) {
      const failed = await tx.backupHistory.findUnique({ where: { id: job.id } });
      return { ...failed, sizeBytes: info.size };
    }
    if (!(s.telegramEnabled && s.deliverFiles)) {
      fullPath = path.join(root, fileName);
      await rename(tempArchive, fullPath);
    }
    await tx.backupHistory.update({ where: { id: job.id }, data: { status: 'SUCCESS', integrityStatus: 'PASSED', deliveryStatus: s.telegramEnabled && s.deliverFiles ? 'SUCCESS' : 'NOT_CONFIGURED', fileName: storedFileName, sizeBytes: BigInt(info.size), completedAt: new Date() } });
    if (type === 'SCHEDULED') { const p = localDateParts(new Date(), s.timezone); await tx.applicationSetting.update({ where: { key: settingKey }, data: { value: { ...s, lastScheduledDate: `${p.year}-${p.month}-${p.day}` } } }); }
    if (type !== 'PRE_RESTORE') await prune(s.retention, s.maxStorageMb, tx);
    const final = await tx.backupHistory.findUnique({ where: { id: job.id } });
    return { ...final, sizeBytes: info.size };
  } catch (error) {
    if (fullPath) await unlink(fullPath).catch(() => {});
    await tx.backupHistory.update({ where: { id: job.id }, data: { status: 'FAILED', error: error.message.slice(0, 1000), completedAt: new Date() } });
    return tx.backupHistory.findUnique({ where: { id: job.id } });
  }
  }, { maxWait: 10_000, timeout: 35 * 60_000 }); }
  finally { await rm(workDir, { recursive: true, force: true }).catch(() => {}); }
}
async function deliverBackup(filePath, fileName, size) {
  if (size > 50_000_000) throw new Error('Backup exceeds Telegram’s 50 MB document upload limit. The temporary file was removed.');
  const s = await getSettings(); const token = decrypt(s.tokenCipher); const form = new FormData();
  form.set('chat_id', s.chatId); form.set('caption', `BladeHub database backup\nStatus: SUCCESS\nSize: ${(size / 1048576).toFixed(1)} MiB\nIntegrity: Passed`);
  const { readFile } = await import('node:fs/promises'); form.set('document', new Blob([await readFile(filePath)]), fileName);
  let last; for (let i = 0; i < 3; i++) { try { const r = await fetch(`https://api.telegram.org/bot${token}/sendDocument`, { method: 'POST', body: form, signal: AbortSignal.timeout(60_000) }); const data = await r.json(); if (r.ok && data.ok) return; last = new Error(`Telegram file delivery failed (HTTP ${r.status}).`); if (r.status < 500 && r.status !== 429) break; } catch (e) { last = e; } await new Promise(r => setTimeout(r, 1000 * 2 ** i)); }
  throw new Error(last instanceof Error && /HTTP \d+/.test(last.message) ? last.message : 'Telegram file delivery failed. The temporary file was removed. Check the bot token, chat ID, and network connection.');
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
  const tick = async () => { if (running) return; running = true; try { const s = await getSettings(); if (!s.enabled) return; const now = new Date(); const parts = localDateParts(now, s.timezone); const date = `${parts.year}-${parts.month}-${parts.day}`; const currentMinutes = Number(parts.hour) * 60 + Number(parts.minute); const [targetHour, targetMinute] = s.time.split(':').map(Number); if (currentMinutes < targetHour * 60 + targetMinute || s.lastScheduledDate === date || (s.frequency === 'weekly' && parts.weekday !== 'Sun')) return; if (s.lastAttemptAt && now.getTime() - new Date(s.lastAttemptAt).getTime() < 15 * 60_000) return; await db.applicationSetting.update({ where: { key: settingKey }, data: { value: { ...s, lastAttemptAt: now.toISOString() } } }); const result = await createBackup('SCHEDULED'); if (result?.status !== 'SUCCESS') console.error('Scheduled backup failed:', result?.error || 'Backup did not complete.'); } catch (e) { console.error('Scheduled backup failed:', e.message); } finally { running = false; } };
  const timer = setInterval(tick, 30_000); timer.unref(); return () => clearInterval(timer);
}
export async function backupFile(id) { const row = await db.backupHistory.findUnique({ where: { id } }); if (!row?.fileName) return null; const full = path.join(root, path.basename(row.fileName)); await stat(full); return { row, full }; }
export async function deleteBackup(id) { const item = await backupFile(id); if (!item) throw new Error('Backup file does not exist.'); await unlink(item.full); return db.backupHistory.update({ where: { id }, data: { fileName: null } }); }
export async function restoreBackup(id) {
  const item = await backupFile(id); if (!item) throw new Error('Backup file does not exist.');
  await cleanupStaleWorkdirs();
  const stage = await mkdtemp(path.join(root, '.bladehub-restore-'));
  try {
    let dumpPath = item.full;
    let stagedUploads = null;
    if (item.full.endsWith('.tar.gz')) {
      const { stdout } = await exec('tar', ['-tzf', item.full], { timeout: 30_000, maxBuffer: 10 * 1024 * 1024 });
      if (!isValidBackupArchive(stdout)) throw new Error('Backup archive contains unexpected entries.');
      await exec('tar', ['-xzf', item.full, '-C', stage, 'database.dump', 'uploads.tar.gz'], { timeout: 30_000 });
      dumpPath = path.join(stage, 'database.dump');
      const inner = path.join(stage, 'uploads.tar.gz');
      const { stdout: uploadEntries } = await exec('tar', ['-tzf', inner], { timeout: 30_000, maxBuffer: 10 * 1024 * 1024 });
      if (!isValidUploadsArchive(uploadEntries)) throw new Error('Backup upload archive contains an unsafe path.');
      stagedUploads = path.join(stage, 'uploads');
      await mkdir(stagedUploads, { recursive: true, mode: 0o700 });
      await exec('tar', ['-xzf', inner, '--no-same-owner', '--no-same-permissions', '-C', stagedUploads], { timeout: 30 * 60_000, maxBuffer: 10 * 1024 * 1024 });
    }
    await exec('pg_restore', ['--list', dumpPath], { timeout: 30_000, maxBuffer: 10 * 1024 * 1024 });
    const safetyBackup = await createBackup('PRE_RESTORE');
    if (safetyBackup?.status !== 'SUCCESS') throw new Error('A verified safety backup could not be created; restore was cancelled.');
    return await db.$transaction(async tx => {
      const lock = await tx.$queryRaw`SELECT pg_try_advisory_xact_lock(721984322) AS locked`;
      if (!lock[0]?.locked) throw new Error('Another restore is already running.');
      restoring = true;
      try {
        const pg = pgConnection();
        await exec('pg_restore', ['--clean', '--if-exists', '--single-transaction', '--no-owner', '--no-privileges', ...pg.args, dumpPath], { timeout: 30 * 60_000, env: pg.env });
        if (stagedUploads) {
          await mkdir(uploadsRoot, { recursive: true, mode: 0o750 });
          for (const name of await readdir(stagedUploads)) {
            if (!/^[a-f0-9-]{36}\.(jpg|png|webp|gif)$/.test(name)) throw new Error('Backup upload archive contains an unsafe file name.');
            const destination = path.join(uploadsRoot, name);
            const incoming = path.join(stagedUploads, name);
            if (!(await lstat(incoming)).isFile()) throw new Error('Backup upload archive contains a non-file entry.');
            const temporary = `${destination}.restore-${randomUUID()}`;
            try { await copyFile(incoming, temporary); await rename(temporary, destination); }
            finally { await unlink(temporary).catch(() => {}); }
          }
        }
        return { restored: true, safetyBackupCreated: true, uploadsIncluded: Boolean(stagedUploads) };
      } finally { restoring = false; }
    }, { maxWait: 10_000, timeout: 35 * 60_000 });
  } finally { await rm(stage, { recursive: true, force: true }).catch(() => {}); }
}
export function isRestoring() { return restoring; }
export async function backupStats() { const [last, count, files] = await Promise.all([db.backupHistory.findFirst({ where: { status: 'SUCCESS' }, orderBy: { completedAt: 'desc' } }), db.backupHistory.count(), readdir(root).catch(() => [])]); return { last, count, availableFiles: files.filter(name => /^bladehub-.*\.tar\.gz$/.test(name)).length }; }
