import 'dart:typed_data';

import '../../../core/errors/result.dart';
import '../models/chat_models.dart';

abstract interface class ChatRepository {
  Stream<Result<List<ChatMessage>>> watchMessages(
    String groupId, {
    int limit = 40,
  });

  Future<Result<List<ChatMessage>>> getRecentMessages({
    required String groupId,
    int limit = 40,
  });

  Future<Result<List<ChatMessage>>> getOlderMessages({
    required String groupId,
    required ChatMessage before,
    int limit = 40,
  });

  Future<Result<ChatMessage>> sendMessage({
    required String groupId,
    required String messageId,
    required ChatMessageType type,
    String? text,
    String? mediaUrl,
    String? thumbnailUrl,
    String? mediaId,
    String? replyToMessageId,
    String? stickerKey,
    String? stickerCreatorId,
    String? stickerCreatorName,
  });

  Future<Result<ChatMessage>> forwardMessage({
    required String sourceGroupId,
    required String messageId,
    String? destinationGroupId,
    String? destinationChatId,
  });

  Future<Result<void>> reportMessage({
    required String groupId,
    required String messageId,
    required String reason,
    String details = '',
  });

  Future<Result<ChatMessage>> editMessage({
    required String groupId,
    required String messageId,
    required String text,
  });

  Future<Result<void>> deleteMessage({
    required String groupId,
    required String messageId,
  });

  Future<Result<void>> pinMessage({
    required String groupId,
    required String messageId,
    required bool pinned,
  });

  Future<Result<void>> addReaction({
    required String groupId,
    required String messageId,
    required String reaction,
  });

  Future<Result<void>> markAsRead({
    required String groupId,
    required List<String> messageIds,
  });

  Future<Result<void>> markAsDelivered({
    required String groupId,
    required List<String> messageIds,
  });

  Future<Result<void>> updateChatBackground({
    required String groupId,
    required String? backgroundUrl,
  });

  Future<Result<ChatMediaUpload>> uploadMedia({
    required String groupId,
    required String mediaId,
    required Uint8List bytes,
    required String fileName,
    required String contentType,
    required void Function(double progress) onProgress,
    void Function()? onBytesUploaded,
  });

  /// Returns the already-prepared media doc when a previous attempt produced
  /// ready output (e.g. the client timed out waiting in [uploadMedia]), so
  /// retries skip re-uploading bytes. Returns null when no ready doc exists.
  Future<Result<ChatMediaUpload?>> findReadyMedia({
    required String groupId,
    required String mediaId,
  });
}


/// Optional capability implemented by the Firebase repository to discard a
/// failed attachment through the authenticated Worker cleanup outbox.
abstract interface class ChatMediaDiscardRepository {
  Future<Result<void>> discardMedia({
    required String groupId,
    required String mediaId,
  });
}
