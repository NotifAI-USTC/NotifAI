import { util } from '@kit.ArkTS';
import { asset } from '@kit.AssetStoreKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { BinaryMessenger, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';

const ASSET_NOT_FOUND = 24000002;

export class SessionBridge implements MethodCallHandler {
  private readonly channel: MethodChannel;

  constructor(messenger: BinaryMessenger) {
    this.channel = new MethodChannel(messenger, 'notifai/session');
    this.channel.setMethodCallHandler(this);
  }

  dispose(): void {
    this.channel.setMethodCallHandler(null);
  }

  async onMethodCall(call: MethodCall, result: MethodResult): Promise<void> {
    try {
      if (call.method === 'read') {
        result.success(await this.read(call.args as string));
      } else if (call.method === 'write') {
        const args = call.args as (string | null)[];
        await this.write(args[0] as string, args[1]);
        result.success(null);
      } else {
        result.notImplemented();
      }
    } catch (caught) {
      const error = caught as BusinessError;
      result.error(String(error.code ?? 'asset_store'), '无法访问系统安全存储', null);
    }
  }

  private async read(key: string): Promise<string | null> {
    const query: asset.AssetMap = new Map<asset.Tag, asset.Value>();
    query.set(asset.Tag.ALIAS, new util.TextEncoder().encodeInto(key));
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    try {
      const records = await asset.query(query);
      if (records.length === 0) return null;
      const secret = records[0].get(asset.Tag.SECRET);
      if (!(secret instanceof Uint8Array)) throw new Error('Missing account session value');
      return util.TextDecoder.create('utf-8').decodeToString(secret);
    } catch (error) {
      if ((error as BusinessError).code === ASSET_NOT_FOUND) return null;
      throw error as Error;
    }
  }

  private async write(key: string, encoded: string | null): Promise<void> {
    const encoder = new util.TextEncoder();
    const attrs: asset.AssetMap = new Map<asset.Tag, asset.Value>();
    attrs.set(asset.Tag.ALIAS, encoder.encodeInto(key));
    if (encoded === null) {
      try {
        await asset.remove(attrs);
      } catch (error) {
        if ((error as BusinessError).code !== ASSET_NOT_FOUND) throw error as Error;
      }
      return;
    }
    attrs.set(asset.Tag.SECRET, encoder.encodeInto(encoded));
    attrs.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_UNLOCKED);
    attrs.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
    await asset.add(attrs);
  }
}
