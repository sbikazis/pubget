import 'dart:convert';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:video_player/video_player.dart';
import '../../../core/media/legacy_media_resolver.dart';
import '../../../core/media/media_storage_provider.dart';
import 'r2_kirari_source_uploader.dart';

/// Kept in sync with the Worker's public callable allowlist. Guests can read
/// published Kirari content but never call write or private-read routes.
/// Public routes that still accept an optional identity. An owner needs the
/// token on `getKirariReel` to see a restricted reel and appeal it; guests and
/// all other public reads remain token-free.
const Set<String> _optionalIdentityKirariReads = <String>{
  'getKirariReel',
};

const Set<String> _publicKirariReads = <String>{
  'getKirariFeed',
  'getKirariHashtagFeed',
  'getKirariReel',
  'getKirariReelsByAudio',
  'getKirariCreatorReels',
  'getKirariAudioLibrary',
  'getKirariAudioTrack',
  'getKirariComments',
};

class KirariReel {
  const KirariReel({
    required this.id,
    required this.creatorId,
    required this.caption,
    required this.videoUrl,
    required this.coverUrl,
    required this.durationSeconds,
    required this.likesCount,
    required this.commentsCount,
    this.audioId,
    this.audioAttribution = const <String, dynamic>{},
    this.renditionPaths = const <String, String>{},
    this.creatorUsername = "",
    this.creatorAvatarUrl = "",
    this.viewerLiked = false,
    this.viewerSaved = false,
    this.contentCategory = 'anime_edit',
    this.animeIds = const <String>[],
    this.characterIds = const <String>[],
    this.hashtags = const <String>[],
    this.animeTitles = const <String>[],
    this.characterNames = const <String>[],
    this.mentionMetadata = const <Map<String, dynamic>>[],
    this.mediaBackend = '',
    this.state = '',
    this.moderationStatus = '',
    this.moderationReason = '',
    this.appealEligible = false,
  });

  final String id;
  final String creatorId;
  final String caption;
  final String videoUrl;
  final String coverUrl;
  final double durationSeconds;
  final int likesCount;
  final int commentsCount;
  final String? audioId;
  final Map<String, dynamic> audioAttribution;
  final Map<String, String> renditionPaths;
  final String creatorUsername;
  final String creatorAvatarUrl;
  final bool viewerLiked;
  final bool viewerSaved;
  final String contentCategory;
  final List<String> animeIds;
  final List<String> characterIds;
  final List<String> hashtags;
  final List<String> animeTitles;
  final List<String> characterNames;
  final List<Map<String, dynamic>> mentionMetadata;
  final String mediaBackend;
  final String state;
  final String moderationStatus;
  final String moderationReason;
  final bool appealEligible;

  KirariReel copyWith({
    int? likesCount,
    bool? viewerLiked,
    bool? viewerSaved,
  }) => KirariReel(
    id: id,
    creatorId: creatorId,
    caption: caption,
    videoUrl: videoUrl,
    coverUrl: coverUrl,
    durationSeconds: durationSeconds,
    likesCount: likesCount ?? this.likesCount,
    commentsCount: commentsCount,
    audioId: audioId,
    audioAttribution: audioAttribution,
    renditionPaths: renditionPaths,
    creatorUsername: creatorUsername,
    creatorAvatarUrl: creatorAvatarUrl,
    viewerLiked: viewerLiked ?? this.viewerLiked,
    viewerSaved: viewerSaved ?? this.viewerSaved,
    contentCategory: contentCategory,
    animeIds: animeIds,
    characterIds: characterIds,
    hashtags: hashtags,
    animeTitles: animeTitles,
    characterNames: characterNames,
      mentionMetadata: mentionMetadata,
      mediaBackend: mediaBackend,
      state: state,
      moderationStatus: moderationStatus,
      moderationReason: moderationReason,
      appealEligible: appealEligible,
    );

  factory KirariReel.fromMap(Map<dynamic, dynamic> map) {
    return KirariReel(
      id: map['id'] as String? ?? '',
      creatorId: map['creatorId'] as String? ?? '',
      caption: map['caption'] as String? ?? '',
      videoUrl: map['playbackUrl'] as String? ?? '',
      coverUrl: map['coverUrl'] as String? ?? '',
      durationSeconds: (map['durationSeconds'] as num?)?.toDouble() ?? 0,
      likesCount: (map['likesCount'] as num?)?.toInt() ?? 0,
      commentsCount: (map['commentsCount'] as num?)?.toInt() ?? 0,
      audioId: map['audioId'] as String?,
      audioAttribution: map['audioAttribution'] is Map
          ? Map<String, dynamic>.from(map['audioAttribution'] as Map)
          : const <String, dynamic>{},
      renditionPaths: map['renditionPaths'] is Map
          ? Map<String, String>.from(map['renditionPaths'] as Map)
          : (map['renditions'] is Map
                ? (map['renditions'] as Map).map(
                    (key, value) => MapEntry(
                      key.toString(),
                      value is Map ? (value['path'] as String? ?? '') : '',
                    ),
                  )
                : const <String, String>{}),
      creatorUsername: map['creatorUsername'] as String? ?? '',
      creatorAvatarUrl: map['creatorAvatarUrl'] as String? ?? '',
      viewerLiked: map['viewerLiked'] == true,
      viewerSaved: map['viewerSaved'] == true,
      contentCategory: map['contentCategory'] as String? ?? 'anime_edit',
      animeIds: (map['animeIds'] as List? ?? const <dynamic>[])
          .whereType<String>()
          .toList(),
      characterIds: (map['characterIds'] as List? ?? const <dynamic>[])
          .whereType<String>()
          .toList(),
      hashtags: (map['hashtags'] as List? ?? const <dynamic>[])
          .whereType<String>()
          .toList(),
      animeTitles: (map['animeMetadata'] as List? ?? const <dynamic>[])
          .whereType<Map>()
          .map((item) => item['title'])
          .whereType<String>()
          .toList(),
      characterNames: (map['characterMetadata'] as List? ?? const <dynamic>[])
          .whereType<Map>()
          .map((item) => item['name'])
          .whereType<String>()
          .toList(),
      mentionMetadata: (map['mentionMetadata'] as List? ?? const <dynamic>[])
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList(),
      mediaBackend: map['mediaBackend'] as String? ?? '',
      state: map['state'] as String? ?? '',
      moderationStatus: map['moderationStatus'] as String? ?? '',
      moderationReason: map['moderationReason'] as String? ?? '',
      appealEligible: map['appealEligible'] == true,
    );
  }
}

