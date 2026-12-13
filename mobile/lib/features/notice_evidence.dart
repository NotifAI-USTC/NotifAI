import 'package:flutter/material.dart';
import 'package:html/parser.dart' as html;

import '../services/notice_content.dart';

/// Locate the actual quotation in sanitized body text, not in URLs, markup,
/// or unrelated AI fields. Preserve whitespace inside the highlighted range.
({String before, String match, String after})? locateEvidence(
  NoticeContent content,
  String quote,
) {
  final text = html.parseFragment(content.html).text ?? '';
  final whitespace = RegExp(r'\s+');
  final needle = quote.replaceAll(whitespace, '');
  if (needle.isEmpty) return null;
  final at = text.replaceAll(whitespace, '').indexOf(needle);
  if (at == -1) return null;
  var start = 0;
  var end = 0;
  var offset = 0;
  for (final m in RegExp(r'\S').allMatches(text)) {
    if (offset == at) start = m.start;
    if (++offset == at + needle.length) {
      end = m.end;
      break;
    }
  }
  return (
    before: start > 100
        ? '…${text.substring(start - 100, start)}'
        : text.substring(0, start),
    match: text.substring(start, end),
    after: text.length - end > 160
        ? '${text.substring(end, end + 160)}…'
        : text.substring(end),
  );
}

class EvidenceLink extends StatelessWidget {
  const EvidenceLink({super.key, required this.quote, required this.content});
  final String quote;
  final NoticeContent? content;

  @override
  Widget build(BuildContext context) => TextButton.icon(
    icon: const Icon(Icons.format_quote),
    label: Text('定位原文：$quote'),
    onPressed: () {
      final hit = content == null ? null : locateEvidence(content!, quote);
      final colors = Theme.of(context).colorScheme;
      showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: const Text('原文证据'),
          content: hit == null
              ? const Text('当前正文中未能定位此摘录，请刷新详情或查看官网核对。')
              : SelectableText.rich(
                  TextSpan(
                    children: [
                      TextSpan(text: hit.before),
                      TextSpan(
                        text: hit.match,
                        style: TextStyle(
                          backgroundColor: colors.primaryContainer,
                          color: colors.onPrimaryContainer,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      TextSpan(text: hit.after),
                    ],
                  ),
                ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
          ],
        ),
      );
    },
  );
}
