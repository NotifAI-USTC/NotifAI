import { common, Want } from '@kit.AbilityKit';
import { calendarManager } from '@kit.CalendarKit';
import { systemShare } from '@kit.ShareKit';
import { BinaryMessenger, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';
import { DeadlineStore } from '../forms/DeadlineStore';

export class DesktopBridge implements MethodCallHandler {
  // Foreground intent callbacks and EntryAbility share the singleton engine.
  static readonly shared: DesktopBridge = new DesktopBridge();
  private channel?: MethodChannel;
  private context?: common.UIAbilityContext;
  private pending: string[] = [];

  attach(messenger: BinaryMessenger, context: common.UIAbilityContext): void {
    this.context = context;
    this.channel = new MethodChannel(messenger, 'notifai/desktop');
    this.channel.setMethodCallHandler(this);
  }

  dispose(): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = undefined;
    this.context = undefined;
  }

  async receive(want: Want): Promise<void> {
    let entry = 'invalid';
    if (want.action === 'ohos.want.action.sendData') {
      try {
        const records = (await systemShare.getSharedData(want)).getRecords();
        if (records.length === 1) {
          const record = records[0];
          const text = record.content;
          if (typeof text === 'string' && text.length <= 16384) entry = 'share:' + text;
        }
      } catch {
        // Never forward a Want URI, file or SDK error as a fallback.
        entry = 'invalid';
      }
    } else {
      const action = want.parameters?.['desktop'];
      if (action !== 'search' && action !== 'favorites' && action !== 'calendar') return;
      entry = action as string;
    }
    this.enqueue(entry);
  }

  search(): void {
    this.enqueue('search');
  }

  private enqueue(entry: string): void {
    if (this.pending.length === 8) this.pending.shift();
    this.pending.push(entry);
    this.channel?.invokeMethod('available', null);
  }

  async onMethodCall(call: MethodCall, result: MethodResult): Promise<void> {
    const context = this.context;
    if (!context) {
      result.error('unavailable', '界面已关闭', null);
      return;
    }
    try {
      switch (call.method) {
        case 'drain':
          result.success(this.pending.splice(0));
          return;
        case 'hasWidget':
          result.success(new DeadlineStore(context).ids().length > 0);
          return;
        case 'deadline':
          await new DeadlineStore(context).update(call.args as string);
          break;
        case 'calendar':
          if (!canIUse('SystemCapability.Applications.CalendarData')) {
            result.error('unavailable', '日历不可用', null);
            return;
          }
          const draft: calendarManager.Event = {
            title: call.argument('title') as string,
            description: call.argument('link') as string,
            startTime: Date.parse((call.argument('date') as string) + 'T00:00:00'),
            endTime: Date.parse((call.argument('nextDate') as string) + 'T00:00:00'),
            isAllDay: true,
            type: calendarManager.EventType.NORMAL
          };
          await calendarManager.getCalendarManager(context).editEvent(draft);
          break;
        default:
          result.notImplemented();
          return;
      }
      result.success(null);
    } catch {
      result.error('system_action_failed', '系统操作失败', null);
    }
  }
}