class KirariAudioTrack {
  const KirariAudioTrack({
    required this.id,
    required this.title,
    required this.artist,
    required this.license,
    required this.attribution,
    required this.audioUrl,
    this.creatorId,
    this.sourceReelId,
    this.licenseUrl,
    this.sourceUrl,
    this.rightsHolder,
    this.sourceCreatorId,
    this.usageCount = 0,
  });
  final String id;
  final String title;
  final String artist;
  final String license;
  final String attribution;
  final String audioUrl;
  final String? creatorId;
  final String? sourceReelId;
  final String? licenseUrl;
  final String? sourceUrl;
  final String? rightsHolder;
  final String? sourceCreatorId;
  final int usageCount;

  factory KirariAudioTrack.fromMap(Map<dynamic, dynamic> map, String url) =>
      KirariAudioTrack(
        id: map['id'] as String? ?? '',
        title: map['title'] as String? ?? 'Untitled audio',
        artist: map['artist'] as String? ?? '',
        license: map['license'] as String? ?? 'unknown',
        attribution: map['attribution'] as String? ?? '',
        audioUrl: url,
        creatorId: map['creatorId'] as String?,
        sourceReelId: map['sourceReelId'] as String?,
        licenseUrl: map['licenseUrl'] as String?,
        sourceUrl: map['sourceUrl'] as String?,
        rightsHolder: map['rightsHolder'] as String?,
        sourceCreatorId: map['sourceCreatorId'] as String?,
        usageCount: (map['usageCount'] as num?)?.toInt() ?? 0,
      );
}

class KirariUploadSession {
  const KirariUploadSession({required this.reelId, required this.storagePath});
  final String reelId;
  final String storagePath;
}

class KirariFeedPageResult {
  const KirariFeedPageResult(
    this.items, {
    required this.hasMore,
    this.nextCursor,
    this.context = const <String, dynamic>{},
  });
  final List<KirariReel> items;
  final bool hasMore;
  final Map<String, dynamic>? nextCursor;
  final Map<String, dynamic> context;
}

class KirariCommentPage {
  const KirariCommentPage({
    required this.items,
    required this.hasMore,
    this.nextCursor,
  });
  final List<Map<String, dynamic>> items;
  final bool hasMore;
  final String? nextCursor;
}

class KirariAudioLibraryPage {
  const KirariAudioLibraryPage({
    required this.tracks,
    required this.hasMore,
    this.nextCursor,
  });
  final List<KirariAudioTrack> tracks;
  final bool hasMore;
  final String? nextCursor;
}

int _analyticsInt(Object? value) {
  final number = value is num
      ? value.toInt()
      : int.tryParse(value?.toString() ?? '') ?? 0;
  return number < 0 ? 0 : number;
}

double _analyticsDouble(Object? value) {
  final number = value is num
      ? value.toDouble()
      : double.tryParse(value?.toString() ?? '') ?? 0;
  return number.isFinite && number > 0 ? number : 0;
}

List<Map<dynamic, dynamic>> _analyticsMaps(Object? value) {
  if (value is! List) return const <Map<dynamic, dynamic>>[];
  return value
      .whereType<Map>()
      .map((item) => Map<dynamic, dynamic>.from(item))
      .toList(growable: false);
}

class KirariAnalyticsOverview {
  const KirariAnalyticsOverview({
    required this.reelCount,
    required this.impressions,
    required this.views,
    required this.qualifiedViews,
    required this.watchSeconds,
    required this.averageWatchSeconds,
    required this.completions,
    required this.completionRate,
    required this.replays,
    required this.replayRate,
    required this.likes,
    required this.comments,
    required this.saves,
    required this.shares,
    required this.earlySkips,
    required this.earlySkipRate,
    required this.negativeFeedback,
    required this.engagementRate,
  });

  factory KirariAnalyticsOverview.fromMap(Map<dynamic, dynamic> map) =>
      KirariAnalyticsOverview(
        reelCount: _analyticsInt(map['reelCount']),
        impressions: _analyticsInt(map['impressions']),
        views: _analyticsInt(map['views']),
        qualifiedViews: _analyticsInt(map['qualifiedViews']),
        watchSeconds: _analyticsDouble(map['watchSeconds']),
        averageWatchSeconds: _analyticsDouble(map['averageWatchSeconds']),
        completions: _analyticsInt(map['completions']),
        completionRate: _analyticsDouble(map['completionRate']),
        replays: _analyticsInt(map['replays']),
        replayRate: _analyticsDouble(map['replayRate']),
        likes: _analyticsInt(map['likes']),
        comments: _analyticsInt(map['comments']),
        saves: _analyticsInt(map['saves']),
        shares: _analyticsInt(map['shares']),
        earlySkips: _analyticsInt(map['earlySkips']),
        earlySkipRate: _analyticsDouble(map['earlySkipRate']),
        negativeFeedback: _analyticsInt(map['negativeFeedback']),
        engagementRate: _analyticsDouble(map['engagementRate']),
      );

  final int reelCount;
  final int impressions;
  final int views;
  final int qualifiedViews;
  final double watchSeconds;
  final double averageWatchSeconds;
  final int completions;
  final double completionRate;
  final int replays;
  final double replayRate;
  final int likes;
  final int comments;
  final int saves;
  final int shares;
  final int earlySkips;
  final double earlySkipRate;
  final int negativeFeedback;
  final double engagementRate;
}

class KirariAnalyticsReel {
  const KirariAnalyticsReel({
    required this.id,
    required this.caption,
    required this.coverPath,
    required this.publishedAtMs,
    required this.durationSeconds,
    required this.impressions,
    required this.views,
    required this.qualifiedViews,
    required this.watchSeconds,
    required this.averageWatchSeconds,
    required this.completions,
    required this.completionRate,
    required this.replays,
    required this.replayRate,
    required this.likes,
    required this.comments,
    required this.saves,
    required this.shares,
    required this.earlySkips,
    required this.earlySkipRate,
    required this.negativeFeedback,
    required this.engagementRate,
    required this.velocityScore,
    required this.hashtags,
  });

