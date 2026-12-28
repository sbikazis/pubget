import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart' hide Result;

import '../../../core/errors/failure.dart';
import '../../../core/errors/firebase_failure_mapper.dart';
import '../../../core/errors/result.dart';
import '../../../core/errors/retry.dart';
import '../models/event_models.dart';
import 'event_repository.dart';
import '../../groups/repositories/group_worker_client.dart';

final class FirebaseEventRepository implements EventRepository {
  FirebaseEventRepository({
    FirebaseFirestore? firestore,
    GroupWorkerClient? workerClient,
  }) : _firestore = firestore ?? FirebaseFirestore.instance,
       _workerClient = workerClient ?? HttpGroupWorkerClient.forFirebase();

  final FirebaseFirestore _firestore;
  final GroupWorkerClient _workerClient;

  CollectionReference<Map<String, dynamic>> get _events =>
      _firestore.collection('events');

  @override
  Future<Result<String>> saveDraft(EventDraft draft) => _guard(() async {
    final result = await _workerClient.post('/callables/saveEventDraft', draft.toCallableMap());
    return result['eventId'] as String;
  });

  @override
  Future<Result<void>> deleteDraft(String eventId) =>
      _call('deleteEventDraft', {'eventId': eventId});

  @override
  Future<Result<PubgetEvent>> publish({
    required String eventId,
    required DateTime startAt,
    required DateTime endAt,
  }) => _guard(() async {
    await _workerClient.post('/callables/publishEvent', <String, dynamic>{
      'eventId': eventId,
      'startAt': startAt.toUtc().toIso8601String(),
      'endAt': endAt.toUtc().toIso8601String(),
      'previewConfirmed': true,
    });
    final snapshot = await _events.doc(eventId).get();
    return PubgetEvent.fromMap(snapshot.data() ?? const {}, id: eventId);
  });

  @override
  Future<Result<void>> cancel(String eventId) =>
      _call('cancelEvent', {'eventId': eventId});

  @override
  Future<Result<void>> end(String eventId) =>
      _call('endEvent', {'eventId': eventId});

  @override
  Future<Result<void>> archive(String eventId) =>
      _call('archiveEvent', {'eventId': eventId});

  @override
  Future<Result<void>> join(String eventId) =>
      _call('joinEvent', {'eventId': eventId});

  @override
  Future<Result<void>> leave(String eventId) =>
      _call('leaveEvent', {'eventId': eventId});

  @override
  Future<Result<void>> submit({
    required String eventId,
    required Map<String, dynamic> responseData,
  }) => _call('submitEventResponse', {
    'eventId': eventId,
    'responseData': responseData,
  });

  @override
  Stream<Result<PubgetEvent>> watchEvent(String eventId) {
    return _events
        .doc(eventId)
        .snapshots()
        .map((snapshot) {
          if (!snapshot.exists || snapshot.data() == null) {
            return const FailureResult<PubgetEvent>(
              NotFoundError('This event no longer exists.'),
            );
          }
          return Success(
            PubgetEvent.fromMap(snapshot.data()!, id: snapshot.id),
          );
        })
        .handleError(
          (Object error) => FailureResult<PubgetEvent>(_eventFailure(error)),
        );
  }

  @override
  Future<Result<List<PubgetEvent>>> getActiveEvents({
    int limit = 20,
    PubgetEvent? after,
  }) => _guard(() async {
    var query = _events
        .where('scope', isEqualTo: 'global')
        .where('status', isEqualTo: 'ACTIVE')
        .orderBy('participantsCount', descending: true)
        .orderBy('endAt')
        .limit(limit);
    if (after != null) {
      query = query.startAfterDocument(await _events.doc(after.id).get());
    }
    final snapshot = await query.get();
    return snapshot.docs
        .map((doc) => PubgetEvent.fromMap(doc.data(), id: doc.id))
        .toList(growable: false);
  });

  @override
  Future<Result<List<PubgetEvent>>> getUpcomingEvents({int limit = 20}) =>
      _query(
        _events
            .where('scope', isEqualTo: 'global')
            .where('status', isEqualTo: 'ACTIVE')
            .where('startAt', isGreaterThan: Timestamp.now())
            .orderBy('startAt')
            .limit(limit),
      );

