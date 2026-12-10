import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { BinaryMessenger, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';

// ArkData's ResultSet shares a 2 MiB buffer. A slice is at most 1 MiB in UTF-8.
const READ_SLICE = 256 * 1024;

export class LocalStoreBridge implements MethodCallHandler {
  private readonly channel: MethodChannel;
  private readonly context: common.UIAbilityContext;
  private store?: relationalStore.RdbStore;
  private tail: Promise<void> = Promise.resolve();

  constructor(messenger: BinaryMessenger, context: common.UIAbilityContext) {
    this.context = context;
    this.channel = new MethodChannel(messenger, 'notifai/local_store');
    this.channel.setMethodCallHandler(this);
  }

  dispose(): void {
    this.channel.setMethodCallHandler(null);
    this.tail = this.tail.then((): Promise<void> => this.closeStore()).catch((): void => {});
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    // Prevent reads and prefix deletions racing with a partially applied batch.
    this.tail = this.tail.then(async (): Promise<void> => {
      try {
        switch (call.method) {
          case 'open':
            await this.openStore();
            result.success(null);
            break;
          case 'read':
            result.success(await this.read(this.openedStore(), call.args as string));
            break;
          case 'writeAll':
            await this.writeAll(this.openedStore(), call.args as Map<string, string | null>);
            result.success(null);
            break;
          case 'removePrefix': {
            const prefix = call.args as string;
            await this.openedStore().execute('DELETE FROM kv WHERE substr(key, 1, length(?)) = ?', [prefix, prefix]);
            result.success(null);
            break;
          }
          case 'close':
            await this.closeStore();
            result.success(null);
            break;
          default:
            result.notImplemented();
        }
      } catch (caught) {
        const error = caught as BusinessError;
        result.error(String(error.code ?? 'local_store'), error.message, null);
      }
    });
  }

  private async openStore(): Promise<void> {
    if (this.store !== undefined) return;
    const config: relationalStore.StoreConfig = {
      name: 'notifai-mobile.db',
      securityLevel: relationalStore.SecurityLevel.S1
    };
    const store = await relationalStore.getRdbStore(this.context, config);
    try {
      await store.execute('CREATE TABLE IF NOT EXISTS kv (key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL)');
      this.store = store;
    } catch (error) {
      await store.close();
      throw error as Error;
    }
  }

  private openedStore(): relationalStore.RdbStore {
    const store = this.store;
    if (store === undefined) throw new Error('本地数据库尚未打开');
    return store;
  }

  private async closeStore(): Promise<void> {
    const store = this.store;
    this.store = undefined;
    if (store !== undefined) await store.close();
  }

  private async read(store: relationalStore.RdbStore, key: string): Promise<string | null> {
    const rows = await store.querySql('SELECT substr(value, 1, ?), length(value) FROM kv WHERE key = ?',
      [READ_SLICE, key]);
    let data: string;
    let length: number;
    try {
      if (!rows.goToFirstRow()) return null;
      data = rows.getString(0);
      length = rows.getLong(1);
    } finally {
      rows.close();
    }
    if (length <= READ_SLICE) return data;

    const slices: string[] = [data];
    for (let start = READ_SLICE + 1; start <= length; start += READ_SLICE) {
      const slice = await store.querySql('SELECT substr(value, ?, ?) FROM kv WHERE key = ?', [start, READ_SLICE, key]);
      try {
        slice.goToFirstRow();
        slices.push(slice.getString(0));
      } finally {
        slice.close();
      }
    }
    return slices.join('');
  }

  private async writeAll(store: relationalStore.RdbStore, entries: Map<string, string | null>): Promise<void> {
    const transaction = await store.createTransaction({});
    try {
      for (const entry of entries.entries()) {
        const key = entry[0];
        const encoded = entry[1];
        if (encoded === null) {
          await transaction.execute('DELETE FROM kv WHERE key = ?', [key]);
        } else {
          await transaction.execute('INSERT OR REPLACE INTO kv (key, value) VALUES (?, ?)', [key, encoded]);
        }
      }
      await transaction.commit();
    } catch (error) {
      await transaction.rollback();
      throw error as Error;
    }
  }
}
