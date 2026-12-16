import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/data/account_api.dart';
import 'package:notifai_mobile/features/account.dart';
import 'package:notifai_mobile/services/platform_actions.dart';
import 'package:notifai_mobile/state/account.dart';
import 'package:notifai_mobile/state/cloud_merge.dart';
import 'package:notifai_mobile/state/user_settings.dart';

CloudConflict _reviewable({int revision = 2}) {
  final base = UserPreferences.defaults();
  return CloudConflict(
    base: base,
    local: base.copyWith(blacklistKeywords: ['本机词'], pinnedIds: ['local-pin']),
    remote: base.copyWith(blacklistKeywords: ['云端词']),
    revision: revision,
  );
}

CloudConflict _disputed({int revision = 2}) {
  final base = UserPreferences.defaults();
  return CloudConflict(
    base: base,
    local: base.copyWith(
      subscriptionMode: 'custom',
      subscribedDepts: ['本机来源'],
      blacklistKeywords: ['本机词'],
    ),
    remote: base.copyWith(
      subscriptionMode: 'custom',
      subscribedDepts: ['云端来源'],
      blacklistKeywords: ['云端词'],
    ),
    revision: revision,
  );
}

CloudConflict _overflowing({int revision = 2}) {
  final base = UserPreferences.defaults();
  List<String> tags(String prefix) => [
    for (var index = 0; index < 25; index++) '$prefix$index',
  ];
  return CloudConflict(
    base: base.copyWith(customTags: {'n1': tags('shared')}),
    local: base.copyWith(
      customTags: {
        'n1': [...tags('shared'), ...tags('local')],
      },
    ),
    remote: base.copyWith(
      customTags: {
        'n1': [...tags('shared'), ...tags('remote')],
      },
    ),
    revision: revision,
  );
}

class _GuestAccount extends ChangeNotifier implements AccountController {
  final attempt = Completer<void>();
  final returns = StreamController<void>.broadcast();
  Future<void> Function()? onOpenBrowser;
  Completer<void>? redeemGate;
  bool browserFinished = true;
  int ssoFinishes = 0;
  int webOpens = 0;
  int loginAttempts = 0;

  OidcFlow get _flow => (
    browserUrl: Uri.parse('https://api.example.test/api/auth/sso/oidc/start'),
    proof: 'app-proof',
  );

  @override
  AccountUser? get user => null;

  @override
  AccountStatus get status => AccountStatus.guest;

  @override
  bool get busy => false;

  @override
  String? get notice => null;

  @override
  Future<AccountCapabilities> getCapabilities() async =>
      const AccountCapabilities(hasOidc: true);

  @override
  Future<OidcFlow> beginOidc() async => _flow;

  @override
  Stream<void> get oidcBrowserReturns => returns.stream;

  @override
  void dispose() {
    unawaited(returns.close());
    super.dispose();
  }

  @override
  Future<void> openOidcInBrowser(Uri url) async {
    webOpens++;
    expect(url, _flow.browserUrl);
    await onOpenBrowser?.call();
  }

  @override
  Future<void> finishOidc(String proof, {String? nickname}) async {
    expect(proof, 'app-proof');
    ssoFinishes++;
    await redeemGate?.future;
    if (!browserFinished) {
      throw const AccountApiException('SSO_APP_PENDING');
    }
    if (nickname == null) {
      throw const AccountApiException('SSO_SIGNUP_REQUIRED');
    }
    expect(nickname, '科大同学');
  }

