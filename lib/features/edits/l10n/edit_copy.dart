import 'package:flutter/widgets.dart';

import '../../../core/errors/failure.dart';
import '../../../core/l10n/app_strings.dart';
import '../models/edit_models.dart';

final class EditCopy {
  const EditCopy(this._s);
  final AppStrings _s;

  static EditCopy of(BuildContext context) => EditCopy(AppStrings.of(context));

  /// Axis 15 §15.18 — the product name lives in exactly one place.
  String get feedTitle => _s.productReelsName;
  String get uploadTitle => _s.pick('Create Reel', 'إنشاء ريل');
  String get chooseVideo => _s.pick('Choose video', 'اختيار فيديو');
  String get recordVideo => _s.pick('Camera', 'الكاميرا');
  String get recordVideoHint => _s.pick('Record video', 'تسجيل فيديو');
  String get replaceVideo => _s.pick('Replace video', 'استبدال الفيديو');
  String get caption => _s.pick('Caption', 'الوصف');
  String get captionHint => _s.pick('Write a caption…', 'اكتب وصفًا…');
  String get animeTag =>
      _s.pick('Anime tag (optional)', 'وسم الأنمي (اختياري)');
  String get animeTagHint => _s.pick('e.g. one_piece', 'مثال: one_piece');
  String get publish => _s.pick('Publish Reel', 'نشر الريل');
  String get continueUpload => _s.pick('Continue', 'متابعة');
  String get retry => _s.pick('Retry upload', 'إعادة محاولة الرفع');
  String get retryProcessing => _s.pick('Retry processing', 'إعادة المعالجة');
  String get saveDraft => _s.pick('Save draft', 'حفظ المسودة');
  String get deleteDraft => _s.pick('Delete draft', 'حذف المسودة');
  String get cancelUpload => _s.pick('Cancel upload', 'إلغاء الرفع');
  String get uploading => _s.pick('Uploading', 'جارٍ الرفع');
  String get queued => _s.pick('Queued', 'في الانتظار');
  String get dismiss => _s.pick('Dismiss', 'إخفاء');
  String get paused => _s.pick(
    'Paused — waiting for connection',
    'متوقف مؤقتًا — بانتظار الاتصال',
  );
  String get processing =>
      _s.pick('Processing on the server', 'جارٍ المعالجة على الخادم');
  String get published => _s.pick('Published', 'تم النشر');
  String get needsReview =>
      _s.pick('Held for review', 'قيد المراجعة الإشرافية');
  String get publishedMessage => _s.pick(
    'Your Reel is live. Open it in the feed.',
    'الريل متاح الآن. افتحه من الريلز.',
  );
  String get publishingInBackground =>
      _s.pick('Publishing in the background…', 'جارٍ النشر في الخلفية…');
  String queueCount(int count) => _s.pick('$count uploads', '$count رفع');
  String get draftStatus => _s.pick('Draft', 'مسودة');
  String get readyStatus => _s.pick('Ready to publish', 'جاهز للنشر');
  String get failedStatus => _s.pick('Needs attention', 'يحتاج إجراءً');
  String get uploadServiceUnavailable => _s.pick(
    'The upload service is temporarily unavailable. Please retry.',
    'خدمة الرفع غير متاحة مؤقتًا. أعد المحاولة من فضلك.',
  );
  String get uploadTimedOut => _s.pick(
    'The upload took too long. Please retry.',
    'استغرق الرفع وقتًا طويلًا. أعد المحاولة من فضلك.',
  );
  String get publishedNotificationTitle =>
      _s.pick('Reel published', 'تم نشر الريل');
  String get publishedNotificationBody => _s.pick(
    'Your Reel is live. Open Reels to watch it.',
    'الريل متاح الآن. افتح الريلز لمشاهدته.',
  );
  String get failedNotificationBody => _s.pick(
    'Reel processing failed. Open the app to retry or delete the draft.',
    'فشلت معالجة الريل. افتح التطبيق لإعادة المحاولة أو حذف المسودة.',
  );
  String get videoReadyOffer => _s.pick(
    'Your Reel is ready — watch it now?',
    'ريلك جاهز — شاهده الآن؟',
  );
  String get watchNow => _s.pick('Watch now', 'شاهده الآن');
  String get openEdit => _s.pick('Open published Reel', 'فتح الريل المنشور');
  String get noVideoYet => _s.pick(
    'Add an MP4 to begin — any aspect ratio works',
    'أضف فيديو MP4 للبدء — أي نسبة عرض مدعومة',
  );
  String get previewUnavailable => _s.pick(
    'Preview unavailable — the local file is gone. Choose the video again.',
    'المعاينة غير متاحة — الملف المحلي غير موجود. اختر الفيديو مرة أخرى.',
  );
  String get syncing => _s.pick('Syncing with server…', 'مزامنة مع الخادم…');
  String get noEdits => _s.pick('No Reels yet', 'لا ريلز بعد');
  String get noEditsMessage => _s.pick(
    'Be the first creator to share a Reel.',
    'كن أول مبدع يشارك ريلاً.',
  );
  String get failedLoad =>
      _s.pick('Reels could not load.', 'تعذّر تحميل الريلز.');
  String get brokenClip => _s.pick(
    'This Reel could not be played.',
    'تعذّر تشغيل هذا الريل.',
  );
  String get offlineClip => _s.pick(
    'Offline — retry when you are connected.',
    'بدون اتصال — أعد المحاولة عند توفر الإنترنت.',
  );
  String get retryClip => _s.pick('Retry', 'إعادة المحاولة');
  String get becameFan => _s.pick(
    'You are now a Fan of this creator!',
    'أصبحت الآن من معجبي هذا المبدع!',
  );
  String get fan => _s.pick('Fan', 'مشجع');
  String get like => _s.pick('Like', 'إعجاب');
  String get unlike => _s.pick('Remove like', 'إلغاء الإعجاب');
  String get comment => _s.pick('Comment', 'تعليق');
  String get share => _s.pick('Share', 'مشاركة');
  String get save => _s.pick('Save', 'حفظ');
  String get respect => _s.pick('Respect', 'احترام');
  String get more => _s.pick('More', 'المزيد');
  String get repost => _s.pick('Repost', 'إعادة نشر');
  String get originalCreator => _s.pick('Original creator', 'المبدع الأصلي');
  String get comments => _s.pick('Comments', 'التعليقات');
  String get newest => _s.pick('Newest', 'الأحدث');
  String get top => _s.pick('Top', 'الأكثر إعجابًا');
  String get report => _s.pick('Report', 'إبلاغ');
  // Axis 15 §15.18 — moderated report flow. The ids must stay in sync with the
  // server's REPORT_CATEGORIES set; only the labels are localized.
  String get reportPrompt => _s.pick(
        'Why are you reporting this Reel?',
        'لماذا تبلّغ عن هذا الريل؟',
      );
  String get reportSubmitted => _s.pick(
        'Thanks — your report was sent to the moderation queue.',
        'شكرًا — أُرسل بلاغك إلى قائمة المراجعة.',
      );
  String get reportFailed => _s.pick(
        'Could not send the report. Please retry.',
        'تعذّر إرسال البلاغ. أعد المحاولة.',
      );
  String reportCategory(String id) => switch (id) {
        'spam' => _s.pick('Spam or scam', 'محتوى مزعج أو احتيالي'),
        'harassment' => _s.pick('Harassment or bullying', 'تحرّش أو تنمّر'),
        'hate' => _s.pick('Hate speech', 'خطاب كراهية'),
        'sexual' => _s.pick('Sexual content', 'محتوى جنسي'),
        'violence' => _s.pick('Violence', 'عنف'),
        'copyright' => _s.pick('Copyright violation', 'انتهاك حقوق النشر'),
        'self_harm' => _s.pick('Self-harm', 'إيذاء النفس'),
        'misleading' => _s.pick('Misinformation', 'معلومات مضللة'),
        _ => _s.pick('Something else', 'سبب آخر'),
      };
  String get notInterested => _s.pick('Not interested', 'غير مهتم');
  String get notInterestedDone => _s.pick(
        'We will show fewer Reels like this.',
        'سنعرض ريلز أقل مشابهة لهذا.',
      );
  String get delete => _s.pick('Delete', 'حذف');
  String get mention => _s.pick('Mention', 'إشارة');
  String get sticker => _s.pick('Sticker', 'ملصق');
  String get mute => _s.pick('Mute', 'كتم');
  String get unmute => _s.pick('Unmute', 'إلغاء الكتم');
  String get play => _s.pick('Play', 'تشغيل');
  String get pause => _s.pick('Pause', 'إيقاف');
  String views(int count) => _s.pick('$count views', '$count مشاهدة');
  String likes(int count) => _s.pick('$count likes', '$count إعجاب');
  String get reply => _s.pick('Reply', 'رد');
  String get cancelReply => _s.pick('Cancel reply', 'إلغاء الرد');
  String replyingTo(String text) =>
      _s.pick('Replying to $text', 'ردًا على $text');
  String get noCommentsMessage => _s.pick(
        'Be the first to reply to this Reel.',
        'كن أول من يرد على هذا الريل.',
      );
  String get loadingMore => _s.pick('Loading…', 'جارٍ التحميل…');
  String get loadMore => _s.pick('Load more', 'عرض المزيد');
  String get loadMoreFailed => _s.pick(
        'Could not load more comments.',
        'تعذّر تحميل المزيد من التعليقات.',
      );

