import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/chat_models.dart';

/// Lightweight durable outbox for pending chat sends (text/sticker/metadata).
///
/// Raw media bytes stay in-memory only; once mediaUrl/mediaId exist the
/// metadata can be persisted for retry after rebuild.
final class PendingChatOutbox {
  PendingChatOutbox({SharedPreferences? prefs}) : _prefsOverride = prefs;

  final SharedPreferences? _prefsOverride;
  final Map<String, Future<void>> _scopeTails = <String, Future<void>>{};

  String _key(String scope) => 'pubget.chat.outbox.$scope';

  /// SharedPreferences is a read-modify-write store. Serialize operations per
  /// chat scope so concurrent sends/removals cannot overwrite each other's
  /// entries or resurrect an already-confirmed message.
  Future<T> _serialized<T>(
    String scope,
    Future<T> Function() operation,
  ) {
    final previous = _scopeTails[scope] ?? Future<void>.value();
    final completer = Completer<T>();
    final next = previous.then((_) async {
      try {
        completer.complete(await operation());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    _scopeTails[scope] = next.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return completer.future;
  }

  Future<SharedPreferences> _prefs() async =>
      _prefsOverride ?? SharedPreferences.getInstance();

  Future<List<ChatMessage>> load(String scope) => _serialized(scope, () async {
    final raw = (await _prefs()).getString(_key(scope));
    if (raw == null || raw.isEmpty) return const <ChatMessage>[];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .whereType<Map>()
          .map((item) {
            final map = Map<String, dynamic>.from(item);
            final id = map['id'] as String? ?? '';
            if (id.isEmpty) return null;
            return ChatMessage.fromMap(
              map,
              id: id,
              sendState: ChatSendState.pending,
            ).copyWith(isOptimistic: true, clearFailureMessage: true);
          })
          .whereType<ChatMessage>()
          .toList(growable: false);
    } catch (_) {
      debugPrint('PendingChatOutbox: dropped an unreadable entry for "$scope".');
      return const <ChatMessage>[];
    }
  });

  Future<void> upsert(String scope, ChatMessage message) =>
      _serialized(scope, () async {
        if (message.id.isEmpty || !_isPersistable(message)) return;
        final prefs = await _prefs();
        final maps = _decodeMaps(prefs.getString(_key(scope)));
        if (maps == null) {
          // The stored list was unreadable. Starting a fresh list is the only
          // option, but say so instead of silently discarding what was there.
          debugPrint(
            'PendingChatOutbox: resetting corrupt outbox for "$scope" on write.',
          );
        }
        final entries = maps ?? <Map<String, dynamic>>[];
        entries.removeWhere((item) => item['id'] == message.id);
        entries.add(_toMap(message));
        await prefs.setString(_key(scope), jsonEncode(entries));
      });

  Future<void> remove(String scope, String messageId) =>
      _serialized(scope, () async {
        final prefs = await _prefs();
        final maps = _decodeMaps(prefs.getString(_key(scope)));
        // Never overwrite a corrupt payload with an empty list: the caller is
        // only removing one message, so leave the raw value untouched.
        if (maps == null) {
          debugPrint(
            'PendingChatOutbox: skipped remove on corrupt outbox for "$scope".',
          );
          return;
        }
        maps.removeWhere((item) => item['id'] == messageId);
        if (maps.isEmpty) {
          await prefs.remove(_key(scope));
          return;
        }
        await prefs.setString(_key(scope), jsonEncode(maps));
      });

  bool _isPersistable(ChatMessage message) {
    if (message.type == ChatMessageType.image ||
        message.type == ChatMessageType.video ||
        message.type == ChatMessageType.gif ||
        message.type == ChatMessageType.audio ||
        message.type == ChatMessageType.file) {
      final hasMedia =
          (message.mediaUrl != null && message.mediaUrl!.isNotEmpty) ||
          (message.mediaId != null && message.mediaId!.isNotEmpty);
      return hasMedia;
    }
    return true;
  }

  List<Map<String, dynamic>>? _decodeMaps(String? raw) {
    if (raw == null || raw.isEmpty) return <Map<String, dynamic>>[];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> _toMap(ChatMessage message) {
    return <String, dynamic>{
      'id': message.id,
      'senderId': message.senderId,
      'senderName': message.senderName,
      'senderAvatar': message.senderAvatar,
      'senderRole': message.senderRole,
      'type': message.type.name,
      'text': message.text,
      'mediaUrl': message.mediaUrl,
      'thumbnailUrl': message.thumbnailUrl,
      'mediaId': message.mediaId,
      'replyToMessageId': message.replyToMessageId,
      'replyPreview': message.replyPreview,
      'stickerKey': message.stickerKey,
      'stickerCreatorId': message.stickerCreatorId,
      'stickerCreatorName': message.stickerCreatorName,
      'createdAt': message.createdAt?.toIso8601String(),
      'editedAt': null,
      'deletedAt': null,
      'pinnedAt': null,
      'reactions': const <String, int>{},
      'recipientCount': 0,
      'deliveredCount': 0,
      'readCount': 0,
    };
  }
}
