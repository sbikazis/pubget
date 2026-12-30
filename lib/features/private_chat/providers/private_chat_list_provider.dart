import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/errors/failure.dart';
import '../../../core/errors/firebase_failure_mapper.dart';
import '../../../core/errors/result.dart';
import '../../../core/loading/loading_state.dart';
import '../models/private_chat_models.dart';
import '../repositories/private_chat_repository.dart';
import '../../groups/services/conversation_realtime_state.dart';

final class PrivateChatListProvider extends ChangeNotifier {
  PrivateChatListProvider({
    required PrivateChatRepository repository,
    ConversationRealtimeState? realtimeState,
  }) : _repository = repository,
       _realtimeState = realtimeState;

  final PrivateChatRepository _repository;
  final ConversationRealtimeState? _realtimeState;
  StreamSubscription<Set<String>>? _muteSubscription;
  Set<String> _mutedChatIds = <String>{};
  String _searchQuery = '';
  final List<PrivateChatSummary> _chats = <PrivateChatSummary>[];
  final Map<String, int> _chatIndex = <String, int>{};
  StreamSubscription<Result<List<PrivateChatSummary>>>? _subscription;
  StreamSubscription<Result<int>>? _unreadSubscription;
  int _streamUnreadCount = 0;
  bool _hasStreamUnreadCount = false;
  LoadingState _state = LoadingState.initial;
  Failure? _failure;
  String? _currentUserId;
  bool _hasMore = true;
  bool _loadingMore = false;
  bool _disposed = false;
  int _sessionGeneration = 0;

  List<PrivateChatSummary> get chats => List.unmodifiable(_chats);
  List<PrivateChatSummary> get visibleChats => _chats.where((chat) {
    final uid = _currentUserId ?? '';
    if (chat.isHiddenFor(uid)) return false;
    final query = _searchQuery.trim().toLowerCase();
    if (query.isEmpty) return true;
    return chat.otherDisplayName(uid).toLowerCase().contains(query) ||
        chat.lastMessageText.toLowerCase().contains(query);
  }).toList(growable: false);
  String get searchQuery => _searchQuery;
  bool isMuted(String chatId) => _mutedChatIds.contains('privateChats_$chatId');

  void setSearchQuery(String value) {
    if (_searchQuery == value) return;
    _searchQuery = value;
    notifyListeners();
  }

  Future<void> setMuted(String chatId, bool muted) async {
    final uid = _currentUserId;
    final realtime = _realtimeState;
    if (uid == null || realtime == null) return;
    await realtime.setMuted(
      userId: uid,
      scopeType: 'privateChats',
      scopeId: chatId,
      muted: muted,
    );
  }
  LoadingState get state => _state;
  Failure? get failure => _failure;
  bool get hasMore => _hasMore;
  String? get currentUserId => _currentUserId;

  int get unreadCount {
    final uid = _currentUserId;
    if (uid == null) return 0;
    if (_hasStreamUnreadCount) return _streamUnreadCount;
    return _chats
        .where((chat) => !chat.isHiddenFor(uid) && chat.isUnreadFor(uid))
        .length;
  }

  Future<void> open(String currentUserId) async {
    if (_currentUserId == currentUserId && _subscription != null) return;
    final generation = ++_sessionGeneration;
    final oldChats = _subscription;
    final oldMutes = _muteSubscription;
    final oldUnread = _unreadSubscription;
    _subscription = null;
    _muteSubscription = null;
    _unreadSubscription = null;
    await oldChats?.cancel();
    await oldMutes?.cancel();
    await oldUnread?.cancel();
    if (_disposed || generation != _sessionGeneration) return;

    _currentUserId = currentUserId;
    _chats.clear();
    _chatIndex.clear();
    _hasMore = true;
    _loadingMore = false;
    _failure = null;
    _state = LoadingState.loading;
    notifyListeners();
    _mutedChatIds = <String>{};
    _streamUnreadCount = 0;
    _hasStreamUnreadCount = false;
    final unreadRepository = _repository;
    if (unreadRepository is PrivateChatUnreadCountRepository) {
      _unreadSubscription = unreadRepository.watchUnreadCount(currentUserId).listen(
        (result) {
          if (!_isCurrentSession(generation, currentUserId)) return;
          result.fold(
            onSuccess: (count) {
              _streamUnreadCount = count;
              _hasStreamUnreadCount = true;
            },
            onFailure: (_) => _hasStreamUnreadCount = false,
          );
          _safeNotify();
        },
        onError: (_) {
          if (!_isCurrentSession(generation, currentUserId)) return;
          _hasStreamUnreadCount = false;
          _safeNotify();
        },
      );
    }
    final realtime = _realtimeState;
    if (realtime != null) {
      _muteSubscription = realtime
          .watchMutedConversationIds(
            userId: currentUserId, scopeType: 'privateChats',
          )
          .listen((ids) {
            if (!_isCurrentSession(generation, currentUserId)) return;
            _mutedChatIds = ids;
            _safeNotify();
          }, onError: (Object error) {
            if (!_isCurrentSession(generation, currentUserId)) return;
            _failure = mapFirebaseFailure(error);
            _safeNotify();
          });
    }
    _subscription = _repository.watchChats().listen(
      (result) => _receive(result, generation: generation),
      onError: (Object error) {
        if (!_isCurrentSession(generation, currentUserId)) return;
        _failure = mapFirebaseFailure(error);
        _state = _chats.isEmpty
            ? (_failure is NetworkError
                  ? LoadingState.offline
                  : LoadingState.error)
            : LoadingState.loaded;
        _safeNotify();
      },
    );
  }

