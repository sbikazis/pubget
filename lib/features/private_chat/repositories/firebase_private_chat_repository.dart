import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart' hide Result;
import 'package:firebase_auth/firebase_auth.dart';
import '../../../core/media/media_kind.dart';
import '../../../core/media/media_repository_factory.dart';
import '../../../core/media/r2_media_storage_provider.dart';

import '../../../core/errors/failure.dart';
import '../../../core/errors/result.dart';
import '../../groups/models/chat_models.dart';
import '../../groups/repositories/group_worker_client.dart';
import '../../groups/services/chat_send_reliability.dart';
import '../models/private_chat_models.dart';
import 'private_chat_repository.dart';

final class FirebasePrivateChatRepository implements PrivateChatRepository, PrivateChatUnreadCountRepository, PrivateChatMediaDiscardRepository {
  FirebasePrivateChatRepository({
    FirebaseFirestore? firestore,
    // Retained for wiring compatibility; writes now use the free Worker path.
    FirebaseFunctions? functions,
    GroupWorkerClient? workerClient,
    R2MediaStorageProvider? mediaStorage,
  }) : _firestoreOverride = firestore,
       _workerClient = workerClient ?? HttpGroupWorkerClient.forFirebase(),
       _mediaStorage = mediaStorage;

  final FirebaseFirestore? _firestoreOverride;
  FirebaseFirestore get _firestore => _firestoreOverride ?? FirebaseFirestore.instance;
  final GroupWorkerClient _workerClient;
  R2MediaStorageProvider? _mediaStorage;

  R2MediaStorageProvider get _mediaStorageProvider =>
      _mediaStorage ??= createR2MediaStorageProvider();

  String? get _uid => FirebaseAuth.instance.currentUser?.uid;

  CollectionReference<Map<String, dynamic>> get _chats =>
      _firestore.collection('privateChats');

  CollectionReference<Map<String, dynamic>> _messages(String chatId) =>
      _chats.doc(chatId).collection('messages');

  Query<Map<String, dynamic>> _listQuery(String uid) => _chats
      .where('participantIds', arrayContains: uid)
      .orderBy('lastMessageAt', descending: true)
      .orderBy(FieldPath.documentId, descending: true);

  List<PrivateChatSummary> _summaries(
    QuerySnapshot<Map<String, dynamic>> snapshot,
  ) {
    // Keep hidden documents in the stream model so a hide performed on
    // another device can clear a previously visible row in the provider.
    // Presentation and unread aggregation apply the per-user hidden flag.
    return snapshot.docs
        .map((doc) => PrivateChatSummary.fromMap(doc.data(), id: doc.id))
        .toList(growable: false);
  }

  @override
  Future<Result<String>> startChat(String otherUserId) => _guard(() async {
    final result = await _workerClient.post(
      '/callables/startPrivateChat',
      <String, dynamic>{'otherUserId': otherUserId},
    );
    return result['chatId'] as String;
  });

  @override
  Stream<Result<List<PrivateChatSummary>>> watchChats({int limit = 20}) {
    final uid = _uid;
    if (uid == null) {
      return Stream<Result<List<PrivateChatSummary>>>.value(
        const FailureResult<List<PrivateChatSummary>>(
          PermissionError('Sign in to view private chats.'),
        ),
      );
    }
    return _resultStream(
      _listQuery(uid)
          .limit(limit)
          .snapshots()
          .map((snapshot) => _summaries(snapshot)),
    );
  }

  @override
  Stream<Result<int>> watchUnreadCount(String userId) {
    return _resultStream(
      _chats
          .where('participantIds', arrayContains: userId)
          .snapshots()
          .map((snapshot) => snapshot.docs
              .map((doc) => PrivateChatSummary.fromMap(doc.data(), id: doc.id))
              .where((chat) =>
                  !chat.isHiddenFor(userId) && chat.isUnreadFor(userId))
              .length),
    );
  }

  @override
  Future<Result<List<PrivateChatSummary>>> getOlderChats({
    required PrivateChatSummary before,
    int limit = 20,
  }) => _guard(() async {
    final uid = _uid;
    if (uid == null) return const <PrivateChatSummary>[];
    final timestamp = before.lastMessageAt;
    if (timestamp == null) return const <PrivateChatSummary>[];
    final snapshot = await _listQuery(uid)
        .startAfter(<Object>[Timestamp.fromDate(timestamp), before.id])
        .limit(limit)
        .get();
    return _summaries(snapshot);
  });

  @override
  Stream<Result<List<ChatMessage>>> watchMessages(
    String chatId, {
    int limit = 40,
  }) {
    return _resultStream(
      _messages(chatId)
          .orderBy('createdAt', descending: true)
          .orderBy(FieldPath.documentId, descending: true)
          .limit(limit)
          .snapshots()
          .map((snapshot) => snapshot.docs
              .map((doc) => ChatMessage.fromMap(doc.data(), id: doc.id))
              .toList(growable: false)),
    );
  }

