import test from 'node:test';
import assert from 'node:assert/strict';
import { backupSettingsError, isValidBackupArchive, isValidUploadsArchive } from '../src/lib/backup-archive.js';

test('complete backup archives require exactly the database and uploads archives', () => {
  assert.equal(isValidBackupArchive('database.dump\nuploads.tar.gz\n'), true);
  assert.equal(isValidBackupArchive('database.dump\n'), false);
  assert.equal(isValidBackupArchive('database.dump\nuploads.tar.gz\n../.env\n'), false);
});

test('upload archives accept only flat application image keys', () => {
  assert.equal(isValidUploadsArchive('./\n./49f5af41-b7e0-4bc0-a64b-824adff8a302.webp\n'), true);
  assert.equal(isValidUploadsArchive('../.env\n'), false);
  assert.equal(isValidUploadsArchive('./nested/image.png\n'), false);
});

test('automatic Telegram backups require a token, chat ID, and file delivery', () => {
  const valid = { enabled: true, telegramEnabled: true, deliverFiles: true, telegramToken: 'provided', chatId: '123' };
  assert.equal(backupSettingsError(valid, false), null);
  assert.match(backupSettingsError({ ...valid, deliverFiles: false }, false), /file delivery/);
  assert.match(backupSettingsError({ ...valid, telegramToken: '' }, false), /bot token/);
  assert.match(backupSettingsError({ ...valid, telegramToken: '   ' }, false), /bot token/);
  assert.equal(backupSettingsError({ ...valid, telegramToken: '' }, true), null);
  assert.match(backupSettingsError({ ...valid, chatId: '' }, true), /chat ID/);
  assert.match(backupSettingsError({ ...valid, telegramEnabled: false }, false), /Automatic backups/);
});
