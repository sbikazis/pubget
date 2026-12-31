import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../errors/failure.dart';
import 'media_kind.dart';
import 'upload_staging_store.dart';

/// Persistent client-side staging and resumable R2 multipart transfer.
///
/// The queue stores the source bytes in app-private support storage and the
/// server session/confirmed part ETags in SharedPreferences. It resumes when
/// the same logical file is retried after process restart. This is foreground
/// recovery; it does not claim OS-managed background transfer while terminated.
final class PersistentR2UploadQueue {
  PersistentR2UploadQueue({
    required String workerUrl,
    required Future<String?> Function() idTokenProvider,
    required http.Client client,
    SharedPreferences? preferences,
    UploadStagingStore? stagingStore,
    this.chunkBytes = 8 * 1024 * 1024,
    this.maxRetries = 5,
  }) : _baseUrl = workerUrl.replaceAll(RegExp(r'/+$'), ''),
       _idTokenProvider = idTokenProvider,
       _client = client,
       _preferences = preferences,
       _stagingStore = stagingStore ?? createUploadStagingStore();

  static const _uuid = Uuid();
  static const _statePrefix = 'pubget.media.upload.v1.';
  final Map<String, Future<String>> _inFlight = <String, Future<String>>{};
  final String _baseUrl;
  final Future<String?> Function() _idTokenProvider;
  final http.Client _client;
  SharedPreferences? _preferences;
  final UploadStagingStore _stagingStore;
  final int chunkBytes;
  final int maxRetries;

  Future<SharedPreferences> _prefs() async =>
      _preferences ??= await SharedPreferences.getInstance();

  Future<void> _cleanupStaleEntries() async {
    const retention = Duration(days: 7);
    final prefs = await _prefs();
    final referenced = <String>{};
    final now = DateTime.now();
    final stateKeys = prefs.getKeys().where((key) => key.startsWith(_statePrefix)).toList();
    for (final key in stateKeys) {
      final raw = prefs.getString(key);
      if (raw == null) {
        await prefs.remove(key);
        continue;
      }
      try {
        final state = jsonDecode(raw) as Map<String, dynamic>;
        final stagedKey = state['stagedKey'] as String?;
        final updatedAt = DateTime.tryParse(state['updatedAt'] as String? ?? '');
        if (updatedAt != null && now.difference(updatedAt) > retention) {
          if (stagedKey != null) await _stagingStore.delete(stagedKey);
          await prefs.remove(key);
        } else if (stagedKey != null) {
          referenced.add(stagedKey);
        }
      } on Object {
        await prefs.remove(key);
      }
    }
    await _stagingStore.cleanup(referenced);
  }

  String _fingerprint({
    required String ownerUid,
    required MediaKind kind,
    required String contentType,
    required String extension,
    required List<int> bytes,
    String? scopeType,
    String? scopeId,
    String? idempotencyKey,
  }) => sha256.convert(utf8.encode([
    ownerUid, kind.name, contentType, extension, scopeType ?? '', scopeId ?? '', idempotencyKey ?? '',
    sha256.convert(bytes).toString(),
  ].join('|'))).toString();

  Uri _uri(String path) => Uri.parse('$_baseUrl$path');

  Future<Map<String, String>> _headers() async {
    final token = await _idTokenProvider();
    if (token == null || token.isEmpty) throw const PermissionError('Sign in to upload media.');
    return {'authorization': 'Bearer $token'};
  }

  Future<Map<String, dynamic>?> _load(String fingerprint) async {
    final raw = (await _prefs()).getString('$_statePrefix$fingerprint');
    if (raw == null || raw.isEmpty) return null;
    try {
      final value = jsonDecode(raw) as Map<String, dynamic>;
      if (value['fingerprint'] != fingerprint ||
          value['operationId'] is! String ||
          value['stagedKey'] is! String ||
          value['parts'] is! List) return null;
      return value;
    } on Object {
      return null;
    }
  }

  Future<void> _save(String fingerprint, Map<String, dynamic> state) async {
    state['fingerprint'] = fingerprint;
    state['updatedAt'] = DateTime.now().toUtc().toIso8601String();
    await (await _prefs()).setString('$_statePrefix$fingerprint', jsonEncode(state));
  }