  factory KirariAnalyticsReel.fromMap(Map<dynamic, dynamic> map) =>
      KirariAnalyticsReel(
        id: map['id'] as String? ?? '',
        caption: map['caption'] as String? ?? '',
        coverPath: map['coverPath'] as String? ?? '',
        publishedAtMs: _analyticsInt(map['publishedAtMs']),
        durationSeconds: _analyticsDouble(map['durationSeconds']),
        impressions: _analyticsInt(map['impressions']),
        views: _analyticsInt(map['views']),
        qualifiedViews: _analyticsInt(map['qualifiedViews']),
        watchSeconds: _analyticsDouble(map['watchSeconds']),
        averageWatchSeconds: _analyticsDouble(map['averageWatchSeconds']),
        completions: _analyticsInt(map['completions']),
        completionRate: _analyticsDouble(map['completionRate']),
        replays: _analyticsInt(map['replays']),
        replayRate: _analyticsDouble(map['replayRate']),
        likes: _analyticsInt(map['likes']),
        comments: _analyticsInt(map['comments']),
        saves: _analyticsInt(map['saves']),
        shares: _analyticsInt(map['shares']),
        earlySkips: _analyticsInt(map['earlySkips']),
        earlySkipRate: _analyticsDouble(map['earlySkipRate']),
        negativeFeedback: _analyticsInt(map['negativeFeedback']),
        engagementRate: _analyticsDouble(map['engagementRate']),
        velocityScore: _analyticsDouble(map['velocityScore']),
        hashtags:
            (map['hashtags'] as List?)?.whereType<String>().toList() ??
            const <String>[],
      );

  final String id;
  final String caption;
  final String coverPath;
  final int publishedAtMs;
  final double durationSeconds;
  final int impressions;
  final int views;
  final int qualifiedViews;
  final double watchSeconds;
  final double averageWatchSeconds;
  final int completions;
  final double completionRate;
  final int replays;
  final double replayRate;
  final int likes;
  final int comments;
  final int saves;
  final int shares;
  final int earlySkips;
  final double earlySkipRate;
  final int negativeFeedback;
  final double engagementRate;
  final double velocityScore;
  final List<String> hashtags;
}

class KirariAnalyticsTag {
  const KirariAnalyticsTag({
    required this.label,
    required this.reels,
    required this.views,
  });

  factory KirariAnalyticsTag.fromMap(Map<dynamic, dynamic> map) =>
      KirariAnalyticsTag(
        label: map['label'] as String? ?? '',
        reels: _analyticsInt(map['reels']),
        views: _analyticsInt(map['views']),
      );

  final String label;
  final int reels;
  final int views;
}

class KirariAnalytics {
  const KirariAnalytics({
    required this.overview,
    required this.scopeReelCount,
    required this.scopeMaxReels,
    required this.scopeTruncated,
    required this.items,
    required this.topReels,
    required this.trending,
    required this.topHashtags,
    required this.topAnime,
    required this.topCharacters,
    required this.topAudio,
    required this.unavailableMetrics,
    required this.generatedAtMs,
  });

  factory KirariAnalytics.fromMap(Map<dynamic, dynamic> map) {
    final scope = map['scope'] is Map
        ? Map<dynamic, dynamic>.from(map['scope'] as Map)
        : const <dynamic, dynamic>{};
    return KirariAnalytics(
      overview: KirariAnalyticsOverview.fromMap(
        map['overview'] is Map
            ? Map<dynamic, dynamic>.from(map['overview'] as Map)
            : const <dynamic, dynamic>{},
      ),
      scopeReelCount: _analyticsInt(scope['reelCount']),
      scopeMaxReels: _analyticsInt(scope['maxReels']),
      scopeTruncated: scope['truncated'] == true,
      items: _analyticsMaps(
        map['items'],
      ).map(KirariAnalyticsReel.fromMap).toList(growable: false),
      topReels: _analyticsMaps(
        map['topReels'],
      ).map(KirariAnalyticsReel.fromMap).toList(growable: false),
      trending: _analyticsMaps(
        map['trending'],
      ).map(KirariAnalyticsReel.fromMap).toList(growable: false),
      topHashtags: _analyticsMaps(
        map['topHashtags'],
      ).map(KirariAnalyticsTag.fromMap).toList(growable: false),
      topAnime: _analyticsMaps(
        map['topAnime'],
      ).map(KirariAnalyticsTag.fromMap).toList(growable: false),
      topCharacters: _analyticsMaps(
        map['topCharacters'],
      ).map(KirariAnalyticsTag.fromMap).toList(growable: false),
      topAudio: _analyticsMaps(
        map['topAudio'],
      ).map(KirariAnalyticsTag.fromMap).toList(growable: false),
      unavailableMetrics:
          (map['unavailableMetrics'] as List?)?.whereType<String>().toList() ??
          const <String>[],
      generatedAtMs: _analyticsInt(map['generatedAt']),
    );
  }

  final KirariAnalyticsOverview overview;
  final int scopeReelCount;
  final int scopeMaxReels;
  final bool scopeTruncated;
  final List<KirariAnalyticsReel> items;
  final List<KirariAnalyticsReel> topReels;
  final List<KirariAnalyticsReel> trending;
  final List<KirariAnalyticsTag> topHashtags;
  final List<KirariAnalyticsTag> topAnime;
  final List<KirariAnalyticsTag> topCharacters;
  final List<KirariAnalyticsTag> topAudio;
  final List<String> unavailableMetrics;
  final int generatedAtMs;
}

