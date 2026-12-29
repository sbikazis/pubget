import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/errors/failure.dart';
import 'package:pubget/core/errors/result.dart';
import 'package:pubget/core/loading/loading_state.dart';
import 'package:pubget/features/notifications/models/app_notification.dart';
import 'package:pubget/features/notifications/models/unread_counts.dart';
import 'package:pubget/features/notifications/providers/notification_provider.dart';
import 'package:pubget/features/notifications/repositories/notification_repository.dart';

void main() {
  test('opening an authenticated inbox silently re-syncs an authorized FCM token', () async {
    final repository = _FakeNotificationRepository();
    final provider = NotificationProvider(repository: repository, pageSize: 2);
    addTearDown(provider.dispose);

    await provider.open('alice');

    expect(repository.tokenPermissionRequests, <bool>[false]);
  });

  test('retry re-fetches after a failed inbox load', () async {
    final repository = _FakeNotificationRepository()
      ..failure = const NetworkError('offline');
    final provider = NotificationProvider(repository: repository, pageSize: 2);
    addTearDown(provider.dispose);

    await provider.open('alice');
    expect(provider.state, LoadingState.offline);
    expect(repository.loads, 1);

    repository
      ..failure = null
      ..page = <AppNotification>[_item('n1')];
    await provider.retry();

    expect(repository.loads, 2);
    expect(provider.state, LoadingState.loaded);
    expect(provider.items.single.id, 'n1');
    expect(provider.hasMore, isFalse);
  });

  test('stream failure completes open and exposes an error state', () async {
    final repository = _FakeNotificationRepository()..emitStreamError = true;
    final provider = NotificationProvider(repository: repository, pageSize: 2);
    addTearDown(provider.dispose);

    await provider.open('alice');

    expect(provider.state, LoadingState.error);
    expect(provider.failure, isNotNull);
  });

  test('stream completion before first data does not leave loading stuck', () async {
    final repository = _FakeNotificationRepository()..closeBeforeFirstData = true;
    final provider = NotificationProvider(repository: repository, pageSize: 2);
    addTearDown(provider.dispose);

    await provider.open('alice');

    expect(provider.state, LoadingState.error);
    expect(provider.failure, isNotNull);
  });

  test('live first page replaces stale live records and preserves older pages',
      () async {
    final controller = StreamController<Result<List<AppNotification>>>();
    final repository = _FakeNotificationRepository()
      ..controller = controller
      ..older = <AppNotification>[_item('n3')];
    final provider = NotificationProvider(repository: repository, pageSize: 2);
    addTearDown(() async {
      provider.dispose();
      await controller.close();
    });

    final opening = provider.open('alice');
    controller.add(Success(<AppNotification>[_item('n1'), _item('n2')]));
    await opening;
    await provider.loadMore();
    expect(provider.items.map((item) => item.id), containsAll(<String>['n1', 'n2', 'n3']));

    controller.add(Success(<AppNotification>[_item('n4'), _item('n1')]));
    await Future<void>.delayed(Duration.zero);

    expect(provider.items.map((item) => item.id).toSet(),
        <String>{'n1', 'n3', 'n4'});
    expect(provider.state, LoadingState.loaded);
  });

  test('read and delete update visible state only after success', () async {
    final repository = _FakeNotificationRepository()
      ..page = <AppNotification>[_item('n1'), _item('n2')];
    final provider = NotificationProvider(repository: repository, pageSize: 2);
    addTearDown(provider.dispose);

    await provider.open('alice');
    final n1 = provider.items.singleWhere((item) => item.id == 'n1');
    await provider.markAsRead(n1);
    expect(provider.items.singleWhere((item) => item.id == 'n1').isUnread, isFalse);

    final n2 = provider.items.singleWhere((item) => item.id == 'n2');
    repository.deleteFailure = const NetworkError('offline');
    await provider.deleteNotification(n2);
    expect(provider.items.map((item) => item.id).toSet(), <String>{'n1', 'n2'});
    expect(provider.failure, isNotNull);

    repository.deleteFailure = null;
    await provider.deleteNotification(n2);
    expect(provider.items.map((item) => item.id), <String>['n1']);
  });

  test('unread count follows the repository stream', () async {
    final counts = StreamController<Result<UnreadCounts>>();
    final repository = _FakeNotificationRepository()..countsController = counts;
    final provider = NotificationProvider(repository: repository, pageSize: 2);
    addTearDown(() async {
      provider.dispose();
      await counts.close();
    });

    final opening = provider.open('alice');
    counts.add(const Success(UnreadCounts(
      notifications: 4, groups: 2, privateChats: 1, mentions: 1,
    )));
    await opening;
    await Future<void>.delayed(Duration.zero);

    expect(provider.unreadCount, 4);
    expect(provider.groupsUnreadCount, 2);
    expect(provider.privateUnreadCount, 1);
    expect(provider.mentionsUnreadCount, 1);

    counts.add(const Success(UnreadCounts(
      notifications: 3, groups: 1, privateChats: 1, mentions: 1,
    )));
    await Future<void>.delayed(Duration.zero);
    expect(provider.unreadCount, 3);
    expect(provider.groupsUnreadCount, 1);
  });

  test('a short last page and close reset hasMore', () async {
    final repository = _FakeNotificationRepository()
      ..page = <AppNotification>[_item('n1'), _item('n2')]
      ..older = <AppNotification>[_item('n3')];
    final provider = NotificationProvider(repository: repository, pageSize: 2);
    addTearDown(provider.dispose);

    await provider.open('alice');
    expect(provider.hasMore, isTrue);

    await provider.loadMore();
    expect(repository.olderLoads, 1);
    expect(provider.items, hasLength(3));
    expect(provider.hasMore, isFalse);

    await provider.close();
    expect(provider.hasMore, isFalse);
    expect(provider.items, isEmpty);
    expect(provider.state, LoadingState.initial);

    await provider.open('alice');
    expect(provider.hasMore, isTrue);
    expect(provider.items, hasLength(2));
  });

  test('pagination errors retain loaded notifications and can be retried',
      () async {
    final repository = _FakeNotificationRepository()
      ..page = <AppNotification>[_item('n1'), _item('n2')]
      ..olderFailure = const NetworkError('offline');
    final provider = NotificationProvider(repository: repository, pageSize: 2);
    addTearDown(provider.dispose);

    await provider.open('alice');
    await provider.loadMore();

    expect(provider.state, LoadingState.loaded);
    expect(provider.items, hasLength(2));
    expect(provider.paginationFailure, isA<NetworkError>());

    repository
      ..olderFailure = null
      ..older = <AppNotification>[_item('n3')];
    await provider.loadMore();

    expect(provider.items, hasLength(3));
    expect(provider.paginationFailure, isNull);
  });
}

