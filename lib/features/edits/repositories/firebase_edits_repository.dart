import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart' hide Result;
import 'package:firebase_core/firebase_core.dart';
import '../data/edit_r2_uploader.dart';
import '../../groups/repositories/group_worker_client.dart';
import '../data/edit_media_resolver.dart';

import '../../../core/errors/failure.dart';
import '../../../core/errors/firebase_failure_mapper.dart';
import '../../../core/errors/http_status_failure.dart';
import '../../../core/errors/result.dart';
import '../../../core/errors/retry.dart';
import '../models/edit_models.dart';
import 'edits_repository.dart';

Failure mapEditException(Object error) {
  if (error is Failure) return error;
  if (error is HttpStatusFailure) return mapFirebaseFailure(error);
  if (error is FirebaseFunctionsException) {
    return _mapCode(error.code, error.message);
  }
  if (error is FirebaseException) {
    return _mapCode(error.code, error.message);
  }
  // Only a genuine transport failure proves the device is offline. The SDK's
  // `unavailable`/`deadline-exceeded` codes come back from a reachable server
  // and must never be presented as "No connection" (issue #200).
  if (error.runtimeType.toString() == 'SocketException') {
    return const NetworkError('Check your connection and try again.');
  }
  if (error is TimeoutException) {
    return const TimeoutError('The upload timed out. Please try again.');
  }
  final text = error.toString().toLowerCase();
  if (text.contains('not authorized') || text.contains('permission')) {
    return const PermissionError(
      'Could not upload this video securely. Sign in again, then retry.',
    );
  }
  return const UnknownError(
    'Something went wrong while preparing your Reel. Please try again.',
  );
}

Failure _mapCode(String code, String? message) {
  final normalized = code.toLowerCase();
  final body = (message ?? '').toLowerCase();
  if (normalized == 'canceled' || normalized == 'cancelled') {
    return const CancelledError('Upload canceled.');
  }
  if (normalized == 'network-request-failed' ||
      normalized == 'network-error') {
    return const NetworkError('Check your connection and try again.');
  }
  if (normalized == 'deadline-exceeded') {
    return const TimeoutError('The upload took too long. Please retry.');
  }
  if (normalized == 'unavailable') {
    return const UnavailableError(
      'The upload service is temporarily unavailable. Please retry.',
    );
  }
  if (normalized == 'unauthenticated') {
    return const PermissionError(
      'Could not upload this video securely. Sign in again, then retry.',
    );
  }
  // Storage rules deny (unauthorized) is usually not an expired session —
  // e.g. production rules still blocking resumable UPDATE on edits/*.mp4.
  if (normalized == 'unauthorized' ||
      normalized == 'permission-denied' ||
      body.contains('not authorized') ||
      body.contains('permission')) {
    return const PermissionError(
      'Could not upload this video securely. Stay signed in and retry.',
    );
  }
  if (normalized == 'resource-exhausted' || normalized == 'quota-exceeded') {
    // §15.2 daily upload quota. The server names the limit in the message;
    // surfacing it beats a generic "something went wrong".
    return RateLimitedError(
      message ?? 'You have reached your daily upload limit. Try again tomorrow.',
    );
  }
  if (normalized == 'failed-precondition') {
    return ValidationError(
      message ??
          'This Edit cannot continue yet. Try again or replace the video.',
    );
  }
  if (normalized == 'not-found') {
    return const NotFoundError('Reel not found.');
  }
  if (normalized == 'invalid-argument') {
    return ValidationError(message ?? 'That Reel request was invalid.');
  }
  if (normalized == 'internal' ||
      normalized == 'unknown' ||
      normalized == 'aborted' ||
      normalized == 'data-loss') {
    return const UnavailableError(
      'The upload could not be prepared. Please try again.',
    );
  }
  return const UnknownError(
    'Something went wrong while preparing your Reel. Please try again.',
  );
}

/// Normalizes user-entered tag text into the canonical, de-duplicated,
/// lower-cased form the server expects. Accepts `#tag`, `tag`, comma,
/// whitespace, and the Arabic comma as separators.
List<String> _parseTags(String? input, {required int max, int? maxLength}) {
  if (input == null) return const <String>[];
  final seen = <String>{};
  final result = <String>[];
  final parts = input
      .split(RegExp(r'[\s,#،]+'))
      .map((part) => part.trim())
      .where((part) => part.isNotEmpty);
  for (final part in parts) {
    final cleaned = part.startsWith('#') ? part.substring(1) : part;
    final key = cleaned.toLowerCase();
    if (maxLength != null && key.length > maxLength) continue;
    if (seen.add(key)) result.add(key);
    if (result.length >= max) break;
  }
  return result;
}

