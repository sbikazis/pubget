import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/app_back_button.dart';
import '../../../app/app_router.dart';
import '../../../core/loading/loading_state.dart';
import '../../../core/l10n/app_strings.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../models/app_notification.dart';
import '../providers/notification_provider.dart';

class NotificationInboxPage extends StatelessWidget {
  const NotificationInboxPage({super.key});

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<NotificationProvider>();
    return Scaffold(
      appBar: AppBar(
        leading: AppBackButton.maybeOf(context),
        title: const Text('Notifications'),
        actions: <Widget>[
          TextButton(
            onPressed: provider.unreadCount > 0 ? provider.markAllAsRead : null,
            child: const Text('Mark all read'),
          ),
        ],
      ),
      body: PubgetLoadingStateView(
        state: provider.state,
        onRetry: () => unawaited(provider.retry()),
        empty: const PubgetEmptyState(
          title: 'No notifications',
          message: 'Important activity will appear here.',
        ),
        error: PubgetErrorState(
          key: const Key('notification-inbox-retry'),
          message: 'Notifications could not load.',
          failure: provider.failure,
          onRetry: () => unawaited(provider.retry()),
        ),
        offline: PubgetOfflineState(
          key: const Key('notification-inbox-retry-offline'),
          onRetry: () => unawaited(provider.retry()),
        ),
        child: NotificationListener<ScrollNotification>(
          onNotification: (event) {
            if (event.metrics.extentAfter < 240) provider.loadMore();
            return false;
          },
          child: ListView.separated(
            padding: const EdgeInsets.all(AppSpacing.md),
            itemCount: provider.items.length,
            separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.sm),
            itemBuilder: (context, index) {
              final item = provider.items[index];
              return _NotificationTile(
                item: item,
                onTap: () async {
                  await provider.markAsRead(item);
                  if (context.mounted) {
                    await AppNavigation.go(context, item.destination);
                  }
                },
              );
            },
          ),
        ),
      ),
      floatingActionButton:
          provider.state == LoadingState.loaded ||
              provider.state == LoadingState.loadingMore
          ? FloatingActionButton.extended(
              onPressed: () async {
                final result = await provider.enablePush();
                if (!context.mounted) return;
                final enabled = result.valueOrNull ?? false;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      enabled
                          ? 'Push notifications enabled'
                          : result.failureOrNull?.message ??
                                'Notification permission was not granted',
                    ),
                  ),
                );
              },
              icon: const Icon(Icons.notifications_active_outlined),
              label: const Text('Enable push'),
            )
          : null,
    );
  }
}

class _NotificationTile extends StatelessWidget {
  const _NotificationTile({required this.item, required this.onTap});

  final AppNotification item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return PubgetCard(
      onTap: onTap,
      child: Row(
        children: <Widget>[
          Icon(
            _icon(item.type),
            color: item.isUnread
                ? Theme.of(context).colorScheme.primary
                : Theme.of(context).colorScheme.outline,
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  _title(context, item),
                  style: TextStyle(
                    fontWeight: item.isUnread
                        ? FontWeight.w800
                        : FontWeight.w500,
                  ),
                ),
                Text(_body(item)),
              ],
            ),
          ),
          if (item.isUnread)
            const Icon(Icons.circle, size: 10, color: Colors.red),
        ],
      ),
    );
  }

  IconData _icon(String type) => switch (type) {
    'group_message' => Icons.forum_outlined,
    'join_request' => Icons.group_add_outlined,
    'request_accepted' => Icons.group_add_outlined,
    'request_rejected' => Icons.group_remove_outlined,
    'friend_request' => Icons.person_add_outlined,
    'friend_accepted' => Icons.person_add_alt_1_outlined,
    'respect_received' => Icons.favorite_outline,
    'kirari_comment' || 'kirari_comment_reply' => Icons.mode_comment_outlined,
    'kirari_comment_like' || 'kirari_like' => Icons.favorite_outline,
    'kirari_published' => Icons.play_circle_outline,
    'game_invite' ||
    'game_started' ||
    'game_completed' => Icons.sports_esports_outlined,
    'achievement_unlocked' => Icons.emoji_events_outlined,
    'edit_published' => Icons.movie_filter_outlined,
    'edit_failed' => Icons.error_outline,
    'edit_needs_review' => Icons.hourglass_top_outlined,
    'rank_promoted' => Icons.trending_up,
    'rank_demoted' => Icons.trending_down,
    'member_warning' => Icons.warning_amber_outlined,
    _ => Icons.notifications_none,
  };

  String _metadataText(AppNotification item, String key) {
    final value = item.metadata[key];
    if (value is String && value.trim().isNotEmpty) return value.trim();
    return '';
  }

  String _title(BuildContext context, AppNotification item) {
    final fromMeta = _metadataText(item, 'title');
    if (fromMeta.isNotEmpty &&
        (item.type == 'rank_promoted' ||
            item.type == 'rank_demoted' ||
            item.type == 'member_warning')) {
      return fromMeta;
    }
    return switch (item.type) {
      'group_message' => 'New group message',
      'join_request' =>
        AppStrings.of(context).notificationTitle('join_request'),
      'request_accepted' =>
        AppStrings.of(context).notificationTitle('request_accepted'),
      'request_rejected' =>
        AppStrings.of(context).notificationTitle('request_rejected'),
      'friend_request' => 'Friend request',
      'friend_accepted' => 'Friend request accepted',
      'respect_received' => 'Respect received',
      'kirari_comment' => 'New comment on your video',
      'kirari_comment_reply' => 'New reply to a comment',
      'kirari_comment_like' => 'Someone liked your comment',
      'kirari_like' => 'Someone liked your video',
      'kirari_published' => 'New video from a creator you follow',
      'game_invite' => 'Game invite',
      'game_started' => 'Game starting',
      'game_completed' => 'Game result',
      'achievement_unlocked' => 'Achievement unlocked',
      'edit_published' => 'Reel published',
      'edit_failed' => 'Reel processing failed',
      'edit_needs_review' => 'Reel held for review',
      'rank_promoted' => 'Rank promoted',
      'rank_demoted' => 'Rank demoted',
      'member_warning' => 'Member warning',
      _ => fromMeta.isNotEmpty ? fromMeta : 'Notification',
    };
  }

  String _body(AppNotification item) {
    if (item.type == 'friend_accepted') {
      return 'Your friend request was accepted.';
    }
    if (item.type == 'kirari_comment') {
      return 'Someone commented on your video.';
    }
    if (item.type == 'kirari_comment_reply') {
      return 'Someone replied to your comment.';
    }
    if (item.type == 'kirari_comment_like') {
      return 'Someone liked your comment.';
    }
    if (item.type == 'kirari_like') {
      return 'Someone liked your video.';
    }
    if (item.type == 'kirari_published') {
      return 'A creator you follow published a new video.';
    }
    final fromMeta = _metadataText(item, 'body');
    if (fromMeta.isNotEmpty &&
        (item.type == 'rank_promoted' ||
            item.type == 'rank_demoted' ||
            item.type == 'member_warning')) {
      return fromMeta;
    }
    if (fromMeta.isNotEmpty && item.action.trim().isEmpty) return fromMeta;
    return item.action;
  }
}
