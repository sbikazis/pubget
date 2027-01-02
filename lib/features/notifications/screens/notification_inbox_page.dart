import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/app_back_button.dart';
import '../../../app/app_router.dart';
import '../../../core/links/pubget_deep_link.dart';
import '../../../core/loading/loading_state.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../l10n/notification_copy.dart';
import '../models/app_notification.dart';
import '../providers/notification_provider.dart';

class NotificationInboxPage extends StatelessWidget {
  const NotificationInboxPage({super.key});

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<NotificationProvider>();
    final copy = NotificationCopy.of(context);
    return Scaffold(
      appBar: AppBar(
        leading: AppBackButton.maybeOf(context),
        title: Text(copy.inboxTitle),
        actions: <Widget>[
          TextButton(
            onPressed: provider.unreadCount > 0
                ? () => unawaited(provider.markAllAsRead())
                : null,
            child: Text(copy.markAllRead),
          ),
        ],
      ),
      body: PubgetLoadingStateView(
        state: provider.state,
        onRetry: () => unawaited(provider.retry()),
        empty: PubgetEmptyState(
          title: copy.emptyTitle,
          message: copy.emptyMessage,
        ),
        error: PubgetErrorState(
          key: const Key('notification-inbox-retry'),
          message: copy.loadError,
          failure: provider.failure,
          onRetry: () => unawaited(provider.retry()),
        ),
        offline: PubgetOfflineState(
          key: const Key('notification-inbox-retry-offline'),
          failure: provider.failure,
          onRetry: () => unawaited(provider.retry()),
        ),
        loadingMoreIndicator: const Padding(
          padding: EdgeInsets.all(AppSpacing.md),
          child: const PubgetPageLoading(compact: true),
        ),
        child: RefreshIndicator(
          onRefresh: provider.retry,
          child: NotificationListener<ScrollNotification>(
            onNotification: (event) {
              if (event.metrics.extentAfter < 240) {
                unawaited(provider.loadMore());
              }
              return false;
            },
            child: ListView.separated(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(AppSpacing.md),
              itemCount: provider.items.length +
                  (provider.failure != null ? 1 : 0) +
                  (provider.paginationFailure != null || provider.hasMore ? 1 : 0),
              separatorBuilder: (_, _) =>
                  const SizedBox(height: AppSpacing.sm),
              itemBuilder: (context, index) {
                if (provider.failure != null && index == 0) {
                  return PubgetStaleBanner(
                    message: copy.refreshError,
                    onRetry: () => unawaited(provider.retry()),
                  );
                }
                final contentIndex =
                    index - (provider.failure != null ? 1 : 0);
                if (contentIndex >= provider.items.length) {
                  if (provider.paginationFailure != null) {
                    return Center(
                      child: TextButton.icon(
                        onPressed: () => unawaited(provider.loadMore()),
                        icon: const Icon(Icons.refresh),
                        label: Text(copy.loadMoreRetry),
                      ),
                    );
                  }
                  return provider.isLoadingMore
                      ? const Padding(
                          padding: EdgeInsets.all(AppSpacing.md),
                          child: const PubgetPageLoading(compact: true),
                        )
                      : const SizedBox.shrink();
                }
                final item = provider.items[contentIndex];
                return _NotificationTile(
                  item: item,
                  onTap: () async {
                    final target = PubgetDeepLink.parse(
                      item.destination,
                      notificationType: item.type,
                    );
                    if (target == null) return;
                    await provider.markAsRead(item);
                    if (context.mounted) {
                      await AppNavigation.go(context, target.path);
                    }
                  },
                  onDelete: () =>
                      unawaited(provider.deleteNotification(item)),
                  deleteLabel: copy.deleteNotification,
                );
              },
            ),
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
                          ? copy.pushEnabled
                          : result.failureOrNull?.message ?? copy.pushDenied,
                    ),
                  ),
                );
              },
              icon: const Icon(Icons.notifications_active_outlined),
              label: Text(copy.enablePush),
            )
          : null,
    );
  }
}

class _NotificationTile extends StatelessWidget {
  const _NotificationTile({
    required this.item,
    required this.onTap,
    required this.onDelete,
    required this.deleteLabel,
  });

  final AppNotification item;
  final VoidCallback onTap;
  final VoidCallback onDelete;
  final String deleteLabel;

