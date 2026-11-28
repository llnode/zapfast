import { asset } from '@kit.AssetStoreKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';

const KEY_LENGTH = 32;

async function readKey(alias: Uint8Array): Promise<Uint8Array> {
  const query: asset.AssetMap = new Map();
  query.set(asset.Tag.ALIAS, alias);
  query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
  const rows = await asset.query(query);
  const secret = rows[0]?.get(asset.Tag.SECRET);
  if (!(secret instanceof Uint8Array) || secret.length !== KEY_LENGTH) {
    throw new Error('Invalid session key');
  }
  return secret;
}

export async function loadSessionKey(directory: string): Promise<Uint8Array> {
  const alias = new util.TextEncoder().encodeInto('whatsaqq.session.v1');
  try {
    return await readKey(alias);
  } catch (error) {
    if ((error as BusinessError).code !== asset.ErrorCode.NOT_FOUND) {
      throw new Error('Unable to read session key');
    }
  }

  // A database with no matching key must remain recoverable from a restored key.
  if (await fileIo.access(directory + '/session.db')) {
    throw new Error('Session database key is missing');
  }

  const random = (await cryptoFramework.createRandom().generateRandom(KEY_LENGTH)).data;
  const attributes: asset.AssetMap = new Map();
  attributes.set(asset.Tag.ALIAS, alias);
  attributes.set(asset.Tag.SECRET, random);
  try {
    await asset.add(attributes);
  } catch (error) {
    if ((error as BusinessError).code !== asset.ErrorCode.DUPLICATED) {
      throw new Error('Unable to save session key');
    }
  } finally {
    random.fill(0);
  }
  return await readKey(alias);
}
