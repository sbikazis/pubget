import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/errors/failure.dart';
import '../../../core/errors/firebase_failure_mapper.dart';
import '../../../core/errors/result.dart';
import '../../../core/media/image_dimensions.dart';
import '../../../core/loading/loading_state.dart';
import '../../../core/network/network_service.dart';
import '../models/chat_models.dart';
import '../repositories/chat_repository.dart';
import '../services/chat_pending_mutations.dart';
import '../services/chat_send_reliability.dart';
import '../services/pending_chat_outbox.dart';

final class ChatProvider extends ChangeNotifier implements ChatMediaUploadHost {
  ChatProvider({
    required ChatRepository repository,
    PendingChatOutbox? outbox,
    NetworkService? network,
  }) : _repository = repository,
       _outbox = outbox ?? PendingChatOutbox(),
       _network = network {
    _network?.addListener(_onNetworkChanged);
  }

  final ChatRepository _repository;
  final PendingChatOutbox _outbox;
  final NetworkService? _network;
  final List<ChatMessage> _messages = <ChatMessage>[];
  final Map<String, int> _messageIndex = <String, int>{};
  final Map<String, ValueNotifier<MediaUploadUiState>> _uploadUi =
      <String, ValueNotifier<MediaUploadUiState>>{};
  final Map<String, Uint8List> _localPreviews = <String, Uint8List>{};
  final Map<String, _PendingMediaUpload> _pendingUploads =
      <String, _PendingMediaUpload>{};
  final Set<String> _deliveredMessageIds = <String>{};
  final Set<String> _readMessageIds = <String>{};
  final Set<String> _pendingReadIds = <String>{};
  final Set<String> _pendingDeliveredIds = <String>{};
  Timer? _receiptRetryTimer;
  int _receiptRetryAttempt = 0;
  final Map<String, int> _autoRetryAttempt = <String, int>{};
  final Map<String, Timer> _autoRetryTimers = <String, Timer>{};
  final Set<String> _autoRetryInFlight = <String>{};
  /// Reaction toggles and deletes applied on the device and not yet answered.
  final ChatPendingMutations _pending = ChatPendingMutations();
  StreamSubscription<Result<List<ChatMessage>>>? _subscription;
  LoadingState _state = LoadingState.initial;
  Failure? _failure;
  String? _groupId;
  String? _currentUserId;
  bool _hasMore = true;
  bool _loadingMore = false;
  bool _disposed = false;
  bool _readInFlight = false;
  ChatMessage? _replyTarget;
  int _sessionGeneration = 0;

  /// Bumps only when the message list / chrome that GroupChatPage cares about
  /// changes — never on byte-upload progress ticks.
  int _contentRevision = 0;

  List<ChatMessage> get messages => List.unmodifiable(_messages);
  int get contentRevision => _contentRevision;

  /// Local camera/gallery bytes for optimistic media bubbles (not for progress).
  @override
  Uint8List? localPreviewBytes(String messageId) => _localPreviews[messageId];

  /// Per-message upload UI; listen with [ValueListenableBuilder], do not
  /// [watch] the whole [ChatProvider] for progress.
  @override
  ValueListenable<MediaUploadUiState>? uploadUiListenable(String messageId) =>
      _uploadUi[messageId];

  /// @Deprecated Prefer [uploadUiListenable]. Kept for tests that only assert
  /// a non-empty upload map shape.
  Map<String, double> get uploadProgress => <String, double>{
    for (final entry in _uploadUi.entries)
      if (entry.value.value.phase == MediaUploadPhase.uploading)
        entry.key: entry.value.value.progress,
  };
  LoadingState get state => _state;
  Failure? get failure => _failure;
  bool get hasMore => _hasMore;
  String? get groupId => _groupId;
  ChatMessage? get replyTarget => _replyTarget;

  void setReplyTarget(ChatMessage? message) {
    final next = message == null || message.isDeleted ? null : message;
    if (_replyTarget?.id == next?.id) return;
    _replyTarget = next;
    notifyListeners();
  }

  void clearReplyTarget() => setReplyTarget(null);

  ChatMessage? messageById(String? id) {
    if (id == null) return null;
    final index = _messageIndex[id];
    if (index == null) return null;
    return _messages[index];
  }

  Future<void> open({
    required String groupId,
    required String currentUserId,
  }) async {
    if (_groupId == groupId && _currentUserId == currentUserId) return;
    final generation = ++_sessionGeneration;
    final oldSubscription = _subscription;
    _subscription = null;
    unawaited(oldSubscription?.cancel());
    _cancelAllAutoRetries();
    _pending.clear();
    _groupId = groupId;
    _currentUserId = currentUserId;
    _messages.clear();
    _messageIndex.clear();
    _deliveredMessageIds.clear();
    _readMessageIds.clear();
    _pendingReadIds.clear();
    _pendingDeliveredIds.clear();
    _receiptRetryTimer?.cancel();
    _receiptRetryAttempt = 0;
    _hasMore = true;
    _loadingMore = false;
    _readInFlight = false;
    _failure = null;
    _state = LoadingState.loading;
    _contentRevision++;
    notifyListeners();
    _subscription = _repository
        .watchMessages(groupId)
        .listen(
          (result) => _receiveForSession(result, groupId, generation),
          onError: (Object error) {
            if (!_isSession(groupId, generation)) return;
            // A Firestore stream error can be a rule rejection, a backend
            // hiccup, or a genuinely dropped connection. Classify it instead
            // of labelling every failure "offline".
            final failure = mapFirebaseFailure(error);
            _failure = failure;
            _state = _messages.isEmpty
                ? (failure is NetworkError
                      ? LoadingState.offline
                      : LoadingState.error)
                : LoadingState.loaded;
            _safeNotify();
          },
        );
    await _restoreOutbox(groupId, generation);
  }

