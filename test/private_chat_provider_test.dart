import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/errors/failure.dart';
import 'package:pubget/core/errors/result.dart';
import 'package:pubget/core/loading/loading_state.dart';
import 'package:pubget/core/network/network_service.dart';
import 'package:pubget/features/groups/models/chat_models.dart';
import 'package:pubget/features/private_chat/models/private_chat_models.dart';
import 'package:pubget/features/private_chat/providers/private_chat_list_provider.dart';
import 'package:pubget/features/private_chat/providers/private_chat_provider.dart';
import 'package:pubget/features/private_chat/repositories/private_chat_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });
  test(
    'optimistic private message remains pending until server confirmation',
    () async {
      final repository = _FakePrivateChatRepository();
      final provider = PrivateChatProvider(repository: repository);
      addTearDown(provider.dispose);
      await provider.open(chatId: 'c1', currentUserId: 'alice');

      final operation = provider.sendText(
        chatId: 'c1',
        senderId: 'alice',
        senderName: 'Alice',
        senderAvatar: '',
        text: 'Hello',
      );

      expect(provider.messages.single.sendState, ChatSendState.pending);
      final pending = provider.messages.single;
      repository.completeNext(Success(_serverMessage(pending.id)));
      await operation;

      expect(provider.messages.single.sendState, ChatSendState.sent);
      expect(provider.messages.single.isOptimistic, isFalse);
    },
  );

  test('reply target is attached once and cleared after private send', () async {
    final repository = _FakePrivateChatRepository();
    final provider = PrivateChatProvider(repository: repository);
    addTearDown(provider.dispose);
    await provider.open(chatId: 'c1', currentUserId: 'alice');
    final target = _serverMessage('target');
    repository.stream.add(Success(<ChatMessage>[target]));
    await pumpEventQueue();
    provider.setReplyTarget(provider.messages.single);

    final send = provider.sendText(
      chatId: 'c1',
      senderId: 'alice',
      senderName: 'Alice',
      senderAvatar: '',
      text: 'reply',
    );
    expect(provider.replyTarget, isNull);
    final pending = provider.messages.last;
    expect(pending.replyToMessageId, 'target');
    repository.completeNext(
      Success(_serverMessage(pending.id)),
    );
    await send;
  });

  test('completion from an old chat cannot mutate the newly opened chat',
      () async {
    final repository = _FakePrivateChatRepository();
    final provider = PrivateChatProvider(repository: repository);
    addTearDown(provider.dispose);
    await provider.open(chatId: 'a', currentUserId: 'alice');
    final send = provider.sendText(
      chatId: 'a',
      senderId: 'alice',
      senderName: 'Alice',
      senderAvatar: '',
      text: 'old chat',
    );
    await provider.open(chatId: 'b', currentUserId: 'alice');
    repository.completeNext(Success(_serverMessage('old')));
    await send;
    expect(provider.chatId, 'b');
    expect(provider.messages, isEmpty);
  });

  test('late private callable response cannot replace stream timestamp', () async {
    final repository = _FakePrivateChatRepository();
    final provider = PrivateChatProvider(repository: repository);
    addTearDown(provider.dispose);
    await provider.open(chatId: 'c1', currentUserId: 'alice');

    final send = provider.sendText(
      chatId: 'c1',
      senderId: 'alice',
      senderName: 'Alice',
      senderAvatar: '',
      text: 'stream first',
    );
    final id = provider.messages.single.id;
    final streamTime = DateTime(2026, 1, 2);
    repository.stream.add(Success(<ChatMessage>[
      _serverMessageAt(id, streamTime),
    ]));
    await pumpEventQueue();
    repository.completeNext(Success(
      _serverMessageAt(id, DateTime(2026, 1, 1)),
    ));
    await send;

    expect(provider.messages.single.createdAt, streamTime);
  });

  test('direct callable success uses the committed server timestamp', () async {
    final repository = _FakePrivateChatRepository();
    final provider = PrivateChatProvider(repository: repository);
    addTearDown(provider.dispose);
    await provider.open(chatId: 'c1', currentUserId: 'alice');
    final send = provider.sendText(
      chatId: 'c1',
      senderId: 'alice',
      senderName: 'Alice',
      senderAvatar: '',
      text: 'keep timestamp',
    );
    final id = provider.messages.single.id;
    final committedAt = DateTime(2026, 1, 1);
    repository.completeNext(Success(_serverMessageAt(id, committedAt)));
    await send;
    expect(provider.messages.single.createdAt, committedAt);
  });

  test('stale receipt completion cannot drain receipts into a new chat',
      () async {
    final repository = _FakePrivateChatRepository()..holdReceipts = true;
    final provider = PrivateChatProvider(repository: repository);
    addTearDown(provider.dispose);
    await provider.open(chatId: 'a', currentUserId: 'alice');
    repository.stream.add(Success(<ChatMessage>[_serverMessage('a-receipt')]));
    await pumpEventQueue();
    await provider.open(chatId: 'b', currentUserId: 'alice');
    repository.stream.add(Success(<ChatMessage>[_serverMessage('b-receipt')]));
    await pumpEventQueue();
    expect(repository.receiptChatIds, orderedEquals(<String>['a', 'b']));
    repository.completeNextReceipt();
    await pumpEventQueue();
    expect(repository.receiptChatIds, orderedEquals(<String>['a', 'b']));
    repository.completeNextReceipt();
  });

  test('leave cannot clear state belonging to a newer open session', () async {
    final repository = _FakePrivateChatRepository()..delayCancel = true;
    final provider = PrivateChatProvider(repository: repository);
    addTearDown(provider.dispose);
    await provider.open(chatId: 'a', currentUserId: 'alice');
    final leaving = provider.leaveChat();
    final opening = provider.open(chatId: 'b', currentUserId: 'alice');
    repository.cancelGate.complete();
    await Future.wait(<Future<void>>[leaving, opening]);
    expect(provider.chatId, 'b');
    repository.stream.add(Success(<ChatMessage>[_serverMessage('b')]));
    await pumpEventQueue();
    expect(provider.messages.single.id, 'b');
  });

  test('stale delivered completion cannot contaminate overlapping B IDs',
      () async {
    final repository = _FakePrivateChatRepository()..holdReceipts = true;
    final provider = PrivateChatProvider(repository: repository);
    addTearDown(provider.dispose);
    await provider.open(chatId: 'a', currentUserId: 'alice');
    repository.stream.add(Success(<ChatMessage>[_serverMessage('same')]));
    await pumpEventQueue();
    await provider.open(chatId: 'b', currentUserId: 'alice');
    repository.stream.add(Success(<ChatMessage>[_serverMessage('same')]));
    await pumpEventQueue();
    expect(repository.receiptChatIds, orderedEquals(<String>['a', 'b']));
    repository.completeNextReceipt(); // stale A completion
    await pumpEventQueue();
    repository.completeNextReceipt(const FailureResult(NetworkError()));
    repository.holdReceipts = false;
    repository.stream.add(Success(<ChatMessage>[_serverMessage('same')]));
    await pumpEventQueue();
    expect(repository.receiptChatIds, orderedEquals(<String>['a', 'b', 'b']));
  });

  test('private receipt retry waits for backoff and resumes on reconnect', () async {
    final repository = _FakePrivateChatRepository()..holdReceipts = true;
    final network = _PrivateTestNetworkService();
    final provider = PrivateChatProvider(
      repository: repository,
      network: network,
    );
    addTearDown(provider.dispose);
    addTearDown(network.dispose);
    await provider.open(chatId: 'c1', currentUserId: 'alice');

    repository.stream.add(Success(<ChatMessage>[_serverMessage('incoming')]));
    await pumpEventQueue();
    expect(repository.receiptChatIds, <String>['c1']);

    repository.completeNextReceipt(const FailureResult(NetworkError()));
    await pumpEventQueue();
    // A failed batch must not recursively retry without waiting.
    expect(repository.receiptChatIds, <String>['c1']);

    network.pulse();
    await pumpEventQueue();
    expect(repository.receiptChatIds, <String>['c1', 'c1']);
    repository.completeNextReceipt();
    await pumpEventQueue();
  });

  test('a failed media upload remains manually retryable', () async {
    final repository = _FakePrivateChatRepository();
    repository.uploadResults.add(const FailureResult(NetworkError()));
    repository.uploadResults.add(
      const Success(
        ChatMediaUpload(
          mediaUrl: 'https://cdn.example/image.jpg',
          thumbnailUrl: null,
          mediaId: 'media-1',
          type: ChatMessageType.image,
        ),
      ),
    );
    final provider = PrivateChatProvider(repository: repository);
    addTearDown(provider.dispose);
    await provider.open(chatId: 'c1', currentUserId: 'alice');
    final first = provider.sendMedia(
      chatId: 'c1',
      senderId: 'alice',
      senderName: 'Alice',
      senderAvatar: '',
      bytes: Uint8List.fromList(<int>[1]),
      fileName: 'image.jpg',
      contentType: 'image/jpeg',
    );
    await first;
    final pending = provider.messages.single;
    expect(pending.sendState, ChatSendState.pending);
    final retry = provider.retry(pending);
    await pumpEventQueue();
    repository.completeNext(Success(_serverMessage(pending.id)));
    await retry;
    expect(provider.messages.single.sendState, ChatSendState.sent);
  });

  test('network failure stays pending; permanent failure can be deleted', () async {
    final repository = _FakePrivateChatRepository();
    final provider = PrivateChatProvider(repository: repository);
    addTearDown(provider.dispose);
    await provider.open(chatId: 'c1', currentUserId: 'alice');

    final operation = provider.sendText(
      chatId: 'c1',
      senderId: 'alice',
      senderName: 'Alice',
      senderAvatar: '',
      text: 'Keep me',
    );
    repository.completeNext(
      const FailureResult(NetworkError('chat_network')),
    );
    await operation;
    expect(provider.messages.single.sendState, ChatSendState.pending);

    final permanent = provider.sendText(
      chatId: 'c1',
      senderId: 'alice',
      senderName: 'Alice',
      senderAvatar: '',
      text: 'Remove me',
    );
    repository.completeNext(
      const FailureResult(ValidationError('chat_validation')),
    );
    await permanent;
    final failed = provider.messages.last;
    expect(failed.sendState, ChatSendState.failed);
    provider.removeFailed(failed.id);
    expect(
      provider.messages.any((message) => message.id == failed.id),
      isFalse,
    );
  });

  test(
    'stream merges incrementally and preserves pending local messages',
    () async {
      final repository = _FakePrivateChatRepository();
      final provider = PrivateChatProvider(repository: repository);
      addTearDown(provider.dispose);
      await provider.open(chatId: 'c1', currentUserId: 'alice');
      repository.stream.add(Success(<ChatMessage>[_serverMessage('one')]));
      await pumpEventQueue();

      final send = provider.sendText(
        chatId: 'c1',
        senderId: 'alice',
        senderName: 'Alice',
        senderAvatar: '',
        text: 'offline',
      );
      repository.completeNext(
        const FailureResult(NetworkError('chat_network')),
      );
      await send;
      repository.stream.add(
        Success(<ChatMessage>[_serverMessage('one'), _serverMessage('two')]),
      );
      await pumpEventQueue();

      expect(provider.messages.map((message) => message.id), contains('one'));
      expect(provider.messages.map((message) => message.id), contains('two'));
      expect(
        provider.messages.where(
          (message) => message.sendState == ChatSendState.pending,
        ),
        hasLength(1),
      );
    },
  );

  test('equal timestamps use message id as deterministic order', () async {
    final repository = _FakePrivateChatRepository();
    final provider = PrivateChatProvider(repository: repository);
    addTearDown(provider.dispose);
    await provider.open(chatId: 'c1', currentUserId: 'alice');
    final timestamp = DateTime(2026);
    repository.stream.add(
      Success(<ChatMessage>[
        _serverMessageAt('c', timestamp),
        _serverMessageAt('a', timestamp),
        _serverMessageAt('b', timestamp),
      ]),
    );
    await pumpEventQueue();
    expect(
      provider.messages.map((message) => message.id),
      orderedEquals(<String>['a', 'b', 'c']),
    );
  });

  test('ChatMessage parses ISO createdAt from callable payloads', () {
    final message = ChatMessage.fromMap(<String, dynamic>{
      'senderId': 'alice',
      'senderName': 'Alice',
      'senderAvatar': '',
      'senderRole': '',
      'type': 'text',
      'text': 'Hello',
      'createdAt': '2026-09-01T08:00:00.000Z',
      'recipientCount': 1,
      'deliveredCount': 0,
      'readCount': 0,
      'reactions': <String, int>{},
    }, id: 'm1');
    expect(message.createdAt, DateTime.parse('2026-09-01T08:00:00.000Z'));
  });

  test('chat list stream errors are not mislabeled as offline', () async {
    final repository = _FakePrivateChatRepository();
    final list = PrivateChatListProvider(repository: repository);
    addTearDown(list.dispose);
    addTearDown(repository.unreadCounts.close);
    await list.open('alice');
    repository.chats.addError(Exception('backend unavailable'));
    await pumpEventQueue();

    expect(list.failure, isA<UnknownError>());
    expect(list.state, LoadingState.error);
  });

  test('stale pagination result cannot populate a newly opened user session', () async {
    final repository = _FakePrivateChatRepository();
    final list = PrivateChatListProvider(repository: repository);
    addTearDown(list.dispose);
    addTearDown(repository.unreadCounts.close);
    await list.open('alice');
    repository.chats.add(Success(<PrivateChatSummary>[
      _privateChatSummary('alice-bob', DateTime(2026, 2, 2)),
    ]));
    await pumpEventQueue();

    final older = Completer<Result<List<PrivateChatSummary>>>();
    repository.olderChatsCompleter = older;
    final loading = list.loadMore();
    await list.open('bob');
    older.complete(Success(<PrivateChatSummary>[
      _privateChatSummary('alice-charlie', DateTime(2026, 1, 1)),
    ]));
    await loading;

    expect(list.currentUserId, 'bob');
    expect(list.chats, isEmpty);
  });

  test('private chat hidden state updates from another device snapshot', () async {
    final repository = _FakePrivateChatRepository();
    final list = PrivateChatListProvider(repository: repository);
    addTearDown(list.dispose);
    addTearDown(repository.unreadCounts.close);
    await list.open('alice');
    repository.chats.add(Success(<PrivateChatSummary>[
      _privateChatSummary('5:alice3:bob', DateTime(2026, 2, 2)),
    ]));
    await pumpEventQueue();
    expect(list.visibleChats, hasLength(1));

    repository.chats.add(Success(<PrivateChatSummary>[
      _privateChatSummary(
        '5:alice3:bob',
        DateTime(2026, 2, 2),
        hiddenFor: const <String, bool>{'alice': true},
      ),
    ]));
    await pumpEventQueue();

    expect(list.visibleChats, isEmpty);
    expect(list.unreadCount, 0);
  });

  test('private unread badge streams the aggregate beyond loaded pages', () async {
    final repository = _FakePrivateChatRepository();
    final list = PrivateChatListProvider(repository: repository);
    addTearDown(list.dispose);
    addTearDown(repository.unreadCounts.close);
    await list.open('alice');
    repository.unreadCounts.add(const Success<int>(27));
    await pumpEventQueue();

    expect(list.unreadCount, 27);
  });

  test('list unreadCount matches conversations unread for the current user', () async {
    final repository = _FakePrivateChatRepository();
    final list = PrivateChatListProvider(repository: repository);
    addTearDown(list.dispose);
    addTearDown(repository.unreadCounts.close);
    addTearDown(repository.chats.close);
    await list.open('alice');
    repository.chats.add(
      Success(<PrivateChatSummary>[
        _privateChatSummary('5:alice3:bob', DateTime(2026, 2, 2)),
        _privateChatSummary(
          'hidden-chat',
          DateTime(2026, 2, 3),
          hiddenFor: const <String, bool>{'alice': true},
        ),
      ]),
    );
    await pumpEventQueue();
    expect(list.visibleChats.map((chat) => chat.id), <String>['5:alice3:bob']);
    expect(list.unreadCount, 1);
  });
}