  @override
  Future<void> signIn(String username, String password) {
    loginAttempts++;
    return attempt.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnverifiedAccount extends _GuestAccount {
  int reconnects = 0;
  int localExits = 0;

  @override
  AccountStatus get status => AccountStatus.unavailable;

  @override
  Future<void> restore() async {
    reconnects++;
  }

  @override
  Future<void> signOutLocally() async {
    localExits++;
  }
}

class _ConflictedAccount extends _GuestAccount {
  @override
  AccountUser get user => const AccountUser(
    id: 'account',
    username: 'student',
    displayName: 'Student',
  );

  @override
  AccountStatus get status => AccountStatus.conflict;

  @override
  bool canOverwrite = false;

  @override
  bool get hasUnsynced => true;

  @override
  bool get hasImportCandidate => false;

  @override
  CloudConflict? conflict = _reviewable();

  int overwrites = 0;
  int signOuts = 0;
  int remoteUses = 0;
  int merges = 0;
  MergeSide? mergedSide;
  CloudConflict? mergedVersions;
  bool mergeResult = true;

  void publish(CloudConflict next) {
    conflict = next;
    notifyListeners();
  }

  @override
  Future<void> refreshConflict() async {
    canOverwrite = true;
    notifyListeners();
  }

  @override
  Future<void> overwriteCloud() async {
    overwrites++;
  }

  @override
  Future<void> useCloudVersion() async {
    remoteUses++;
  }

  @override
  Future<bool> mergeConflict(CloudConflict reviewed, {MergeSide? side}) async {
    merges++;
    mergedVersions = reviewed;
    mergedSide = side;
    return mergeResult;
  }

  @override
  Future<void> signOut() async {
    signOuts++;
  }
}

void main() {
  testWidgets('Android 优先打开 Custom Tab，不可用时只打开外部浏览器', (tester) async {
    const native = MethodChannel('notifai/oidc');
    const launcher = MethodChannel('plugins.flutter.io/url_launcher');
    const url = 'https://api.example.test/api/auth/sso/oidc/start?app=launch';
    final messenger = tester.binding.defaultBinaryMessenger;
    var tabAvailable = true;
    var externalOpens = 0;
    messenger.setMockMethodCallHandler(native, (call) async {
      expect(call.method, 'openCustomTab');
      expect(call.arguments, url);
      return tabAvailable;
    });
    messenger.setMockMethodCallHandler(launcher, (call) async {
      expect(call.method, 'launch');
      expect(call.arguments['url'], url);
      externalOpens++;
      return true;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(native, null);
      messenger.setMockMethodCallHandler(launcher, null);
    });

    final actions = PlatformActions(webBaseUrl: 'https://app.notifai.test');
    await actions.openAccountAuthentication(url);
    expect(externalOpens, 0);
    tabAvailable = false;
    await actions.openAccountAuthentication(url);
    expect(externalOpens, 1);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets(
    'small, large-text login keeps errors local and protects busy back',
    (tester) async {
      final account = _GuestAccount();
      addTearDown(account.dispose);
      await tester.binding.setSurfaceSize(const Size(375, 480));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: ListView(children: [AccountPanel(account: account)]),
          ),
        ),
      );
      await tester.tap(find.text('登录 NotifAI'));
      await tester.pumpAndSettle();

      final dialog = find.byType(AlertDialog);
      expect(find.byType(AutofillGroup), findsOneWidget);
      expect(find.byTooltip('显示密码'), findsOneWidget);

      final fields = find.byType(TextFormField);
      await tester.ensureVisible(fields.first);
      await tester.enterText(fields.first, 'student');
      await tester.ensureVisible(fields.last);
      await tester.enterText(fields.last, 'wrong');
      final submit = find.widgetWithText(FilledButton, '登录');
      await tester.ensureVisible(submit);
      await tester.tap(submit);
      await tester.pump();
      expect(account.loginAttempts, 1);
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(dialog, findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '登录'))
            .onPressed,
        isNull,
      );

      account.attempt.completeError(
        const AccountApiException('INVALID_CREDENTIALS'),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: dialog, matching: find.text('用户名或密码不正确')),
        findsOneWidget,
      );
      expect(
        tester.widget<TextFormField>(fields.last).controller!.text,
        isEmpty,
      );
      expect(tester.takeException(), isNull);

