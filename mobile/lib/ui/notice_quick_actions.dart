import 'package:flutter/material.dart';

import '../app.dart';
import '../data/models.dart';
import '../data/schedule_api.dart';
import 'common.dart';
import 'recommendations.dart';
import 'share_sheet.dart';

class NoticeQuickActions extends StatelessWidget {
  const NoticeQuickActions({
    super.key,
    required this.services,
    required this.notice,
    this.loadFeedback = true,
    this.sessions = const [],
  });

  final AppServices services;
  final Notice notice;
  final bool loadFeedback;

  /// Loaded sessions of this notice, so the share sheet can drop stale stages.
  final List<ScheduleSession> sessions;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: services.settings,
    builder: (context, _) {
      final preferences = services.settings.value;
      final pinned = preferences.pinnedIds.contains(notice.id);
      final starred = preferences.starredIds.contains(notice.id);
      final canEdit = !services.settings.readOnly;
      final actions = Wrap(
        spacing: 8,
        alignment: WrapAlignment.end,
        children: [
          IconButton(
            tooltip: pinned ? '取消置顶通知' : '置顶通知',
            isSelected: pinned,
            icon: const Icon(Icons.push_pin_outlined),
            selectedIcon: const Icon(Icons.push_pin),
            onPressed: canEdit
                ? () => perform(
                    context,
                    () => services.settings.togglePin(notice.id),
                  )
                : null,
          ),
          IconButton(
            tooltip: starred ? '管理收藏' : '收藏通知',
            isSelected: starred,
            icon: const Icon(Icons.star_border),
            selectedIcon: const Icon(Icons.star),
            onPressed: canEdit
                ? () => chooseFavorite(context, services, notice)
                : null,
          ),
          IconButton(
            tooltip: '分享通知',
            icon: const Icon(Icons.ios_share),
            onPressed: () => perform(
              context,
              () => ShareSheet.show(
                context,
                notice: notice,
                actions: services.actions,
                sessions: sessions,
              ),
            ),
          ),
        ],
      );
      final controller = services.recommendations;
      return IconButtonTheme(
        data: const IconButtonThemeData(
          style: ButtonStyle(
            iconSize: WidgetStatePropertyAll(22),
            minimumSize: WidgetStatePropertyAll(Size.square(48)),
          ),
        ),
        child: controller == null || (!loadFeedback && !controller.enabled)
            ? Align(
                alignment: AlignmentDirectional.centerEnd,
                heightFactor: 1,
                child: actions,
              )
            : RecommendationFeedbackActions(
                controller: controller,
                notice: notice,
                load: loadFeedback,
                trailing: actions,
              ),
      );
    },
  );
}
