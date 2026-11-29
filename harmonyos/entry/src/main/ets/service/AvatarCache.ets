import { fileIo, fileUri } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';

const MAX_AVATAR_BYTES = 1024 * 1024;
const CACHE_LIFETIME = 7 * 24 * 60 * 60;
const AVATAR_ID = /^[0-9-]+@(s\.whatsapp\.net|g\.us|lid|newsletter)$/;

export class AvatarCache {
  readonly directory: string;

  constructor(cacheDir: string, account: string) {
    this.directory = AVATAR_ID.test(account) ? cacheDir + '/avatars/' + account : '';
  }

  load(): Map<string, string> {
    const avatars = new Map<string, string>();
    if (!this.directory) {
      return avatars;
    }
    try {
      if (!fileIo.accessSync(this.directory)) {
        fileIo.mkdirSync(this.directory, true);
      }
      const cutoff = Date.now() / 1000 - CACHE_LIFETIME;
      for (const name of fileIo.listFileSync(this.directory)) {
        const id = name.slice(0, -4);
        if (name.endsWith('.img') && AVATAR_ID.test(id)) {
          const path = this.directory + '/' + name;
          if (fileIo.statSync(path).mtime >= cutoff) {
            avatars.set(id, fileUri.getUriFromPath(path));
          }
        }
      }
    } catch (_) {
      // The network loader can still supply avatars if the cache is unavailable.
    }
    return avatars;
  }

  async store(id: string, url: string): Promise<string> {
    if (!this.directory || !AVATAR_ID.test(id) || !url.startsWith('https://')) {
      return '';
    }
    const request = http.createHttp();
    const path = this.directory + '/' + id + '.img';
    const pending = path + '.pending';
    try {
      const response = await request.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        usingCache: false,
        connectTimeout: 5000,
        readTimeout: 8000,
        maxLimit: MAX_AVATAR_BYTES
      });
      if (response.responseCode !== 200 || !(response.result instanceof ArrayBuffer) ||
        response.result.byteLength === 0 || response.result.byteLength > MAX_AVATAR_BYTES) {
        return '';
      }
      const file = await fileIo.open(pending, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
      let written = 0;
      try {
        written = await fileIo.write(file.fd, response.result);
      } finally {
        await fileIo.close(file);
      }
      if (written !== response.result.byteLength) {
        return '';
      }
      await fileIo.rename(pending, path);
      return fileUri.getUriFromPath(path);
    } catch (_) {
      return '';
    } finally {
      request.destroy();
      void fileIo.unlink(pending).catch(() => {});
    }
  }
}