PrivateChatSummary _privateChatSummary(
  String id,
  DateTime lastMessageAt, {
  Map<String, bool> hiddenFor = const <String, bool>{},
}) => PrivateChatSummary(
  id: id,
  participantIds: const <String>['alice', 'bob'],
  userA: 'alice',
  userB: 'bob',
  lastMessageAt: lastMessageAt,
  lastMessageText: 'Message',
  lastMessageSenderId: 'bob',
  createdAt: DateTime(2026, 1, 1),
  participants: const <String, PrivateChatParticipant>{
    'alice': PrivateChatParticipant(displayName: 'Alice', avatarUrl: ''),
    'bob': PrivateChatParticipant(displayName: 'Bob', avatarUrl: ''),
  },
  hiddenFor: hiddenFor,
);

ChatMessage _serverMessage(String id) => ChatMessage.fromMap(<String, dynamic>{
  'senderId': 'bob',
  'senderName': 'Bob',
  'senderAvatar': '',
  'senderRole': '',
  'type': 'text',
  'text': id,
  'createdAt': DateTime(2026, 1, id == 'two' ? 2 : 1),
  'recipientCount': 1,
  'deliveredCount': 1,
  'readCount': 0,
  'reactions': <String, int>{},
}, id: id);

ChatMessage _serverMessageAt(String id, DateTime createdAt) =>
    ChatMessage.fromMap(<String, dynamic>{
      'senderId': 'bob',
      'senderName': 'Bob',
      'senderAvatar': '',
      'senderRole': '',
      'type': 'text',
      'text': id,
      'createdAt': createdAt,
      'recipientCount': 1,
      'deliveredCount': 1,
      'readCount': 0,
      'reactions': <String, int>{},
    }, id: id);