abstract interface class KirariRepository {
  Future<KirariFeedPageResult> getFeed({
    String type = 'forYou',
    int limit = 8,
    Map<String, dynamic>? cursor,
  });
  Future<KirariFeedPageResult> getHashtagFeed({
    required String hashtag,
    int limit = 8,
    Map<String, dynamic>? cursor,
  });
  Future<List<KirariAudioTrack>> getAudioLibrary({int limit = 30});
  Future<KirariAudioLibraryPage> getAudioLibraryPage({
    int limit = 30,
    String? before,
  });
  Future<KirariAudioTrack> getAudioTrack(String audioId);
  Future<void> reportAudioTrack(String audioId, {required String reason});
  Future<void> reviewAudioTrack({
    required String audioId,
    required String decision,
  });
  Future<List<KirariReel>> getReelsByAudio(String audioId, {int limit = 24});
  Future<List<KirariReel>> getReelsByEntity({
    required String entityType,
    required String entityId,
    int limit = 12,
  });
  Future<List<KirariReel>> getCreatorReels(String creatorId, {int limit = 20});
  Future<KirariAnalytics> getCreatorAnalytics({int limit = 5});
  Future<KirariReel> getReel(String reelId);
  Future<KirariFeedPageResult> getSavedReels({
    int limit = 30,
    Map<String, dynamic>? cursor,
  });
  Future<String> getPlaybackUrl(KirariReel reel, {required int quality});
  Future<void> giveCreatorRespect({
    required String creatorId,
    required int value,
  });
  Future<List<Map<String, dynamic>>> getComments(
    String reelId, {
    String? before,
    int limit = 30,
  });
  Future<KirariCommentPage> getCommentsPage(
    String reelId, {
    String? before,
    int limit = 30,
  });
  Future<void> addComment(
    String reelId,
    String text, {
    required String idempotencyKey,
    String? parentId,
    String? stickerKey,
    List<String> mentions = const <String>[],
  });
  Future<void> commentAction(String reelId, String commentId, String kind);
  Future<void> setCreatorMute({required String creatorId, required bool muted});
  Future<void> resetRecommendationProfile();
  Future<List<Map<String, dynamic>>> getModerationQueue({int limit = 50});
  Future<void> reviewContent({
    required String reelId,
    String? commentId,
    required String decision,
  });
  Future<Map<String, dynamic>> submitKirariAppeal({
    required String reelId,
    required String reason,
    String? evidenceUrl,
  });
  Future<Map<String, dynamic>> getKirariAppealStatus(String reelId);
  Future<void> resolveKirariAppeal({
    required String appealId,
    required String decision,
    String? note,
  });
  Future<KirariUploadSession> startUpload({
    required String caption,
    required List<String> hashtags,
    required String idempotencyKey,
    Map<String, dynamic> editSettings = const <String, dynamic>{},
    String? audioId,
    bool allowOriginalAudioReuse = false,
    List<String> animeIds = const <String>[],
    List<String> characterIds = const <String>[],
    List<String> mentions = const <String>[],
    List<Map<String, String>> animeMetadata = const <Map<String, String>>[],
    List<Map<String, String>> characterMetadata = const <Map<String, String>>[],
    List<Map<String, String>> mentionMetadata = const <Map<String, String>>[],
    String contentCategory = 'anime_edit',
    String? groupId,
    String? eventId,
  });
  Future<void> uploadSource({
    required String storagePath,
    required XFile video,
    required void Function(double progress) onProgress,
  });
  Future<void> finalizeUpload(String reelId);
  Future<void> retryProcessing(String reelId);
  Future<void> cancelUpload(String reelId);
  Future<void> action(String reelId, String kind);
  Future<String> startPlayback(String reelId);
  Future<void> recordPlayback({
    required String reelId,
    required String sessionId,
    required String eventId,
    required double watchSeconds,
    required double percent,
  });
  Future<void> deleteReel(String reelId);
  Future<XFile?> pickGalleryVideo();
  Future<XFile?> pickGalleryImage();
  Future<void> uploadCover({required String storagePath, required XFile image});
}

class FirebaseKirariRepository implements KirariRepository {
  FirebaseKirariRepository({
    LegacyMediaResolver? legacyResolver,
    ImagePicker? picker,
    http.Client? httpClient,
    String? workerUrl,
    Future<String?> Function()? idTokenProvider,
  }) : _legacyResolver = legacyResolver ?? legacyMediaResolver,
       _picker = picker ?? ImagePicker(),
       _httpClient = httpClient ?? http.Client(),
       _idTokenProvider = idTokenProvider,
       _workerUrl = (workerUrl ?? resolveMediaBackendConfig().workerUrl)
           .replaceAll(RegExp(r'/+$'), '');

  /// Legacy objects published before R2 are resolved by an authorized server
  /// bridge; this app never talks to the Firebase Storage SDK.
  final LegacyMediaResolver _legacyResolver;
  final ImagePicker _picker;
  final http.Client _httpClient;
  final Future<String?> Function()? _idTokenProvider;
  final String _workerUrl;
  late final R2KirariSourceUploader _sourceUploader = R2KirariSourceUploader(
    workerUrl: _workerUrl,
    uidProvider: () => FirebaseAuth.instance.currentUser?.uid ?? '',
    getIdToken: _getIdToken,
  );
  final Map<String, _SignedUrl> _resolvedUrlCache = <String, _SignedUrl>{};

