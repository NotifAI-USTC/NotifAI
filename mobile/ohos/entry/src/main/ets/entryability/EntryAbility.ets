import { AbilityConstant, Want } from '@kit.AbilityKit';
import { FlutterAbility, FlutterEngine } from '@ohos/flutter_ohos';
import { AppLinksBridge } from '../bridge/AppLinksBridge';
import { LocalStoreBridge } from '../bridge/LocalStoreBridge';
import { PlatformActionsBridge } from '../bridge/PlatformActionsBridge';
import { ReminderBridge } from '../bridge/ReminderBridge';
import { SessionBridge } from '../bridge/SessionBridge';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';

function linkFromWant(want: Want): string | null {
  const uri = want.uri || want.parameters?.['notifaiReminderUri'];
  return typeof uri === 'string' && uri.startsWith('notifai://') ? uri : null;
}

export default class EntryAbility extends FlutterAbility {
  private initialUri: string | null = null;
  private links?: AppLinksBridge;
  private localStore?: LocalStoreBridge;
  private platformActions?: PlatformActionsBridge;
  private reminders?: ReminderBridge;
  private sessions?: SessionBridge;

  onCreate(want: Want, launchParams: AbilityConstant.LaunchParam): void {
    this.initialUri = linkFromWant(want);
    super.onCreate(want, launchParams);
  }

  onNewWant(want: Want, launchParams: AbilityConstant.LaunchParam): void {
    super.onNewWant(want, launchParams);
    this.links?.open(linkFromWant(want));
  }

  configureFlutterEngine(flutterEngine: FlutterEngine): void {
    super.configureFlutterEngine(flutterEngine);
    GeneratedPluginRegistrant.registerWith(flutterEngine);
    const messenger = flutterEngine.getDartExecutor().getBinaryMessenger();
    this.links = new AppLinksBridge(messenger, this.initialUri);
    this.localStore = new LocalStoreBridge(messenger, this.context);
    this.platformActions = new PlatformActionsBridge(this.context, messenger);
    this.reminders = new ReminderBridge(messenger, this.context);
    this.sessions = new SessionBridge(messenger);
  }

  cleanUpFlutterEngine(flutterEngine: FlutterEngine): void {
    this.links?.dispose();
    this.localStore?.dispose();
    this.platformActions?.dispose();
    this.reminders?.dispose();
    this.sessions?.dispose();
    super.cleanUpFlutterEngine(flutterEngine);
  }
}