final class _PrivateTestNetworkService extends NetworkService {
  _PrivateTestNetworkService() : super(probe: () async => true);

  @override
  bool get isOnline => true;

  void pulse() => notifyListeners();
}

final class _FakePrivateChatRepository implements PrivateChatRepository, PrivateChatUnreadCountRepository {
  final cancelGate = Completer<void>();
  late final StreamController<Result<List<ChatMessage>>> stream =
      StreamController<Result<List<ChatMessage>>>.broadcast(
        onCancel: () => delayCancel ? cancelGate.future : null,
      );
  final chats = StreamController<Result<List<PrivateChatSummary>>>.broadcast();
  final unreadCounts = StreamController<Result<int>>.broadcast();
  final pendingCompleters = <Completer<Result<ChatMessage>>>[];
  final pendingReceiptCompleters = <Completer<Result<void>>>[];
  final uploadResults = <Result<ChatMediaUpload>>[];
  final receiptChatIds = <String>[];
  Completer<Result<List<PrivateChatSummary>>>? olderChatsCompleter;
  bool holdReceipts = false;
  bool delayCancel = false;

  void completeNext(Result<ChatMessage> result) {
    final next = pendingCompleters.firstWhere((c) => !c.isCompleted);
    next.complete(result);
  }

  void completeNextReceipt([Result<void>? result]) {
    final next = pendingReceiptCompleters.firstWhere((c) => !c.isCompleted);
    next.complete(result ?? const Success<void>(null));
  }

