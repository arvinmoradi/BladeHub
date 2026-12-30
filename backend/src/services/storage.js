import { mkdir, writeFile, unlink } from 'node:fs/promises';
import { createReadStream } from 'node:fs';
import path from 'node:path';
import { randomUUID } from 'node:crypto';
import { config } from '../config.js';

const root = path.resolve(config.UPLOAD_DIR);
export const localStorage = {
  async put(buffer, extension) {
    await mkdir(root, { recursive: true });
    const key = `${randomUUID()}.${extension}`;
    await writeFile(path.join(root, key), buffer, { flag: 'wx', mode: 0o640 });
    return key;
  },
  async remove(key) {
    if (!/^[a-f0-9-]{36}\.(jpg|png|webp|gif)$/.test(key)) return;
    await unlink(path.join(root, key)).catch(error => { if (error.code !== 'ENOENT') throw error; });
  },
  readStream(key) {
    if (!/^[a-f0-9-]{36}\.(jpg|png|webp|gif)$/.test(key)) throw new Error('Invalid storage key.');
    return createReadStream(path.join(root, key));
  },
};