AppNotification _item(String id) => AppNotification(
  id: id,
  type: 'friend_request',
  actorId: 'bob',
  targetId: 'alice',
  action: 'sent a friend request',
  destination: '/friend-requests',
  metadata: const <String, dynamic>{},
  createdAt: DateTime(2026, 1, 1, 12, id.hashCode % 24),
  readAt: null,
  groupKey: null,
);

final class _FakeNotificationRepository implements NotificationRepository {
  int loads = 0;
  int olderLoads = 0;
  final List<bool> tokenPermissionRequests = <bool>[];
  final List<String> deletedIds = <String>[];
  Failure? failure;
  Failure? deleteFailure;
  Failure? olderFailure;
  bool emitStreamError = false;
  bool closeBeforeFirstData = false;
  StreamController<Result<List<AppNotification>>>? controller;
  StreamController<Result<UnreadCounts>>? countsController;
  List<AppNotification> page = const <AppNotification>[];
  List<AppNotification> older = const <AppNotification>[];
  UnreadCounts counts = const UnreadCounts(
    notifications: 0,
    groups: 0,
    privateChats: 0,
    mentions: 0,
  );

  @override
  Stream<Result<List<AppNotification>>> getNotifications(
    String uid, {
    int limit = 30,
  }) {
    loads++;
    if (controller != null) return controller!.stream;
    if (emitStreamError) {
      return Stream<Result<List<AppNotification>>>.error(
        StateError('stream failed'),
      );
    }
    if (closeBeforeFirstData) return const Stream.empty();
    final error = failure;
    if (error != null) return Stream.value(FailureResult(error));
    return Stream.value(Success(page.take(limit).toList(growable: false)));
  }

  @override
  Future<Result<List<AppNotification>>> getOlderNotifications({
    required String uid,
    required AppNotification before,
    int limit = 30,
  }) async {
    olderLoads++;
    final error = olderFailure ?? failure;
    if (error != null) return FailureResult(error);
    return Success(older.take(limit).toList(growable: false));
  }

  @override
  Stream<Result<UnreadCounts>> watchUnreadCounts(String uid) =>
      countsController?.stream ?? Stream.value(Success(counts));

  @override
  Future<Result<void>> markAsRead(String notificationId) async =>
      const Success<void>(null);

  @override
  Future<Result<void>> markAllAsRead() async => const Success<void>(null);

  @override
  Future<Result<void>> deleteNotification(String notificationId) async {
    deletedIds.add(notificationId);
    final error = deleteFailure;
    if (error != null) return FailureResult(error);
    return const Success<void>(null);
  }

  @override
  Future<Result<bool>> registerDeviceToken({bool requestPermission = true}) async {
    tokenPermissionRequests.add(requestPermission);
    return const Success(true);
  }

  @override
  Future<Result<void>> unregisterDeviceToken() async =>
      const Success<void>(null);
}