  Future<String?> _tokenOrNull() async {
    final token = await (_idTokenProvider ?? () async {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) return null;
      return user.getIdToken();
    })();
    return token == null || token.isEmpty ? null : token;
  }

  Future<String> _getIdToken() async {
    final token = await _tokenOrNull();
    if (token == null) {
      throw StateError('Sign in before using Kirari media.');
    }
    return token;
  }

  Future<Map<String, String>> _authHeaders([
    Map<String, String> extra = const <String, String>{},
    bool includeToken = true,
  ]) async {
    final token = includeToken ? await _tokenOrNull() : null;
    return <String, String>{
      if (token != null) 'Authorization': 'Bearer $token',
      ...extra,
    };
  }

  /// R2 playback links are short-lived bearer URLs. Cache them only until
  /// shortly before expiry so a long feed never uses a stale signature.
  Future<String> _resolveKirariUrl(String storagePath) async {
    final cached = _resolvedUrlCache[storagePath];
    final refreshAt = DateTime.now().add(const Duration(seconds: 30));
    if (cached != null && cached.expiresAt.isAfter(refreshAt))
      return cached.url;

    final uri = Uri.parse(
      '$_workerUrl/kirari/resolve',
    ).replace(queryParameters: <String, String>{'key': storagePath});
    final response = await _httpClient.get(
      uri,
      headers: await _authHeaders(),
    );
    if (response.statusCode != 200) {
      throw HttpException(
        'Kirari media resolution failed (${response.statusCode}): ${response.body}',
      );
    }
    final payload = jsonDecode(response.body) as Map<String, dynamic>;
    final url = payload['url'] as String?;
    final expires = payload['expires'];
    if (url == null || url.isEmpty || expires is! int) {
      throw const FormatException(
        'Kirari Worker returned an invalid playback URL.',
      );
    }
    _resolvedUrlCache[storagePath] = _SignedUrl(
      url,
      DateTime.fromMillisecondsSinceEpoch(expires * 1000),
    );
    while (_resolvedUrlCache.length > 128) {
      _resolvedUrlCache.remove(_resolvedUrlCache.keys.first);
    }
    return url;
  }

  Future<String> _downloadUrl(
    String storagePath, {
    String? mediaBackend,
  }) async {
    if (mediaBackend == 'r2') return _resolveKirariUrl(storagePath);
    // The resolver owns an expiry-aware cache, so do not keep another
    // indefinite future cache here — that would serve stale signed URLs.
    final resolved = await _legacyResolver.resolve(storagePath);
    if (resolved == null) {
      throw StateError('Legacy Kirari media is not available.');
    }
    return resolved.url;
  }

  Future<Map<dynamic, dynamic>> _call(
    String name,
    Map<String, dynamic> data,
  ) async {
    final uri = Uri.parse('$_workerUrl/callables/$name');
    final isPublicRead = _publicKirariReads.contains(name);
    final wantsOptionalIdentity = _optionalIdentityKirariReads.contains(name);
    final headers = await _authHeaders(const <String, String>{
      'Content-Type': 'application/json',
    }, !isPublicRead || wantsOptionalIdentity);
    if (!isPublicRead && !headers.containsKey('Authorization')) {
      throw StateError('Sign in before using this Kirari action.');
    }
    final response = await _httpClient.post(
      uri,
      headers: headers,
      body: jsonEncode(data),
    );
    Map<dynamic, dynamic> body;
    try {
      final decoded = jsonDecode(response.body);
      body = decoded is Map ? Map<dynamic, dynamic>.from(decoded) : <dynamic, dynamic>{};
    } on FormatException {
      body = <dynamic, dynamic>{};
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException(
        body['error'] as String? ?? 'Kirari request failed.',
        uri: uri,
      );
    }
    if (body.isEmpty && response.body.isNotEmpty) {
      throw const FormatException('Kirari returned an invalid response.');
    }
    return body;
  }

  Future<List<KirariReel>> _resolveReels(dynamic raw) async {
    if (raw is! List) return const <KirariReel>[];
    final resolved = await Future.wait(
      raw.whereType<Map>().map((value) async {
        try {
          final map = Map<dynamic, dynamic>.from(value);
          final variants = map['renditions'];
          final paths = variants is Map ? variants : const <dynamic, dynamic>{};
          final preferred = paths['540'] ?? paths['360'] ?? paths['720'];
          final videoPath = preferred is Map
              ? preferred['path'] as String?
              : null;
          final coverPath = map['coverPath'] as String?;
          final mediaBackend = map['mediaBackend'] as String?;
          if (videoPath == null || videoPath.isEmpty) return null;
          final videoUrl = _downloadUrl(videoPath, mediaBackend: mediaBackend);
          final coverUrl = coverPath == null || coverPath.isEmpty
              ? Future<String>.value('')
              : _downloadUrl(
                  coverPath,
                  mediaBackend: mediaBackend,
                ).catchError((_) => '');
          final urls = await Future.wait<String>([videoUrl, coverUrl]);
          return KirariReel.fromMap({
            ...map,
            'playbackUrl': urls.first,
            'coverUrl': urls[1],
          });
        } catch (_) {
          // A single unavailable media object must not discard the whole feed.
          return null;
        }
      }),
    );
    return resolved.whereType<KirariReel>().toList(growable: false);
  }

  @override
  Future<KirariFeedPageResult> getFeed({
    String type = 'forYou',
    int limit = 8,
    Map<String, dynamic>? cursor,
  }) async {
    final result = await _call('getKirariFeed', {
      'type': type,
      'limit': limit,
      if (cursor != null) ...cursor,
    });
    final reels = await _resolveReels(result['items']);
    final nextCursor = result['nextCursor'];
    return KirariFeedPageResult(
      reels,
      hasMore: result['hasMore'] == true,
      nextCursor: nextCursor is Map
          ? Map<String, dynamic>.from(nextCursor)
          : null,
    );
  }

  @override
  Future<KirariFeedPageResult> getHashtagFeed({
    required String hashtag,
    int limit = 8,
    Map<String, dynamic>? cursor,
  }) async {
    final result = await _call('getKirariHashtagFeed', {
      'hashtag': hashtag,
      'limit': limit,
      if (cursor?['id'] is String) 'before': cursor!['id'],
    });
    final next = result['nextCursor'];
    return KirariFeedPageResult(
      await _resolveReels(result['items']),
      hasMore: result['hasMore'] == true,
      nextCursor: next is String ? <String, dynamic>{'id': next} : null,
      context: result['context'] is Map
          ? Map<String, dynamic>.from(result['context'] as Map)
          : const <String, dynamic>{},
    );
  }

  @override
  Future<List<KirariReel>> getReelsByAudio(
    String audioId, {
    int limit = 24,
  }) async {
    final result = await _call('getKirariReelsByAudio', {
      'audioId': audioId,
      'limit': limit,
    });
    return _resolveReels(result['items']);
  }

  @override
  Future<List<KirariReel>> getReelsByEntity({
    required String entityType,
    required String entityId,
    int limit = 12,
  }) async {
    final result = await _call('getKirariReelsByEntity', {
      'entityType': entityType,
      'entityId': entityId,
      'limit': limit,
    });
    return _resolveReels(result['items']);
  }

  @override
  Future<List<KirariReel>> getCreatorReels(
    String creatorId, {
    int limit = 20,
  }) async {
    final result = await _call('getKirariCreatorReels', {
      'creatorId': creatorId,
      'limit': limit,
    });
    return _resolveReels(result['items']);
  }

  @override
  Future<KirariAnalytics> getCreatorAnalytics({int limit = 5}) async {
    final result = await _call('getKirariCreatorAnalytics', {'limit': limit});
    return KirariAnalytics.fromMap(result);
  }

  @override
  Future<KirariReel> getReel(String reelId) async {
    final map = await _call('getKirariReel', {'reelId': reelId});
    final variants = map['renditions'];
    final paths = variants is Map ? variants : const <dynamic, dynamic>{};
    final preferred = paths['540'] ?? paths['360'] ?? paths['720'];
    final state = map['state'] as String? ?? '';
    final moderationStatus = map['moderationStatus'] as String? ?? '';
    final publiclyPlayable = state.isEmpty ||
        (state == 'published' && moderationStatus == 'approved');
    final videoPath = preferred is Map ? preferred['path'] as String? : null;
    final coverPath = map['coverPath'] as String?;
    final mediaBackend = map['mediaBackend'] as String?;
    // Restricted/removed owner reels are metadata-only. The Worker's signed
    // media gate intentionally refuses their bytes, so requesting a URL would
    // produce a dead player; the viewer shows the real state and, for the
    // owner, an appeal control instead.
    final playbackUrl = !publiclyPlayable || videoPath == null || videoPath.isEmpty
        ? '' : await _downloadUrl(videoPath, mediaBackend: mediaBackend);
    return KirariReel.fromMap({
      ...map,
      'playbackUrl': playbackUrl,
      'coverUrl': !publiclyPlayable || coverPath == null || coverPath.isEmpty
          ? ''
          : await _downloadUrl(coverPath, mediaBackend: mediaBackend),
    });
  }

  @override
  Future<KirariFeedPageResult> getSavedReels({
    int limit = 30,
    Map<String, dynamic>? cursor,
  }) async {
    final payload = <String, dynamic>{'limit': limit};
    if (cursor != null && cursor['cursor'] != null) {
      payload['cursor'] = cursor['cursor'];
    }
    final result = await _call('getSavedKirariReels', payload);
    final nextCursor = result['nextCursor'];
    return KirariFeedPageResult(
      await _resolveReels(result['items']),
      hasMore: result['hasMore'] == true,
      nextCursor: nextCursor is String && nextCursor.isNotEmpty
          ? <String, dynamic>{'cursor': nextCursor}
          : null,
    );
  }

  @override
  Future<String> getPlaybackUrl(KirariReel reel, {required int quality}) async {
    final path = reel.renditionPaths['$quality'];
    if (path == null || path.isEmpty) return reel.videoUrl;
    return _downloadUrl(path, mediaBackend: reel.mediaBackend);
  }

  @override
  Future<List<Map<String, dynamic>>> getModerationQueue({
    int limit = 50,
  }) async {
    final result = await _call('getKirariModerationQueue', {'limit': limit});
    final raw = result['items'];
    if (raw is! List) return const <Map<String, dynamic>>[];
    return raw
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
  }

  @override
  Future<void> reviewContent({
    required String reelId,
    String? commentId,
    required String decision,
  }) async {
    final payload = <String, dynamic>{'reelId': reelId, 'decision': decision};
    if (commentId != null) payload['commentId'] = commentId;
    await _call('reviewKirariContent', payload);
  }

  @override
  Future<Map<String, dynamic>> submitKirariAppeal({
    required String reelId,
    required String reason,
    String? evidenceUrl,
  }) async {
    final payload = <String, dynamic>{'reelId': reelId, 'reason': reason};
    if (evidenceUrl != null && evidenceUrl.isNotEmpty) {
      payload['evidenceUrl'] = evidenceUrl;
    }
    final result = await _call('submitKirariAppeal', payload);
    return Map<String, dynamic>.from(result);
  }

  @override
  Future<Map<String, dynamic>> getKirariAppealStatus(String reelId) async {
    final result = await _call('getKirariAppealStatus', {'reelId': reelId});
    return Map<String, dynamic>.from(result);
  }

  @override
  Future<void> resolveKirariAppeal({
    required String appealId,
    required String decision,
    String? note,
  }) async {
    await _call('resolveKirariAppeal', <String, dynamic>{
      'appealId': appealId,
      'decision': decision,
      if (note != null && note.isNotEmpty) 'note': note,
    });
  }

  @override
  Future<void> giveCreatorRespect({
    required String creatorId,
    required int value,
  }) async {
    await _call('giveRespect', {'toUserId': creatorId, 'value': value});
  }

  @override
  Future<List<KirariAudioTrack>> getAudioLibrary({int limit = 30}) async =>
      (await getAudioLibraryPage(limit: limit)).tracks;

  @override
  Future<KirariAudioLibraryPage> getAudioLibraryPage({
    int limit = 30,
    String? before,
  }) async {
    final result = await _call('getKirariAudioLibrary', {
      'limit': limit,
      if (before != null) 'before': before,
    });
    final raw = result['items'];
    final tracks = <KirariAudioTrack>[];
    if (raw is List) {
      for (final value in raw.whereType<Map>()) {
        final map = Map<dynamic, dynamic>.from(value);
        final path = map['audioPath'] as String?;
        if (path == null || path.isEmpty) continue;
        final url = await _downloadUrl(
          path,
          mediaBackend: map['mediaBackend'] as String?,
        );
        tracks.add(KirariAudioTrack.fromMap(map, url));
      }
    }
    return KirariAudioLibraryPage(
      tracks: tracks,
      hasMore: result['hasMore'] == true,
      nextCursor: result['nextCursor'] as String?,
    );
  }

  @override
  Future<KirariAudioTrack> getAudioTrack(String audioId) async {
    final result = await _call('getKirariAudioTrack', {'audioId': audioId});
    final path = result['audioPath'] as String?;
    if (path == null || path.isEmpty) {
      throw StateError('Approved audio track has no media path.');
    }
    final url = await _downloadUrl(
      path,
      mediaBackend: result['mediaBackend'] as String?,
    );
    return KirariAudioTrack.fromMap(result, url);
  }

  @override
  Future<void> reportAudioTrack(
    String audioId, {
    required String reason,
  }) async {
    await _call('reportKirariAudioTrack', {
      'audioId': audioId,
      'reason': reason,
    });
  }

  @override
  Future<void> reviewAudioTrack({
    required String audioId,
    required String decision,
  }) async {
    await _call('reviewKirariAudioTrack', {
      'audioId': audioId,
      'decision': decision,
    });
  }

  @override
  Future<List<Map<String, dynamic>>> getComments(
    String reelId, {
    String? before,
    int limit = 30,
  }) async => (await getCommentsPage(
    reelId, before: before, limit: limit,
  )).items;

  @override
  Future<KirariCommentPage> getCommentsPage(
    String reelId, {
    String? before,
    int limit = 30,
  }) async {
    final payload = <String, dynamic>{'reelId': reelId, 'limit': limit};
    if (before != null) payload['before'] = before;
    final result = await _call('getKirariComments', payload);
    final raw = result['items'];
    final items = raw is List
        ? raw.whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item)).toList()
        : <Map<String, dynamic>>[];
    return KirariCommentPage(
      items: items,
      hasMore: result['hasMore'] == true,
      nextCursor: result['nextCursor'] as String?,
    );
  }

  @override
  Future<void> addComment(
    String reelId,
    String text, {
    required String idempotencyKey,
    String? parentId,
    String? stickerKey,
    List<String> mentions = const <String>[],
  }) async {
    final payload = <String, dynamic>{
      'reelId': reelId,
      'text': text,
      'idempotencyKey': idempotencyKey,
      'mentions': mentions,
    };
    if (parentId != null) payload['parentId'] = parentId;
    if (stickerKey != null) payload['stickerKey'] = stickerKey;
    await _call('addKirariComment', payload);
  }

  @override
  Future<void> commentAction(
    String reelId,
    String commentId,
    String kind,
  ) async {
    await _call('kirariCommentAction', {
      'reelId': reelId,
      'commentId': commentId,
      'kind': kind,
    });
  }

  @override
  Future<void> setCreatorMute({
    required String creatorId,
    required bool muted,
  }) async {
    await _call('setKirariCreatorMute', {
      'creatorId': creatorId,
      'muted': muted,
    });
  }

  @override
  Future<void> resetRecommendationProfile() async {
    await _call('resetKirariRecommendationProfile', const <String, dynamic>{});
  }

  @override
  Future<KirariUploadSession> startUpload({
    required String caption,
    required List<String> hashtags,
    required String idempotencyKey,
    Map<String, dynamic> editSettings = const <String, dynamic>{},
    String? audioId,
    bool allowOriginalAudioReuse = false,
    List<String> animeIds = const <String>[],
    List<String> characterIds = const <String>[],
    List<String> mentions = const <String>[],
    List<Map<String, String>> animeMetadata = const <Map<String, String>>[],
    List<Map<String, String>> characterMetadata = const <Map<String, String>>[],
    List<Map<String, String>> mentionMetadata = const <Map<String, String>>[],
    String contentCategory = 'anime_edit',
    String? groupId,
    String? eventId,
  }) async {
    final payload = <String, dynamic>{
      'caption': caption,
      'hashtags': hashtags,
      'idempotencyKey': idempotencyKey,
      'editSettings': editSettings,
      'durationSeconds': (editSettings['durationSeconds'] as num?)?.toDouble() ?? 0,
      'allowOriginalAudioReuse': allowOriginalAudioReuse,
      'animeIds': animeIds,
      'characterIds': characterIds,
      'mentions': mentions,
      'animeMetadata': animeMetadata,
      'characterMetadata': characterMetadata,
      'mentionMetadata': mentionMetadata,
      'contentCategory': contentCategory,
    };
    if (audioId != null) payload['audioId'] = audioId;
    if (groupId != null) payload['groupId'] = groupId;
    if (eventId != null) payload['eventId'] = eventId;
    final result = await _call('startKirariUpload', payload);
    final path = result['storagePath'] as String?;
    final reelId = result['reelId'] as String?;
    if (path == null || reelId == null) {
      throw StateError(
        'The server returned an incomplete Kirari upload session.',
      );
    }
    return KirariUploadSession(reelId: reelId, storagePath: path);
  }

  @override
  Future<void> uploadSource({
    required String storagePath,
    required XFile video,
    required void Function(double progress) onProgress,
  }) async {
    final file = File(video.path);
    final total = await file.length();
    if (total <= 0) {
      throw StateError('Choose a video before uploading.');
    }

    // If a previous attempt completed the object but the app stopped before
    // finalization, do not send the same durable local bytes twice.
    if (await _sourceUploader.sourceExists(storagePath, expectedSize: total)) {
      await _sourceUploader.clearSession(storagePath);
      onProgress(1);
      return;
    }

    await _sourceUploader.upload(
      file: file,
      storagePath: storagePath,
      contentType: 'video/mp4',
      onProgress: onProgress,
    );
  }

  @override
  Future<void> finalizeUpload(String reelId) async {
    await _call('finalizeKirariUpload', {'reelId': reelId});
  }

  @override
  Future<void> retryProcessing(String reelId) async {
    await _call('retryKirariProcessing', {'reelId': reelId});
  }

  @override
  Future<void> cancelUpload(String reelId) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    await _call('cancelKirariUpload', {'reelId': reelId});
    if (uid != null) {
      await _sourceUploader.abort('kirari/$uid/$reelId/source.mp4');
    }
  }

  @override
  Future<void> action(String reelId, String kind) async {
    await _call('kirariAction', {'reelId': reelId, 'kind': kind});
  }

  @override
  Future<String> startPlayback(String reelId) async {
    final result = await _call('startKirariPlayback', {'reelId': reelId});
    final id = result['sessionId'] as String?;
    if (id == null || id.isEmpty)
      throw StateError('Playback session was not created.');
    return id;
  }

  @override
  Future<void> recordPlayback({
    required String reelId,
    required String sessionId,
    required String eventId,
    required double watchSeconds,
    required double percent,
  }) async {
    await _call('recordKirariPlayback', {
      'reelId': reelId,
      'sessionId': sessionId,
      'eventId': eventId,
      'watchSeconds': watchSeconds,
      'percent': percent,
    });
  }

  @override
  Future<void> deleteReel(String reelId) async {
    await _call('deleteKirariReel', {'reelId': reelId});
  }

  @override
  Future<XFile?> pickGalleryVideo() => _picker.pickVideo(
    source: ImageSource.gallery,
    maxDuration: const Duration(seconds: 60),
  );

  @override
  Future<XFile?> pickGalleryImage() =>
      _picker.pickImage(source: ImageSource.gallery);

  @override
  Future<void> uploadCover({
    required String storagePath,
    required XFile image,
  }) async {
    await _sourceUploader.uploadCover(
      storagePath: storagePath,
      file: File(image.path),
    );
  }
}