  @override
  Future<Result<List<ChatMessage>>> getOlderMessages({
    required String chatId,
    required ChatMessage before,
    int limit = 40,
  }) => _guard(() async {
    final timestamp = before.createdAt;
    if (timestamp == null) return const <ChatMessage>[];
    final snapshot = await _messages(chatId)
        .orderBy('createdAt', descending: true)
        .orderBy(FieldPath.documentId, descending: true)
        .startAfter(<Object>[Timestamp.fromDate(timestamp), before.id])
        .limit(limit)
        .get();
    return snapshot.docs
        .map((doc) => ChatMessage.fromMap(doc.data(), id: doc.id))
        .toList(growable: false);
  });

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
  }) => _guard(() async {
    final result = await _workerClient.post(
      '/callables/sendPrivateMessage',
      <String, dynamic>{
        'chatId': chatId,
        'messageId': messageId,
        'type': type.name,
        'text': ?text,
        'mediaId': ?mediaId,
        'replyToMessageId': ?replyToMessageId,
      },
    );
    return ChatMessage.fromMap(
      Map<String, dynamic>.from(result['message'] as Map),
      id: result['messageId'] as String,
    );
  });

  @override
  Future<Result<void>> deleteMessage({
    required String chatId,
    required String messageId,
  }) =>
      _call('deletePrivateMessage', {'chatId': chatId, 'messageId': messageId});

  @override
  Future<Result<void>> markAsRead({
    required String chatId,
    required List<String> messageIds,
  }) => _call('markPrivateMessagesRead', {
    'chatId': chatId,
    'messageIds': messageIds,
  });

  @override
  Future<Result<void>> markAsDelivered({
    required String chatId,
    required List<String> messageIds,
  }) => _call('markPrivateMessagesDelivered', {
    'chatId': chatId,
    'messageIds': messageIds,
  });

  @override
  Future<Result<void>> deleteChat(String chatId) =>
      _call('deletePrivateChat', {'chatId': chatId});

  @override
  Future<Result<ChatMediaUpload>> uploadMedia({
    required String chatId,
    required String mediaId,
    required Uint8List bytes,
    required String fileName,
    required String contentType,
    required void Function(double progress) onProgress,
  }) => _guard(() async {
    final uid = _uid;
    if (uid == null || bytes.isEmpty) {
      throw const PermissionError('Sign in before sending media.');
    }
    final type = chatMediaTypeFor(contentType: contentType, fileName: fileName);

    // A previous attempt may have completed the R2 PUT and committed the
    // server-owned media document even if the client lost the registration
    // response. Reuse that ready object for the stable mediaId instead of
    // uploading a second object and colliding with the existing registration.
    final existingSnapshot = await _firestore
        .collection('privateChats')
        .doc(chatId)
        .collection('media')
        .doc(mediaId)
        .get();
    final existing = existingSnapshot.data();
    final expectedStoredMediaType =
        type == ChatMessageType.gif ? 'image' : type.name;
    if (existing != null &&
        existing['status'] == 'ready' &&
        existing['uploaderId'] == uid &&
        existing['mediaType'] == expectedStoredMediaType) {
      final originalPath = existing['originalPath'] as String?;
      final mediaPath = existing['mediumPath'] as String? ?? originalPath;
      if (originalPath != null && mediaPath != null) {
        return ChatMediaUpload(
          mediaUrl: mediaPath,
          thumbnailUrl: existing['thumbnailPath'] as String?,
          mediaId: mediaId,
          type: type,
          width: (existing['width'] as num?)?.toInt(),
          height: (existing['height'] as num?)?.toInt(),
        );
      }
    }

    final kind = switch (type) {
      ChatMessageType.video => MediaKind.reels,
      ChatMessageType.audio => MediaKind.audio,
      ChatMessageType.file => MediaKind.documents,
      _ => MediaKind.image,
    };
    final extension = _extension(fileName, contentType);
    final path = await _mediaStorageProvider.upload(
      ownerUid: uid,
      kind: kind,
      bytes: bytes,
      contentType: contentType,
      extension: extension,
      scopeType: 'privateChats',
      scopeId: chatId,
      onProgress: onProgress,
      retainForMetadataCommit: true,
      idempotencyKey: mediaId,
    );

    // Chat media metadata is server-owned by Firestore rules. The Worker
    // verifies the uploaded R2 object and creates the ready metadata record.
    try {
      await _workerClient.post('/callables/registerChatMedia', {
        'scopeType': 'privateChats',
        'scopeId': chatId,
        'mediaId': mediaId,
        'key': path,
        'mediaType': type.name,
        'fileName': fileName,
      });
      await _mediaStorageProvider.acknowledgeUpload(path);
    } catch (_) {
      // Ask the Worker to durably queue cleanup even if registration failed
      // before the Firestore media document was created. Direct deletion is a
      // fallback only when the cleanup callable itself is unavailable.
      try {
        await _workerClient.post('/callables/discardChatMedia', {
          'scopeType': 'privateChats',
          'scopeId': chatId,
          'mediaId': mediaId,
          'key': path,
        });
      } catch (_) {
        try {
          await _mediaStorageProvider.delete(path);
        } catch (_) {}
      }
      await _mediaStorageProvider.discardUpload(path);
      rethrow;
    }
    onProgress(1);

    return ChatMediaUpload(
      mediaUrl: path,
      thumbnailUrl: type == ChatMessageType.image ? path : null,
      mediaId: mediaId,
      type: type,
    );
  });

  @override
  Future<Result<void>> discardMedia({
    required String chatId,
    required String mediaId,
  }) => _call('discardChatMedia', {
    'scopeType': 'privateChats',
    'scopeId': chatId,
    'mediaId': mediaId,
  });

  String _extension(String fileName, String contentType) {
    if (contentType == 'video/quicktime') return 'mov';
    if (contentType == 'video/webm') return 'webm';
    if (contentType.startsWith('video/')) return 'mp4';
    if (contentType == 'audio/mpeg') return 'mp3';
    if (contentType == 'audio/aac') return 'aac';
    if (contentType == 'audio/ogg') return 'ogg';
    if (contentType == 'audio/mp4') return 'm4a';
    if (contentType == 'image/png') return 'png';
    if (contentType == 'image/webp') return 'webp';
    if (contentType == 'image/gif') return 'gif';
    if (contentType == 'application/pdf') return 'pdf';
    return 'jpg';
  }
  Future<Result<void>> _call(String name, Map<String, dynamic> data) =>
      _guard(() async {
        await _workerClient.post('/callables/$name', data);
      });

  Stream<Result<T>> _resultStream<T>(Stream<T> source) =>
      source.transform(
        StreamTransformer<T, Result<T>>.fromHandlers(
          handleData: (T value, EventSink<Result<T>> sink) =>
              sink.add(Success<T>(value)),
          handleError: (
            Object error,
            StackTrace stackTrace,
            EventSink<Result<T>> sink,
          ) {
            sink.add(FailureResult<T>(_chatFailure(error)));
          },
        ),
      );

  Future<Result<T>> _guard<T>(Future<T> Function() action) async {
    try {
      return Success<T>(await action());
    } on Object catch (error) {
      return FailureResult<T>(_chatFailure(error));
    }
  }
}

