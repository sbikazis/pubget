import 'package:cloud_firestore/cloud_firestore.dart';

import '../../../core/api/core_read_worker_client.dart';
import '../../../core/errors/failure.dart';
import '../../../core/errors/firebase_failure_mapper.dart';
import '../../../core/errors/result.dart';
import '../models/mafia_models.dart';
import 'mafia_repository.dart';

final class FirebaseMafiaRepository implements MafiaRepository {
  FirebaseMafiaRepository({
    FirebaseFirestore? firestore,
    required CoreReadWorkerClient workerClient,
  }) : _firestore = firestore ?? FirebaseFirestore.instance,
       _workerClient = workerClient;

  final FirebaseFirestore _firestore;
  final CoreReadWorkerClient _workerClient;

  CollectionReference<Map<String, dynamic>> get _games =>
      _firestore.collection('mafia_games');

  @override
  Future<Result<String>> create({
    required String groupId,
    int minPlayers = MafiaLimits.minPlayers,
    int maxPlayers = MafiaLimits.maxPlayers,
  }) => _guard(() async {
    final data = await _workerClient.post('/callables/createMafiaGame', {
      'groupId': groupId,
      'minPlayers': minPlayers,
      'maxPlayers': maxPlayers,
    });
    return data['gameId'] as String;
  });

  @override
  Future<Result<List<MafiaGame>>> getGroupGames(
    String groupId, {
    int limit = 20,
  }) => _guard(() async {
    final snapshot = await _games
        .where('groupId', isEqualTo: groupId)
        .where(
          'status',
          whereIn: const <String>[
            'WAITING',
            'STARTING',
            'ROLE_REVEAL',
            'NIGHT',
            'DAY',
            'DISCUSSION',
            'VOTING',
            'VOTE_RESULT',
            'RESOLUTION',
          ],
        )
        .orderBy('createdAt', descending: true)
        .limit(limit.clamp(1, 50).toInt())
        .get();
    return snapshot.docs
        .map((doc) => MafiaGame.fromMap(doc.data(), id: doc.id))
        .toList(growable: false);
  });

  @override
  Future<Result<void>> join(String gameId) =>
      _call('joinMafiaGame', {'gameId': gameId});

  @override
  Future<Result<void>> start(String gameId) =>
      _call('startMafiaGame', {'gameId': gameId});

  @override
  Future<Result<void>> leave(String gameId) =>
      _call('leaveMafiaGame', {'gameId': gameId});

  @override
  Future<Result<void>> submitNightAction({
    required String gameId,
    required String targetId,
    required int nightNumber,
    String? actionId,
  }) => _call('submitMafiaAction', {
    'gameId': gameId,
    'type': 'night_action',
    'targetId': targetId,
    'actionId': actionId ?? '${DateTime.now().microsecondsSinceEpoch}-night-$targetId',
  });

  @override
  Future<Result<void>> submitVote({
    required String gameId,
    required String targetId,
    required int dayNumber,
    String? actionId,
  }) => _call('submitMafiaAction', {
    'gameId': gameId,
    'type': 'vote',
    'targetId': targetId,
    'actionId': actionId ?? '${DateTime.now().microsecondsSinceEpoch}-vote-$targetId',
  });

  @override
  Future<Result<void>> endTurn(String gameId, {String? actionId}) =>
      _call('submitMafiaAction', {
        'gameId': gameId,
        'type': 'end_turn',
        'actionId': actionId ?? '${DateTime.now().microsecondsSinceEpoch}-turn',
      });

  @override
  Future<Result<void>> submitLastWords(
    String gameId,
    String text, {
    String? actionId,
  }) => _call('submitMafiaAction', {
    'gameId': gameId,
    'type': 'last_words',
    'text': text.trim(),
    'actionId': actionId ?? '${DateTime.now().microsecondsSinceEpoch}-last-words',
  });

  @override
  Future<Result<void>> sendMafiaMessage(
    String gameId,
    String text, {
    String? actionId,
  }) => _call('submitMafiaAction', {
    'gameId': gameId,
    'type': 'mafia_message',
    'text': text.trim(),
    'actionId': actionId ?? '${DateTime.now().microsecondsSinceEpoch}-mafia-chat',
  });

  @override
  Future<Result<void>> sendChat({
    required String gameId,
    required String text,
    required MafiaPlayer self,
  }) => _call('sendMafiaChat', {'gameId': gameId, 'text': text.trim()});