class _SignedUrl {
  const _SignedUrl(this.url, this.expiresAt);

  final String url;
  final DateTime expiresAt;
}

class KirariPlaybackReporter {
  KirariPlaybackReporter(this.repository, this.reelId);

  final KirariRepository repository;
  final String reelId;
  String? _sessionId;
  int _sequence = 0;
  double _lastPosition = 0;
  bool _busy = false;

  Future<void> start() async {
    _sessionId = await repository.startPlayback(reelId);
    _lastPosition = 0;
    _sequence = 0;
  }

  Future<void> report(VideoPlayerController controller) async {
    final session = _sessionId;
    if (session == null ||
        _busy ||
        !controller.value.isInitialized ||
        !controller.value.isPlaying) {
      return;
    }
    final duration = controller.value.duration.inMilliseconds / 1000;
    final position = controller.value.position.inMilliseconds / 1000;
    if (duration <= 0) return;
    if (position + 0.5 < _lastPosition && _lastPosition / duration >= 0.95) {
      await start();
      return;
    }
    if (position <= _lastPosition) return;
    final watched = (position - _lastPosition).clamp(0, 5).toDouble();
    if (watched <= 0) return;
    _busy = true;
    try {
      await repository.recordPlayback(
        reelId: reelId,
        sessionId: session,
        eventId: '$session-${_sequence++}',
        watchSeconds: watched,
        percent: (position / duration * 100).clamp(0, 100).toDouble(),
      );
      _lastPosition = position;
    } catch (_) {
      // Keep the last acknowledged position so the next heartbeat retries
      // without turning a temporary network failure into lost watch progress.
    } finally {
      _busy = false;
    }
  }
}