  @override
  Future<Result<List<PubgetEvent>>> getRecentEvents({
    int limit = 20,
    PubgetEvent? after,
  }) => _guard(() async {
    var query = _events
        .where('scope', isEqualTo: 'global')
        .where('status', isEqualTo: 'ENDED')
        .orderBy('endAt', descending: true)
        .limit(limit);
    if (after != null) {
      query = query.startAfterDocument(await _events.doc(after.id).get());
    }
    final snapshot = await query.get();
    return snapshot.docs
        .map((doc) => PubgetEvent.fromMap(doc.data(), id: doc.id))
        .toList(growable: false);
  });

  @override
  Future<Result<List<PubgetEvent>>> getGroupEvents({
    required String groupId,
    int limit = 20,
  }) => _guard(() async {
    // Multi-group visibility is membership-based (any selected group). Keep
    // the lookup on the trusted callable because Firestore rules cannot
    // safely authorize an OR query across groupId/groupIds candidates.
    final data = await _workerClient.post(
      '/callables/getGroupEvents',
      <String, dynamic>{'groupId': groupId, 'limit': limit},
    );
    final raw = data['events'];
    if (raw is! List) return const <PubgetEvent>[];
    return raw
        .whereType<Map>()
        .map((event) => PubgetEvent.fromMap(
              Map<String, dynamic>.from(event),
              id: event['id'] as String? ?? '',
            ))
        .where((event) => event.id.isNotEmpty)
        .toList(growable: false);
  });

  @override
  Future<Result<List<PubgetEvent>>> getMyEvents({
    required String userId,
    int limit = 20,
  }) => _query(
    _events
        .where('creatorId', isEqualTo: userId)
        .where('status', isNotEqualTo: 'DRAFT')
        .orderBy('status')
        .orderBy('updatedAt', descending: true)
        .limit(limit),
  );

  @override
  Future<Result<List<PubgetEvent>>> getMyDrafts({required String userId}) =>
      _query(
        _events
            .where('creatorId', isEqualTo: userId)
            .where('status', isEqualTo: 'DRAFT')
            .orderBy('updatedAt', descending: true)
            .limit(20),
      );

  @override
  Future<Result<List<PubgetEvent>>> search(String query) async {
    final normalized = query.trim().toLowerCase();
    if (normalized.isEmpty) return const Success(<PubgetEvent>[]);
    return _query(
      _events
          .where('scope', isEqualTo: 'global')
          .where('status', whereIn: <String>['ACTIVE', 'ENDED'])
          .where('searchName', isGreaterThanOrEqualTo: normalized)
          .where('searchName', isLessThanOrEqualTo: '$normalized\uf8ff')
          .limit(20),
    );
  }

  @override
  Future<Result<List<PubgetEvent>>> getEventsByAnime({
    required String animeId,
    int limit = 20,
  }) => _query(
    _events
        .where('animeIds', arrayContains: animeId)
        .where('status', whereIn: <String>['ACTIVE', 'ENDED'])
        .limit(limit),
  );

  @override
  Future<Result<EventResponse?>> getMyResponse({
    required String eventId,
    required String userId,
  }) => _guard(() async {
    final snapshot = await _events
        .doc(eventId)
        .collection('responses')
        .doc(userId)
        .get();
    final data = snapshot.data();
    if (!snapshot.exists || data == null) return null;
    return EventResponse.fromMap(data, userId: userId);
  });

  @override
  Future<Result<String?>> getMyReaction({
    required String eventId,
    required String userId,
  }) => _guard(() async {
    final snapshot = await _events
        .doc(eventId)
        .collection('reactions')
        .doc(userId)
        .get();
    if (!snapshot.exists) return null;
    final reaction = snapshot.data()?['reaction'];
    return reaction is String ? reaction : null;
  });

  @override
  Future<Result<EventCreationQuota>> getCreationQuota() => _guard(() async {
    final result = await _workerClient.post('/callables/getEventCreationQuota', <String, dynamic>{});
    return EventCreationQuota.fromMap(result);
  });

  @override
  Future<Result<void>> crosspost({
    required String eventId,
    List<String> groupIds = const <String>[],
    bool toGlobal = false,
  }) => _call('crosspostEvent', {
    'eventId': eventId,
    if (toGlobal) 'toGlobal': true,
    if (groupIds.isNotEmpty) 'groupIds': groupIds,
  });

  @override
  Future<Result<EventPreview>> preview({required String eventId}) =>
      _guard(() async {
        final result = await _workerClient.post('/callables/previewEvent', <String, dynamic>{'eventId': eventId});
        return EventPreview.fromMap(result);
      });