  @override
  Future<Result<String>> startChat(String otherUserId) async =>
      const Success('c1');

  @override
  Stream<Result<List<PrivateChatSummary>>> watchChats({int limit = 20}) =>
      chats.stream;

  @override
  Stream<Result<int>> watchUnreadCount(String userId) => unreadCounts.stream;

  @override
  Future<Result<List<PrivateChatSummary>>> getOlderChats({
    required PrivateChatSummary before,
    int limit = 20,
  }) => olderChatsCompleter?.future ??
      Future.value(const Success(<PrivateChatSummary>[]));

  @override
  Stream<Result<List<ChatMessage>>> watchMessages(
    String chatId, {
    int limit = 40,
  }) => stream.stream;

  @override
  Future<Result<ChatMessage>> sendMessage({
    required String chatId,
    required String messageId,
    required ChatMessageType type,
    String? text,
    String? mediaUrl,
    String? thumbnailUrl,
    String? mediaId,
    String? replyToMessageId,
  }) {
    final completer = Completer<Result<ChatMessage>>();
    pendingCompleters.add(completer);
    return completer.future;
  }

  @override
  Future<Result<List<ChatMessage>>> getOlderMessages({
    required String chatId,
    required ChatMessage before,
    int limit = 40,
  }) async => const Success(<ChatMessage>[]);

  @override
  Future<Result<void>> deleteMessage({
    required String chatId,
    required String messageId,
  }) async => const Success(null);

  @override
  Future<Result<void>> markAsRead({
    required String chatId,
    required List<String> messageIds,
  }) {
    receiptChatIds.add(chatId);
    if (!holdReceipts) return Future.value(const Success(null));
    final completer = Completer<Result<void>>();
    pendingReceiptCompleters.add(completer);
    return completer.future;
  }

  @override
  Future<Result<void>> markAsDelivered({
    required String chatId,
    required List<String> messageIds,
  }) {
    receiptChatIds.add(chatId);
    if (!holdReceipts) return Future.value(const Success(null));
    final completer = Completer<Result<void>>();
    pendingReceiptCompleters.add(completer);
    return completer.future;
  }

  @override
  Future<Result<void>> deleteChat(String chatId) async => const Success(null);

  @override
  Future<Result<ChatMediaUpload>> uploadMedia({
    required String chatId,
    required String mediaId,
    required Uint8List bytes,
    required String fileName,
    required String contentType,
    required void Function(double progress) onProgress,
  }) async => uploadResults.isEmpty
      ? const FailureResult(NetworkError())
      : uploadResults.removeAt(0);
}