  // Axis 15 §15.16 — feed strategy labels.
  String feedLabel(FeedType type) => switch (type) {
        FeedType.forYou => _s.feedForYou,
        FeedType.following => _s.feedFollowing,
        FeedType.trending => _s.feedTrending,
      };

  // Axis 15 §15.7 — tag inputs.
  String get hashtags => _s.pick('Hashtags (optional)', 'الوسوم (اختياري)');
  String get hashtagsHint => _s.pick(
        'Add up to 12 tags, separated by spaces or commas',
        'أضف حتى 12 وسمًا، مفصولة بمسافات أو فواصل',
      );
  String get characterTags =>
      _s.pick('Characters (optional)', 'الشخصيات (اختياري)');
  String get characterTagsHint => _s.pick(
        'Tag up to 8 characters so fans can find this Reel',
        'وسم حتى 8 شخصيات ليجدها المعجبون',
      );
  String get audio => _s.pick('Audio (optional)', 'الصوت (اختياري)');
  String get audioHint =>
      _s.pick('Pick audio from the library', 'اختر صوتًا من المكتبة');
  String get audioNone => _s.pick('None selected', 'لم يتم الاختيار');
  String get audioClear => _s.pick('Remove audio', 'إزالة الصوت');
  String get audioOffline => _s.pick(
        'Reconnect to pick audio',
        'أعد الاتصال لاختيار صوت',
      );

