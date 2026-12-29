import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:pubget/core/errors/failure.dart';
import 'package:pubget/core/errors/result.dart';
import 'package:pubget/core/l10n/app_strings.dart';
import 'package:pubget/core/loading/loading_state.dart';
import 'package:pubget/features/notifications/l10n/notification_copy.dart';
import 'package:pubget/features/notifications/models/app_notification.dart';
import 'package:pubget/features/notifications/models/unread_counts.dart';
import 'package:pubget/features/notifications/providers/notification_provider.dart';
import 'package:pubget/features/notifications/repositories/notification_repository.dart';
import 'package:pubget/features/notifications/screens/notification_inbox_page.dart';

void main() {
  testWidgets('empty inbox renders the real empty state', (tester) async {
    final provider = NotificationProvider(
      repository: const _GroupedRepository(<AppNotification>[]),
    );
    addTearDown(provider.dispose);
    await provider.open('alice');

    await tester.pumpWidget(
      MaterialApp(
        home: ChangeNotifierProvider<NotificationProvider>.value(
          value: provider,
          child: const NotificationInboxPage(),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('No notifications'), findsOneWidget);
    expect(find.text('Important activity will appear here.'), findsOneWidget);
  });

  testWidgets('failed inbox renders an actionable error, not sample content',
      (tester) async {
    final provider = NotificationProvider(
      repository: _FailingGroupedRepository(),
    );
    addTearDown(provider.dispose);
    await provider.open('alice');

    await tester.pumpWidget(
      MaterialApp(
        home: ChangeNotifierProvider<NotificationProvider>.value(
          value: provider,
          child: const NotificationInboxPage(),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Notifications could not load.'), findsOneWidget);
    expect(find.byKey(const Key('notification-inbox-retry')), findsOneWidget);
    expect(find.text('No notifications'), findsNothing);
  });

  test('group fields survive the Firestore map round trip', () {
    final notification = AppNotification.fromMap(
      <String, dynamic>{
        'type': 'kirari_like',
        'groupKey': 'kirari_likes_reel',
        'groupCount': 3,
        'actorIds': <String>['a1', 'a2', 'a3'],
        'lastActorId': 'a3',
        'action': 'liked',
        'destination': '/kirari/reel',
      },
      id: 'n1',
    );
    expect(notification.isGrouped, isTrue);
    expect(notification.groupCount, 3);
    expect(notification.actorIds, <String>['a1', 'a2', 'a3']);
    expect(notification.lastActorId, 'a3');
  });

  test('grouped copy is bilingual and plural-aware', () {
    expect(NotificationCopy(AppStrings.english).groupedLikes(3), '3 users liked your video');
    expect(NotificationCopy(AppStrings.arabic).groupedLikes(3), 'أعجب 3 مستخدمين بفيديوك');
    expect(NotificationCopy(AppStrings.arabic).groupedLikes(1), 'أعجب شخص بفيديوك');
  });

  testWidgets('the inbox renders one grouped tile with its count', (tester) async {
    final grouped = AppNotification.fromMap(
      <String, dynamic>{
        'type': 'kirari_like',
        'groupKey': 'kirari_likes_reel',
        'groupCount': 3,
        'actorIds': <String>['a1', 'a2', 'a3'],
        'lastActorId': 'a3',
        'action': 'liked',
        'destination': '/kirari/reel',
        'createdAt': DateTime(2026, 1, 1),
      },
      id: 'n1',
    );
    final provider = NotificationProvider(
      repository: _GroupedRepository(<AppNotification>[grouped]),
    );
    addTearDown(provider.dispose);
    await provider.open('alice');
    expect(provider.state, LoadingState.loaded);

    await tester.pumpWidget(
      MaterialApp(
        home: ChangeNotifierProvider<NotificationProvider>.value(
          value: provider,
          child: const NotificationInboxPage(),
        ),
      ),
    );
    // A finite pump avoids waiting on any ambient loading animation.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Notifications'), findsOneWidget);
    expect(find.text('3 users liked your video'), findsOneWidget);
    expect(find.text('×3'), findsOneWidget);
  });
}

final class _GroupedRepository implements NotificationRepository {
  const _GroupedRepository(this.items);

  final List<AppNotification> items;

  @override
  Stream<Result<List<AppNotification>>> getNotifications(String uid, {int limit = 30}) =>
      Stream.value(Success(items));

  @override
  Future<Result<List<AppNotification>>> getOlderNotifications({
    required String uid,
    required AppNotification before,
    int limit = 30,
  }) async => const Success(<AppNotification>[]);

  @override
  Stream<Result<UnreadCounts>> watchUnreadCounts(String uid) => Stream.value(
    const Success(UnreadCounts(notifications: 1, groups: 0, privateChats: 0, mentions: 0)),
  );

  @override
  Future<Result<void>> markAsRead(String notificationId) async => const Success<void>(null);

  @override
  Future<Result<void>> markAllAsRead() async => const Success<void>(null);

  @override
  Future<Result<void>> deleteNotification(String notificationId) async =>
      const Success<void>(null);

  @override
  Future<Result<bool>> registerDeviceToken({bool requestPermission = true}) async => const Success(true);

  @override
  Future<Result<void>> unregisterDeviceToken() async => const Success<void>(null);
}


final class _FailingGroupedRepository implements NotificationRepository {
  @override
  Stream<Result<List<AppNotification>>> getNotifications(
    String uid, {int limit = 30}
  ) => Stream.value(const FailureResult(UnknownError('backend unavailable')));

  @override
  Future<Result<List<AppNotification>>> getOlderNotifications({
    required String uid,
    required AppNotification before,
    int limit = 30,
  }) async => const Success(<AppNotification>[]);

  @override
  Stream<Result<UnreadCounts>> watchUnreadCounts(String uid) =>
      Stream.value(const Success(UnreadCounts(
        notifications: 0, groups: 0, privateChats: 0, mentions: 0,
      )));

  @override
  Future<Result<void>> markAsRead(String notificationId) async =>
      const Success<void>(null);

  @override
  Future<Result<void>> markAllAsRead() async => const Success<void>(null);

  @override
  Future<Result<void>> deleteNotification(String notificationId) async =>
      const Success<void>(null);

  @override
  Future<Result<bool>> registerDeviceToken({bool requestPermission = true}) async => const Success(true);

  @override
  Future<Result<void>> unregisterDeviceToken() async =>
      const Success<void>(null);
}
