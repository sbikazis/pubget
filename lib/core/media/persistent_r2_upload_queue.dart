import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'media_kind.dart';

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
    Directory? stagingDirectory,
    this.chunkBytes = 8 * 1024 * 1024,
    this.maxRetries = 5,
  }) : _baseUrl = workerUrl.replaceAll(RegExp(r'/+$'), ''),
       _idTokenProvider = idTokenProvider,
       _client = client,
       _preferences = preferences,
       _stagingDirectory = stagingDirectory;

  static const _uuid = Uuid();
  static const _statePrefix = 'pubget.media.upload.v1.';
  final String _baseUrl;
  final Future<String?> Function() _idTokenProvider;
  final http.Client _client;
  SharedPreferences? _preferences;
  Directory? _stagingDirectory;
  final int chunkBytes;
  final int maxRetries;

  Future<SharedPreferences> _prefs() async =>
      _preferences ??= await SharedPreferences.getInstance();

  Future<Directory> _directory() async {
    final directory = _stagingDirectory ??=
        Directory('${(await getApplicationSupportDirectory()).path}/media_upload_queue');
    if (!await directory.exists()) await directory.create(recursive: true);
    await _cleanupStaleEntries(directory);
    return directory;
  }

  Future<void> _cleanupStaleEntries(Directory directory) async {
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
        final path = state['stagedPath'] as String?;
        final updatedAt = DateTime.tryParse(state['updatedAt'] as String? ?? '');
        if (updatedAt != null && now.difference(updatedAt) > retention) {
          if (path != null) {
            final file = File(path);
            if (await file.exists()) await file.delete();
          }
          await prefs.remove(key);
        } else if (path != null) {
          referenced.add(path);
        }
      } on Object {
        await prefs.remove(key);
      }
    }
    // Remove crash leftovers created before their queue record was committed.
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is File && !referenced.contains(entity.path)) {
        final modified = await entity.lastModified();
        if (now.difference(modified) > const Duration(hours: 24)) {
          await entity.delete();
        }
      }
    }
  }

  String _fingerprint({
    required String ownerUid,
    required MediaKind kind,
    required String contentType,
    required String extension,
    required List<int> bytes,
    String? scopeType,
    String? scopeId,
  }) => sha256.convert(utf8.encode([
    ownerUid, kind.name, contentType, extension, scopeType ?? '', scopeId ?? '',
    sha256.convert(bytes).toString(),
  ].join('|'))).toString();

  Uri _uri(String path) => Uri.parse('$_baseUrl$path');

  Future<Map<String, String>> _headers() async {
    final token = await _idTokenProvider();
    if (token == null || token.isEmpty) throw StateError('Sign in to upload media.');
    return {'authorization': 'Bearer $token'};
  }

  Future<Map<String, dynamic>?> _load(String fingerprint) async {
    final raw = (await _prefs()).getString('$_statePrefix$fingerprint');
    if (raw == null || raw.isEmpty) return null;
    try {
      final value = jsonDecode(raw) as Map<String, dynamic>;
      if (value['fingerprint'] != fingerprint ||
          value['operationId'] is! String ||
          value['stagedPath'] is! String ||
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
  }) async {
    if (chunkBytes != 8 * 1024 * 1024) {
      throw StateError('The Worker multipart protocol currently requires 8 MiB chunks.');
    }
    final fingerprint = _fingerprint(
      ownerUid: ownerUid, kind: kind, contentType: contentType,
      extension: extension, bytes: bytes, scopeType: scopeType, scopeId: scopeId,
    );
    final directory = await _directory();
    var state = await _load(fingerprint);
    File staged;
    if (state == null || !await File(state['stagedPath'] as String).exists()) {
      final operationId = _uuid.v4();
      staged = File('${directory.path}/$operationId.upload');
      final temporary = File('${staged.path}.tmp');
      await temporary.writeAsBytes(bytes, flush: true);
      await temporary.rename(staged.path);
      state = <String, dynamic>{
        'operationId': operationId,
        'stagedPath': staged.path,
        'sizeBytes': bytes.length,
        'uploadId': null,
        'key': null,
        'status': 'queued',
        'parts': <Map<String, dynamic>>[],
      };
      await _save(fingerprint, state);
    } else {
      staged = File(state['stagedPath'] as String);
      if (await staged.length() != bytes.length) {
        await staged.delete();
        final operationId = _uuid.v4();
        staged = File('${directory.path}/$operationId.upload');
        await staged.writeAsBytes(bytes, flush: true);
        state = <String, dynamic>{
          'operationId': operationId, 'stagedPath': staged.path,
          'sizeBytes': bytes.length, 'uploadId': null, 'key': null,
          'status': 'queued', 'parts': <Map<String, dynamic>>[],
        };
        await _save(fingerprint, state);
      }
    }

    final operationId = state['operationId'] as String;
    final start = await _client.post(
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
      return upload(
        ownerUid: ownerUid, kind: kind, bytes: bytes, contentType: contentType,
        extension: extension, scopeType: scopeType, scopeId: scopeId,
        onProgress: onProgress,
      );
    }
    if (state['status'] != 'uploading') throw HttpException('Upload session is not resumable.');

    final total = await staged.length();
    final count = (total / chunkBytes).ceil();
    var confirmed = (state['parts'] as List).cast<Map<String, dynamic>>();
    for (var partNumber = 1; partNumber <= count; partNumber++) {
      final matchingParts = confirmed.where((p) => p['partNumber'] == partNumber).toList();
      final existing = matchingParts.isEmpty ? null : matchingParts.first;
      if (existing != null) {
        onProgress?.call(((partNumber * chunkBytes).clamp(0, total) / total).toDouble());
        continue;
      }
      final startOffset = (partNumber - 1) * chunkBytes;
      final endOffset = (startOffset + chunkBytes).clamp(0, total);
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
          await request.sink.addStream(staged.openRead(startOffset, endOffset));
          await request.sink.close();
          final response = await http.Response.fromStream(pending).timeout(const Duration(minutes: 3));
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
              await Future<void>.delayed(Duration(milliseconds: (250 * (1 << attempt)).clamp(250, 4000)));
            }
          }
        }
      }
      if (!succeeded) throw lastError ?? StateError('Upload part could not be confirmed.');
      onProgress?.call((endOffset / total).clamp(0, 1).toDouble());
    }

    final complete = await _client.post(
      _uri('/media/multipart/$operationId/complete'),
      headers: {...await _headers(), 'content-type': 'application/json'},
      body: '{}',
    ).timeout(const Duration(minutes: 2));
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
        final path = state['stagedPath'] as String?;
        if (path != null) {
          final file = File(path);
          if (await file.exists()) await file.delete();
        }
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
      try {
        final state = jsonDecode(raw) as Map<String, dynamic>;
        if (state['operationId'] != operationId) continue;
        await _client.delete(
          _uri('/media/multipart/$operationId/abort'),
          headers: await _headers(),
        );
        final path = state['stagedPath'] as String?;
        if (path != null && await File(path).exists()) await File(path).delete();
        await prefs.remove(prefKey);
      } on Object {
        // Keep state if remote cancellation cannot be confirmed.
      }
    }
  }

  Exception _httpFailure(int status, String message) {
    if (status == 401 || status == 403) return HttpException('Upload permission denied.');
    if (status == 413 || status == 400 || status == 415) return FormatException(message);
    if (status == 429) return HttpException('Upload rate limited (HTTP $status).');
    if (status >= 500) return HttpException('Upload service unavailable (HTTP $status).');
    return HttpException('$message (HTTP $status).');
  }
}
