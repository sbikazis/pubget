import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'persistent_r2_upload_queue.dart';

import '../errors/failure.dart';
import 'media_kind.dart';
import 'media_storage_provider.dart';

/// Talks to the Cloudflare R2 worker (`worker/`) — see that service's README
/// for the endpoint contract.
///
/// Security posture:
/// * credentials never reach the app — the worker signs uploads server-side;
/// * the app only ever holds short-lived presigned URLs (15 min) or the
///   worker's own authenticated endpoints;
/// * object keys are minted by the worker for direct-to-R2 uploads and by
///   `buildMediaKey` for small proxied uploads; a user file name never
///   becomes a key.
final class R2MediaStorageProvider implements MediaStorageProvider {
  R2MediaStorageProvider({
    required String workerUrl,
    required Future<String?> Function() idTokenProvider,
    http.Client? client,
    this.directUploadMaxBytes = 2 * 1024 * 1024,
    SharedPreferences? preferences,
    Directory? stagingDirectory,
    int chunkBytes = 8 * 1024 * 1024,
  }) : _baseUrl = workerUrl.replaceAll(RegExp(r'/+

  final String _baseUrl;
  final Future<String?> Function() _idTokenProvider;
  final http.Client _client;
  final PersistentR2UploadQueue _uploadQueue;

  /// Payloads at or below this size go through the worker's proxied
  /// `POST /upload` (one round trip, no presign quota spent); larger ones
  /// use a presigned PUT straight to R2.
  final int directUploadMaxBytes;

  /// Releases this provider's HTTP connection pool.
  ///
  /// Repositories that share a provider should close it when their owning
  /// scope is disposed. One-shot URL resolvers must close it after resolving.
  void close() => _client.close();

  @override
  MediaBackend get backend => MediaBackend.r2;

  @override
  Future<String> upload({
    required String ownerUid,
    required MediaKind kind,
    required Uint8List bytes,
    required String contentType,
    required String extension,
    String? scopeType,
    String? scopeId,
    void Function(double progress)? onProgress,
  }) async {
    return _uploadQueue.upload(
      ownerUid: ownerUid,
      kind: kind,
      bytes: bytes,
      contentType: contentType,
      extension: extension,
      scopeType: scopeType,
      scopeId: scopeId,
      onProgress: onProgress,
    );
  }

  /// Called only after the corresponding Firestore metadata commit succeeds.
  /// Until then, the staged file and completed R2 session remain recoverable.
  Future<void> acknowledgeUpload(String storageKey) =>
      _uploadQueue.acknowledge(storageKey);

  /// Explicitly aborts an in-flight persistent operation.
  Future<void> cancelUpload(String operationId) =>
      _uploadQueue.cancel(operationId);

  Future<String> _uploadProxied({
    required MediaKind kind,
    required Uint8List bytes,
    required String contentType,
    required String extension,
    String? scopeType,
    String? scopeId,
  }) async {
    final token = await _requireToken();
    final fields = <String, String>{
      'kind': kind.name,
      'contentType': contentType,
      'ext': extension,
    };
    if (scopeType != null) fields['scopeType'] = scopeType;
    if (scopeId != null) fields['scopeId'] = scopeId;
    final request = http.MultipartRequest('POST', _uri('/upload'))
      ..headers['Authorization'] = 'Bearer $token'
      ..fields.addAll(fields)
      ..files.add(
        http.MultipartFile.fromBytes(
          'file',
          bytes,
          filename: 'upload.$extension',
          contentType: null,
        ),
      );

    final streamed = await _client
        .send(request)
        .timeout(const Duration(minutes: 5));
    final response = await http.Response.fromStream(streamed);
    return _unwrapKey(response);
  }

  Future<String> _uploadPresigned({
    required MediaKind kind,
    required Uint8List bytes,
    required String contentType,
    required String extension,
    String? scopeType,
    String? scopeId,
  }) async {
    final token = await _requireToken();
    final query = <String, String>{
      'kind': kind.name,
      'contentType': contentType,
      'sizeBytes': '${bytes.length}',
      'ext': extension,
    };
    if (scopeType != null) query['scopeType'] = scopeType;
    if (scopeId != null) query['scopeId'] = scopeId;
    final presignResponse = await _client
        .get(
          _uri('/presign', query),
          headers: {'Authorization': 'Bearer $token'},
        )
        .timeout(const Duration(seconds: 30));
    if (presignResponse.statusCode != 200) {
      throw _mapWorkerError(presignResponse);
    }
    final decoded =
        jsonDecode(utf8.decode(presignResponse.bodyBytes))
            as Map<String, dynamic>;
    final uploadUrl = decoded['uploadUrl'] as String?;
    final key = decoded['key'] as String?;
    final headers = (decoded['headers'] as Map<String, dynamic>?)?.map(
      (k, v) => MapEntry(k, '$v'),
    );
    if (uploadUrl == null || key == null) {
      throw const UnknownError(
        'The upload service returned an invalid response.',
      );
    }

    final destination = Uri.tryParse(uploadUrl);
    if (destination == null ||
        destination.scheme != 'https' ||
        destination.host.isEmpty ||
        destination.userInfo.isNotEmpty) {
      throw const UnknownError(
        'The upload service returned an invalid upload destination.',
      );
    }

    // Scoped upload URLs point back to this Worker so it can re-check
    // current conversation membership at PUT time. Send the ID token only
    // when the destination is exactly this Worker origin; never forward it
    // to an external object-storage host.
    final putRequest = http.Request('PUT', destination)
      ..bodyBytes = bytes
      ..headers['Content-Type'] = contentType;
    if (destination.origin == Uri.parse(_baseUrl).origin) {
      putRequest.headers['Authorization'] = 'Bearer $token';
    }
    headers?.forEach((name, value) {
      // The signature covers these exact values, so the worker tells the app
      // which ones to send back. `content-length` and `host` are set by the
      // HTTP transport itself — setting them by hand duplicates the header and
      // would break the signature. The transport derives `content-length` from
      // the body, which is exactly the size that was signed.
      final lower = name.toLowerCase();
      if (lower == 'content-length' || lower == 'host') return;
      putRequest.headers[name] = value;
    });
    final putResponse = await _client
        .send(putRequest)
        .timeout(const Duration(minutes: 10));
    if (putResponse.statusCode < 200 || putResponse.statusCode >= 300) {
      // Use the same 429/5xx classification as the rest of the Worker API so
      // a server outage is never reported to the user as a lost connection.
      throw _mapStatusError(putResponse.statusCode, 'R2 rejected the upload.');
    }
    return key;
  }

  @override
  Future<void> delete(String storageKey) async {
    final token = await _requireToken();
    final response = await _client
        .delete(
          _uri('/media/${Uri.encodeComponent(storageKey)}'),
          headers: {'Authorization': 'Bearer $token'},
        )
        .timeout(const Duration(seconds: 30));
    if (response.statusCode == 204 || response.statusCode == 200) return;
    if (response.statusCode == 404) return;
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const PermissionError('Sign in again to manage this media.');
    }
    throw _mapStatusError(response.statusCode, 'Could not delete this file.');
  }

  /// Resolves a signed download URL together with its expiry (epoch seconds).
  /// Keeping the expiry lets callers cache the URL only until shortly before
  /// it goes stale, instead of re-hitting the Worker on every widget rebuild.
  Future<({String url, DateTime expiresAt})> resolveUrlWithExpiry(
    String storageKey,
  ) async {
    final token = await _requireToken();
    final response = await _client
        .get(
          _uri('/resolve', {'key': storageKey}),
          headers: {'Authorization': 'Bearer $token'},
        )
        .timeout(const Duration(seconds: 30));
    if (response.statusCode == 404) {
      throw const NotFoundError("R2 object is not migrated yet.");
    }
    if (response.statusCode != 200) {
      throw _mapWorkerError(response);
    }
    final decoded =
        jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    final url = decoded['url'] as String?;
    if (url == null || !url.startsWith('https://')) {
      throw const UnknownError(
        'The media service returned an invalid media URL.',
      );
    }
    // `expiresAt` is epoch seconds from the Worker. An absent or malformed
    // value yields an already-expiry-safe timestamp so callers never serve a
    // signature past its real lifetime.
    final rawExpiry = decoded['expiresAt'];
    final expiresAt = rawExpiry is num
        ? DateTime.fromMillisecondsSinceEpoch(rawExpiry.toInt() * 1000)
        : DateTime.fromMillisecondsSinceEpoch(0);
    return (url: url, expiresAt: expiresAt);
  }

  @override
  Future<String> resolveUrl(String storageKey) async =>
      (await resolveUrlWithExpiry(storageKey)).url;

  Future<String> _requireToken() async {
    final token = await _idTokenProvider();
    if (token == null || token.isEmpty) {
      throw const PermissionError('Sign in to upload media.');
    }
    return token;
  }

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri.parse('$_baseUrl$path').replace(queryParameters: query);

  String _unwrapKey(http.Response response) {
    if (response.statusCode == 200 || response.statusCode == 201) {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      final key = (decoded as Map<String, dynamic>)['key'] as String?;
      if (key != null) return key;
      throw const UnknownError(
        'The upload service returned an invalid response.',
      );
    }
    throw _mapWorkerError(response);
  }

  Failure _mapWorkerError(http.Response response) {
    var message = 'This file was rejected by the media service.';
    try {
      final decoded =
          jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
      final serverMessage = decoded['error'] as String?;
      if (serverMessage != null && serverMessage.isNotEmpty) {
        message = serverMessage;
      }
    } on Object {
      // Keep the generic message when the body is not JSON.
    }
    return _mapStatusError(response.statusCode, message);
  }

  /// Shared classifier for every Worker status the app talks to, including
  /// streamed PUT responses that have no JSON body. Only transport-level
  /// failures are [NetworkError]; 429/5xx mean the service is reachable but
  /// unable to serve the request right now.
  Failure _mapStatusError(int status, String message) {
    if (status == 401 || status == 403) {
      return const PermissionError('Sign in to upload media.');
    }
    if (status == 413 || status == 400 || status == 415) {
      return ValidationError(message);
    }
    if (status == 429) {
      return const RateLimitedError('Too many uploads. Please wait a moment.');
    }
    if (status >= 500) {
      return const UnavailableError('The media service is unavailable.');
    }
    return NetworkError('$message (HTTP $status).');
  }
}
), ''),
       _idTokenProvider = idTokenProvider,
       _client = client ?? http.Client(),
       _uploadQueue = PersistentR2UploadQueue(
         workerUrl: workerUrl,
         idTokenProvider: idTokenProvider,
         client: client ?? http.Client(),
         preferences: preferences,
         stagingDirectory: stagingDirectory,
         chunkBytes: chunkBytes,
       );

  final String _baseUrl;
  final Future<String?> Function() _idTokenProvider;
  final http.Client _client;

  /// Payloads at or below this size go through the worker's proxied
  /// `POST /upload` (one round trip, no presign quota spent); larger ones
  /// use a presigned PUT straight to R2.
  final int directUploadMaxBytes;

  /// Releases this provider's HTTP connection pool.
  ///
  /// Repositories that share a provider should close it when their owning
  /// scope is disposed. One-shot URL resolvers must close it after resolving.
  void close() => _client.close();

  @override
  MediaBackend get backend => MediaBackend.r2;

  @override
  Future<String> upload({
    required String ownerUid,
    required MediaKind kind,
    required Uint8List bytes,
    required String contentType,
    required String extension,
    String? scopeType,
    String? scopeId,
    void Function(double progress)? onProgress,
  }) async {
    onProgress?.call(0);
    final key = bytes.length <= directUploadMaxBytes
        ? await _uploadProxied(
            kind: kind,
            bytes: bytes,
            contentType: contentType,
            extension: extension,
            scopeType: scopeType,
            scopeId: scopeId,
          )
        : await _uploadPresigned(
            kind: kind,
            bytes: bytes,
            contentType: contentType,
            extension: extension,
            scopeType: scopeType,
            scopeId: scopeId,
          );
    onProgress?.call(1);
    return key;
  }

  Future<String> _uploadProxied({
    required MediaKind kind,
    required Uint8List bytes,
    required String contentType,
    required String extension,
    String? scopeType,
    String? scopeId,
  }) async {
    final token = await _requireToken();
    final fields = <String, String>{
      'kind': kind.name,
      'contentType': contentType,
      'ext': extension,
    };
    if (scopeType != null) fields['scopeType'] = scopeType;
    if (scopeId != null) fields['scopeId'] = scopeId;
    final request = http.MultipartRequest('POST', _uri('/upload'))
      ..headers['Authorization'] = 'Bearer $token'
      ..fields.addAll(fields)
      ..files.add(
        http.MultipartFile.fromBytes(
          'file',
          bytes,
          filename: 'upload.$extension',
          contentType: null,
        ),
      );

    final streamed = await _client
        .send(request)
        .timeout(const Duration(minutes: 5));
    final response = await http.Response.fromStream(streamed);
    return _unwrapKey(response);
  }

  Future<String> _uploadPresigned({
    required MediaKind kind,
    required Uint8List bytes,
    required String contentType,
    required String extension,
    String? scopeType,
    String? scopeId,
  }) async {
    final token = await _requireToken();
    final query = <String, String>{
      'kind': kind.name,
      'contentType': contentType,
      'sizeBytes': '${bytes.length}',
      'ext': extension,
    };
    if (scopeType != null) query['scopeType'] = scopeType;
    if (scopeId != null) query['scopeId'] = scopeId;
    final presignResponse = await _client
        .get(
          _uri('/presign', query),
          headers: {'Authorization': 'Bearer $token'},
        )
        .timeout(const Duration(seconds: 30));
    if (presignResponse.statusCode != 200) {
      throw _mapWorkerError(presignResponse);
    }
    final decoded =
        jsonDecode(utf8.decode(presignResponse.bodyBytes))
            as Map<String, dynamic>;
    final uploadUrl = decoded['uploadUrl'] as String?;
    final key = decoded['key'] as String?;
    final headers = (decoded['headers'] as Map<String, dynamic>?)?.map(
      (k, v) => MapEntry(k, '$v'),
    );
    if (uploadUrl == null || key == null) {
      throw const UnknownError(
        'The upload service returned an invalid response.',
      );
    }

    final destination = Uri.tryParse(uploadUrl);
    if (destination == null ||
        destination.scheme != 'https' ||
        destination.host.isEmpty ||
        destination.userInfo.isNotEmpty) {
      throw const UnknownError(
        'The upload service returned an invalid upload destination.',
      );
    }

    // Scoped upload URLs point back to this Worker so it can re-check
    // current conversation membership at PUT time. Send the ID token only
    // when the destination is exactly this Worker origin; never forward it
    // to an external object-storage host.
    final putRequest = http.Request('PUT', destination)
      ..bodyBytes = bytes
      ..headers['Content-Type'] = contentType;
    if (destination.origin == Uri.parse(_baseUrl).origin) {
      putRequest.headers['Authorization'] = 'Bearer $token';
    }
    headers?.forEach((name, value) {
      // The signature covers these exact values, so the worker tells the app
      // which ones to send back. `content-length` and `host` are set by the
      // HTTP transport itself — setting them by hand duplicates the header and
      // would break the signature. The transport derives `content-length` from
      // the body, which is exactly the size that was signed.
      final lower = name.toLowerCase();
      if (lower == 'content-length' || lower == 'host') return;
      putRequest.headers[name] = value;
    });
    final putResponse = await _client
        .send(putRequest)
        .timeout(const Duration(minutes: 10));
    if (putResponse.statusCode < 200 || putResponse.statusCode >= 300) {
      // Use the same 429/5xx classification as the rest of the Worker API so
      // a server outage is never reported to the user as a lost connection.
      throw _mapStatusError(putResponse.statusCode, 'R2 rejected the upload.');
    }
    return key;
  }

  @override
  Future<void> delete(String storageKey) async {
    final token = await _requireToken();
    final response = await _client
        .delete(
          _uri('/media/${Uri.encodeComponent(storageKey)}'),
          headers: {'Authorization': 'Bearer $token'},
        )
        .timeout(const Duration(seconds: 30));
    if (response.statusCode == 204 || response.statusCode == 200) return;
    if (response.statusCode == 404) return;
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const PermissionError('Sign in again to manage this media.');
    }
    throw _mapStatusError(response.statusCode, 'Could not delete this file.');
  }

  /// Resolves a signed download URL together with its expiry (epoch seconds).
  /// Keeping the expiry lets callers cache the URL only until shortly before
  /// it goes stale, instead of re-hitting the Worker on every widget rebuild.
  Future<({String url, DateTime expiresAt})> resolveUrlWithExpiry(
    String storageKey,
  ) async {
    final token = await _requireToken();
    final response = await _client
        .get(
          _uri('/resolve', {'key': storageKey}),
          headers: {'Authorization': 'Bearer $token'},
        )
        .timeout(const Duration(seconds: 30));
    if (response.statusCode == 404) {
      throw const NotFoundError("R2 object is not migrated yet.");
    }
    if (response.statusCode != 200) {
      throw _mapWorkerError(response);
    }
    final decoded =
        jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    final url = decoded['url'] as String?;
    if (url == null || !url.startsWith('https://')) {
      throw const UnknownError(
        'The media service returned an invalid media URL.',
      );
    }
    // `expiresAt` is epoch seconds from the Worker. An absent or malformed
    // value yields an already-expiry-safe timestamp so callers never serve a
    // signature past its real lifetime.
    final rawExpiry = decoded['expiresAt'];
    final expiresAt = rawExpiry is num
        ? DateTime.fromMillisecondsSinceEpoch(rawExpiry.toInt() * 1000)
        : DateTime.fromMillisecondsSinceEpoch(0);
    return (url: url, expiresAt: expiresAt);
  }

  @override
  Future<String> resolveUrl(String storageKey) async =>
      (await resolveUrlWithExpiry(storageKey)).url;

  Future<String> _requireToken() async {
    final token = await _idTokenProvider();
    if (token == null || token.isEmpty) {
      throw const PermissionError('Sign in to upload media.');
    }
    return token;
  }

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri.parse('$_baseUrl$path').replace(queryParameters: query);

  String _unwrapKey(http.Response response) {
    if (response.statusCode == 200 || response.statusCode == 201) {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      final key = (decoded as Map<String, dynamic>)['key'] as String?;
      if (key != null) return key;
      throw const UnknownError(
        'The upload service returned an invalid response.',
      );
    }
    throw _mapWorkerError(response);
  }

  Failure _mapWorkerError(http.Response response) {
    var message = 'This file was rejected by the media service.';
    try {
      final decoded =
          jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
      final serverMessage = decoded['error'] as String?;
      if (serverMessage != null && serverMessage.isNotEmpty) {
        message = serverMessage;
      }
    } on Object {
      // Keep the generic message when the body is not JSON.
    }
    return _mapStatusError(response.statusCode, message);
  }

  /// Shared classifier for every Worker status the app talks to, including
  /// streamed PUT responses that have no JSON body. Only transport-level
  /// failures are [NetworkError]; 429/5xx mean the service is reachable but
  /// unable to serve the request right now.
  Failure _mapStatusError(int status, String message) {
    if (status == 401 || status == 403) {
      return const PermissionError('Sign in to upload media.');
    }
    if (status == 413 || status == 400 || status == 415) {
      return ValidationError(message);
    }
    if (status == 429) {
      return const RateLimitedError('Too many uploads. Please wait a moment.');
    }
    if (status >= 500) {
      return const UnavailableError('The media service is unavailable.');
    }
    return NetworkError('$message (HTTP $status).');
  }
}