  // Entity surfaces (Reel / Audio / Hashtag).
  String get reelDetails => _s.pick('Reel', 'ريل');
  String get creatorFallback => _s.pick('Pubget creator', 'مبدع على Pubget');
  String get originalAudio => _s.pick('Original Audio', 'الصوت الأصلي');
  String get useAudio => _s.pick('Use this audio', 'استخدم هذا الصوت');
  String get audioSource => _s.pick('Audio source', 'مصدر الصوت');
  String get openOriginalReel =>
      _s.pick('Open original Reel', 'فتح الريل الأصلي');
  String get relatedReels =>
      _s.pick('Reels using this audio', 'ريلز تستخدم هذا الصوت');
  String usedInReels(int count) => _s.pick(
    'Used in $count ${count == 1 ? 'Reel' : 'Reels'}',
    'مستخدم في $count ريل',
  );
  String get audioPartialLoadError => _s.pick(
    'Some Kirari audio data could not be loaded.',
    'تعذر تحميل بعض بيانات الصوت في Kirari.',
  );
  String get noAudioReels =>
      _s.pick('No Reels use this audio yet', 'لا ريلز تستخدم هذا الصوت بعد');
  String get noAudioReelsBody => _s.pick(
    'Reels that keep this audio will show up here.',
    'ستظهر هنا الريلز التي تحتفظ بهذا الصوت.',
  );
  String get noHashtagReels =>
      _s.pick('No Reels with this hashtag yet', 'لا ريلز بهذا الوسم بعد');
  String get noHashtagReelsBody => _s.pick(
    'Tagged Reels appear here as creators publish them.',
    'تظهر الريلز الموسومة هنا عند نشرها.',
  );
  String get remixEnabled => _s.pick('Remix enabled', 'إعادة المزج متاحة');
  String get remixDisabled => _s.pick('Remix disabled', 'إعادة المزج معطّلة');
  String get mentions => _s.pick('Mentions', 'الإشارات');
  String charactersCount(int count) => _s.pick(
    '$count ${count == 1 ? 'character' : 'characters'}',
    '$count شخصية',
  );
  String animeTagOf(String tag) => _s.pick('Anime · $tag', 'أنمي · $tag');
  String get openReel => _s.pick('Open Reel', 'فتح الريل');
  String get reelUnavailable =>
      _s.pick('This Reel is not available', 'هذا الريل غير متاح');
  String get reelUnavailableBody => _s.pick(
    'It may have been deleted or is still processing.',
    'قد يكون محذوفًا أو ما زال قيد المعالجة.',
  );