  Future<String> upload({
    required String ownerUid,
    required MediaKind kind,
    required List<int> bytes,
    required String contentType,
    required String extension,
    String? scopeType,
    String? scopeId,
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
    String? idempotencyKey,
  }) {
    final fingerprint = _fingerprint(
      ownerUid: ownerUid,
      kind: kind,
      contentType: contentType,
      extension: extension,
      bytes: bytes,
      scopeType: scopeType,
      scopeId: scopeId,
      idempotencyKey: idempotencyKey,
    );
    final pending = _inFlight[fingerprint];
    if (pending != null) return pending;
    final operation = _uploadInternal(
      fingerprint: fingerprint,
      ownerUid: ownerUid,
      kind: kind,
      bytes: bytes,
      contentType: contentType,
      extension: extension,
      scopeType: scopeType,
      scopeId: scopeId,
      onProgress: onProgress,
      isCancelled: isCancelled,
      idempotencyKey: idempotencyKey,
    );
    _inFlight[fingerprint] = operation;
    return operation.whenComplete(() {
      if (identical(_inFlight[fingerprint], operation)) {
        _inFlight.remove(fingerprint);
      }
    });
  }

  Future<String> _uploadInternal({
    required String fingerprint,
    required String ownerUid,
    required MediaKind kind,
    required List<int> bytes,
    required String contentType,
    required String extension,
    String? scopeType,
    String? scopeId,
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
    String? idempotencyKey,
  }) async {
    if (chunkBytes != 8 * 1024 * 1024) {
      throw StateError('The Worker multipart protocol currently requires 8 MiB chunks.');
    }
    await _cleanupStaleEntries();
    var state = await _load(fingerprint);
    String stagedKey;
    if (state == null || !await _stagingStore.exists(state['stagedKey'] as String? ?? '')) {
      final operationId = _uuid.v4();
      stagedKey = '$operationId.upload';
      await _stagingStore.write(stagedKey, bytes);
      state = <String, dynamic>{
        'operationId': operationId,
        'stagedKey': stagedKey,
        'sizeBytes': bytes.length,
        'uploadId': null,
        'key': null,
        'status': 'queued',
        'parts': <Map<String, dynamic>>[],
      };
      await _save(fingerprint, state);
    } else {
      stagedKey = state['stagedKey'] as String;
      if (await _stagingStore.length(stagedKey) != bytes.length) {
        await _stagingStore.delete(stagedKey);
        final operationId = _uuid.v4();
        stagedKey = '$operationId.upload';
        await _stagingStore.write(stagedKey, bytes);
        state = <String, dynamic>{
          'operationId': operationId, 'stagedKey': stagedKey,
          'sizeBytes': bytes.length, 'uploadId': null, 'key': null,
          'status': 'queued', 'parts': <Map<String, dynamic>>[],
        };
        await _save(fingerprint, state);
      }
    }

    final operationId = state['operationId'] as String;
    if (isCancelled?.call() ?? false) {
      await cancel(operationId);
      throw const CancelledError('Upload canceled.');
    }
    late http.Response start;
    try {
      start = await _client.post(
      _uri('/media/multipart'),
      headers: {...await _headers(), 'content-type': 'application/json'},
      body: jsonEncode({
        'operationId': operationId,
        'kind': kind.name,
        'contentType': contentType,
        'extension': extension,
        'sizeBytes': bytes.length,
        if (scopeType != null) 'scopeType': scopeType,
        if (scopeId != null) 'scopeId': scopeId,
      }),
    ).timeout(const Duration(seconds: 30));
    } on Object catch (error) {
      state['status'] = 'paused';
      state['lastError'] = error.toString();
      await _save(fingerprint, state);
      rethrow;
    }
    if (start.statusCode != 200 && start.statusCode != 201) {
      throw _httpFailure(start.statusCode, 'Could not create upload session.');
    }
    var session = jsonDecode(start.body) as Map<String, dynamic>;
    final key = session['key'] as String?;
    final uploadId = session['uploadId'] as String?;
    if (key == null || uploadId == null) throw StateError('Invalid upload session response.');
    state['key'] = key;
    state['uploadId'] = uploadId;
    state['parts'] = session['parts'] ?? state['parts'];
    state['status'] = session['status'] ?? 'uploading';
    await _save(fingerprint, state);
    if (state['status'] == 'completed') {
      onProgress?.call(1);
      return key;
    }
    if (state['status'] == 'aborted') {
      state['operationId'] = _uuid.v4();
      state['uploadId'] = null;
      state['key'] = null;
      state['parts'] = <Map<String, dynamic>>[];
      state['status'] = 'queued';
      await _save(fingerprint, state);
      return _uploadInternal(
        fingerprint: fingerprint,
        ownerUid: ownerUid, kind: kind, bytes: bytes, contentType: contentType,
        extension: extension, scopeType: scopeType, scopeId: scopeId,
        onProgress: onProgress, isCancelled: isCancelled,
        idempotencyKey: idempotencyKey,
      );
    }
    if (state['status'] != 'uploading') throw Exception('Upload session is not resumable.');

    final total = await _stagingStore.length(stagedKey);
    final count = (total / chunkBytes).ceil();
    var confirmed = (state['parts'] as List).cast<Map<String, dynamic>>();
    for (var partNumber = 1; partNumber <= count; partNumber++) {
      if (isCancelled?.call() ?? false) {
        await cancel(operationId);
        throw const CancelledError('Upload canceled.');
      }
      final matchingParts = confirmed.where((p) => p['partNumber'] == partNumber).toList();
      final existing = matchingParts.isEmpty ? null : matchingParts.first;
      if (existing != null) {
        onProgress?.call(((partNumber * chunkBytes).clamp(0, total) / total).toDouble());
        continue;
      }
      final startOffset = (partNumber - 1) * chunkBytes;
      final endOffset = (startOffset + chunkBytes).clamp(0, total).toInt();
      var succeeded = false;
      Object? lastError;
      for (var attempt = 0; attempt <= maxRetries && !succeeded; attempt++) {
        try {
          final request = http.StreamedRequest(
            'PUT', _uri('/media/multipart/$operationId/$partNumber'),
          )
            ..contentLength = endOffset - startOffset
            ..headers.addAll({
              ...await _headers(),
              'content-type': contentType,
              'content-length': (endOffset - startOffset).toString(),
            });
          final pending = _client.send(request);
          await request.sink.addStream(_stagingStore.read(stagedKey, startOffset, endOffset));
          await request.sink.close();
          final streamedResponse = await pending.timeout(const Duration(minutes: 3));
          final response = await http.Response.fromStream(streamedResponse).timeout(const Duration(minutes: 3));
          if (response.statusCode == 201) {
            final payload = jsonDecode(response.body) as Map<String, dynamic>;
            confirmed = [
              ...confirmed.where((p) => p['partNumber'] != partNumber),
              {'partNumber': partNumber, 'etag': payload['etag']},
            ]..sort((a, b) => (a['partNumber'] as int).compareTo(b['partNumber'] as int));
            state['parts'] = confirmed;
            state['status'] = 'uploading';
            await _save(fingerprint, state);
            succeeded = true;
          } else if (response.statusCode == 409 || response.statusCode >= 500 || response.statusCode == 429) {
            lastError = _httpFailure(response.statusCode, 'Upload part failed.');
            session = await _reconcile(operationId);
            confirmed = (session['parts'] as List).cast<Map<String, dynamic>>();
            if (confirmed.any((p) => p['partNumber'] == partNumber)) {
              state['parts'] = confirmed;
              await _save(fingerprint, state);
              succeeded = true;
            } else if (attempt < maxRetries) {
              await Future<void>.delayed(Duration(milliseconds: (250 * (1 << attempt)).clamp(250, 4000).toInt()));
            }
          } else {
            throw _httpFailure(response.statusCode, 'Upload part failed.');
          }
        } on Object catch (error) {
          lastError = error;
          if (error is PermissionError || error is ValidationError || error is NotFoundError) {
            state['status'] = 'failed';
            state['lastError'] = error.toString();
            await _save(fingerprint, state);
            rethrow;
          }
          if (attempt < maxRetries) {
            try {
              session = await _reconcile(operationId);
              confirmed = (session['parts'] as List).cast<Map<String, dynamic>>();
              if (confirmed.any((p) => p['partNumber'] == partNumber)) {
                state['parts'] = confirmed;
                await _save(fingerprint, state);
                succeeded = true;
              }
            } on Object {
              // Preserve the local checkpoint and retry after backoff.
            }
            if (!succeeded) {
              await Future<void>.delayed(Duration(milliseconds: (250 * (1 << attempt)).clamp(250, 4000).toInt()));
            }
          }
        }
      }
      if (!succeeded) {
        state['status'] = 'paused';
        state['lastError'] = lastError?.toString() ?? 'Upload part could not be confirmed.';
        await _save(fingerprint, state);
        throw lastError ?? Exception('Upload part could not be confirmed.');
      }
      onProgress?.call((endOffset / total).clamp(0, 1).toDouble());
    }

    if (isCancelled?.call() ?? false) {
      await cancel(operationId);
      throw const CancelledError('Upload canceled.');
    }
    late http.Response complete;
    try {
      complete = await _client.post(
      _uri('/media/multipart/$operationId/complete'),
      headers: {...await _headers(), 'content-type': 'application/json'},
      body: '{}',
    ).timeout(const Duration(minutes: 2));
    } on Object catch (error) {
      state['status'] = 'paused';
      state['lastError'] = error.toString();
      await _save(fingerprint, state);
      rethrow;
    }
    if (complete.statusCode != 201 && complete.statusCode != 200) {
      final reconciled = await _reconcile(operationId);
      if (reconciled['status'] != 'completed') {
        throw _httpFailure(complete.statusCode, 'Could not finalize uploaded media.');
      }
    }
    state['status'] = 'completed';
    await _save(fingerprint, state);
    onProgress?.call(1);
    return key;
  }