      final cancel = find.text('取消');
      await tester.ensureVisible(cancel);
      await tester.tap(cancel);
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
    },
  );

  test('SSO 返回链接只接受固定地址，不接受任何附加参数', () {
    expect(isOidcReturnLink(Uri.parse('notifai://auth/complete')), isTrue);
    for (final url in [
      'notifai://detail/complete',
      'notifai://auth/other',
      'notifai://auth/complete?proof=fake',
      'notifai://auth/complete#fragment',
      'notifai://user@auth/complete',
      'https://auth/complete',
    ]) {
      expect(isOidcReturnLink(Uri.parse(url)), isFalse, reason: url);
    }
  });

  testWidgets('浏览器回调与返回前台重叠时仅兑换一次，新身份填写昵称登录', (tester) async {
    final account = _GuestAccount()..redeemGate = Completer<void>();
    addTearDown(account.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AccountPanel(account: account)),
      ),
    );
    Future<void> tap(String text) async {
      final button = find.text(text);
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    await tap('登录 NotifAI');
    account.returns.add(null);
    await tester.pumpAndSettle();
    expect(account.ssoFinishes, 0);
    await tap('使用统一身份认证');
    expect(account.webOpens, 1);
    expect(account.ssoFinishes, 0);
    account.returns.add(null);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    account.returns.add(null);
    await tester.pump();
    expect(account.ssoFinishes, 1);
    account.redeemGate!.complete();
    await tester.pumpAndSettle();
    expect(find.text('继续登录'), findsNothing);
    final nickname = find.widgetWithText(TextField, '账号昵称');
    await tester.ensureVisible(nickname);
    await tester.enterText(nickname, '科大同学');
    await tap('创建账号并登录');
    expect(find.byType(AlertDialog), findsNothing);
    expect(account.loginAttempts, 0);
  });

  testWidgets('浏览器启动后手动返回 App 也会自动接续', (tester) async {
    final account = _GuestAccount();
    addTearDown(account.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AccountPanel(account: account)),
      ),
    );
    Future<void> tap(String text) async {
      final button = find.text(text);
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    await tap('登录 NotifAI');
    await tap('使用统一身份认证');
    expect(account.webOpens, 1);
    expect(account.ssoFinishes, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(account.ssoFinishes, 1);
    expect(find.text('账号昵称'), findsOneWidget);
  });

  testWidgets('外部浏览器在启动回执前返回，回到 App 后仍会接续', (tester) async {
    final account = _GuestAccount()
      ..browserFinished = false
      ..onOpenBrowser = () async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      };
    addTearDown(account.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AccountPanel(account: account)),
      ),
    );
    Future<void> tap(String text) async {
      final button = find.text(text);
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    await tap('登录 NotifAI');
    await tap('使用统一身份认证');
    expect(account.ssoFinishes, 1);
    expect(find.textContaining('请先完成校园认证'), findsOneWidget);
    expect(find.text('账号昵称'), findsNothing);
    account.browserFinished = true;
    await tap('继续登录');
    expect(find.text('账号昵称'), findsOneWidget);
    await tap('重新发起认证');
    expect(find.text('使用统一身份认证'), findsOneWidget);
    expect(find.textContaining('请先完成校园认证'), findsNothing);
  });

  testWidgets('无法打开系统浏览器时可重新发起，不兑换失败流程', (tester) async {
    final account = _GuestAccount()
      ..onOpenBrowser = () async => throw StateError('No browser');
    addTearDown(account.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AccountPanel(account: account)),
      ),
    );
    Future<void> tap(String text) async {
      final button = find.text(text);
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    await tap('登录 NotifAI');
    await tap('使用统一身份认证');
    expect(account.ssoFinishes, 0);
    expect(find.textContaining('无法打开统一身份认证页面'), findsOneWidget);
    expect(find.text('继续登录'), findsNothing);
    account.onOpenBrowser = null;
    await tap('使用统一身份认证');
    expect(account.webOpens, 2);
    expect(find.text('继续登录'), findsOneWidget);
  });

  testWidgets('未验证的本机会话可重连或确认仅退出本机', (tester) async {
    final account = _UnverifiedAccount();
    addTearDown(account.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AccountPanel(account: account, allowLogin: false)),
      ),
    );
    expect(find.text('登录 NotifAI'), findsNothing);
    await tester.tap(find.text('重新连接'));
    await tester.pumpAndSettle();
    expect(account.reconnects, 1);
    await tester.tap(find.text('仅退出本机'));
    await tester.pumpAndSettle();
    expect(find.textContaining('服务器上的登录仍有效'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(account.localExits, 0);
    await tester.tap(find.text('仅退出本机'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认仅退出本机'));
    await tester.pumpAndSettle();
    expect(account.localExits, 1);
  });

  Future<void> openConflict(WidgetTester tester, _ConflictedAccount account) =>
      tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(children: [AccountPanel(account: account)]),
          ),
        ),
      );

  testWidgets('cloud overwrite requires readable revision and confirmation', (
    tester,
  ) async {
    final account = _ConflictedAccount();
    addTearDown(account.dispose);
    await openConflict(tester, account);
    final overwrite = find.widgetWithText(OutlinedButton, '用本机版本覆盖');
    expect(tester.widget<OutlinedButton>(overwrite).onPressed, isNull);
    expect(find.text('使用云端版本'), findsOneWidget);
    await tester.ensureVisible(find.text('重试读取云端版本'));
    await tester.tap(find.text('重试读取云端版本'));
    await tester.pumpAndSettle();
    expect(tester.widget<OutlinedButton>(overwrite).onPressed, isNotNull);

    await tester.ensureVisible(overwrite);
    await tester.tap(overwrite);
    await tester.pumpAndSettle();
    expect(find.text('覆盖云端设置？'), findsOneWidget);
    expect(account.overwrites, 0);
    await tester.tap(find.text('确认覆盖'));
    await tester.pumpAndSettle();
    expect(account.overwrites, 1);

    await tester.ensureVisible(find.text('退出登录'));
    await tester.tap(find.text('退出登录'));
    await tester.pumpAndSettle();
    expect(find.text('尚未同步的修改可能丢失。'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(account.signOuts, 0);
  });

  testWidgets('使用云端版本需要确认会丢弃本机修改', (tester) async {
    final account = _ConflictedAccount();
    addTearDown(account.dispose);
    await openConflict(tester, account);

    final remote = find.widgetWithText(OutlinedButton, '使用云端版本');
    await tester.ensureVisible(remote);
    await tester.tap(remote);
    await tester.pumpAndSettle();
    expect(find.text('使用云端版本？'), findsOneWidget);
    expect(find.textContaining('将丢弃所有尚未同步的本机修改'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(account.remoteUses, 0);

    await tester.tap(remote);
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认使用云端'));
    await tester.pumpAndSettle();
    expect(account.remoteUses, 1);
  });

  testWidgets('差异可逐项展开查看本机与云端内容', (tester) async {
    final account = _ConflictedAccount();
    addTearDown(account.dispose);
    await openConflict(tester, account);

    expect(find.text('与上次同步相比 · 云端版本 2'), findsOneWidget);
    final row = find.text('屏蔽词 · 本机 1 项，云端 1 项');
    expect(row, findsOneWidget);
    expect(find.text('本机：新增 本机词'), findsNothing);
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.text('本机：新增 本机词'), findsOneWidget);
    expect(find.text('云端：新增 云端词'), findsOneWidget);
  });

  testWidgets('冲突项必须先选择一侧，合并需要再次确认', (tester) async {
    final account = _ConflictedAccount()..conflict = _disputed();
    addTearDown(account.dispose);
    await openConflict(tester, account);

    final merge = find.widgetWithText(FilledButton, '合并双方修改');
    expect(tester.widget<FilledButton>(merge).onPressed, isNull);
    expect(find.text('来源订阅'), findsOneWidget);

    final local = find.text('冲突项采用本机修改');
    await tester.ensureVisible(local);
    await tester.tap(local);
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(merge).onPressed, isNotNull);

    await tester.ensureVisible(merge);
    await tester.tap(merge);
    await tester.pumpAndSettle();
    expect(find.text('合并双方修改？'), findsOneWidget);
    expect(find.textContaining('以本机为准'), findsOneWidget);
    expect(account.merges, 0);
    await tester.tap(find.text('确认合并'));
    await tester.pumpAndSettle();
    expect(account.merges, 1);
    expect(account.mergedSide, MergeSide.local);
    expect(account.mergedVersions?.revision, 2);
  });

  testWidgets('云端版本变化后必须重新选择并确认', (tester) async {
    final account = _ConflictedAccount()..conflict = _disputed();
    addTearDown(account.dispose);
    await openConflict(tester, account);

    final merge = find.widgetWithText(FilledButton, '合并双方修改');
    await tester.ensureVisible(find.text('冲突项采用云端修改'));
    await tester.tap(find.text('冲突项采用云端修改'));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(merge).onPressed, isNotNull);

    account.publish(_disputed(revision: 3));
    await tester.pumpAndSettle();
    expect(find.text('与上次同步相比 · 云端版本 3'), findsOneWidget);
    expect(tester.widget<FilledButton>(merge).onPressed, isNull);
    expect(account.merges, 0);
  });

  testWidgets('合并结果超出容量时提示且不提供合并', (tester) async {
    final account = _ConflictedAccount()..conflict = _overflowing();
    addTearDown(account.dispose);
    await openConflict(tester, account);

    expect(find.text('合并结果超出容量或引用无效。请调整设置，系统不会截断数据。'), findsOneWidget);
    final merge = find.widgetWithText(FilledButton, '合并双方修改');
    expect(tester.widget<FilledButton>(merge).onPressed, isNull);
  });

  testWidgets('缺少基线时不做逐项比较，只提供整份选择', (tester) async {
    final account = _ConflictedAccount()..conflict = null;
    addTearDown(account.dispose);
    await openConflict(tester, account);

    expect(find.text('缺少上次同步的基线，无法逐项比较，请选择整份版本。'), findsOneWidget);
    expect(find.text('合并双方修改'), findsNothing);
    expect(find.text('使用云端版本'), findsOneWidget);
    expect(find.text('用本机版本覆盖'), findsOneWidget);
  });
}
