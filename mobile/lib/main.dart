import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'app.dart';
import 'data/account_api.dart';
import 'data/local_store.dart';
import 'data/notice_repository.dart';
import 'services/platform_actions.dart';
import 'services/reminder_service.dart';
import 'services/runtime_platform.dart';
import 'state/account.dart';
import 'state/campus_preferences.dart';
import 'state/user_settings.dart';

const _harmonySessions = MethodChannel('notifai/session');

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const AppBootstrap());
}

Future<AppServices> createAppServices({
  String? databasePath,
  String apiBase = defaultApiBase,
  String webBase = defaultWebBase,
}) async {
  final store = await LocalStore.open(path: databasePath);
  try {
    final repository = NoticeRepository(store: store, baseUrl: apiBase);
    final settings = UserSettings(store);
    await settings.initialize();
    final actions = PlatformActions(webBaseUrl: webBase);
    const secrets = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final apiUri = Uri.parse(apiBase.trim());
    final sessionBase = apiUri.replace(
      path: apiUri.path.replaceFirst(RegExp(r'/+$'), ''),
    );
    final sessionKey = 'session.v1:$sessionBase|${Uri.parse(webBase).origin}';
    final harmonySessionKey = isHarmonyOS
        ? sha256.convert(utf8.encode(sessionKey)).toString()
        : null;
    final account = AccountController(
      api: AccountApi(baseUrl: apiBase, webBaseUrl: webBase),
      settings: settings,
      readSession: () async {
        final raw = harmonySessionKey == null
            ? await secrets.read(key: sessionKey)
            : await _harmonySessions.invokeMethod<String>(
                'read',
                harmonySessionKey,
              );
        if (raw == null) return null;
        final value = jsonDecode(raw);
        if (value is! Map<String, dynamic> ||
            value['userId'] is! String ||
            value['token'] is! String ||
            !RegExp(r'^[a-f0-9]{32}$').hasMatch(value['userId'] as String) ||
            !RegExp(r'^[A-Za-z0-9_-]{43}$')
                .hasMatch(value['token'] as String)) {
          throw const FormatException('本机会话格式无效');
        }
        return (
          userId: value['userId'] as String,
          token: value['token'] as String,
        );
      },
      writeSession: (session) {
        final encoded = session == null
            ? null
            : jsonEncode({'userId': session.userId, 'token': session.token});
        if (harmonySessionKey != null) {
          return _harmonySessions.invokeMethod<void>('write', [
            harmonySessionKey,
            encoded,
          ]);
        }
        return encoded == null
            ? secrets.delete(key: sessionKey)
            : secrets.write(key: sessionKey, value: encoded);
      },
      openBrowser: actions.openAccountAuthentication,
      draftStore: store,
      draftNamespace: sessionKey,
    );
    await account.initialize();
    final reminders = ReminderService(store, repository, settings);
    // Queue initialization first, but don't gate the public feed on native
    // calls. Explicit reminder actions use the same serial queue.
    unawaited(
      reminders.initialize().then<void>((_) {}, onError: (Object _) {}),
    );
    return AppServices(
      store: store,
      repository: repository,
      settings: settings,
      actions: actions,
      reminders: reminders,
      account: account,
      recommendations: account.recommendations,
      campusPreferences: CampusPreferencesController(
        store: store,
        settings: settings,
        account: account,
      ),
    );
  } catch (_) {
    await store.close();
    rethrow;
  }
}

class AppBootstrap extends StatefulWidget {
  const AppBootstrap({super.key});
  @override
  State<AppBootstrap> createState() => _AppBootstrapState();
}

class _AppBootstrapState extends State<AppBootstrap> {
  late Future<AppServices> _startup = createAppServices();
  @override
  Widget build(BuildContext context) => FutureBuilder<AppServices>(
    future: _startup,
    builder: (context, snapshot) {
      if (snapshot.hasData) return NotifaiApp(services: snapshot.data!);
      return MaterialApp(
        title: 'NotifAI',
        debugShowCheckedModeBanner: false,
        theme: appTheme(Brightness.light),
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Scaffold(
          body: SafeArea(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: snapshot.hasError
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.storage_outlined, size: 48),
                          const SizedBox(height: 16),
                          const Text('NotifAI 启动失败'),
                          const SizedBox(height: 8),
                          Text(
                            '请重试。若仍无法启动，请检查设备存储空间。',
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 16),
                          FilledButton.icon(
                            onPressed: () =>
                                setState(() => _startup = createAppServices()),
                            icon: const Icon(Icons.refresh),
                            label: const Text('重试'),
                          ),
                        ],
                      )
                    : const CircularProgressIndicator(
                        semanticsLabel: '正在读取本地偏好',
                      ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