  /// Detach the live session while durable uploads/outbox entries continue.
  ///
  /// When [groupId] is provided this only detaches if the caller still owns the
  /// active session. This prevents a stacked/hidden chat page (whose dispose
  /// runs on pop) from tearing down another page's session.
  Future<void> leaveGroup({String? groupId}) async {
    if (groupId != null && _groupId != groupId) return;
    final generation = ++_sessionGeneration;
    final subscription = _subscription;
    _subscription = null;
    await subscription?.cancel();
    if (generation != _sessionGeneration) return;
    _cancelAllAutoRetries();
    _pendingReadIds.clear();
    _pendingDeliveredIds.clear();
    _receiptRetryTimer?.cancel();
    _pending.clear();
    _groupId = null;
    _currentUserId = null;
    _replyTarget = null;
    _failure = null;
  }

  Future<void> loadMore() async {
    final groupId = _groupId;
    final generation = _sessionGeneration;
    if (groupId == null ||
        !_hasMore ||
        _loadingMore ||
        _messages.isEmpty ||
        _state == LoadingState.loading) {
      return;
    }
    _loadingMore = true;
    _state = LoadingState.loadingMore;
    notifyListeners();
    final result = await _repository.getOlderMessages(
      groupId: groupId,
      before: _messages.first,
    );
    if (_disposed || !_isSession(groupId, generation)) return;
    result.fold(
      onSuccess: (older) {
        _merge(older);
        _hasMore = older.isNotEmpty;
        _state = _messages.isEmpty ? LoadingState.empty : LoadingState.loaded;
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

  Future<void> sendText({
    required String groupId,
    required String senderId,
    required String senderName,
    required String senderAvatar,
    required String senderRole,
    required String text,
    String? replyToMessageId,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final generation = _sessionGeneration;
    final replyId = replyToMessageId ?? _replyTarget?.id;
    final replyPreview = _previewFor(_replyTarget);
    final pending = ChatMessage.optimistic(
      id: _newId(),
      senderId: senderId,
      senderName: senderName,
      senderAvatar: senderAvatar,
      senderRole: senderRole,
      type: ChatMessageType.text,
      text: trimmed,
      replyToMessageId: replyId,
      replyPreview: replyPreview,
    );
    // Drop reply chrome in the same notify as the optimistic bubble.
    _replyTarget = null;
    if (_isSession(groupId, generation)) _upsert(pending);
    await _persistPending(pending, groupId: groupId);
    final result = await _repository.sendMessage(
      groupId: groupId,
      messageId: pending.id,
      type: ChatMessageType.text,
      text: trimmed,
      replyToMessageId: replyId,
    );
    _finishSendForGroup(pending.id, result, groupId, generation);
  }

  Future<void> sendSticker({
    required String groupId,
    required String senderId,
    required String senderName,
    required String senderAvatar,
    required String senderRole,
    required String stickerKey,
    String? replyToMessageId,
  }) async {
    final generation = _sessionGeneration;
    final replyId = replyToMessageId ?? _replyTarget?.id;
    final replyPreview = _previewFor(_replyTarget);
    final pending = ChatMessage.optimistic(
      id: _newId(),
      senderId: senderId,
      senderName: senderName,
      senderAvatar: senderAvatar,
      senderRole: senderRole,
      type: ChatMessageType.sticker,
      text: null,
      stickerKey: stickerKey,
      stickerCreatorId: 'pubget',
      stickerCreatorName: 'Pubget',
      replyToMessageId: replyId,
      replyPreview: replyPreview,
    );
    _replyTarget = null;
    if (_isSession(groupId, generation)) _upsert(pending);
    await _persistPending(pending, groupId: groupId);
    final result = await _repository.sendMessage(
      groupId: groupId,
      messageId: pending.id,
      type: ChatMessageType.sticker,
      stickerKey: stickerKey,
      stickerCreatorId: 'pubget',
      stickerCreatorName: 'Pubget',
      replyToMessageId: replyId,
    );
    _finishSendForGroup(pending.id, result, groupId, generation);
  }

  Future<void> sendCustomSticker({
    required String groupId,
    required String senderId,
    required String senderName,
    required String senderAvatar,
    required String senderRole,
    required Uint8List bytes,
    required String fileName,
    required String contentType,
    required String stickerCreatorId,
    required String stickerCreatorName,
  }) async {
    final generation = _sessionGeneration;
    final replyId = _replyTarget?.id;
    final replyPreview = _previewFor(_replyTarget);
    final mediaId = _newId();
    final pending = ChatMessage.optimistic(
      id: mediaId,
      senderId: senderId,
      senderName: senderName,
      senderAvatar: senderAvatar,
      senderRole: senderRole,
      type: ChatMessageType.sticker,
      text: null,
      mediaId: mediaId,
      stickerCreatorId: stickerCreatorId,
      stickerCreatorName: stickerCreatorName,
      replyToMessageId: replyId,
      replyPreview: replyPreview,
    );
    _pendingUploads[mediaId] = _PendingMediaUpload(
      groupId: groupId,
      bytes: bytes,
      fileName: fileName,
      contentType: contentType,
      senderId: senderId,
      senderName: senderName,
      senderAvatar: senderAvatar,
      senderRole: senderRole,
      replyToMessageId: replyId,
      replyPreview: replyPreview,
      forceType: ChatMessageType.sticker,
      stickerCreatorId: stickerCreatorId,
      stickerCreatorName: stickerCreatorName,
    );
    _replyTarget = null;
    if (_isSession(groupId, generation)) {
      _beginLocalMediaPreview(mediaId, bytes);
      _upsert(pending);
    }
    await _persistPending(pending, groupId: groupId);
    await _performMediaUpload(mediaId, generation: generation);
  }

  Future<void> sendMedia({
    required String groupId,
    required String senderId,
    required String senderName,
    required String senderAvatar,
    required String senderRole,
    required Uint8List bytes,
    required String fileName,
    required String contentType,
  }) async {
    final generation = _sessionGeneration;
    final replyId = _replyTarget?.id;
    final replyPreview = _previewFor(_replyTarget);
    final mediaId = _newId();
    final type = chatMediaTypeFor(contentType: contentType, fileName: fileName);
    final pending = ChatMessage.optimistic(
      id: mediaId,
      senderId: senderId,
      senderName: senderName,
      senderAvatar: senderAvatar,
      senderRole: senderRole,
      type: type,
      text: null,
      mediaId: mediaId,
      // Measure from the header so the bubble is laid out at its true shape from
      // the first frame. Guessing a ratio here and correcting it when the server
      // answers is what made sent images visibly resize and shove the list.
      mediaWidth: _localMediaSize(bytes, type)?.width,
      mediaHeight: _localMediaSize(bytes, type)?.height,
      replyToMessageId: replyId,
      replyPreview: replyPreview,
    );
    _pendingUploads[mediaId] = _PendingMediaUpload(
      groupId: groupId,
      bytes: bytes,
      fileName: fileName,
      contentType: contentType,
      senderId: senderId,
      senderName: senderName,
      senderAvatar: senderAvatar,
      senderRole: senderRole,
      replyToMessageId: replyId,
      replyPreview: replyPreview,
    );
    _replyTarget = null;
    if (_isSession(groupId, generation)) {
      _beginLocalMediaPreview(mediaId, bytes);
      _upsert(pending);
    }
    await _persistPending(pending, groupId: groupId);
    await _performMediaUpload(mediaId, generation: generation);
  }

  /// Intrinsic size of locally picked bytes, or null when it is not a raster
  /// image or the header cannot be read (e.g. HEIC on iOS).
  ({int width, int height})? _localMediaSize(Uint8List bytes, ChatMessageType type) {
    if (type != ChatMessageType.image && type != ChatMessageType.gif) return null;
    try {
      return readImageDimensions(bytes);
    } catch (_) {
      return null;
    }
  }

  void _beginLocalMediaPreview(String mediaId, Uint8List bytes) {
    _localPreviews[mediaId] = bytes;
    _uploadUi
            .putIfAbsent(
              mediaId,
              () => ValueNotifier<MediaUploadUiState>(
                MediaUploadUiState.uploadingStart,
              ),
            )
            .value =
        MediaUploadUiState.uploadingStart;
  }

  void _setUploadProgress(String mediaId, double progress) {
    if (_disposed) return;
    final notifier = _uploadUi[mediaId];
    if (notifier == null) return;
    notifier.value = MediaUploadUiState(
      phase: MediaUploadPhase.uploading,
      progress: progress.clamp(0, 1),
    );
    // Intentionally no notifyListeners — bubbles listen via ValueListenable.
  }

  void _setUploadProcessing(String mediaId) {
    if (_disposed) return;
    final notifier = _uploadUi[mediaId];
    if (notifier == null) return;
    notifier.value = const MediaUploadUiState(
      phase: MediaUploadPhase.processing,
    );
  }

  void _clearUploadUi(String mediaId, {bool clearPreview = true}) {
    _uploadUi.remove(mediaId)?.dispose();
    if (clearPreview) {
      _localPreviews.remove(mediaId);
    }
  }

  Future<void> _performMediaUpload(
    String mediaId, {
    required int generation,
  }) async {
    final payload = _pendingUploads[mediaId];
    if (payload == null) return;
    if (!_isSession(payload.groupId, generation)) return;
    // A previous attempt may already have produced a ready media doc (e.g. the
    // client timed out inside uploadMedia while the server kept processing).
    // Reuse it instead of re-uploading the raw bytes.
    final existing = await _repository.findReadyMedia(
      groupId: payload.groupId,
      mediaId: mediaId,
    );
    if (_disposed) return;
    if (existing.isSuccess && existing.valueOrNull != null) {
      await _completeMediaSend(mediaId, existing.valueOrNull!, payload, generation);
      return;
    }
    _setUploadProgress(mediaId, 0);
    final upload = await _repository.uploadMedia(
      groupId: payload.groupId,
      mediaId: mediaId,
      bytes: payload.bytes,
      fileName: payload.fileName,
      contentType: payload.contentType,
      onProgress: (progress) {
        if (_isSession(payload.groupId, generation)) {
          _setUploadProgress(mediaId, progress);
        }
      },
      onBytesUploaded: () {
        if (_isSession(payload.groupId, generation)) {
          _setUploadProcessing(mediaId);
        }
      },
    );
    if (_disposed) return;
    upload.fold(
      onSuccess: (media) async {
        await _completeMediaSend(mediaId, media, payload, generation);
      },
      onFailure: (failure) {
        // Keep local preview so failed/retry bubbles stay visible.
        _clearUploadUi(mediaId, clearPreview: false);
        final index = _isSession(payload.groupId, generation)
            ? _messages.indexWhere((item) => item.id == mediaId)
            : -1;
        if (index != -1) {
          if (isTransientChatFailure(failure)) {
            _messages[index] = _messages[index].copyWith(
              sendState: ChatSendState.pending,
              clearFailureMessage: true,
            );
            _scheduleAutoRetry(mediaId);
          } else {
            _messages[index] = _messages[index].copyWith(
              sendState: ChatSendState.failed,
              failureMessage: chatFailureCode(failure),
            );
          }
        }
        if (_isSession(payload.groupId, generation)) {
          _failure = failure;
          _contentRevision++;
          _safeNotify();
        }
      },
    );
  }

  Future<void> _completeMediaSend(
    String mediaId,
    ChatMediaUpload media,
    _PendingMediaUpload payload,
    int generation,
  ) async {
    final type = payload.forceType ?? media.type;
    final pending = ChatMessage.optimistic(
      id: mediaId,
      senderId: payload.senderId,
      senderName: payload.senderName,
      senderAvatar: payload.senderAvatar,
      senderRole: payload.senderRole,
      type: type,
      text: null,
      mediaUrl: media.mediaUrl,
      thumbnailUrl: media.thumbnailUrl,
      mediaId: media.mediaId,
      // Server-measured dimensions win: they cover the formats the local header
      // reader does not understand (HEIC/HEIF on iOS).
      mediaWidth: media.width ?? _localMediaSize(payload.bytes, type)?.width,
      mediaHeight: media.height ?? _localMediaSize(payload.bytes, type)?.height,
      stickerCreatorId: payload.stickerCreatorId,
      stickerCreatorName: payload.stickerCreatorName,
      replyToMessageId: payload.replyToMessageId,
      replyPreview: payload.replyPreview,
    );
    // Drop progress overlay; keep local bytes as AppImageLoader placeholder
    // until the remote frame paints (avoids empty-bubble flicker).
    final isActiveGroup = _isSession(payload.groupId, generation);
    _clearUploadUi(mediaId, clearPreview: false);
    if (isActiveGroup) _upsert(pending);
    await _persistPending(pending, groupId: payload.groupId);
    final result = await _repository.sendMessage(
      groupId: payload.groupId,
      messageId: mediaId,
      type: type,
      mediaUrl: media.mediaUrl,
      thumbnailUrl: media.thumbnailUrl,
      mediaId: media.mediaId,
      replyToMessageId: pending.replyToMessageId,
      stickerCreatorId: payload.stickerCreatorId,
      stickerCreatorName: payload.stickerCreatorName,
    );
    if (result.isSuccess) clearReplyTarget();
    _finishSendForGroup(mediaId, result, payload.groupId, generation);
    if (result.isSuccess) _pendingUploads.remove(mediaId);
  }

  Future<void> retry(ChatMessage message) async {
    if (message.isDeleted) return;
    if (message.sendState != ChatSendState.failed &&
        message.sendState != ChatSendState.pending) {
      return;
    }
    // Never race an in-flight automatic retry for the same messageId —
    // both would send the same id and duplicate the server write.
    if (_autoRetryInFlight.contains(message.id)) return;
    final groupId = _groupId;
    final generation = _sessionGeneration;
    if (groupId == null) return;
    _autoRetryAttempt[message.id] = 0;
    if (_pendingUploads.containsKey(message.id) &&
        (message.mediaUrl == null || message.mediaUrl!.isEmpty)) {
      final payload = _pendingUploads[message.id];
      if (payload != null) {
        _beginLocalMediaPreview(message.id, payload.bytes);
      }
      _upsert(
        message.copyWith(
          sendState: ChatSendState.pending,
          clearFailureMessage: true,
        ),
      );
      await _performMediaUpload(message.id, generation: generation);
      return;
    }
    _upsert(
      message.copyWith(
        sendState: ChatSendState.pending,
        clearFailureMessage: true,
      ),
    );
    await _persistPending(message, groupId: groupId);
    final result = await _repository.sendMessage(
      groupId: _groupId ?? '',
      messageId: message.id,
      type: message.type,
      text: message.text,
      mediaUrl: message.mediaUrl,
      thumbnailUrl: message.thumbnailUrl,
      mediaId: message.mediaId,
      replyToMessageId: message.replyToMessageId,
      stickerKey: message.stickerKey,
      stickerCreatorId: message.stickerCreatorId,
      stickerCreatorName: message.stickerCreatorName,
    );
    _finishSendForGroup(message.id, result, groupId, generation);
  }

  Future<Result<ChatMessage>> forwardMessage({
    required String messageId,
    String? destinationGroupId,
    String? destinationChatId,
  }) async {
    final groupId = _groupId;
    if (groupId == null) {
      return const FailureResult(UnknownError());
    }
    return _repository.forwardMessage(
      sourceGroupId: groupId,
      messageId: messageId,
      destinationGroupId: destinationGroupId,
      destinationChatId: destinationChatId,
    );
  }

  Future<Result<void>> reportMessage({
    required String messageId,
    required String reason,
    String details = '',
  }) async {
    final groupId = _groupId;
    if (groupId == null) {
      return const FailureResult(UnknownError());
    }
    return _repository.reportMessage(
      groupId: groupId,
      messageId: messageId,
      reason: reason,
      details: details,
    );
  }

  Future<void> removeFailed(String messageId) async {
    final initialIndex = _messageIndex[messageId];
    if (initialIndex == null ||
        _messages[initialIndex].sendState != ChatSendState.failed) {
      return;
    }
    final groupId = _groupId;
    final mediaId = _messages[initialIndex].mediaId;
    // Do not make a failed upload disappear locally until the server has
    // atomically confirmed it is not referenced and queued its R2 cleanup.
    if (groupId != null && mediaId != null &&
        _repository is ChatMediaDiscardRepository) {
      final cleanup = await (_repository as ChatMediaDiscardRepository)
          .discardMedia(groupId: groupId, mediaId: mediaId);
      if (!cleanup.isSuccess) {
        _failure = cleanup.failureOrNull;
        _safeNotify();
        return;
      }
    }
    final index = _messageIndex[messageId];
    if (index == null || _messages[index].sendState != ChatSendState.failed) {
      return;
    }
    _cancelAutoRetry(messageId);
    _messages.removeAt(index);
    _messageIndex.remove(messageId);
    _reindexFrom(index);
    _pendingUploads.remove(messageId);
    // The chrome Selector rebuilds on the revision only, so a removal that
    // skipped it left the failed bubble on screen.
    _contentRevision++;
    if (groupId != null) unawaited(_outbox.remove(groupId, messageId));
    notifyListeners();
  }

  Future<Result<void>> deleteMessage(String messageId) async {
    final groupId = _groupId;
    final generation = _sessionGeneration;
    if (groupId == null) return const FailureResult(UnknownError());
    // The bubble goes on the confirmation tap, not on the server's answer: the
    // round trip is the whole delay the user was feeling. The server keeps a
    // tombstone rather than removing the document, so the watch stream confirms
    // the same state idempotently instead of bringing the message back.
    final before = messageById(messageId);
    final stamp = DateTime.now();
    final tombstoned = before != null && !before.isDeleted
        ? _applyDeleted(messageId, stamp)
        : null;
    final result = await _repository.deleteMessage(
      groupId: groupId,
      messageId: messageId,
    );
    if (result.isSuccess) return result;
    if (!_isSession(groupId, generation)) return result;
    _pending.confirmDelete(messageId);
    // Put the message back the way the server last described it, unless the
    // stream already answered with something newer than this attempt.
    if (tombstoned != null) {
      final current = messageById(messageId);
      if (current != null && current.deletedAt == stamp) {
        _replaceMessage(messageId, before!);
      }
    }
    return result;
  }

  Future<Result<void>> addReaction(String messageId, String reaction) async {
    final groupId = _groupId;
    final uid = _currentUserId;
    final generation = _sessionGeneration;
    if (groupId == null || uid == null || uid.isEmpty) {
      return const FailureResult(UnknownError());
    }
    // The server toggles, so the direction comes from the last answer it gave
    // in `reactionUsers`. A second tap while the first is on the wire is
    // dropped rather than toggled twice into the opposite state.
    if (_pending.reactionInFlight(messageId, reaction)) {
      return const Success(null);
    }
    final before = messageById(messageId);
    if (before == null || before.isDeleted) {
      return const FailureResult(UnknownError());
    }
    final optimistic = before.withReactionToggled(reaction, uid);
    _pending.expectReaction(messageId, reaction, optimistic);
    _replaceMessage(messageId, optimistic);
    final result = await _repository.addReaction(
      groupId: groupId,
      messageId: messageId,
      reaction: reaction,
    );
    if (result.isSuccess || !_isSession(groupId, generation)) return result;
    _pending.confirmReaction(messageId, reaction);
    // The call failed, so the emoji goes back to what the server last said —
    // unless the stream has already described this message since, in which case
    // that answer is newer than this attempt and stays.
    final current = messageById(messageId);
    if (current != null &&
        current.reactions[reaction] == optimistic.reactions[reaction] &&
        current.hasReacted(reaction, uid) == optimistic.hasReacted(reaction, uid)) {
      _replaceMessage(messageId, before);
    }
    return result;
  }

  /// Writes a local answer over a message the server has already described.
  ///
  /// The revision moves with it: both chat lists memoise their rows against
  /// [contentRevision], so a patch without it leaves the previous bubble
  /// painting.
  void _replaceMessage(String messageId, ChatMessage message) {
    final index = _messageIndex[messageId];
    if (index == null) return;
    _messages[index] = message;
    _contentRevision++;
    notifyListeners();
  }

  /// Applies the tombstone a confirmed delete shows immediately.
  ChatMessage? _applyDeleted(String messageId, DateTime stamp) {
    final index = _messageIndex[messageId];
    if (index == null) return null;
    final tombstoned = _messages[index].copyWith(
      sendState: ChatSendState.sent,
      deletedAt: stamp,
    );
    _messages[index] = tombstoned;
    _pending.expectDelete(messageId, stamp);
    _contentRevision++;
    notifyListeners();
    return tombstoned;
  }

  Future<Result<ChatMessage>> editMessage({
    required String messageId,
    required String text,
  }) async {
    final groupId = _groupId;
    final generation = _sessionGeneration;
    if (groupId == null) {
      return const FailureResult(UnknownError());
    }
    final result = await _repository.editMessage(
      groupId: groupId,
      messageId: messageId,
      text: text,
    );
    if (_isSession(groupId, generation)) {
      result.fold(onSuccess: _upsert, onFailure: (_) {});
    }
    return result;
  }

  Future<Result<void>> pinMessage(String messageId, bool pinned) {
    final groupId = _groupId;
    if (groupId == null) {
      return Future.value(const FailureResult(UnknownError()));
    }
    return _repository.pinMessage(
      groupId: groupId,
      messageId: messageId,
      pinned: pinned,
    );
  }

  Future<void> markAsRead(List<ChatMessage> visibleMessages) async {
    final groupId = _groupId;
    final uid = _currentUserId;
    final generation = _sessionGeneration;
    if (groupId == null || uid == null) return;
    _pendingReadIds.addAll(
      visibleMessages
          .where(
            (message) =>
                message.senderId != uid &&
                !message.isOptimistic &&
                !_readMessageIds.contains(message.id),
          )
          .map((message) => message.id)
          .toList(),
    );
    await _drainReadReceipts(groupId: groupId, generation: generation);
  }

  Future<void> _drainReadReceipts({
    required String groupId,
    required int generation,
  }) async {
    if (_readInFlight || !_isSession(groupId, generation)) return;
    final readIds = _pendingReadIds
        .where((id) => !_readMessageIds.contains(id))
        .take(50)
        .toList(growable: false);
    final deliveredIds = _pendingDeliveredIds
        .where((id) => !_deliveredMessageIds.contains(id))
        .take(50)
        .toList(growable: false);
    if (readIds.isEmpty && deliveredIds.isEmpty) return;
    _readInFlight = true;
    final result = readIds.isNotEmpty
        ? await _repository.markAsRead(groupId: groupId, messageIds: readIds)
        : await _repository.markAsDelivered(
            groupId: groupId, messageIds: deliveredIds,
          );
    if (!_isSession(groupId, generation)) return;
    _readInFlight = false;
    if (result.isSuccess) {
      _receiptRetryAttempt = 0;
      _receiptRetryTimer?.cancel();
      if (readIds.isNotEmpty) {
        _readMessageIds.addAll(readIds);
        _deliveredMessageIds.addAll(readIds);
        _pendingReadIds.removeAll(readIds);
        _pendingDeliveredIds.removeAll(readIds);
      } else {
        _deliveredMessageIds.addAll(deliveredIds);
        _pendingDeliveredIds.removeAll(deliveredIds);
      }
    } else {
      _failure = result.failureOrNull;
      _safeNotify();
      _scheduleReceiptRetry(groupId, generation);
      return;
    }
    if (_isSession(groupId, generation)) {
      await _drainReadReceipts(groupId: groupId, generation: generation);
    }
  }

  void _scheduleReceiptRetry(String groupId, int generation) {
    if (_disposed || !_isSession(groupId, generation) ||
        _receiptRetryTimer?.isActive == true) return;
    final delay = chatSendBackoffDelay(_receiptRetryAttempt.clamp(0, 8));
    _receiptRetryAttempt++;
    _receiptRetryTimer = Timer(delay, () {
      _receiptRetryTimer = null;
      if (_isSession(groupId, generation)) {
        unawaited(_drainReadReceipts(
          groupId: groupId, generation: generation,
        ));
      }
    });
  }

  Future<Result<void>> updateBackground(String? backgroundUrl) {
    final groupId = _groupId;
    if (groupId == null) {
      return Future.value(const FailureResult(UnknownError()));
    }
    return _repository.updateChatBackground(
      groupId: groupId,
      backgroundUrl: backgroundUrl,
    );
  }

  void _receiveForSession(
    Result<List<ChatMessage>> result,
    String groupId,
    int generation,
  ) {
    if (_disposed || !_isSession(groupId, generation)) return;
    result.fold(
      onSuccess: (incoming) {
        // A live Firestore snapshot arrived: this is conclusive evidence that
        // the device is online, whatever the DNS probe last reported.
        _network?.noteSuccessfulRequest();
        _merge(incoming);
        _contentRevision++;
        unawaited(_markDelivered(incoming));
        _state = _messages.isEmpty ? LoadingState.empty : LoadingState.loaded;
        _failure = null;
        _kickPendingRetries();
      },
      onFailure: (failure) {
        _failure = failure;
        _state = _messages.isEmpty
            ? (failure is NetworkError
                  ? LoadingState.offline
                  : LoadingState.error)
            : LoadingState.loaded;
      },
    );
    notifyListeners();
  }

  void _merge(Iterable<ChatMessage> incoming) {
    for (final message in incoming) {
      final index = _messageIndex[message.id];
      if (index == null) {
        _insertOrdered(message);
        continue;
      }
      final local = _messages[index];
      // Server documents always reconcile by messageId (heal false failures).
      if (!message.isOptimistic) {
        if (local.sendState == ChatSendState.pending ||
            local.sendState == ChatSendState.failed ||
            local.isOptimistic) {
          _cancelAutoRetry(message.id);
          final groupId = _groupId;
          if (groupId != null) {
            unawaited(_outbox.remove(groupId, message.id));
          }
        }
        // Keep local createdAt so serverTimestamp reconcile does not reshuffle
        // the bubble and yank the scroll position.
        var reconciled = local.createdAt != null
            ? message.copyWith(
                createdAt: local.createdAt,
                sendState: ChatSendState.sent,
              )
            : message.copyWith(sendState: ChatSendState.sent);
        // A reaction or a delete this device has already shown stays on top
        // until the server's own copy catches up, so a snapshot that predates
        // the commit cannot make the emoji or the deleted bubble blink back.
        reconciled = _pending.overlay(message.id, reconciled);
        _clearUploadUi(message.id);
        _replaceOrdered(index, reconciled);
        continue;
      }
      if (local.sendState != ChatSendState.failed) {
        _replaceOrdered(index, message);
      }
    }
  }

  void _upsert(ChatMessage message) {
    final index = _messageIndex[message.id];
    if (index == null) {
      _insertOrdered(message);
    } else {
      _replaceOrdered(index, message);
    }
    _contentRevision++;
    notifyListeners();
  }

  int _compareMessages(ChatMessage a, ChatMessage b) {
    final aTime = a.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
    final bTime = b.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
    final timestamp = aTime.compareTo(bTime);
    return timestamp != 0 ? timestamp : a.id.compareTo(b.id);
  }

  void _insertOrdered(ChatMessage message) {
    var low = 0;
    var high = _messages.length;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (_compareMessages(_messages[middle], message) <= 0) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    _messages.insert(low, message);
    _reindexFrom(low);
  }

  void _replaceOrdered(int index, ChatMessage message) {
    final current = _messages[index];
    if (_compareMessages(current, message) == 0) {
      _messages[index] = message;
      return;
    }
    _messages.removeAt(index);
    _messageIndex.remove(current.id);
    _reindexFrom(index);
    _insertOrdered(message);
  }

  void _reindexFrom(int start) {
    for (var index = start; index < _messages.length; index++) {
      _messageIndex[_messages[index].id] = index;
    }
  }

  void _finishSendForGroup(
    String id,
    Result<ChatMessage> result,
    String? targetGroupId,
    int generation,
  ) {
    if (_disposed) return;
    if (targetGroupId == null || !_isSession(targetGroupId, generation)) {
      if (result.isSuccess && targetGroupId != null) {
        unawaited(_outbox.remove(targetGroupId, id));
      }
      return;
    }
    result.fold(
      onSuccess: (message) {
        _cancelAutoRetry(id);
        // Keep the local preview bytes until the watching stream reconciles the
        // server document (that paint already has the remote frame). Clearing
        // them here caused a white flash on successful media sends.
        _clearUploadUi(id, clearPreview: false);
        final groupId = _groupId;
        if (groupId != null) {
          unawaited(_outbox.remove(groupId, id));
        }
        final index = _messageIndex[id];
        final local = index != null ? _messages[index] : null;
        final reconciled = local?.createdAt != null
            ? message.copyWith(
                createdAt: local!.createdAt,
                sendState: ChatSendState.sent,
              )
            : message.copyWith(sendState: ChatSendState.sent);
        _upsert(reconciled);
      },
      onFailure: (failure) {
        final index = _messageIndex[id];
        if (index == null) return;
        final current = _messages[index];
        // Stream already confirmed this messageId — ignore transport false-negatives.
        if (!current.isOptimistic && current.sendState == ChatSendState.sent) {
          _cancelAutoRetry(id);
          final groupId = _groupId;
          if (groupId != null) {
            unawaited(_outbox.remove(groupId, id));
          }
          return;
        }
        if (isTransientChatFailure(failure)) {
          _messages[index] = current.copyWith(
            sendState: ChatSendState.pending,
            clearFailureMessage: true,
          );
          notifyListeners();
          unawaited(_persistPending(_messages[index]));
          _scheduleAutoRetry(id);
          return;
        }
        _cancelAutoRetry(id);
        _messages[index] = current.copyWith(
          sendState: ChatSendState.failed,
          failureMessage: chatFailureCode(failure),
        );
        _failure = failure;
        notifyListeners();
      },
    );
  }

  Future<void> _restoreOutbox(String groupId, int generation) async {
    try {
      final pending = await _outbox.load(groupId);
      if (_disposed || !_isSession(groupId, generation)) return;
      for (final message in pending) {
        if (_messageIndex.containsKey(message.id)) continue;
        _upsert(message.copyWith(sendState: ChatSendState.pending));
        _scheduleAutoRetry(message.id);
      }
    } catch (_) {
      // Outbox is best-effort; never block chat open.
    }
  }

  Future<void> _persistPending(ChatMessage message, {String? groupId}) async {
    try {
      final targetGroupId = groupId ?? _groupId;
      if (targetGroupId == null) return;
      await _outbox.upsert(targetGroupId, message);
    } catch (_) {}
  }

  void _onNetworkChanged() {
    // "Unknown" means we are no longer proven offline — pending sends should
    // be retried instead of waiting for a second DNS probe to succeed.
    if (_network?.canAttemptRequest == true) {
      _kickPendingRetries(forceImmediate: true);
      final groupId = _groupId;
      if (groupId != null) {
        _receiptRetryTimer?.cancel();
        _receiptRetryTimer = null;
        _receiptRetryAttempt = 0;
        unawaited(_drainReadReceipts(
          groupId: groupId, generation: _sessionGeneration,
        ));
      }
    }
  }

  void _kickPendingRetries({bool forceImmediate = false}) {
    for (final message in _messages) {
      if (message.sendState != ChatSendState.pending || message.isDeleted) {
        continue;
      }
      if (forceImmediate) {
        _autoRetryTimers.remove(message.id)?.cancel();
        unawaited(_autoRetrySend(message.id));
      } else if (!_autoRetryTimers.containsKey(message.id) &&
          !_autoRetryInFlight.contains(message.id)) {
        _scheduleAutoRetry(message.id);
      }
    }
  }

  void _scheduleAutoRetry(String id) {
    if (_disposed) return;
    _autoRetryTimers.remove(id)?.cancel();
    final attempt = _autoRetryAttempt[id] ?? 0;
    if (attempt >= kChatSendMaxAggressiveRetries) {
      final index = _messageIndex[id];
      if (index != null &&
          _messages[index].sendState == ChatSendState.pending) {
        _messages[index] = _messages[index].copyWith(
          sendState: ChatSendState.failed,
          failureMessage: ChatFailureCodes.network,
        );
        // Bump the chrome revision so the Selector slice changes and the
        // pending->failed flip actually repaints (previously it didn't).
        _contentRevision++;
        _safeNotify();
      }
      return;
    }
    final delay = chatSendBackoffDelay(attempt);
    _autoRetryAttempt[id] = attempt + 1;
    _autoRetryTimers[id] = Timer(delay, () {
      _autoRetryTimers.remove(id);
      unawaited(_autoRetrySend(id));
    });
  }

  Future<void> _autoRetrySend(String id) async {
    if (_disposed || _autoRetryInFlight.contains(id)) return;
    final index = _messageIndex[id];
    if (index == null) return;
    final message = _messages[index];
    final groupId = _groupId;
    final generation = _sessionGeneration;
    if (groupId == null) return;
    // The attempt counter is incremented when a retry is scheduled. An
    // attempt equal to the cap is therefore the final allowed retry; only a
    // value above the cap should be rejected here. The scheduler itself stops
    // creating another retry after that final attempt fails.
    if ((_autoRetryAttempt[id] ?? 0) > kChatSendMaxAggressiveRetries) {
      if (message.sendState == ChatSendState.pending) {
        _messages[index] = message.copyWith(
          sendState: ChatSendState.failed,
          failureMessage: ChatFailureCodes.network,
        );
        _contentRevision++;
        _safeNotify();
      }
      return;
    }
    if (message.sendState != ChatSendState.pending || message.isDeleted) {
      return;
    }
    if (!message.isOptimistic && message.sendState == ChatSendState.sent) {
      return;
    }
    _autoRetryInFlight.add(id);
    try {
      if (_pendingUploads.containsKey(id) &&
          (message.mediaUrl == null || message.mediaUrl!.isEmpty)) {
        final payload = _pendingUploads[id];
        if (payload != null) {
          _beginLocalMediaPreview(id, payload.bytes);
        }
        await _performMediaUpload(id, generation: generation);
        return;
      }
      final result = await _repository.sendMessage(
        groupId: groupId,
        messageId: message.id,
        type: message.type,
        text: message.text,
        mediaUrl: message.mediaUrl,
        thumbnailUrl: message.thumbnailUrl,
        mediaId: message.mediaId,
        replyToMessageId: message.replyToMessageId,
        stickerKey: message.stickerKey,
        stickerCreatorId: message.stickerCreatorId,
        stickerCreatorName: message.stickerCreatorName,
      );
      _finishSendForGroup(id, result, groupId, generation);
    } finally {
      _autoRetryInFlight.remove(id);
    }
  }

  void _cancelAutoRetry(String id) {
    _autoRetryTimers.remove(id)?.cancel();
    _autoRetryAttempt.remove(id);
    _autoRetryInFlight.remove(id);
  }

  void _cancelAllAutoRetries() {
    for (final timer in _autoRetryTimers.values) {
      timer.cancel();
    }
    _autoRetryTimers.clear();
    _autoRetryAttempt.clear();
    _autoRetryInFlight.clear();
  }

  bool _isSession(String groupId, int generation) =>
      !_disposed && _sessionGeneration == generation && _groupId == groupId;

  String? _previewFor(ChatMessage? message) {
    if (message == null) return null;
    if (message.isDeleted) return 'Original message unavailable';
    if (message.type == ChatMessageType.text &&
        (message.text ?? '').trim().isNotEmpty) {
      return message.text!.trim();
    }
    if (message.isCatalogSticker) return '[sticker]';
    return '[${message.type.name}]';
  }

  String _newId() =>
      '${DateTime.now().microsecondsSinceEpoch}_${_messages.length}';

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _markDelivered(List<ChatMessage> incoming) async {
    final groupId = _groupId;
    final uid = _currentUserId;
    final generation = _sessionGeneration;
    if (groupId == null || uid == null) return;
    _pendingDeliveredIds.addAll(incoming
        .where((message) =>
            message.senderId != uid &&
            !message.isOptimistic &&
            !_deliveredMessageIds.contains(message.id))
        .map((message) => message.id));
    await _drainReadReceipts(groupId: groupId, generation: generation);
  }

  @override
  void dispose() {
    _disposed = true;
    _network?.removeListener(_onNetworkChanged);
    _cancelAllAutoRetries();
    _receiptRetryTimer?.cancel();
    for (final notifier in _uploadUi.values) {
      notifier.dispose();
    }
    _uploadUi.clear();
    _localPreviews.clear();
    unawaited(_subscription?.cancel());
    super.dispose();
  }
}

final class _PendingMediaUpload {
  const _PendingMediaUpload({
    required this.groupId,
    required this.bytes,
    required this.fileName,
    required this.contentType,
    required this.senderId,
    required this.senderName,
    required this.senderAvatar,
    required this.senderRole,
    this.replyToMessageId,
    this.replyPreview,
    this.forceType,
    this.stickerCreatorId,
    this.stickerCreatorName,
  });

  final String groupId;
  final Uint8List bytes;
  final String fileName;
  final String contentType;
  final String senderId;
  final String senderName;
  final String senderAvatar;
  final String senderRole;
  final String? replyToMessageId;
  final String? replyPreview;
  final ChatMessageType? forceType;
  final String? stickerCreatorId;
  final String? stickerCreatorName;
}