  @override
  Future<Result<void>> heartbeat(String gameId) =>
      _call('heartbeatMafia', {'gameId': gameId});

  @override
  Stream<Result<MafiaGame>> watchGame(String gameId) {
    return _games
        .doc(gameId)
        .snapshots()
        .map((snapshot) {
          if (!snapshot.exists || snapshot.data() == null) {
            return const FailureResult<MafiaGame>(
              NotFoundError('This Mafia game no longer exists.'),
            );
          }
          return Success(MafiaGame.fromMap(snapshot.data()!, id: snapshot.id));
        })
        .handleError(
          (Object error) => FailureResult<MafiaGame>(_fail(error)),
        );
  }

  @override
  Stream<Result<List<MafiaPlayer>>> watchPlayers(String gameId) {
    return _games
        .doc(gameId)
        .collection('players')
        .snapshots()
        .map((snapshot) {
          return Success(
            snapshot.docs
                .map((doc) => MafiaPlayer.fromMap(doc.data(), id: doc.id))
                .toList(growable: false),
          );
        })
        .handleError(
          (Object error) => FailureResult<List<MafiaPlayer>>(_fail(error)),
        );
  }

  @override
  Stream<Result<MafiaPrivateState>> watchPrivate({
    required String gameId,
    required String userId,
  }) {
    return _games
        .doc(gameId)
        .collection('players')
        .doc(userId)
        .collection('private')
        .doc('data')
        .snapshots()
        .map((snapshot) {
          return Success(MafiaPrivateState.fromMap(snapshot.data()));
        })
        .handleError(
          (Object error) => FailureResult<MafiaPrivateState>(_fail(error)),
        );
  }

  @override
  Stream<Result<List<Map<String, dynamic>>>> watchEvents(String gameId) {
    return _games
        .doc(gameId)
        .collection('events')
        .orderBy('createdAt', descending: true)
        .limit(40)
        .snapshots()
        .map((snapshot) {
          return Success(
            snapshot.docs.map((doc) => doc.data()).toList(growable: false),
          );
        })
        .handleError(
          (Object error) =>
              FailureResult<List<Map<String, dynamic>>>(_fail(error)),
        );
  }

  @override
  Stream<Result<List<Map<String, dynamic>>>> watchChat(String gameId) {
    return _games
        .doc(gameId)
        .collection('chat')
        .orderBy('time')
        .limit(80)
        .snapshots()
        .map((snapshot) {
          return Success(
            snapshot.docs.map((doc) => doc.data()).toList(growable: false),
          );
        })
        .handleError(
          (Object error) =>
              FailureResult<List<Map<String, dynamic>>>(_fail(error)),
        );
  }

  @override
  Stream<Result<List<Map<String, dynamic>>>> watchMafiaMessages(String gameId) {
    return _games
        .doc(gameId)
        .collection('mafia_messages')
        .orderBy('createdAt')
        .limit(80)
        .snapshots()
        .map((snapshot) => Success(
              snapshot.docs.map((doc) => doc.data()).toList(growable: false),
            ))
        .handleError(
          (Object error) =>
              FailureResult<List<Map<String, dynamic>>>(_fail(error)),
        );
  }

  Future<Result<void>> _call(String name, Map<String, dynamic> data) =>
      _guard(() async {
        await _workerClient.post('/callables/$name', data);
      });

  Future<Result<T>> _guard<T>(Future<T> Function() action) async {
    try {
      return Success<T>(await action());
    } on Object catch (error) {
      return FailureResult<T>(_fail(error));
    }
  }
}

Failure _fail(Object error) {
  if (error is CoreReadWorkerException) {
    if (error.statusCode == 408) return const TimeoutError();
    if (error.statusCode == 429) return RateLimitedError(error.message);
    return switch (error.code ?? error.message) {
      'unauthenticated' || 'permission-denied' => PermissionError(error.message),
      'not-found' => NotFoundError(error.message),
      'unavailable' => UnavailableError(error.message),
      'resource-exhausted' => RateLimitedError(error.message),
      'invalid-argument' || 'failed-precondition' || 'already-exists' =>
        ValidationError(error.message),
      _ => error.statusCode >= 500
          ? UnavailableError(error.message)
          : UnknownError(error.message),
    };
  }
  return mapFirebaseFailure(error);
}
