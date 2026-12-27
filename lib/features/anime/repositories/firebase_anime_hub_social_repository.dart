import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart' hide Result;
import 'package:firebase_auth/firebase_auth.dart';

import '../../../core/errors/failure.dart';
import '../../../core/errors/firebase_failure_mapper.dart';
import '../../../core/errors/result.dart';
import '../../../core/errors/retry.dart';
import '../models/anime_list_models.dart';
import '../models/anime_rating_models.dart';
import 'anime_hub_social_repository.dart';
import '../../groups/repositories/group_worker_client.dart';

final class FirebaseAnimeHubSocialRepository
    implements AnimeHubSocialRepository {
  FirebaseAnimeHubSocialRepository({
    FirebaseFirestore? firestore,
    GroupWorkerClient? workerClient,
  }) : _firestore = firestore ?? FirebaseFirestore.instance,
       _workerClient = workerClient ?? HttpGroupWorkerClient.forFirebase();

  final FirebaseFirestore _firestore;
  final GroupWorkerClient _workerClient;

  @override
  Future<Result<AnimeCommunityStats?>> getAnimeStats(String animeId) =>
      _guard(() async {
        final snap = await _firestore
            .collection('anime_stats')
            .doc(animeId)
            .get();
        if (!snap.exists || snap.data() == null) return null;
        return AnimeCommunityStats.fromMap(snap.data()!, id: snap.id);
      });

  @override
  Future<Result<AnimeReview?>> getMyRating(String animeId) => _guard(() async {
    final uid = _uid;
    if (uid == null) return null;
    final snap = await _firestore
        .collection('users')
        .doc(uid)
        .collection('anime_ratings')
        .doc(animeId)
        .get();
    if (!snap.exists || snap.data() == null) return null;
    return AnimeReview.fromMap(snap.data()!, id: uid);
  });

  @override
  Future<Result<List<AnimeReview>>> listReviews(
    String animeId, {
    int limit = 30,
  }) => _guard(() async {
    final snap = await _firestore
        .collection('anime_stats')
        .doc(animeId)
        .collection('reviews')
        .orderBy('updatedAt', descending: true)
        .limit(limit)
        .get();
    return snap.docs
        .map((doc) => AnimeReview.fromMap(doc.data(), id: doc.id))
        .toList(growable: false);
  });

  @override
  Future<Result<AnimeReview>> upsertRating({
    required String animeId,
    required AnimeCriteriaScores criteria,
    String title = '',
    String? imageUrl,
    String comment = '',
  }) => _guard(() async {
    final data = await _workerClient.post('/callables/upsertAnimeRating', <String, dynamic>{
          'animeId': animeId,
          'criteria': criteria.toMap(),
          'title': title,
          'imageUrl': ?imageUrl,
          'comment': comment,
        });
    return AnimeReview(
      animeId: data['animeId'] as String? ?? animeId,
      userId: _uid ?? '',
      criteria: AnimeCriteriaScores.fromMap(
        data['criteria'] is Map
            ? Map<String, dynamic>.from(data['criteria'] as Map)
            : criteria.toMap(),
      ),
      overall: (data['overall'] as num?)?.toDouble() ?? criteria.overall,
      comment: data['comment'] as String? ?? comment,
      title: title,
      imageUrl: imageUrl,
    );
  });

  @override
  Future<Result<void>> deleteRating(String animeId) => _guard(() async {
    await _workerClient.post('/callables/deleteAnimeRating', <String, dynamic>{'animeId': animeId});
  });

  @override
  Future<Result<void>> reportReview({
    required String animeId,
    required String targetUserId,
    required String reason,
    String details = '',
  }) => _guard(() async {
    await _workerClient.post('/callables/reportAnimeReview', <String, dynamic>{
      'animeId': animeId,
      'targetUserId': targetUserId,
      'reason': reason,
      'details': details,
    });
  });

  @override
  Future<Result<void>> reportAnime({
    required String animeId,
    required String reason,
    String details = '',
  }) => _guard(() async {
    await _workerClient.post('/callables/reportAnime', <String, dynamic>{
      'animeId': animeId,
      'category': reason,
      'detail': details,
    });
  });

  @override
  Future<Result<List<AnimeCommunityStats>>> listTopRated({int limit = 40}) =>
      _guard(() async {
        final snap = await _firestore
            .collection('anime_stats')
            .orderBy('averageScore', descending: true)
            .orderBy('ratingCount', descending: true)
            .limit(limit)
            .get();
        return snap.docs
            .map((doc) => AnimeCommunityStats.fromMap(doc.data(), id: doc.id))
            .where((item) => item.ratingCount > 0)
            .toList(growable: false);
      });

  @override
  Future<Result<List<AnimeCommunityStats>>> listMostListed({int limit = 40}) =>
      _guard(() async {
        final snap = await _firestore
            .collection('anime_stats')
            .orderBy('listedCount', descending: true)
            .limit(limit)
            .get();
        return snap.docs
            .map((doc) => AnimeCommunityStats.fromMap(doc.data(), id: doc.id))
            .where((item) => item.listedCount > 0)
            .toList(growable: false);
      });

  @override
  Future<Result<List<AnimeCommunityStats>>> getAnimeCommunityStats(
    List<String> animeIds,
  ) => _guard(() async {
    final ids = {
      for (final raw in animeIds)
        if (raw.trim().isNotEmpty) raw.trim(),
    }.toList(growable: false);
    if (ids.isEmpty) return const <AnimeCommunityStats>[];
    final data = await _workerClient.post('/callables/getAnimeCommunityStats', <String, dynamic>{'animeIds': ids});
    final raw = data['stats'] as Map? ?? const <String, dynamic>{};
    return <AnimeCommunityStats>[
      for (final entry in raw.entries)
        AnimeCommunityStats.fromMap(
          Map<String, dynamic>.from(entry.value as Map),
          id: entry.key,
        ),
    ];
  });

  @override
  Future<Result<List<CharacterCommunityStats>>> listPopularCharacters({
    int limit = 40,
  }) => _guard(() async {
    final snap = await _firestore
        .collection('character_stats')
        .orderBy('favoritesCount', descending: true)
        .limit(limit)
        .get();
    return snap.docs
        .map((doc) => CharacterCommunityStats.fromMap(doc.data(), id: doc.id))
        .where((item) => item.favoritesCount > 0)
        .toList(growable: false);
  });

  @override
  Future<Result<CharacterCommunityStats?>> getCharacterStats(
    String characterId,
  ) => _guard(() async {
    final snap = await _firestore
        .collection('character_stats')
        .doc(characterId)
        .get();
    if (!snap.exists || snap.data() == null) return null;
    return CharacterCommunityStats.fromMap(snap.data()!, id: snap.id);
  });

  @override
  Future<Result<List<AnimeReview>>> listUserRatings(String userId) =>
      _guard(() async {
        final snap = await _firestore
            .collection('users')
            .doc(userId)
            .collection('anime_ratings')
            .get();
        final items = snap.docs
            .map((doc) => AnimeReview.fromMap(doc.data(), id: userId))
            .toList(growable: false);
        items.sort((a, b) => b.overall.compareTo(a.overall));
        return items;
      });

  @override
  Future<Result<List<AnimeListEntry>>> listUserAnimeList(String userId) =>
      _guard(() async {
        final snap = await _firestore
            .collection('users')
            .doc(userId)
            .collection('anime_lists')
            .get();
        return snap.docs
            .map((doc) => AnimeListEntry.fromMap(doc.data(), id: doc.id))
            .toList(growable: false);
      });

  @override
  Future<Result<List<AnimeCustomList>>> listUserCustomAnimeLists(
    String userId,
  ) => _guard(() async {
    final data = await _workerClient.post('/callables/getCustomAnimeLists', <String, dynamic>{'userId': userId});
    final raw = data['items'] as List<Object?>? ?? const <Object?>[];
    return raw
        .whereType<Map>()
        .map(
          (item) => AnimeCustomList.fromMap(Map<String, dynamic>.from(item)),
        )
        .toList(growable: false);
  });

  @override
  Future<Result<List<CharacterFavorite>>> listUserCharacterFavorites(
    String userId,
  ) => _guard(() async {
    final snap = await _firestore
        .collection('users')
        .doc(userId)
        .collection('character_favorites')
        .limit(80)
        .get();
    return snap.docs
        .map((doc) => CharacterFavorite.fromMap(doc.data(), id: doc.id))
        .toList(growable: false);
  });

  @override
  Future<Result<List<CharacterDiscussion>>> listCharacterDiscussions(
    String characterId, {
    int limit = 30,
  }) => _guard(() async {
    final snap = await _firestore
        .collection('character_discussions')
        .doc(characterId)
        .collection('posts')
        .orderBy('createdAt', descending: true)
        .limit(limit)
        .get();
    return snap.docs
        .map(
          (doc) =>
              CharacterDiscussion.fromMap(_withDate(doc.data()), id: doc.id),
        )
        .toList(growable: false);
  });

  @override
  Future<Result<CharacterDiscussion>> postCharacterDiscussion({
    required String characterId,
    required String text,
  }) => _guard(() async {
    final data = await _workerClient.post('/callables/postCharacterDiscussion', <String, dynamic>{'characterId': characterId, 'text': text});
    return CharacterDiscussion(
      id: data['id'] as String? ?? '',
      characterId: data['characterId'] as String? ?? characterId,
      userId: data['userId'] as String? ?? _uid ?? '',
      username: data['username'] as String? ?? '',
      text: data['text'] as String? ?? text,
      createdAt: DateTime.now(),
    );
  });

  @override
  Future<Result<void>> deleteCharacterDiscussion({
    required String characterId,
    required String postId,
  }) => _guard(() async {
    await _workerClient.post('/callables/deleteCharacterDiscussion', <String, dynamic>{'characterId': characterId, 'postId': postId});
  });

  Map<String, dynamic> _withDate(Map<String, dynamic> data) {
    final raw = data['createdAt'];
    if (raw is Timestamp) {
      return <String, dynamic>{...data, 'createdAt': raw.toDate()};
    }
    return data;
  }

  String? get _uid => FirebaseAuth.instance.currentUser?.uid;

  Future<Result<T>> _guard<T>(Future<T> Function() action) async {
    try {
      return Success(
        await runWithRetry(action, mapError: _fail),
      );
    } on Object catch (error) {
      return FailureResult(_fail(error));
    }
  }
}

Failure _fail(Object error) {
  if (error is GroupWorkerException) {
    return switch (error.statusCode) {
      401 || 403 => PermissionError(error.message),
      404 => NotFoundError(error.message),
      400 || 409 => ValidationError(error.message),
      429 => RateLimitedError(error.message),
      503 => UnavailableError(error.message),
      _ => mapFirebaseFailure(error, message: 'This community action failed.'),
    };
  }
  if (error is FirebaseFunctionsException) {
    return switch (error.code) {
      'unauthenticated' || 'permission-denied' => PermissionError(
        error.message ?? 'Anime ratings require a signed-in account.',
      ),
      'resource-exhausted' => CooldownActiveError(
        error.message ?? 'Please wait before rating again.',
      ),
      'unavailable' => const UnavailableError('The Anime Hub service is temporarily unavailable.'),
      'deadline-exceeded' => const TimeoutError('The Anime Hub request timed out.'),
      'invalid-argument' => ValidationError(
        error.message ?? 'That rating is not valid.',
      ),
      _ => mapFirebaseFailure(error, message: 'Anime rating update failed.'),
    };
  }
  return mapFirebaseFailure(error, message: 'Anime rating update failed.');
}
