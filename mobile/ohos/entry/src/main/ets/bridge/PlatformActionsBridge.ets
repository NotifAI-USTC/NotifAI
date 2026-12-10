import { common, Want } from '@kit.AbilityKit';
import { uniformTypeDescriptor } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo, picker } from '@kit.CoreFileKit';
import { systemShare } from '@kit.ShareKit';
import { BinaryMessenger, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';

const READ_CHUNK_BYTES = 64 * 1024;

class PlatformActionsError extends Error {
  readonly code: string;

  constructor(code: string, message: string) {
    super(message);
    this.code = code;
  }
}

export class PlatformActionsBridge implements MethodCallHandler {
  private readonly context: common.UIAbilityContext;
  private readonly channel: MethodChannel;

  constructor(context: common.UIAbilityContext, messenger: BinaryMessenger) {
    this.context = context;
    this.channel = new MethodChannel(messenger, 'notifai/platform_actions');
    this.channel.setMethodCallHandler(this);
  }

  dispose(): void {
    this.channel.setMethodCallHandler(null);
  }

  async onMethodCall(call: MethodCall, result: MethodResult): Promise<void> {
    try {
      switch (call.method) {
        case 'openExternal':
          await this.openExternal(call.args as string);
          break;
        case 'shareText':
          await this.shareText(call);
          break;
        case 'pickPreferences':
          result.success(await this.pickPreferences(call.args as number));
          return;
        case 'saveDocument':
          await this.saveDocument(call.argument('name') as string, call.argument('bytes') as Uint8Array);
          break;
        default:
          result.notImplemented();
          return;
      }
      result.success(null);
    } catch (caught) {
      if (caught instanceof PlatformActionsError) {
        result.error(caught.code, caught.message, null);
      } else {
        // SDK messages can include a private file path or SSO URL.
        const code = (caught as BusinessError).code;
        result.error(String(code ?? 'system_action_failed'),
          code === undefined ? '系统操作失败' : `系统操作失败（${code}）`, null);
      }
    }
  }

  private async openExternal(uri: string): Promise<void> {
    if (uri.startsWith('mailto:')) {
      await this.context.startAbility({ action: 'ohos.want.action.sendToData', uri: uri });
      return;
    }
    if (!uri.startsWith('https://') && !uri.startsWith('http://')) {
      throw new PlatformActionsError('invalid_url', '链接协议无效');
    }
    const want: Want = {
      action: 'ohos.want.action.viewData',
      entities: ['entity.system.browsable'],
      uri: uri,
    };
    await this.context.startAbility(want);
  }

  private async shareText(call: MethodCall): Promise<void> {
    if (!canIUse('SystemCapability.Collaboration.SystemShare')) {
      throw new PlatformActionsError('share_unavailable', '此设备不支持系统分享');
    }
    const record: systemShare.SharedRecord = {
      utd: uniformTypeDescriptor.UniformDataType.PLAIN_TEXT,
      content: call.argument('text') as string,
      title: call.argument('title') as string,
    };
    const controller = new systemShare.ShareController(new systemShare.SharedData(record));
    await controller.show(this.context, {
      selectionMode: systemShare.SelectionMode.SINGLE,
      previewMode: systemShare.SharePreviewMode.DEFAULT,
      anchor: {
        windowOffset: { x: call.argument('left') as number, y: call.argument('top') as number },
        size: { width: call.argument('width') as number, height: call.argument('height') as number },
      },
    });
  }

  private async pickPreferences(maxBytes: number): Promise<Uint8Array | null> {
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = ['JSON|.json'];
    const uris = await new picker.DocumentViewPicker(this.context).select(options);
    if (uris.length === 0) return null; // Picker was dismissed.

    const file = await fileIo.open(uris[0], fileIo.OpenMode.READ_ONLY);
    try {
      return await this.readPreferences(file.fd, maxBytes);
    } finally {
      await fileIo.close(file);
    }
  }

  private async readPreferences(fd: number, maxBytes: number): Promise<Uint8Array> {
    const size = (await fileIo.stat(fd)).size;
    if (size > maxBytes) throw new PlatformActionsError('file_too_large', '偏好文件过大');
    let bytes = new Uint8Array(size);
    // Keep every read positional: reading without an offset advances the file pointer.
    let length = size === 0 ? 0 : await fileIo.read(fd, bytes.buffer, { offset: 0 });
    let chunk = new Uint8Array(length === size ? 1 : Math.min(READ_CHUNK_BYTES, maxBytes - length + 1));
    while (true) {
      // Check actual bytes, including one byte past the cap if the file grew after stat().
      const count = await fileIo.read(fd, chunk.buffer, {
        offset: length,
        length: Math.min(chunk.byteLength, maxBytes - length + 1),
      });
      if (count === 0) return length === bytes.byteLength ? bytes : bytes.subarray(0, length);
      const nextLength = length + count;
      if (nextLength > maxBytes) throw new PlatformActionsError('file_too_large', '偏好文件过大');
      if (nextLength > bytes.byteLength) {
        const expanded = new Uint8Array(Math.min(maxBytes, Math.max(nextLength, bytes.byteLength * 2)));
        expanded.set(bytes);
        bytes = expanded;
      }
      bytes.set(chunk.subarray(0, count), length);
      length = nextLength;
      if (chunk.byteLength === 1 && length < maxBytes) {
        chunk = new Uint8Array(Math.min(READ_CHUNK_BYTES, maxBytes - length + 1));
      }
    }
  }

  private async saveDocument(name: string, bytes: Uint8Array): Promise<void> {
    const options = new picker.DocumentSaveOptions();
    options.newFileNames = [name];
    const uris = await new picker.DocumentViewPicker(this.context).save(options);
    if (uris.length === 0) return;

    const file = await fileIo.open(uris[0], fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    try {
      let written = 0;
      const end = bytes.byteOffset + bytes.byteLength;
      while (written < bytes.byteLength) {
        const start = bytes.byteOffset + written;
        const remaining = start === 0 && end === bytes.buffer.byteLength ? bytes.buffer :
          bytes.buffer.slice(start, end);
        const count = await fileIo.write(file.fd, remaining, { offset: written });
        if (count === 0) throw new PlatformActionsError('write_failed', '文件写入未完成');
        written += count;
      }
    } finally {
      await fileIo.close(file);
    }
  }
}
