import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/features/groups/models/chat_models.dart';
import 'package:pubget/features/groups/services/pending_chat_outbox.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('concurrent upserts preserve every pending message', () async {
    final outbox = PendingChatOutbox();
    await Future.wait(<Future<void>>[
      outbox.upsert('group-a', _pending('message-a', 'first')),
      outbox.upsert('group-a', _pending('message-b', 'second')),
      outbox.upsert('group-a', _pending('message-c', 'third')),
    ]);

    final restored = await outbox.load('group-a');
    expect(
      restored.map((message) => message.id).toSet(),
      <String>{'message-a', 'message-b', 'message-c'},
    );
  });

  test('a confirmed send removal cannot be overwritten by an earlier upsert', () async {
    final outbox = PendingChatOutbox();
    final persist = outbox.upsert('group-a', _pending('message-a', 'sent'));
    final confirm = outbox.remove('group-a', 'message-a');

    await Future.wait(<Future<void>>[persist, confirm]);

    expect(await outbox.load('group-a'), isEmpty);
  });

  test('operations in different groups do not share outbox entries', () async {
    final outbox = PendingChatOutbox();
    await Future.wait(<Future<void>>[
      outbox.upsert('group-a', _pending('same-id', 'group A')),
      outbox.upsert('group-b', _pending('same-id', 'group B')),
    ]);

    expect((await outbox.load('group-a')).single.text, 'group A');
    expect((await outbox.load('group-b')).single.text, 'group B');
  });
}

ChatMessage _pending(String id, String text) => ChatMessage.optimistic(
  id: id,
  senderId: 'alice',
  senderName: 'Alice',
  senderAvatar: '',
  senderRole: 'member',
  type: ChatMessageType.text,
  text: text,
);
