import {
  Any, BinaryMessenger, EventChannel, EventSink, MethodCall, MethodCallHandler, MethodChannel, MethodResult,
  StreamHandler
} from '@ohos/flutter_ohos';

const EVENTS = 'com.llfbandit.app_links/events';

export class AppLinksBridge implements MethodCallHandler, StreamHandler {
  private readonly messenger: BinaryMessenger;
  private readonly methods: MethodChannel;
  private readonly initialUri: string | null;
  private latestUri: string | null;
  private pendingUri: string | null;
  private sink: EventSink | null = null;

  constructor(messenger: BinaryMessenger, initialUri: string | null) {
    this.messenger = messenger;
    this.initialUri = initialUri;
    this.latestUri = initialUri;
    this.pendingUri = initialUri;
    // Match the existing Dart AppLinks transport; routing/validation stays in Dart.
    this.methods = new MethodChannel(messenger, 'com.llfbandit.app_links/messages');
    this.methods.setMethodCallHandler(this);
    new EventChannel(messenger, EVENTS).setStreamHandler(this);
  }

  open(uri: string | null): void {
    if (uri === null) return;
    this.latestUri = uri;
    if (this.sink === null) {
      this.pendingUri = uri;
    } else {
      this.sink.success(uri);
    }
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'getInitialLink':
        result.success(this.initialUri);
        break;
      case 'getLatestLink':
        result.success(this.latestUri);
        break;
      default:
        result.notImplemented();
    }
  }

  onListen(_args: Any, events: EventSink): void {
    this.sink = events;
    if (this.pendingUri !== null) {
      events.success(this.pendingUri);
      this.pendingUri = null;
    }
  }

  onCancel(_args: Any): void {
    this.sink = null;
  }

  dispose(): void {
    this.sink = null;
    this.methods.setMethodCallHandler(null);
    this.messenger.setMessageHandler(EVENTS, null);
  }
}