class UnavailableKirariRepository implements KirariRepository {
  UnavailableKirariRepository(this.message);
  final String message;
  StateError _unavailable() => StateError(message);

  @override
  Future<KirariFeedPageResult> getFeed({
    String type = 'forYou',
    int limit = 8,
    Map<String, dynamic>? cursor,
  }) async => throw _unavailable();
  @override
  Future<KirariFeedPageResult> getHashtagFeed({
    required String hashtag,
    int limit = 8,
    Map<String, dynamic>? cursor,
  }) async => throw _unavailable();
  @override
  Future<List<KirariAudioTrack>> getAudioLibrary({int limit = 30}) async =>
      throw _unavailable();
  @override
  Future<KirariAudioLibraryPage> getAudioLibraryPage({
    int limit = 30,
    String? before,
  }) async => throw _unavailable();
  @override
  Future<KirariAudioTrack> getAudioTrack(String audioId) async =>
      throw _unavailable();
  @override
  Future<void> reportAudioTrack(String audioId, {required String reason}) async =>
      throw _unavailable();
  @override
  Future<void> reviewAudioTrack({
    required String audioId,
    required String decision,
  }) async => throw _unavailable();
  @override
  Future<String> getPlaybackUrl(
    KirariReel reel, {
    required int quality,
  }) async => throw _unavailable();
  @override
  Future<List<KirariReel>> getCreatorReels(
    String creatorId, {
    int limit = 20,
  }) async => throw _unavailable();
  @override
  Future<KirariAnalytics> getCreatorAnalytics({int limit = 5}) async =>
      throw _unavailable();
  @override
  Future<KirariReel> getReel(String reelId) async => throw _unavailable();
  @override
  Future<KirariFeedPageResult> getSavedReels({
    int limit = 30,
    Map<String, dynamic>? cursor,
  }) async => throw _unavailable();
  @override
  Future<List<KirariReel>> getReelsByAudio(
    String audioId, {
    int limit = 24,
  }) async => throw _unavailable();
  @override
  Future<List<KirariReel>> getReelsByEntity({
    required String entityType,
    required String entityId,
    int limit = 12,
  }) async => throw _unavailable();
  @override
  Future<List<Map<String, dynamic>>> getModerationQueue({
    int limit = 50,
  }) async => throw _unavailable();
  @override
  Future<void> reviewContent({
    required String reelId,
    String? commentId,
    required String decision,
  }) async => throw _unavailable();
  @override
  Future<Map<String, dynamic>> submitKirariAppeal({
    required String reelId,
    required String reason,
    String? evidenceUrl,
  }) async => throw _unavailable();
  @override
  Future<Map<String, dynamic>> getKirariAppealStatus(String reelId) async =>
      throw _unavailable();
  @override
  Future<void> resolveKirariAppeal({
    required String appealId,
    required String decision,
    String? note,
  }) async => throw _unavailable();
  @override
  Future<void> giveCreatorRespect({
    required String creatorId,
    required int value,
  }) async => throw _unavailable();
  @override
  Future<List<Map<String, dynamic>>> getComments(
    String reelId, {
    String? before,
    int limit = 30,
  }) async => throw _unavailable();
  @override
  Future<KirariCommentPage> getCommentsPage(
    String reelId, {
    String? before,
    int limit = 30,
  }) async => throw _unavailable();
  @override
  Future<void> addComment(
    String reelId,
    String text, {
    required String idempotencyKey,
    String? parentId,
    String? stickerKey,
    List<String> mentions = const <String>[],
  }) async => throw _unavailable();
  @override
  Future<void> commentAction(
    String reelId,
    String commentId,
    String kind,
  ) async => throw _unavailable();
  @override
  Future<void> setCreatorMute({
    required String creatorId,
    required bool muted,
  }) async => throw _unavailable();
  @override
  Future<void> resetRecommendationProfile() async => throw _unavailable();
  @override
  Future<KirariUploadSession> startUpload({
    required String caption,
    required List<String> hashtags,
    required String idempotencyKey,
    Map<String, dynamic> editSettings = const <String, dynamic>{},
    String? audioId,
    bool allowOriginalAudioReuse = false,
    List<String> animeIds = const <String>[],
    List<String> characterIds = const <String>[],
    List<String> mentions = const <String>[],
    List<Map<String, String>> animeMetadata = const <Map<String, String>>[],
    List<Map<String, String>> characterMetadata = const <Map<String, String>>[],
    List<Map<String, String>> mentionMetadata = const <Map<String, String>>[],
    String contentCategory = 'anime_edit',
    String? groupId,
    String? eventId,
  }) async => throw _unavailable();
  @override
  Future<void> uploadSource({
    required String storagePath,
    required XFile video,
    required void Function(double progress) onProgress,
  }) async => throw _unavailable();
  @override
  Future<void> finalizeUpload(String reelId) async => throw _unavailable();
  @override
  Future<void> retryProcessing(String reelId) async => throw _unavailable();
  @override
  Future<void> cancelUpload(String reelId) async => throw _unavailable();
  @override
  Future<void> action(String reelId, String kind) async => throw _unavailable();
  @override
  Future<String> startPlayback(String reelId) async => throw _unavailable();
  @override
  Future<void> recordPlayback({
    required String reelId,
    required String sessionId,
    required String eventId,
    required double watchSeconds,
    required double percent,
  }) async => throw _unavailable();
  @override
  Future<void> deleteReel(String reelId) async => throw _unavailable();
  @override
  Future<XFile?> pickGalleryVideo() async => null;
  @override
  Future<XFile?> pickGalleryImage() async => null;
  @override
  Future<void> uploadCover({
    required String storagePath,
    required XFile image,
  }) async => throw _unavailable();
}
