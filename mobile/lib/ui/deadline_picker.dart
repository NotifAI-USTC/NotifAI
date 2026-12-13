import 'package:flutter/material.dart';

import '../data/models.dart';

Future<DeadlineOccurrence?> pickDeadline(
  BuildContext context,
  List<DeadlineOccurrence> stages,
) => showModalBottomSheet<DeadlineOccurrence>(
  context: context,
  useSafeArea: true,
  showDragHandle: true,
  builder: (context) => SafeArea(
    top: false,
    child: ListView.builder(
      shrinkWrap: true,
      itemCount: stages.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return ListTile(
            title: Text(
              '选择截止事项',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            trailing: IconButton(
              tooltip: '取消',
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close),
            ),
          );
        }
        final item = stages[index - 1];
        return ListTile(
          key: ValueKey(item.occurrenceId),
          title: Text(item.label),
          subtitle: Text(
            [
              ?item.audience,
              item.date,
              if (item.time != null) '${item.time} 北京时间' else '未注明时刻',
            ].join(' · '),
          ),
          onTap: () => Navigator.pop(context, item),
        );
      },
    ),
  ),
);