  String primaryActionLabel({required bool hasVideo, required String phase}) {
    return switch (phase) {
      'uploading' => uploading,
      'processing' => processing,
      'published' => published,
      'failed' || 'paused' => retry,
      _ => hasVideo ? publish : chooseVideo,
    };
  }

  String failureFor(Edit edit) {
    if (edit.statusEnum == EditStatus.needsReview ||
        edit.moderationStatus == 'needs_review') {
      return edit.moderationReason ??
          _s.pick(
            'This Reel is held for review (possible third-party watermark).',
            'هذا الريل قيد المراجعة (احتمال وجود علامة مائية لمنصة أخرى).',
          );
    }
    if (edit.moderationStatus == 'flagged' ||
        edit.statusEnum == EditStatus.rejected) {
      return edit.moderationReason ??
          _s.pick(
            'This Reel was flagged and was not published.',
            'تم وسم هذا الريل ولم يُنشر.',
          );
    }
    return switch (edit.failureReason) {
      'invalid-video' => _s.pick(
        'This video is not a supported MP4, or it is too large.',
        'هذا الفيديو ليس MP4 مدعومًا، أو حجمه كبير جدًا.',
      ),
      'duration' => _s.pick(
          'Reels can be up to 60 seconds long.',
          'يمكن أن يصل طول الريل إلى 60 ثانية.',
        ),
      'aspect-unrecoverable' => _s.pick(
        'We could not prepare this video for full-screen display. Delete the draft or try another file.',
        'تعذر تجهيز هذا الفيديو للعرض بملء الشاشة. احذف المسودة أو جرّب ملفًا آخر.',
      ),
      _ => _s.pick(
        'Processing failed. You can retry or replace the video.',
        'فشلت المعالجة. يمكنك إعادة المحاولة أو استبدال الفيديو.',
      ),
    };
  }

  String friendlyFailure(Failure failure) {
    if (failure is PermissionError) {
      final raw = failure.message.toLowerCase();
      if (raw.contains('sign in again') || raw.contains('unauthenticated')) {
        return _s.pick(
          'Could not upload this video securely. Sign in again, then retry.',
          'تعذر رفع الفيديو بشكل آمن. سجّل الدخول مجددًا ثم أعد المحاولة.',
        );
      }
      return _s.pick(
        'Could not upload this video securely. Please retry.',
        'تعذر رفع الفيديو بشكل آمن. أعد المحاولة من فضلك.',
      );
    }
    if (failure is NetworkError) {
      return _s.pick(
        'No connection — your draft is saved. Retry when you are online.',
        'لا يوجد اتصال — مسودتك محفوظة. أعد المحاولة عند توفر الإنترنت.',
      );
    }
    if (failure is CancelledError) {
      return _s.pick('Upload canceled.', 'تم إلغاء الرفع.');
    }
    if (failure is UnavailableError) return uploadServiceUnavailable;
    if (failure is TimeoutError) return uploadTimedOut;
    final raw = failure.message.toLowerCase();
    if (raw.contains('not authorized') || raw.contains('permission')) {
      return _s.pick(
        'Could not prepare the video right now. Please retry.',
        'تعذر تجهيز الفيديو الآن. أعد المحاولة.',
      );
    }
    return failure.message;
  }

  String compactCount(int count) {
    if (count >= 1000000) {
      return '${(count / 1000000).toStringAsFixed(1)}M';
    }
    if (count >= 1000) {
      return '${(count / 1000).toStringAsFixed(1)}K';
    }
    return '$count';
  }
}
