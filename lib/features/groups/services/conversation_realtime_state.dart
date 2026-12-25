import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

/// Conversation-scoped, short-lived typing and presence signals.
final class ConversationRealtimeState {
  ConversationRealtimeState({FirebaseFirestore? firestore})
    : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  CollectionReference<Map<String, dynamic>> _collection(
    String scopeType,
    String scopeId,
    String kind,
  ) {
    if (scopeType != 'groups' && scopeType != 'privateChats') {
      throw ArgumentError.value(scopeType, 'scopeType');
    }
    if (scopeId.trim().isEmpty || scopeId.contains('/')) {
      throw ArgumentError.value(scopeId, 'scopeId');
    }
    return _firestore.collection(scopeType).doc(scopeId).collection(kind);
  }

  Stream<Set<String>> watchTyping({
    required String scopeType,
    required String scopeId,
    required String currentUserId,
  }) {
    late final StreamController<Set<String>> controller;
    StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? subscription;
    Timer? ticker;
    QuerySnapshot<Map<String, dynamic>>? latest;
    void emit() {
      final snapshot = latest;
      if (snapshot == null || controller.isClosed) return;
      final now = DateTime.now();
      controller.add(snapshot.docs
          .where((doc) {
            if (doc.id == currentUserId) return false;
            final until = doc.data()['typingUntil'];
            return until is Timestamp && until.toDate().isAfter(now);
          })
          .map((doc) => doc.id)
          .toSet());
    }

    controller = StreamController<Set<String>>(
      onListen: () {
        subscription = _collection(scopeType, scopeId, 'typing')
            .snapshots()
            .listen((snapshot) {
              latest = snapshot;
              emit();
            }, onError: controller.addError);
        ticker = Timer.periodic(const Duration(seconds: 1), (_) => emit());
      },
      onCancel: () {
        ticker?.cancel();
        unawaited(subscription?.cancel());
      },
    );
    return controller.stream;
  }

  Future<void> setTyping({
    required String scopeType,
    required String scopeId,
    required String userId,
    required bool typing,
  }) async {
    final ref = _collection(scopeType, scopeId, 'typing').doc(userId);
    if (!typing) {
      await ref.delete();
      return;
    }
    await ref.set(<String, dynamic>{
      'typingUntil': Timestamp.fromDate(
        DateTime.now().add(const Duration(seconds: 6)),
      ),
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  Stream<Map<String, bool>> watchPresence({
    required String scopeType,
    required String scopeId,
  }) {
    late final StreamController<Map<String, bool>> controller;
    StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? subscription;
    Timer? ticker;
    QuerySnapshot<Map<String, dynamic>>? latest;
    void emit() {
      final snapshot = latest;
      if (snapshot == null || controller.isClosed) return;
      final now = DateTime.now();
      controller.add(<String, bool>{
        for (final doc in snapshot.docs)
          doc.id: _isOnline(doc.data(), now),
      });
    }

    controller = StreamController<Map<String, bool>>(
      onListen: () {
        subscription = _collection(scopeType, scopeId, 'presence')
            .snapshots()
            .listen((snapshot) {
              latest = snapshot;
              emit();
            }, onError: controller.addError);
        ticker = Timer.periodic(const Duration(seconds: 15), (_) => emit());
      },
      onCancel: () {
        ticker?.cancel();
        unawaited(subscription?.cancel());
      },
    );
    return controller.stream;
  }

  static bool _isOnline(Map<String, dynamic> data, DateTime now) {
    final active = data['lastActiveAt'];
    if (data['online'] != true || active is! Timestamp) return false;
    final age = now.difference(active.toDate());
    return age >= Duration.zero && age <= const Duration(seconds: 90);
  }

  Future<void> setPresence({
    required String scopeType,
    required String scopeId,
    required String userId,
    required bool online,
  }) async {
    final ref = _collection(scopeType, scopeId, 'presence').doc(userId);
    await ref.set(<String, dynamic>{
      'online': online,
      'lastActiveAt': FieldValue.serverTimestamp(),
      if (!online) 'lastSeenAt': Timestamp.fromDate(DateTime.now()),
    }, SetOptions(merge: true));
  }

  Stream<Set<String>> watchMutedConversationIds({
    required String userId,
    required String scopeType,
  }) {
    if (scopeType != 'groups' && scopeType != 'privateChats') {
      throw ArgumentError.value(scopeType, 'scopeType');
    }
    return _firestore
        .collection('users')
        .doc(userId)
        .collection('mutedChats')
        .where('scopeType', isEqualTo: scopeType)
        .snapshots()
        .map((snapshot) => snapshot.docs
            .where((doc) {
              final data = doc.data();
              if (data['muted'] != true) return false;
              final until = data['mutedUntil'];
              return until is! Timestamp || until.toDate().isAfter(DateTime.now());
            })
            .map((doc) => doc.id)
            .toSet());
  }

  Future<void> setMuted({
    required String userId,
    required String scopeType,
    required String scopeId,
    required bool muted,
    DateTime? until,
  }) async {
    if (scopeType != 'groups' && scopeType != 'privateChats') {
      throw ArgumentError.value(scopeType, 'scopeType');
    }
    final ref = _firestore
        .collection('users')
        .doc(userId)
        .collection('mutedChats')
        .doc('${scopeType}_${scopeId}');
    if (!muted) {
      await ref.delete();
      return;
    }
    await ref.set(<String, dynamic>{
      'scopeType': scopeType,
      'scopeId': scopeId,
      'muted': true,
      'mutedUntil': until == null ? null : Timestamp.fromDate(until),
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }
}
