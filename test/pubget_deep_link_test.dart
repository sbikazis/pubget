import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/links/pubget_deep_link.dart';
import 'package:pubget/features/notifications/models/app_notification.dart';

void main() {
  group('PubgetDeepLink notification destination validation', () {
    test('resolves supported group, private chat and profile destinations', () {
      expect(
        PubgetDeepLink.parse(
          '/group-chat?groupId=g-1',
          notificationType: 'group_message',
        )?.path,
        '/group-chat?groupId=g-1',
      );
      expect(
        PubgetDeepLink.parse(
          '/private-chat?chatId=c-1',
          notificationType: 'private_message',
        )?.path,
        '/private-chat?chatId=c-1',
      );
      expect(
        PubgetDeepLink.parse(
          '/profile?uid=u-1',
          notificationType: 'friend_accepted',
        )?.path,
        '/profile?uid=u-1',
      );
    });

    test('game invites resolve to both supported game domains', () {
      expect(
        PubgetDeepLink.parse(
          '/game/game-1',
          notificationType: 'game_invite',
        )?.path,
        '/game/game-1',
      );
      expect(
        PubgetDeepLink.parse(
          '/mafia/game-1',
          notificationType: 'game_invite',
        )?.path,
        '/mafia/game-1',
      );
    });

    test('missing legacy destinations do not default to Home', () {
      final item = AppNotification.fromMap(
        <String, dynamic>{'type': 'unknown'},
        id: 'legacy-1',
      );
      expect(item.destination, isEmpty);
      expect(PubgetDeepLink.parse(item.destination), isNull);
    });

    test('rejects known notification types routed to the wrong domain', () {
      expect(
        PubgetDeepLink.parse(
          '/private-chat?chatId=c-1',
          notificationType: 'group_message',
        ),
        isNull,
      );
      expect(
        PubgetDeepLink.parse(
          '/home',
          notificationType: 'kirari_like',
        ),
        isNull,
      );
    });

    test('rejects unknown routes, external hosts and malformed entity ids', () {
      expect(PubgetDeepLink.parse('/not-a-route'), isNull);
      expect(PubgetDeepLink.parse('https://evil.example/group/g-1'), isNull);
      expect(PubgetDeepLink.parse('/group-chat?groupId='), isNull);
      expect(PubgetDeepLink.parse('/group-chat?groupId=a&groupId=b'), isNull);
      expect(PubgetDeepLink.parse('/event/'), isNull);
    });

    test('supports canonical host links and preserves auth-gated targets', () {
      expect(
        PubgetDeepLink.parse(
          'https://pubget-aaf27.web.app/group/g-1',
          notificationType: 'request_accepted',
        )?.path,
        '/group/g-1',
      );
      expect(
        PubgetDeepLink.parse(
          '/edits?highlight=edit-1',
          notificationType: 'edit_published',
        )?.path,
        '/reel/edit-1',
      );
    });

    test('resolves Fan Work, Anime and Kirari entity destinations', () {
      expect(
        PubgetDeepLink.parse(
          '/fan-work/work-1',
          notificationType: 'fan_work_liked',
        )?.path,
        '/fan-work/work-1',
      );
      expect(
        PubgetDeepLink.parse('/anime/character/char-1')?.path,
        '/anime/character/char-1',
      );
      expect(
        PubgetDeepLink.parse('/kirari/reel/reel-1')?.path,
        '/kirari/reel/reel-1',
      );
      expect(
        PubgetDeepLink.parse(
          '/event/event-1',
          notificationType: 'event_result_available',
        )?.path,
        '/event/event-1',
      );
    });

    test('rejects unsafe uri components and accepts supported static routes', () {
      expect(PubgetDeepLink.parse('/groups#fragment'), isNull);
      expect(PubgetDeepLink.parse('https://user@pubget-aaf27.web.app/groups'), isNull);
      expect(
        PubgetDeepLink.parse(
          '/groups',
          notificationType: 'group_disbanded',
        )?.path,
        '/groups',
      );
    });
  });
}
