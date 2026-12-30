const uploadName = /^\.\/[a-f0-9-]{36}\.(jpg|png|webp|gif)$/;

function entriesOf(output) {
  return String(output).split(/\r?\n/).map(entry => entry.trim()).filter(Boolean);
}

export function isValidBackupArchive(output) {
  const entries = entriesOf(output);
  return entries.length === 2 && entries.includes('database.dump') && entries.includes('uploads.tar.gz');
}

export function isValidUploadsArchive(output) {
  return entriesOf(output).every(entry => entry === './' || uploadName.test(entry));
}

export function backupSettingsError(input, existingTokenConfigured) {
  const hasNewToken = typeof input.telegramToken === 'string' && input.telegramToken.trim().length > 0;
  if (input.telegramEnabled && !input.deliverFiles) return 'Telegram backup mode requires file delivery. Enable backup file delivery before saving.';
  if (input.enabled && !input.telegramEnabled) return 'Automatic backups require Telegram file delivery so scheduled archives do not accumulate on the server.';
  if (input.telegramEnabled && !(hasNewToken || (existingTokenConfigured && !input.removeToken))) return 'Telegram notifications need a configured bot token.';
  if (input.telegramEnabled && !input.chatId) return 'Telegram notifications need a chat ID.';
  return null;
}