class FirebaseEditsRepository
    implements EditsRepository, AnimeEditsRepository, CharacterEditsRepository {
  FirebaseEditsRepository({
    FirebaseFirestore? firestore,
    GroupWorkerClient? workerClient,
    bool reels = false,
  }) : _firestore = firestore ?? FirebaseFirestore.instance,
       _workerClient = workerClient ?? HttpGroupWorkerClient.forFirebase(),
       _reels = reels;

  final FirebaseFirestore _firestore;
  final GroupWorkerClient _workerClient;
  final bool _reels;
  String? _activeEditId;

  String get _collection => _reels ? 'reels' : 'edits';
  String _callable(String editName) {
    if (!_reels) return editName;
    return editName.replaceFirst('Edit', 'Reel').replaceFirst('edit', 'reel');
  }

  String _returnedId(Map<dynamic, dynamic> data) {
    return (data['reelId'] ?? data['editId']) as String;
  }


  Future<Result<T>> _guard<T>(Future<T> Function() action) async {
    try {
      return Success(
        await runWithRetry(action, mapError: mapEditException),
      );
    } on Failure catch (error) {
      return FailureResult(error);
    } on Object catch (error) {
      return FailureResult(mapEditException(error));
    }
  }

  Future<Edit> _readEdit(
    String editId, {
    String? caption,
    String? animeTag,
    String? hashtags,
    String? characterTags,
  }) async {
    final snap = await _firestore.collection(_collection).doc(editId).get();
    if (!snap.exists || snap.data() == null) {
      return Edit(
        id: editId,
        creatorId: '',
        videoUrl: '',
        thumbnailUrl: '',
        caption: caption ?? '',
        animeTag: animeTag ?? '',
        hashtags: _parseTags(hashtags, max: 12, maxLength: 64),
        characterIds: _parseTags(characterTags, max: 8, maxLength: 128),
        likesCount: 0,
        commentsCount: 0,
        viewsCount: 0,
        score: 0,
        createdAt: DateTime.now(),
        status: 'processing',
      );
    }
    return _resolveEditMedia(Edit.fromMap(snap.data()!, id: editId));
  }

  Future<Edit> _resolveEditMedia(Edit edit) async {
    if (!edit.isPublished || edit.mediaBackend != 'r2') return edit;
    final resolved = await Future.wait<String>([
      resolveEditMediaUrl(edit.videoUrl),
      resolveEditMediaUrl(edit.thumbnailUrl),
    ]);
    return edit.copyWith(videoUrl: resolved[0], thumbnailUrl: resolved[1]);
  }

  @override
  Future<Result<Edit>> uploadEdit({
    required EditUploadSource source,
    required String contentType,
    required String caption,
    required String animeTag,
    String? hashtags,
    String? characterTags,
    String? audioId,
    String? fileName,
    int? sizeBytes,
    String? idempotencyKey,
    String? resumeEditId,
    String? resumeVideoPath,
    UploadStarted? onStarted,
    UploadProgress? onProgress,
  }) => _guard(() async {
    late final String path;
    late final String editId;
    final resumeId = resumeEditId?.trim();
    final resumePath = resumeVideoPath?.trim();
    if (resumeId != null &&
        resumeId.isNotEmpty &&
        resumePath != null &&
        resumePath.isNotEmpty) {
      editId = resumeId;
      path = resumePath;
      final existing = await _firestore.collection(_collection).doc(editId).get();
      if (!existing.exists || existing.data() == null) {
        throw StateError('The saved Reel upload no longer exists.');
      }
      final existingData = existing.data()!;
      if (existingData['status'] != 'uploading') {
        return _resolveEditMedia(Edit.fromMap(existingData, id: editId));
      }
      if (existingData['mediaBackend'] != 'r2') {
        throw StateError('This saved Reel uses legacy storage. Start a new upload.');
      }
    } else {
      final startPayload = <String, dynamic>{
        'caption': caption,
        'animeTag': animeTag,
      };
      // Tags are normalized client-side for a clean payload, but the server
      // re-validates and owns the stored values.
      final parsedHashtags = _parseTags(hashtags, max: 12, maxLength: 64);
      if (parsedHashtags.isNotEmpty) {
        startPayload['hashtags'] = parsedHashtags;
      }
      final parsedCharacters =
          _parseTags(characterTags, max: 8, maxLength: 128);
      if (parsedCharacters.isNotEmpty) {
        startPayload['characterIds'] = parsedCharacters;
      }
      // Sound track is chosen at publish time, not at play time. Sending it
      // here means the server validates the id against `reelAudios` before any
      // byte is uploaded, so a bad id fails fast instead of after the upload.
      final trimmedAudioId = audioId?.trim();
      if (trimmedAudioId != null && trimmedAudioId.isNotEmpty) {
        startPayload['audioId'] = trimmedAudioId;
      }
      final key = idempotencyKey;
      if (key != null) startPayload['idempotencyKey'] = key;
      final start = await _workerClient.post(
        '/callables/${_callable("startEditUpload")}',
        startPayload,
      );
      path = start['videoPath'] as String;
      editId = _returnedId(start);
      final started = await _firestore.collection(_collection).doc(editId).get();
      final startedData = started.data();
      if (startedData != null && startedData['status'] != 'uploading') {
        return _resolveEditMedia(Edit.fromMap(startedData, id: editId));
      }
    }
    onStarted?.call(editId, path);
    _activeEditId = editId;
    await uploadEditVideoToR2(
      editId: editId,
      source: source,
      // Preserve the Edit upload API's MP4-only contract.
      contentType: 'video/mp4',
      onProgress: onProgress,
    );
    onProgress?.call(1);

    // Explicit finalize — recovers when the R2 transition trigger is delayed.
    final finalized = await finalizeEditUpload(editId);
    if (finalized.isSuccess) {
      _activeEditId = null;
      return finalized.valueOrNull!;
    }
    // Upload itself succeeded; surface server state even if finalize soft-fails.
    final readBack = await _readEdit(
      editId,
      caption: caption,
      animeTag: animeTag,
      hashtags: hashtags,
      characterTags: characterTags,
    );
    _activeEditId = null;
    return readBack;
  });

  @override
  Future<Result<Edit>> finalizeEditUpload(String editId) => _guard(() async {
    await _workerClient.post('/callables/${_callable("finalizeEditUpload")}', {
      'editId': editId,
    });
    return _readEdit(editId);
  });

  @override
  Future<Result<void>> cancelUpload() async {
    final editId = _activeEditId;
    if (editId == null) return const Success<void>(null);
    await cancelEditVideoUpload();
    await _workerClient.post('/callables/${_callable("deleteEdit")}', {
      'editId': editId,
    });
    _activeEditId = null;
    return const Success<void>(null);
  }

  @override
  Stream<Result<Edit>> watchEdit(String editId) {
    return _firestore.collection(_collection).doc(editId).snapshots().asyncMap((
      snap,
    ) async {
      if (!snap.exists || snap.data() == null) {
        return const FailureResult<Edit>(NotFoundError('Reel not found.'));
      }
      return Success(await _resolveEditMedia(Edit.fromMap(snap.data()!, id: snap.id)));
    });
  }

  @override
  Future<Result<void>> retryProcessing(String editId) =>
      _call(_callable('retryEditProcessing'), {'editId': editId});

  @override
  Future<Result<EditPage>> getFeed({
    Edit? after,
    int limit = 5,
    String? audioId,
    String? animeId,
    String? characterId,
    String? hashtag,
    String? creatorId,
    FeedType feedType = FeedType.forYou,
  }) => _guard(() async {
        final normalizedHashtag = hashtag?.trim().replaceAll('#', '').toLowerCase();
        try {
          // The server owns both the scope and the ranking strategy. The
          // client only declares what it is asking for.
          final payload = <String, dynamic>{
            'limit': limit,
            'feedType': feedType.name,
            if (after != null) 'afterId': after.id,
          };
          if (audioId != null) payload['audioId'] = audioId;
          if (animeId != null) payload['animeId'] = animeId;
          if (characterId != null) payload['characterId'] = characterId;
          if (creatorId != null) payload['creatorId'] = creatorId;
          if (normalizedHashtag != null && normalizedHashtag.isNotEmpty) {
            payload['hashtag'] = normalizedHashtag;
          }
          final result = await _workerClient.post(
            '/callables/${_callable("getEditFeed")}',
            payload,
          );
          final raw = result['items'];
          if (raw is List && raw.isNotEmpty) {
            final items = raw
                .whereType<Map>()
                .map(
                  (item) => Edit.fromMap(
                    Map<String, dynamic>.from(item),
                    id: item['id'] as String? ?? '',
                  ),
                )
                .where((edit) => edit.id.isNotEmpty)
                .toList(growable: false);
            if (items.isNotEmpty) {
              final resolvedItems = await Future.wait(items.map(_resolveEditMedia));
              return EditPage(resolvedItems, hasMore: result['hasMore'] == true);
            }
          }
        } on Object {
          // Fall through to the published score query.
        }
        // Fallback: keep the server's own score ordering and apply the
        // requested scope in memory. This deliberately does NOT re-rank for
        // feedType — a client-side "trending" guess would be a lie. It also
        // avoids requiring a composite index per scope field.
        return _scopedFallbackFeed(
          limit: limit,
          after: after,
          audioId: audioId,
          animeId: animeId,
          characterId: characterId,
          hashtag: normalizedHashtag,
          creatorId: creatorId,
        );
      });

  static bool _scopeMatches(
    Edit edit, {
    String? audioId,
    String? animeId,
    String? characterId,
    String? hashtag,
    String? creatorId,
  }) {
    if (audioId != null && edit.audioId != audioId) return false;
    if (animeId != null && edit.animeId != animeId) return false;
    if (creatorId != null && edit.creatorId != creatorId) return false;
    if (characterId != null && !edit.characterIds.contains(characterId)) {
      return false;
    }
    if (hashtag != null && hashtag.isNotEmpty && !edit.hashtags.contains(hashtag)) {
      return false;
    }
    return true;
  }

  Future<EditPage> _scopedFallbackFeed({
    required int limit,
    Edit? after,
    String? audioId,
    String? animeId,
    String? characterId,
    String? hashtag,
    String? creatorId,
  }) async {
    var query = _firestore
        .collection(_collection)
        .where('status', isEqualTo: 'published')
        .where('moderationStatus', isEqualTo: 'approved')
        .orderBy('score', descending: true)
        .orderBy('createdAt', descending: true)
        .orderBy(FieldPath.documentId, descending: true);
    if (after != null) {
      query = query.startAfter([after.score, after.createdAt, after.id]);
    }
    final batchSize = limit < 5 ? limit * 2 : 10;
    final matches = <Edit>[];
    var sourceExhausted = false;
    for (var batch = 0; batch < 6 && !sourceExhausted; batch++) {
      final snapshot = await query.limit(batchSize).get();
      final docs = snapshot.docs;
      if (docs.isEmpty) {
        sourceExhausted = true;
        break;
      }
      if (docs.length < batchSize) sourceExhausted = true;
      for (final doc in docs) {
        final edit = Edit.fromMap(doc.data(), id: doc.id);
        if (_scopeMatches(
          edit,
          audioId: audioId,
          animeId: animeId,
          characterId: characterId,
          hashtag: hashtag,
          creatorId: creatorId,
        )) {
          matches.add(edit);
        }
      }
      query = query.startAfterDocument(docs.last);
    }
    final page = await Future.wait(matches.take(limit).map(_resolveEditMedia));
    // Honest paging: if we filled the page and the source still had documents
    // left to scan, there is likely more.
    final hasMore = !sourceExhausted || matches.length > limit;
    return EditPage(page, hasMore: hasMore);
  }

  @override
  Future<Result<List<Edit>>> getCreatorEdits(
    String creatorId, {
    int limit = 12,
  }) => _guard(() async {
    final snapshot = await _firestore
        .collection(_collection)
        .where('creatorId', isEqualTo: creatorId)
        .where('status', isEqualTo: 'published')
        .where('moderationStatus', isEqualTo: 'approved')
        .orderBy('createdAt', descending: true)
        .orderBy(FieldPath.documentId, descending: true)
        .limit(limit)
        .get();
    return Future.wait(snapshot.docs
        .map((doc) => _resolveEditMedia(Edit.fromMap(doc.data(), id: doc.id))));
  });

  /// Equality-only query on the stored `audioId`, so no composite index is
  /// required. Publishing state is filtered client-side.
  @override
  Future<Result<List<Edit>>> getEditsByAudio(
    String audioId, {
    int limit = 24,
  }) => _guard(() async {
    final id = audioId.trim();
    if (id.isEmpty) return const <Edit>[];
    final snapshot = await _firestore
        .collection(_collection)
        .where('audioId', isEqualTo: id)
        .limit(limit.clamp(1, 50))
        .get();
    return _publishedNewestFirst(snapshot.docs);
  });

  /// Single `array-contains` query on the stored `hashtags` array, so no
  /// composite index is required.
  @override
  Future<Result<List<Edit>>> getEditsByHashtag(
    String hashtag, {
    int limit = 24,
  }) => _guard(() async {
    final tag = hashtag.trim().replaceFirst(RegExp(r'^#+'), '');
    if (tag.isEmpty) return const <Edit>[];
    final snapshot = await _firestore
        .collection(_collection)
        .where('hashtags', arrayContains: tag)
        .limit(limit.clamp(1, 50))
        .get();
    return _publishedNewestFirst(snapshot.docs);
  });

  Future<List<Edit>> _publishedNewestFirst(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
  ) async {
    final items =
        docs
            .map((doc) => Edit.fromMap(doc.data(), id: doc.id))
            .where((edit) => edit.isPublished)
            .toList(growable: false)
          ..sort((a, b) {
            final left = a.publishedAt ?? a.createdAt;
            final right = b.publishedAt ?? b.createdAt;
            if (left == null && right == null) return 0;
            if (left == null) return 1;
            if (right == null) return -1;
            return right.compareTo(left);
          });
    return Future.wait(items.map(_resolveEditMedia));
  }

  @override
  Future<Result<List<Edit>>> getCharacterEdits(
    String characterId, {
    int limit = 12,
  }) => _guard(() async {
    final id = characterId.trim();
    if (id.isEmpty) return const <Edit>[];
    final snapshot = await _firestore
        .collection(_collection)
        .where('status', isEqualTo: 'published')
        .where('moderationStatus', isEqualTo: 'approved')
        .where('characterIds', arrayContains: id)
        .orderBy('score', descending: true)
        .orderBy('createdAt', descending: true)
        .orderBy(FieldPath.documentId, descending: true)
        .limit(limit.clamp(1, 24))
        .get();
    return Future.wait(snapshot.docs
        .map((doc) => _resolveEditMedia(Edit.fromMap(doc.data(), id: doc.id))));
  });

  @override
  Future<Result<List<Edit>>> getAnimeEdits(
    String animeId, {
    int limit = 12,
  }) => _guard(() async {
    final id = animeId.trim();
    if (id.isEmpty) return const <Edit>[];
    final snapshot = await _firestore
        .collection(_collection)
        .where('status', isEqualTo: 'published')
        .where('moderationStatus', isEqualTo: 'approved')
        .where('animeTag', isEqualTo: id)
        .orderBy('score', descending: true)
        .orderBy('createdAt', descending: true)
        .orderBy(FieldPath.documentId, descending: true)
        .limit(limit.clamp(1, 24))
        .get();
    return Future.wait(snapshot.docs
        .map((doc) => _resolveEditMedia(Edit.fromMap(doc.data(), id: doc.id))));
  });

  @override
  Future<Result<Edit>> getEdit(String editId) => _guard(() async {
    final doc = await _firestore.collection(_collection).doc(editId).get();
    if (!doc.exists || doc.data() == null) {
      throw const NotFoundError('Reel not found.');
    }
    return _resolveEditMedia(Edit.fromMap(doc.data()!, id: doc.id));
  });

  Future<Result<void>> _call(String name, Map<String, dynamic> data) =>
      _guard(() async {
        await _workerClient.post('/callables/$name', data);
      });

  @override
  Future<Result<Edit>> repostEdit(String editId) => _guard(() async {
    final result = await _workerClient.post(
      '/callables/${_callable("repostEdit")}',
      {'editId': editId},
    );
    return (await getEdit(_returnedId(result))).valueOrNull!;
  });

  @override
  Future<Result<void>> deleteEdit(String editId) =>
      _call(_callable('deleteEdit'), {'editId': editId});

  @override
  Future<Result<void>> likeEdit({required String editId, required bool like}) =>
      _call(_callable('likeEdit'), {'editId': editId, 'like': like});

  @override
  Future<Result<void>> addComment({
    required String editId,
    required String text,
    String? replyToCommentId,
    String kind = 'text',
    List<String> mentions = const <String>[],
  }) => _call(_callable('addEditComment'), {
    'editId': editId,
    'text': text,
    'kind': kind,
    if (mentions.isNotEmpty) 'mentions': mentions,
    if (replyToCommentId != null && replyToCommentId.isNotEmpty)
      'replyToCommentId': replyToCommentId,
  });

  @override
  Future<Result<void>> recordView({
    required String editId,
    required String sessionId,
    required double watchPercent,
    required double watchSeconds,
    String eventType = 'progress',
  }) => _call(_callable('recordEditView'), {
    'editId': editId,
    'sessionId': sessionId,
    'watchPercent': watchPercent,
    'watchSeconds': watchSeconds,
    'eventType': eventType,
  });

  @override
  Future<Result<void>> recordImpression({
    required String editId,
    required String sessionId,
  }) => _call(_callable('recordEditView'), {
    'editId': editId,
    'sessionId': sessionId,
    'eventType': 'impression',
    'watchPercent': 0,
    'watchSeconds': 0,
  });

  @override
  Future<Result<String>> startPlayback(String editId) => _guard(() async {
    final result = await _workerClient.post(
      '/callables/${_callable("startEditPlayback")}',
      {'editId': editId},
    );
    return result['sessionId'] as String;
  });

  @override
  Future<Result<List<EditComment>>> getComments(
    String editId, {
    EditComment? after,
    int limit = 30,
    EditCommentSort sort = EditCommentSort.newest,
  }) => _guard(() async {
    Query<Map<String, dynamic>> query = _firestore
        .collection(_collection)
        .doc(editId)
        .collection('comments')
        .orderBy(
          sort == EditCommentSort.top ? 'likesCount' : 'createdAt',
          descending: true,
        )
        .limit(limit.clamp(1, 50));
    final cursor = after;
    if (cursor != null) {
      // Both sort keys need the document id as the trailing tiebreaker --
      // see `editCommentCursor`.
      final values = editCommentCursor(cursor, sort);
      if (values != null) query = query.startAfter(values);
    }
    final snapshot = await query.get();
    return snapshot.docs
        .map((doc) => EditComment.fromMap(doc.data(), id: doc.id))
        .toList(growable: false);
  });

  @override
  Future<Result<void>> commentAction({
    required String editId,
    required String commentId,
    required String action,
  }) => _call(_callable('editCommentAction'), {
    'editId': editId,
    'commentId': commentId,
    'action': action,
  });

  @override
  Future<Result<void>> recordSignal({
    required String editId,
    required String type,
  }) => _call(_callable('recordEditSignal'), {'editId': editId, 'type': type});

  @override
  Future<Result<void>> reportEdit({
    required String editId,
    required String category,
    String? detail,
  }) => _call(_callable('reportEdit'), {
    'editId': editId,
    'category': category,
    if (detail != null && detail.isNotEmpty) 'detail': detail,
  });

  @override
  Future<Result<void>> muteReelCreator({
    required String creatorId,
    required bool mute,
  }) => _call(_callable('muteReelCreator'), {
    'creatorId': creatorId,
    'mute': mute,
  });

  @override
  Future<Result<SavedReelsPage>> listSavedReels({
    String? afterId,
    int limit = 30,
  }) => _guard(() async {
    final payload = <String, dynamic>{'limit': limit};
    if (afterId != null && afterId.isNotEmpty) payload['afterId'] = afterId;
    final data = await _workerClient.post(
      '/callables/${_callable("listSavedReels")}',
      payload,
    );
    final raw = (data['items'] as List<dynamic>? ?? const <dynamic>[]);
    final items = raw
        .whereType<Map<dynamic, dynamic>>()
        // The saved record is a snapshot taken at save time, so `editId` -- not
        // the subcollection doc id -- identifies the Reel.
        .map((entry) => Edit.fromMap(
              <String, dynamic>{...entry, 'id': entry['editId']},
              id: '${entry['editId']}',
            ))
        .where((edit) => edit.id.isNotEmpty)
        .toList(growable: false);
    final resolvedItems = await Future.wait(items.map(_resolveEditMedia));
    return SavedReelsPage(resolvedItems, hasMore: data['hasMore'] == true);
  });
}