Failure _chatFailure(Object error) {
  if (error is GroupWorkerException) {
    return switch (error.statusCode) {
      401 || 403 => const PermissionError(ChatFailureCodes.permission),
      404 => const NotFoundError(ChatFailureCodes.notFound),
      409 => const TransactionConflictError(ChatFailureCodes.serviceUnavailable),
      429 => const RateLimitedError(ChatFailureCodes.rateLimited),
      >= 500 => const UnavailableError(ChatFailureCodes.serviceUnavailable),
      >= 400 => const ValidationError(ChatFailureCodes.validation),
      _ => const UnknownError(ChatFailureCodes.unknown),
    };
  }
  if (error is FirebaseFunctionsException) {
    return switch (error.code) {
      'unauthenticated' ||
      'permission-denied' => const PermissionError(ChatFailureCodes.permission),
      'not-found' => const NotFoundError(ChatFailureCodes.notFound),
      'unavailable' ||
      'internal' ||
      'aborted' ||
      'data-loss' => const UnavailableError(
        ChatFailureCodes.serviceUnavailable,
      ),
      'deadline-exceeded' => const TimeoutError(ChatFailureCodes.timeout),
      'resource-exhausted' => const RateLimitedError(ChatFailureCodes.rateLimited),
      'invalid-argument' ||
      'failed-precondition' ||
      'already-exists' => const ValidationError(ChatFailureCodes.validation),
      _ => const UnavailableError(ChatFailureCodes.serviceUnavailable),
    };
  }
  if (error is FirebaseException) {
    return switch (error.code) {
      'network-request-failed' ||
      'network-error' => const NetworkError(ChatFailureCodes.network),
      'unavailable' ||
      'internal' ||
      'aborted' ||
      'data-loss' => const UnavailableError(
        ChatFailureCodes.serviceUnavailable,
      ),
      'deadline-exceeded' => const TimeoutError(ChatFailureCodes.timeout),
      _ => const UnavailableError(ChatFailureCodes.serviceUnavailable),
    };
  }
  return const UnknownError(ChatFailureCodes.unknown);
}
