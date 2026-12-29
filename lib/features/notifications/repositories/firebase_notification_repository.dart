import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';

import '../../../core/api/core_read_worker_client.dart';
import '../../../core/errors/failure.dart';
import '../../../core/errors/firebase_failure_mapper.dart';
import '../../../core/errors/result.dart';
import '../models/app_notification.dart';
import '../models/unread_counts.dart';
import 'notification_repository.dart';

final class FirebaseNotificationRepository implements NotificationRepository {
  FirebaseNotificationRepository({
    required FirebaseFirestore firestore,
    required CoreReadWorkerClient workerClient,
    required FirebaseMessaging messaging,
  }) : _firestore = firestore,
       _workerClient = workerClient,
       _messaging = messaging;

  final FirebaseFirestore _firestore;
  final CoreReadWorkerClient _workerClient;
  final FirebaseMessaging _messaging;
  String? _registeredToken;
  StreamSubscription<String>? _tokenRefreshSubscription;

  CollectionReference<Map<String, dynamic>> _notifications(String uid) =>
      _firestore.collection('users').doc(uid).collection('notifications');

  @override
  Stream<Result<List<AppNotification>>> getNotifications(
    String uid, {
    int limit = 30,
  }) => _notifications(uid)
      .orderBy('createdAt', descending: true)
      .orderBy(FieldPath.documentId, descending: true)
      .limit(limit)
      .snapshots()
      .transform(
        StreamTransformer<
          QuerySnapshot<Map<String, dynamic>>,
          Result<List<AppNotification>>
        >.fromHandlers(
          handleData: (snapshot, sink) {
            sink.add(Success(
              snapshot.docs
                  .map((doc) => AppNotification.fromMap(doc.data(), id: doc.id))
                  .toList(growable: false),
            ));
          },
          handleError: (error, stackTrace, sink) {
            sink.add(FailureResult<List<AppNotification>>(_failure(error)));
          },
        ),
      );

  @override
  Future<Result<List<AppNotification>>> getOlderNotifications({
    required String uid,
    required AppNotification before,
    int limit = 30,
  }) => _guard(() async {
    final createdAt = before.createdAt;
    if (createdAt == null) return const <AppNotification>[];
    final snapshot = await _notifications(uid)
        .orderBy('createdAt', descending: true)
        .orderBy(FieldPath.documentId, descending: true)
        .startAfter(<Object>[Timestamp.fromDate(createdAt), before.id])
        .limit(limit)
        .get();
    return snapshot.docs
        .map((doc) => AppNotification.fromMap(doc.data(), id: doc.id))
        .toList(growable: false);
  });

  @override
  Stream<Result<UnreadCounts>> watchUnreadCounts(String uid) => _firestore
      .collection('users')
      .doc(uid)
      .snapshots()
      .transform(
        StreamTransformer<
          DocumentSnapshot<Map<String, dynamic>>,
          Result<UnreadCounts>
        >.fromHandlers(
          handleData: (snapshot, sink) {
            sink.add(Success(UnreadCounts(
              notifications: _count(snapshot, 'unreadNotificationsCount'),
              groups: _count(snapshot, 'unreadGroupsCount'),
              privateChats: _count(snapshot, 'unreadPrivateMessagesCount'),
              mentions: _count(snapshot, 'unreadMentionsCount'),
            )));
          },
          handleError: (error, stackTrace, sink) {
            sink.add(FailureResult<UnreadCounts>(_failure(error)));
          },
        ),
      );

  @override
  Future<Result<void>> markAsRead(String notificationId) =>
      _call('markNotificationRead', {'notificationId': notificationId});

  @override
  Future<Result<void>> markAllAsRead() =>
      _call('markAllNotificationsRead', const <String, dynamic>{});

  @override
  Future<Result<void>> deleteNotification(String notificationId) =>
      _call('deleteNotification', {'notificationId': notificationId});

  @override
  Future<Result<bool>> registerDeviceToken({
    bool requestPermission = true,
  }) => _guard(() async {
    var settings = await _messaging.getNotificationSettings();
    if (requestPermission &&
        settings.authorizationStatus != AuthorizationStatus.authorized &&
        settings.authorizationStatus != AuthorizationStatus.provisional) {
      settings = await _messaging.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );
    }
    if (settings.authorizationStatus != AuthorizationStatus.authorized &&
        settings.authorizationStatus != AuthorizationStatus.provisional) {
      return false;
    }

    final token = await _messaging.getToken();
    if (token == null || token.isEmpty) return false;
    await _registerToken(token);

    // Install exactly one refresh listener. Refresh registration is retried on
    // the next authenticated app open if the network is temporarily unavailable.
    _tokenRefreshSubscription ??= _messaging.onTokenRefresh.listen(
      (refreshedToken) {
        unawaited(_registerToken(refreshedToken).catchError((Object error) {
          debugPrint('FCM token refresh registration failed: $error');
        }));
      },
      onError: (Object error, StackTrace stackTrace) {
        debugPrint('FCM token refresh stream failed: $error');
      },
    );
    return true;
  });

  Future<void> _registerToken(String token) async {
    await _workerClient.post('/callables/registerFcmToken', {
      'token': token,
      'platform': kIsWeb ? 'web' : defaultTargetPlatform.name,
    });
    _registeredToken = token;
  }

  @override
  Future<Result<void>> unregisterDeviceToken() async {
    try {
      await _tokenRefreshSubscription?.cancel();
      _tokenRefreshSubscription = null;
      final token = await _messaging.getToken() ?? _registeredToken;
      if (token == null || token.isEmpty) return const Success(null);
      final result = await _call('unregisterFcmToken', {'token': token});
      if (result.isSuccess) _registeredToken = null;
      return result;
    } on Object catch (error) {
      return FailureResult(_failure(error));
    }
  }

  Future<Result<void>> _call(String name, Map<String, dynamic> data) =>
      _guard(() async {
        await _workerClient.post('/callables/$name', data);
      });

  Future<Result<T>> _guard<T>(Future<T> Function() action) async {
    try {
      return Success(await action());
    } on Object catch (error) {
      return FailureResult(_failure(error));
    }
  }
}

int _count(DocumentSnapshot<Map<String, dynamic>> snapshot, String field) =>
    ((snapshot.data()?[field] as num?)?.toInt() ?? 0).clamp(0, 9999);

Failure _failure(Object error) {
  if (error is FirebaseException) return mapFirebaseFailure(error);
  if (error is CoreReadWorkerException) {
    if (error.statusCode == 408) return const TimeoutError();
    if (error.statusCode == 401 || error.statusCode == 403) {
      return PermissionError(error.message);
    }
    if (error.statusCode == 429) return RateLimitedError(error.message);
    if (error.statusCode >= 500) return UnavailableError(error.message);
    return ValidationError(error.message);
  }
  return mapFirebaseFailure(error);
}
