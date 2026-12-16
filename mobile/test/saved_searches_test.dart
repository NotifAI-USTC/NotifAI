import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/data/account_api.dart';
import 'package:notifai_mobile/data/feeds_api.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/state/account.dart';
import 'package:notifai_mobile/state/saved_searches.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Account extends ChangeNotifier implements AccountController {
  _Account(this.id);
  String id;
  @override
  AccountUser get user =>
      AccountUser(id: id, username: 'student', displayName: '同学');
  @override
  bool busy = false;
  @override
  AccountStatus status = AccountStatus.synced;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late LocalStore store;
  late UserSettings settings;
  late SavedSearches guest;
  setUp(() async {
    sqfliteFfiInit();
    store = await LocalStore.open(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    settings = UserSettings(store);
    await settings.initialize();
    guest = SavedSearches(store, settings);
  });
  tearDown(() async {
    settings.dispose();
    await store.close();
  });

  test('保存、重开、去重、移除及两个页面同时写入不丢条件', () async {
    final first = SearchRule(
      keyword: ' 考试 ',
      sourceId: 'teach',
      category: 'exam',
      dateFrom: '2026-01-02',
      dateTo: '2026-02-28',
      deadlineFrom: '2026-02-01',
      deadlineTo: '2026-03-01',
      openOnly: true,
      audience: '本科生',
      contentType: 'notice',
      limit: 50,
    );
    final other = SavedSearches(store, settings);
    await Future.wait([
      guest.save(first),
      other.save(SearchRule(keyword: '讲座')),
    ]);
    final saved = await SavedSearches(store, settings).read();
    expect(saved.map((item) => item.search.keyword), ['讲座', '考试']);
    expect(saved.last.search.toJson(), first.toJson());
    await expectLater(
      guest.save(SearchRule(keyword: ' 讲座 ')),
      throwsA(SearchSaveFailure.duplicate),
    );
    await other.remove(saved.last.id);
    expect((await guest.read()).single.search.keyword, '讲座');
    await guest.remove(saved.first.id);
    expect(await other.read(), isEmpty);
  });

  test('游客、不同账号相互隔离，账号未确认或页面过期不读写', () async {
    final account = _Account('a' * 32);
    await guest.save(SearchRule(keyword: '游客搜索'));
    await settings.switchProfile(account: true, accountId: account.id);
    final first = SavedSearches(store, settings, account: account);
    expect(await first.read(), isEmpty);
    await first.save(SearchRule(keyword: '账号搜索'));
    await expectLater(guest.read(), throwsStateError);
    account.status = AccountStatus.unavailable;
    await expectLater(first.read(), throwsStateError);
    account.status = AccountStatus.synced;
    account.busy = true;
    await expectLater(first.save(SearchRule(keyword: '切换时')), throwsStateError);
    account.busy = false;
    account.id = 'b' * 32;
    await expectLater(first.read(), throwsStateError);
    await settings.switchProfile(account: true, accountId: account.id);
    expect(
      await SavedSearches(store, settings, account: account).read(),
      isEmpty,
    );
    await settings.switchProfile(account: false);
    await expectLater(guest.read(), throwsStateError);
    expect(
      (await SavedSearches(store, settings).read()).single.search.keyword,
      '游客搜索',
    );
    account.dispose();
  });

  test('不覆盖未来版本或损坏的本机记录', () async {
    const key = 'saved-searches.v1:guest';
    const data = {'version': 2, 'items': []};
    await store.write(key, data);
    await expectLater(
      guest.save(SearchRule(keyword: '考试')),
      throwsA(isA<DataValidationException>()),
    );
    expect(await store.read(key), data);
    await store.write(key, {
      'version': 1,
      'items': [
        {'id': 'invalid'},
      ],
    });
    await expectLater(guest.read(), throwsA(isA<DataValidationException>()));
  });

  test('达到 40 条后保留旧记录，移除后可再保存', () async {
    for (var i = 0; i < 40; i++) {
      await guest.save(SearchRule(keyword: '活动$i'));
    }
    final newRule = SearchRule(keyword: '新活动');
    await expectLater(guest.save(newRule), throwsA(SearchSaveFailure.full));
    final saved = await guest.read();
    expect(saved.last.search.keyword, '活动0');
    await guest.remove(saved.last.id);
    expect((await guest.save(newRule)).first.search.keyword, '新活动');
  });

  test('规则拒绝无效日期，带入公开范围时移除身份、适用对象和屏蔽词', () {
    final invalid = throwsA(isA<DataValidationException>());
    expect(() => SearchRule(keyword: '考试', dateFrom: '2026-02-29'), invalid);
    expect(
      () => SearchRule(
        keyword: '考试',
        deadlineFrom: '2026-03-02',
        deadlineTo: '2026-03-01',
      ),
      invalid,
    );
    expect(() => SearchRule(keyword: '  '), invalid);
    expect(() => SearchRule(keyword: 'calendar-feeds/PRIVATE/token'), invalid);
    expect(SearchRule(keyword: '本科生考试').publicKeyword([]), '');
    expect(SearchRule(keyword: '校友交流', audience: '校友').publicKeyword([]), '');
    expect(SearchRule(keyword: 'AI 竞赛').publicKeyword(['ai']), '');
    expect(SearchRule(keyword: 'AI 竞赛').publicKeyword(['论文']), 'AI 竞赛');
  });
}