  Future<Map<String, dynamic>> _reconcile(String operationId) async {
    final response = await _client.get(
      _uri('/media/multipart/$operationId'),
      headers: await _headers(),
    ).timeout(const Duration(seconds: 30));
    if (response.statusCode != 200) throw _httpFailure(response.statusCode, 'Could not reconcile upload session.');
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  Future<void> acknowledge(String storageKey) async {
    final prefs = await _prefs();
    final keys = prefs.getKeys().where((key) => key.startsWith(_statePrefix)).toList();
    for (final prefKey in keys) {
      final raw = prefs.getString(prefKey);
      if (raw == null) continue;
      try {
        final state = jsonDecode(raw) as Map<String, dynamic>;
        if (state['key'] != storageKey) continue;
        final stagedKey = state['stagedKey'] as String?;
        if (stagedKey != null) await _stagingStore.delete(stagedKey);
        await prefs.remove(prefKey);
      } on Object {
        await prefs.remove(prefKey);
      }
    }
  }

  Future<void> cancel(String operationId) async {
    final prefs = await _prefs();
    final keys = prefs.getKeys().where((key) => key.startsWith(_statePrefix)).toList();
    for (final prefKey in keys) {
      final raw = prefs.getString(prefKey);
      if (raw == null) continue;
      Map<String, dynamic> state;
      try {
        state = jsonDecode(raw) as Map<String, dynamic>;
      } on Object {
        continue;
      }
      if (state['operationId'] != operationId) continue;
      final uploadId = state['uploadId'] as String?;
      if (uploadId != null && uploadId.isNotEmpty) {
        try {
          await _client.delete(
            _uri('/media/multipart/$operationId/abort'),
            headers: await _headers(),
          );
        } on Object {
          // The server's seven-day expiry cleanup remains the final safety net.
        }
      }
      final stagedKey = state['stagedKey'] as String?;
      if (stagedKey != null) await _stagingStore.delete(stagedKey);
      await prefs.remove(prefKey);
    }
  }

  Failure _httpFailure(int status, String message) {
    if (status == 401 || status == 403) return const PermissionError('Upload permission denied.');
    if (status == 413 || status == 400 || status == 415) return ValidationError(message);
    if (status == 404 || status == 410) return NotFoundError(message);
    if (status == 429) return const RateLimitedError('Upload rate limited. Please wait and retry.');
    if (status >= 500) return const UnavailableError('Upload service unavailable. Please retry.');
    return UnknownError('$message (HTTP $status).');
  }
}
