import { createBackup } from './services/backups.js';
try {
  const result = await createBackup('MANUAL');
  console.log(`Database backup complete: ${result.fileName} (${result.sizeBytes} bytes)`);
} catch (error) {
  console.error(`Database backup failed: ${error.message}`);
  process.exitCode = 1;
}