  Future<void> close() async {
    final generation = ++_sessionGeneration;
    final chats = _subscription;
    final mutes = _muteSubscription;
    final unread = _unreadSubscription;
    _subscription = null;
    _muteSubscription = null;
    _unreadSubscription = null;
    await chats?.cancel();
    await mutes?.cancel();
    await unread?.cancel();
    if (_disposed || generation != _sessionGeneration) return;
    _mutedChatIds = <String>{};
    _streamUnreadCount = 0;
    _hasStreamUnreadCount = false;
    _currentUserId = null;
    _chats.clear();
    _chatIndex.clear();
    _liveChatIds.clear();
    _olderChatIds.clear();
    _hasMore = true;
    _loadingMore = false;
    _failure = null;
    _state = LoadingState.initial;
    _safeNotify();
  }

  Future<void> loadMore() async {
    if (!_hasMore ||
        _loadingMore ||
        _chats.isEmpty ||
        _state == LoadingState.loading) {
      return;
    }
    final generation = _sessionGeneration;
    final userId = _currentUserId;
    if (userId == null) return;
    _loadingMore = true;
    _state = LoadingState.loadingMore;
    notifyListeners();
    final result = await _repository.getOlderChats(before: _chats.last);
    if (!_isCurrentSession(generation, userId)) return;
    result.fold(
      onSuccess: (older) {
        _merge(older);
        _hasMore = older.isNotEmpty;
        _state = _chats.isEmpty ? LoadingState.empty : LoadingState.loaded;
      },
      onFailure: (failure) {
        _failure = failure;
        _state = failure is NetworkError
            ? LoadingState.offline
            : LoadingState.error;
      },
    );
    _loadingMore = false;
    notifyListeners();
  }

  Future<Result<String>> startChat(String otherUserId) async {
    final result = await _repository.startChat(otherUserId);
    return result;
  }

  Future<Result<void>> hideChat(String chatId) async {
    final generation = _sessionGeneration;
    final userId = _currentUserId;
    final result = await _repository.deleteChat(chatId);
    if (result.isSuccess && _isCurrentSession(generation, userId ?? '')) {
      final index = _chatIndex[chatId];
      if (index != null) {
        _chats.removeAt(index);
        _chatIndex.remove(chatId);
        _reindexFrom(index);
        _state = _chats.isEmpty ? LoadingState.empty : LoadingState.loaded;
        notifyListeners();
      }
    }
    return result;
  }

  void _receive(
    Result<List<PrivateChatSummary>> result, {
    required int generation,
  }) {
    if (_disposed || generation != _sessionGeneration) return;
    result.fold(
      onSuccess: (incoming) {
        _merge(incoming);
        _state = _chats.isEmpty ? LoadingState.empty : LoadingState.loaded;
        _failure = null;
      },
      onFailure: (failure) {
        _failure = failure;
        _state = _chats.isEmpty
            ? (failure is NetworkError
                  ? LoadingState.offline
                  : LoadingState.error)
            : LoadingState.loaded;
      },
    );
    notifyListeners();
  }

  void _merge(Iterable<PrivateChatSummary> incoming) {
    for (final chat in incoming) {
      final index = _chatIndex[chat.id];
      if (index == null) {
        _insertOrdered(chat);
      } else {
        _chats.removeAt(index);
        _chatIndex.remove(chat.id);
        _reindexFrom(index);
        _insertOrdered(chat);
      }
    }
  }

  int _compare(PrivateChatSummary a, PrivateChatSummary b) {
    final aTime = a.lastMessageAt ?? DateTime.fromMillisecondsSinceEpoch(0);
    final bTime = b.lastMessageAt ?? DateTime.fromMillisecondsSinceEpoch(0);
    final timestamp = bTime.compareTo(aTime);
    return timestamp != 0 ? timestamp : b.id.compareTo(a.id);
  }

  void _insertOrdered(PrivateChatSummary chat) {
    var low = 0;
    var high = _chats.length;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (_compare(_chats[middle], chat) <= 0) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    _chats.insert(low, chat);
    _reindexFrom(low);
  }

  void _reindexFrom(int start) {
    for (var index = start; index < _chats.length; index++) {
      _chatIndex[_chats[index].id] = index;
    }
  }

  bool _isCurrentSession(int generation, String userId) =>
      !_disposed && generation == _sessionGeneration && _currentUserId == userId;

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _sessionGeneration++;
    unawaited(_subscription?.cancel());
    unawaited(_muteSubscription?.cancel());
    unawaited(_unreadSubscription?.cancel());
    super.dispose();
  }
}