  @override
  Future<Result<void>> reportEvent({
    required String eventId,
    required String category,
    String detail = '',
  }) => _call('reportEvent', {
    'eventId': eventId,
    'category': category,
    if (detail.trim().isNotEmpty) 'detail': detail.trim(),
  });

  @override
  Future<Result<EventResult>> resolve({
    required String eventId,
    String? winnerOptionId,
    List<String>? winnerIds,
  }) => _guard(() async {
    final data = await _workerClient.post('/callables/resolveEvent', <String, dynamic>{
          'eventId': eventId,
          ...?winnerOptionId == null
              ? null
              : <String, dynamic>{'winnerOptionId': winnerOptionId},
          ...?winnerIds == null || winnerIds.isEmpty
              ? null
              : <String, dynamic>{'winnerIds': winnerIds},
      });
    return EventResult.fromMap(data['result'] is Map
        ? Map<String, dynamic>.from(data['result'] as Map)
        : null);
  });

  @override
  Future<Result<EventAnalytics>> getAnalytics(String eventId) =>
      _guard(() async {
        final result = await _workerClient.post('/callables/getEventAnalytics', <String, dynamic>{'eventId': eventId});
        return EventAnalytics.fromMap(result);
      });

  @override
  Future<Result<String>> addComment({
    required String eventId,
    required String text,
  }) => _guard(() async {
    final data = await _workerClient.post('/callables/addEventComment', <String, dynamic>{'eventId': eventId, 'text': text});
    return data['commentId'] as String? ?? '';
  });

  @override
  Future<Result<void>> react({
    required String eventId,
    required String reaction,
  }) => _call('reactToEvent', {
    'eventId': eventId,
    'reaction': reaction,
  });

  @override
  Stream<Result<List<EventComment>>> watchComments(String eventId) {
    return _events
        .doc(eventId)
        .collection('comments')
        .orderBy('createdAt', descending: true)
        .limit(50)
        .snapshots()
        .map(
          (snapshot) => Success<List<EventComment>>(
            snapshot.docs
                .where((doc) => doc.data()['deletedAt'] == null)
                .map(
                  (doc) => EventComment.fromMap(
                    doc.data(),
                    id: doc.id,
                  ),
                )
                .toList(growable: false),
          ),
        )
        .handleError(
          (Object error) =>
              FailureResult<List<EventComment>>(_eventFailure(error)),
        );
  }

  Future<Result<List<PubgetEvent>>> _query(Query<Map<String, dynamic>> query) =>
      _guard(() async {
        final snapshot = await query.get();
        return snapshot.docs
            .map((doc) => PubgetEvent.fromMap(doc.data(), id: doc.id))
            .toList(growable: false);
      });

  Future<Result<void>> _call(String name, Map<String, dynamic> data) =>
      _guard(() async {
        await _workerClient.post('/callables/$name', data);
      });

  Future<Result<T>> _guard<T>(Future<T> Function() action) async {
    try {
      return Success<T>(
        await runWithRetry(action, mapError: _eventFailure),
      );
    } on Object catch (error) {
      return FailureResult<T>(_eventFailure(error));
    }
  }
}

Failure _eventFailure(Object error) {
  if (error is GroupWorkerException) {
    return switch (error.statusCode) {
      401 || 403 => PermissionError(error.message),
      404 => NotFoundError(error.message),
      400 || 409 => ValidationError(error.message),
      429 => RateLimitedError(error.message),
      503 => UnavailableError(error.message),
      _ => mapFirebaseFailure(error, message: 'This event action failed.'),
    };
  }
  if (error is FirebaseFunctionsException) {
    return switch (error.code) {
      'unauthenticated' || 'permission-denied' => PermissionError(
        error.message ?? "You don't have permission.",
      ),
      'not-found' => NotFoundError(error.message ?? 'Event not found.'),
      'unavailable' => UnavailableError(
        error.message ?? 'The event service is temporarily unavailable.',
      ),
      'resource-exhausted' => RateLimitedError(
        error.message ?? 'Too many event requests. Please wait.',
      ),
      'deadline-exceeded' => TimeoutError(
        error.message ?? 'The event request timed out.',
      ),
      'already-exists' => ValidationError(
        error.message ?? 'You already submitted a response.',
      ),
      _ => mapFirebaseFailure(error, message: 'This event action failed.'),
    };
  }
  return mapFirebaseFailure(error);
}
