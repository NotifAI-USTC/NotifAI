import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';

import '../data/models.dart';
import 'runtime_platform.dart';

/// Explicit allowlist: no preference records, personal tags, account IDs or
/// search context. The public attachment links are not attachment contents.
Uint8List collectionBytes(Iterable<Notice> notices) {
  final bytes = BytesBuilder(copy: false)..add(utf8.encode('{"items":['));
  var first = true;
  for (final n in notices) {
    if (!first) bytes.addByte(44);
    first = false;
    bytes.add(
      utf8.encode(
        jsonEncode({
          'id': n.id,
          'title': n.title,
          'source': n.source,
          'publishDate': n.publishDate,
          'originUrl': n.originUrl,
          'deadline': n.deadline,
          if (n.hasDeadlineProjection)
            'deadlineOccurrences': n.deadlineOccurrences
                .map((item) => item.toJson())
                .toList(),
          'aiSummary': n.aiSummary,
          'analysisStatus': n.analysisStatus,
          'analysisDetails': n.analysisDetails,
          'categories': n.categories,
          'targetAudience': n.targetAudience,
          'coreAction': n.coreAction,
          'cleanContent': n.cleanContent,
          'attachments': n.attachments,
        }),
      ),
    );
    if (bytes.length > 16 * 1024 * 1024) {
      throw StateError('导出内容超过 16 MiB，请减少选中数量');
    }
  }
  bytes.add(utf8.encode(']}'));
  return bytes.takeBytes();
}

Future<void> _saveDocument({
  required String name,
  required Uint8List bytes,
  required String mimeType,
  required String title,
}) async {
  if (isHarmonyOS) {
    await const MethodChannel('notifai/platform_actions')
        .invokeMethod<void>('saveDocument', {'name': name, 'bytes': bytes});
  } else {
    await FilePicker.saveFile(
      fileName: name,
      bytes: bytes,
      mimeType: mimeType,
      dialogTitle: title,
    );
  }
}

Future<void> exportCollection(Iterable<Notice> notices) => _saveDocument(
  name: 'notifai-collection-${dateOnly(DateTime.now())}.json',
  bytes: collectionBytes(notices),
  mimeType: 'application/json',
  title: '导出通知',
);

/// Saves the Markdown export of a favorites folder as a file.
Future<void> exportFavoritesMarkdown(String text) => _saveDocument(
  name: 'notifai-favorites.md',
  bytes: Uint8List.fromList(utf8.encode(text)),
  mimeType: 'text/markdown',
  title: '导出收藏夹',
);
