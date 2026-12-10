import { common } from '@kit.AbilityKit';
import { reminderAgentManager } from '@kit.BackgroundTasksKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { notificationManager } from '@kit.NotificationKit';
import notification from '@ohos.notification';
import { BinaryMessenger, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';

const NOTIFICATION_DISABLED = 1600004;
const REMINDER_NOT_FOUND = 1700003;
const REMINDER_LIMIT = 1700002;
const SLOT = notificationManager.SlotType.SERVICE_INFORMATION;

export class ReminderBridge implements MethodCallHandler {
  private readonly channel: MethodChannel;
  private readonly context: common.UIAbilityContext;

  constructor(messenger: BinaryMessenger, context: common.UIAbilityContext) {
    this.context = context;
    this.channel = new MethodChannel(messenger, 'notifai/reminders');
    this.channel.setMethodCallHandler(this);
  }

  dispose(): void {
    this.channel.setMethodCallHandler(null);
  }

  async onMethodCall(call: MethodCall, result: MethodResult): Promise<void> {
    try {
      switch (call.method) {
        case 'isNotificationEnabled':
          result.success(await notificationManager.isNotificationEnabled());
          break;
        case 'requestPermission':
          await this.requestPermission();
          result.success(null);
          break;
        case 'schedule': {
          const args = call.args as (string | number)[];
          await this.schedule(args[0] as number, args[1] as string, args[2] as string, args[3] as string,
            args[4] as string);
          result.success(null);
          break;
        }
        case 'pending':
          result.success(await this.pending());
          break;
        case 'cancel':
          await this.cancel(call.args as number);
          result.success(null);
          break;
        case 'sendTest': {
          const args = call.args as string[];
          await this.sendTest(args[0], args[1]);
          result.success(null);
          break;
        }
        default:
          result.notImplemented();
      }
    } catch (caught) {
      const error = caught as BusinessError;
      let message = error.message;
      if (error.code === REMINDER_LIMIT) {
        message = '已达到 HarmonyOS 的待提醒数量上限，请先取消其他提醒';
      } else if (error.code === 201 && (call.method === 'schedule' || call.method === 'pending')) {
        message = 'HarmonyOS 未授予代理提醒权限，请使用已开通代理提醒能力的应用签名';
      }
      result.error(String(error.code ?? 'reminder'), message, null);
    }
  }

  private async requestPermission(): Promise<void> {
    if (await notificationManager.isNotificationEnabled()) return;
    try {
      await notificationManager.requestEnableNotification(this.context);
    } catch (caught) {
      // A refusal is a permission result, not a channel failure. Dart reads the
      // resulting state and cancels plans when permission has been revoked.
      if ((caught as BusinessError).code !== NOTIFICATION_DISABLED) throw caught as Error;
    }
  }

  private async pending(): Promise<number[]> {
    const reminders = await reminderAgentManager.getAllValidReminders();
    const ids = new Set<number>();
    for (const info of reminders) {
      const id = info.reminderReq.notificationId;
      if (id !== undefined) ids.add(id);
    }
    return Array.from(ids);
  }

  private async cancel(notificationId: number): Promise<void> {
    const reminders = await reminderAgentManager.getAllValidReminders();
    for (const info of reminders) {
      if (info.reminderReq.notificationId === notificationId) await this.cancelReminder(info.reminderId);
    }
  }

  private async cancelReminder(reminderId: number): Promise<void> {
    try {
      await reminderAgentManager.cancelReminder(reminderId);
    } catch (caught) {
      // A reminder can expire or be dismissed after the list was obtained.
      if ((caught as BusinessError).code !== REMINDER_NOT_FOUND) throw caught as Error;
    }
  }

  private async schedule(notificationId: number, noticeId: string, title: string, body: string,
    at: string): Promise<void> {
    const uri = `notifai://detail/${encodeURIComponent(noticeId)}`;
    const existing = (await reminderAgentManager.getAllValidReminders()).filter(
      (info: reminderAgentManager.ReminderInfo): boolean => info.reminderReq.notificationId === notificationId);
    if (existing.length === 1) {
      const previous = existing[0].reminderReq;
      const agent = previous.wantAgent;
      if (agent?.uri === uri && agent.parameters?.['notifaiReminderAt'] === at &&
        previous.title === title && previous.content === body) return;
    }
    const target = Number(at);
    if (target <= Date.now()) throw new Error('提醒时间必须晚于当前时间');
    // Matching notification IDs replace cards, not necessarily pending agents.
    for (const info of existing) {
      await this.cancelReminder(info.reminderId);
    }
    const remaining = target - Date.now();
    if (remaining <= 0) throw new Error('提醒时间必须晚于当前时间');
    // This is the OS reminder agent's countdown, not an app timer. Using the
    // chosen instant avoids reinterpreting ambiguous wall times during DST.
    const request: reminderAgentManager.ReminderRequestTimer = {
      reminderType: reminderAgentManager.ReminderType.REMINDER_TYPE_TIMER,
      triggerTimeInSeconds: Math.ceil(remaining / 1000),
      ringDuration: 0,
      title: title,
      content: body,
      notificationId: notificationId,
      slotType: SLOT,
      tapDismissed: true,
      wantAgent: {
        pkgName: this.context.abilityInfo.bundleName,
        abilityName: 'EntryAbility',
        uri: uri,
        parameters: { 'notifaiReminderUri': uri, 'notifaiReminderAt': at }
      }
    };
    const id = await reminderAgentManager.publishReminder(request);
    const published = (await reminderAgentManager.getAllValidReminders()).some(
      (info: reminderAgentManager.ReminderInfo): boolean =>
        info.reminderId === id && info.reminderReq.notificationId === notificationId &&
          info.reminderReq.wantAgent?.uri === uri);
    if (!published) throw new Error('系统未保留提醒计划，请检查通知权限和设备限制');
  }

  private async sendTest(title: string, body: string): Promise<void> {
    const request: notificationManager.NotificationRequest = {
      id: 1,
      notificationSlotType: SLOT,
      content: {
        // NotificationRequest still declares this field using the original enum.
        contentType: notification.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: { title: title, text: body }
      }
    };
    await notificationManager.publish(request);
  }
}
