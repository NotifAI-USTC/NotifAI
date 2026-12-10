import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';

import '../services/runtime_platform.dart';

/// A versioned JSON store. Database and JSON errors deliberately reach the caller.
abstract class LocalStore {
  factory LocalStore.fromDatabase(Database database) = _SqliteLocalStore;
  LocalStore._();

  Database get database => throw UnsupportedError('Not a sqflite store');

  static Future<LocalStore> open({
    String? path,
    DatabaseFactory? factory,
  }) async {
    if (factory == null && path == null && isHarmonyOS) {
      const channel = _HarmonyLocalStore.channel;
      await channel.invokeMethod<void>('open');
      return _HarmonyLocalStore();
    }
    final dbFactory = factory ?? databaseFactory;
    final location =
        path ?? '${await dbFactory.getDatabasesPath()}/notifai-mobile.sqlite';
    final database = await dbFactory.openDatabase(
      location,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, version) async {
          await db.execute(
            'CREATE TABLE kv (key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL)',
          );
        },
      ),
    );
    return LocalStore.fromDatabase(database);
  }

  Future<Object?> read(String key) async {
    final value = await _readEncoded(key);
    return value == null ? null : jsonDecode(value);
  }

  Future<void> write(String key, Object? value) => writeAll({key: value});

  Future<void> writeAll(Map<String, Object?> values) async {
    // Encoding before BEGIN avoids partially committing an unencodable update.
    final encoded = values.map(
      (key, value) => MapEntry(key, value == null ? null : jsonEncode(value)),
    );
    await _writeEncoded(encoded);
  }

  Future<void> remove(String key) => write(key, null);
  Future<void> removePrefix(String prefix);
  Future<void> close();

  Future<String?> _readEncoded(String key);
  Future<void> _writeEncoded(Map<String, String?> values);
}

class _SqliteLocalStore extends LocalStore {
  _SqliteLocalStore(this.database) : super._();

  @override
  final Database database;

  @override
  Future<String?> _readEncoded(String key) async {
    final rows = await database.query(
      'kv',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.single['value'] as String;
  }

  @override
  Future<void> _writeEncoded(Map<String, String?> encoded) async {
    await database.transaction((txn) async {
      final batch = txn.batch();
      for (final entry in encoded.entries) {
        if (entry.value == null) {
          batch.delete('kv', where: 'key = ?', whereArgs: [entry.key]);
        } else {
          batch.insert('kv', {
            'key': entry.key,
            'value': entry.value,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      }
      await batch.commit(noResult: true);
    });
  }

  @override
  Future<void> removePrefix(String prefix) async {
    await database.delete(
      'kv',
      where: 'substr(key, 1, length(?)) = ?',
      whereArgs: [prefix, prefix],
    );
  }

  @override
  Future<void> close() => database.close();
}

class _HarmonyLocalStore extends LocalStore {
  _HarmonyLocalStore() : super._();

  static const channel = MethodChannel('notifai/local_store');

  @override
  Future<String?> _readEncoded(String key) =>
      channel.invokeMethod<String>('read', key);

  @override
  Future<void> _writeEncoded(Map<String, String?> values) =>
      channel.invokeMethod<void>('writeAll', values);

  @override
  Future<void> removePrefix(String prefix) =>
      channel.invokeMethod<void>('removePrefix', prefix);

  @override
  Future<void> close() => channel.invokeMethod<void>('close');
}