  @override
  Widget build(BuildContext context) {
    final copy = NotificationCopy.of(context);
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
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        _title(item, copy),
                        style: TextStyle(
                          fontWeight: item.isUnread
                              ? FontWeight.w800
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                    if (item.isGrouped)
                      Padding(
                        padding: const EdgeInsets.only(left: AppSpacing.sm),
                        child: Text(
                          '×${item.groupCount}',
                          style: Theme.of(context).textTheme.labelLarge,
                        ),
                      ),
                  ],
                ),
                Text(_body(item, copy)),
              ],
            ),
          ),
          if (item.isUnread)
            const Icon(Icons.circle, size: 10, color: Colors.red),
          IconButton(
            tooltip: deleteLabel,
            onPressed: onDelete,
            icon: const Icon(Icons.delete_outline),
          ),
        ],
      ),
    );
  }

  IconData _icon(String type) => switch (type) {
    'group_message' => Icons.forum_outlined,
    'join_request' => Icons.group_add_outlined,
    'friend_request' => Icons.person_add_outlined,
    'friend_accepted' => Icons.person_add_alt_1_outlined,
    'respect_received' => Icons.favorite_outline,
    'kirari_comment' || 'kirari_comment_reply' => Icons.mode_comment_outlined,
    'kirari_comment_like' || 'kirari_like' => Icons.favorite_outline,
    'kirari_published' => Icons.play_circle_outline,
    'kirari_appeal_approved' || 'kirari_appeal_rejected' =>
      Icons.gavel_outlined,
    'kirari_moderation_update' => Icons.policy_outlined,
    'kirari_mention' => Icons.alternate_email,
    'game_invite' || 'game_started' || 'game_completed' =>
      Icons.sports_esports_outlined,
    'achievement_unlocked' => Icons.emoji_events_outlined,
    'edit_published' => Icons.movie_filter_outlined,
    'edit_failed' => Icons.error_outline,
    'edit_needs_review' => Icons.hourglass_top_outlined,
    'event_ended' || 'event_result_available' => Icons.event_available_outlined,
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

  String _title(AppNotification item, NotificationCopy copy) {
    final fromMeta = _metadataText(item, 'title');
    if (fromMeta.isNotEmpty &&
        (item.type == 'rank_promoted' ||
            item.type == 'rank_demoted' ||
            item.type == 'member_warning')) {
      return fromMeta;
    }
    if (item.isGrouped) {
      return switch (item.type) {
        'kirari_like' || 'kirari_comment_like' =>
          copy.groupedLikes(item.groupCount),
        'kirari_comment' || 'kirari_comment_reply' =>
          copy.groupedComments(item.groupCount),
        'group_message' => copy.groupedGroupMessages(item.groupCount),
        'join_request' => copy.groupedJoinRequests(item.groupCount),
        'friend_request' => copy.groupedFriendRequests(item.groupCount),
        'respect_received' => copy.groupedRespects(item.groupCount),
        _ => copy.groupedGeneric(item.groupCount),
      };
    }
    return switch (item.type) {
      'group_message' => copy.newGroupMessage,
      'join_request' => copy.joinRequest,
      'request_accepted' => copy.requestAccepted,
      'friend_request' => copy.friendRequest,
      'friend_accepted' => copy.friendAccepted,
      'respect_received' => copy.respectReceived,
      'kirari_comment' => copy.newComment,
      'kirari_comment_reply' => copy.newReply,
      'kirari_comment_like' => copy.commentLiked,
      'kirari_like' => copy.videoLiked,
      'kirari_published' => copy.creatorPublished,
      'kirari_appeal_approved' => copy.kirariAppealApproved,
      'kirari_appeal_rejected' => copy.kirariAppealRejected,
      'kirari_moderation_update' => copy.kirariModerationUpdate,
      'kirari_mention' => copy.kirariMentionTitle,
      'game_invite' => copy.gameInvite,
      'game_started' => copy.gameStarted,
      'game_completed' => copy.gameResult,
      'achievement_unlocked' => copy.achievementUnlocked,
      'edit_published' => copy.reelPublished,
      'edit_failed' => copy.reelFailed,
      'edit_needs_review' => copy.reelReview,
      'event_ended' => copy.eventEnded,
      'event_result_available' => copy.eventResult,
      'rank_promoted' => copy.rankPromoted,
      'rank_demoted' => copy.rankDemoted,
      'member_warning' => copy.memberWarning,
      _ => fromMeta.isNotEmpty ? fromMeta : copy.genericNotification,
    };
  }

  String _body(AppNotification item, NotificationCopy copy) {
    if (item.type == 'friend_accepted') return copy.friendAcceptedBody;
    if (item.type == 'kirari_comment') return copy.newCommentBody;
    if (item.type == 'kirari_comment_reply') return copy.newReplyBody;
    if (item.type == 'kirari_comment_like') return copy.commentLikedBody;
    if (item.type == 'kirari_like') return copy.videoLikedBody;
    if (item.type == 'kirari_published') return copy.creatorPublishedBody;
    if (item.type == 'kirari_appeal_approved') return copy.kirariAppealApproved;
    if (item.type == 'kirari_appeal_rejected') return copy.kirariAppealRejected;
    if (item.type == 'kirari_moderation_update') return copy.kirariModerationBody;
    if (item.type == 'kirari_mention') return copy.kirariMentionBody;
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
