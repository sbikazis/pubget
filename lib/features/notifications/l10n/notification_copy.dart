import 'package:flutter/widgets.dart';

import '../../../core/l10n/app_strings.dart';

/// Inbox copy lives here so the bell has one bilingual source of truth.
/// The server stores stable type names, never user-facing sentences.
final class NotificationCopy {
  const NotificationCopy(this._strings);

  final AppStrings _strings;

  static NotificationCopy of(BuildContext context) =>
      NotificationCopy(AppStrings.of(context));

  String get inboxTitle => _strings.pick('Notifications', 'الإشعارات');
  String get markAllRead => _strings.pick('Mark all read', 'تعليم الكل كمقروء');
  String get emptyTitle => _strings.pick('No notifications', 'لا توجد إشعارات');
  String get emptyMessage => _strings.pick(
    'Important activity will appear here.',
    'ستظهر هنا الأنشطة المهمة.',
  );
  String get loadError => _strings.pick(
    'Notifications could not load.',
    'تعذّر تحميل الإشعارات.',
  );
  String get refreshError => _strings.pick(
    'Could not refresh notifications. Showing the last available results.',
    'تعذّر تحديث الإشعارات. نعرض آخر النتائج المتاحة.',
  );
  String get loadMoreRetry => _strings.pick(
    'Could not load older notifications. Tap to retry.',
    'تعذّر تحميل الإشعارات الأقدم. اضغط لإعادة المحاولة.',
  );
  String get deleteNotification => _strings.pick(
    'Delete notification',
    'حذف الإشعار',
  );
  String get enablePush => _strings.pick('Enable push', 'تفعيل الإشعارات');
  String get pushEnabled => _strings.pick(
    'Push notifications enabled',
    'تم تفعيل الإشعارات',
  );
  String get pushDenied => _strings.pick(
    'Notification permission was not granted',
    'لم يتم منح إذن الإشعارات',
  );

  String get newGroupMessage =>
      _strings.pick('New group message', 'رسالة جديدة في المجموعة');
  String get joinRequest => _strings.pick('Join request', 'طلب انضمام');
  String get requestAccepted => _strings.pick('Request accepted', 'تم قبول الطلب');
  String get friendRequest => _strings.pick('Friend request', 'طلب صداقة');
  String get friendAccepted =>
      _strings.pick('Friend request accepted', 'تم قبول طلب الصداقة');
  String get respectReceived => _strings.pick('Respect received', 'احترام جديد');
  String get newComment => _strings.pick('New comment on your video', 'تعليق جديد على فيديوك');
  String get newReply => _strings.pick('New reply to a comment', 'رد جديد على تعليق');
  String get commentLiked => _strings.pick('Someone liked your comment', 'أعجب شخص بتعليقك');
  String get videoLiked => _strings.pick('Someone liked your video', 'أعجب شخص بفيديوك');
  String get creatorPublished =>
      _strings.pick('New video from a creator you follow', 'فيديو جديد من صانع تتابعه');
  String get gameInvite => _strings.pick('Game invite', 'دعوة لعبة');
  String get gameStarted => _strings.pick('Game starting', 'اللعبة تبدأ قريبًا');
  String get gameResult => _strings.pick('Game result', 'نتيجة اللعبة');
  String get achievementUnlocked =>
      _strings.pick('Achievement unlocked', 'إنجاز جديد');
  String get reelPublished => _strings.pick('Reel published', 'تم نشر الريل');
  String get reelFailed => _strings.pick('Reel processing failed', 'فشلت معالجة الريل');
  String get reelReview => _strings.pick('Reel held for review', 'الريل قيد المراجعة');
  String get kirariModerationUpdate =>
      _strings.pick('Kirari moderation update', 'تحديث مراجعة كيراري');
  String get kirariAppealApproved =>
      _strings.pick('Your Kirari appeal was approved', 'تم قبول طعنك في كيراري');
  String get kirariAppealRejected =>
      _strings.pick('Your Kirari appeal was reviewed', 'تمت مراجعة طعنك في كيراري');
  String get kirariModerationBody =>
      _strings.pick('Your video moderation status has changed.', 'تم تحديث حالة مراجعة الفيديو الخاص بك.');
  String get kirariMentionTitle =>
      _strings.pick('You were mentioned in Kirari', 'تمت الإشارة إليك في كيراري');
  String get kirariMentionBody =>
      _strings.pick('Someone mentioned you in a video or comment.', 'أشار إليك شخص في فيديو أو تعليق.');
  String get rankPromoted => _strings.pick('Rank promoted', 'تمت ترقية الرتبة');
  String get rankDemoted => _strings.pick('Rank demoted', 'تم تخفيض الرتبة');
  String get memberWarning => _strings.pick('Member warning', 'تنبيه عضو');
  String get eventEnded => _strings.pick('Event ended', 'انتهى الحدث');
  String get eventResult => _strings.pick('Event result', 'نتيجة الحدث');
  String get genericNotification => _strings.pick('Notification', 'إشعار');

  String get friendAcceptedBody => _strings.pick(
    'Your friend request was accepted.',
    'تم قبول طلب الصداقة الخاص بك.',
  );
  String get newCommentBody => _strings.pick(
    'Someone commented on your video.',
    'علّق شخص على فيديوك.',
  );
  String get newReplyBody => _strings.pick(
    'Someone replied to your comment.',
    'ردّ شخص على تعليقك.',
  );
  String get commentLikedBody => _strings.pick(
    'Someone liked your comment.',
    'أعجب شخص بتعليقك.',
  );
  String get videoLikedBody => _strings.pick(
    'Someone liked your video.',
    'أعجب شخص بفيديوك.',
  );
  String get creatorPublishedBody => _strings.pick(
    'A creator you follow published a new video.',
    'نشر صانع تتابعه فيديو جديدًا.',
  );

  String groupedLikes(int count) => count == 1
      ? videoLiked
      : _strings.pick('$count users liked your video', 'أعجب $count مستخدمين بفيديوك');
  String groupedComments(int count) => count == 1
      ? newComment
      : _strings.pick('$count users commented on your video', 'علّق $count مستخدمين على فيديوك');
  String groupedGroupMessages(int count) => count == 1
      ? newGroupMessage
      : _strings.pick('$count new group messages', '$count رسائل جديدة في المجموعة');
  String groupedJoinRequests(int count) => count == 1
      ? joinRequest
      : _strings.pick('$count join requests', '$count طلبات انضمام');
  String groupedFriendRequests(int count) => count == 1
      ? friendRequest
      : _strings.pick('$count friend requests', '$count طلبات صداقة');
  String groupedRespects(int count) => count == 1
      ? respectReceived
      : _strings.pick('$count respects received', 'تلقّيت $count احترامًا');
  String groupedGeneric(int count) => count == 1
      ? genericNotification
      : _strings.pick('$count new activities', '$count أنشطة جديدة');
}
