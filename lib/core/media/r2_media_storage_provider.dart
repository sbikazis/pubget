import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../errors/failure.dart';
import 'persistent_r2_upload_queue.dart';
import 'upload_staging_store.dart';
import 'media_kind.dart';
import 'media_storage_provider.dart';

/// Talks to the Cloudflare R2 worker (`worker/`) — see that service's README
/// for the endpoint contract.
///
/// Security posture:
/// * credentials never reach the app — the worker signs uploads server-side;
/// * the app only ever holds short-lived presigned URLs (15 min) or the
///   worker's own authenticated endpoints;
/// * object keys are minted by the Worker from a stable operation ID;
///   user-provided file names never become storage keys.
final class R2MediaStorageProvider implements MediaStorageProvider {
  R2MediaStorageProvider({
    required String workerUrl,
    required Future<String?> Function() idTokenProvider,
    http.Client? client,
    SharedPreferences? preferences,
    UploadStagingStore? stagingStore,
    int chunkBytes = 8 * 1024 * 1024,
  }) : _baseUrl = workerUrl.replaceAll(RegExp(r'/+$'), ''),
       _idTokenProvider = idTokenProvider,
       _client = client ?? http.Client() {
    _uploadQueue = PersistentR2UploadQueue(
      workerUrl: workerUrl,
      idTokenProvider: idTokenProvider,
      client: _client,
      preferences: preferences,
      stagingStore: stagingStore,
      chunkBytes: chunkBytes,
    );
  }

  final String _baseUrl;
  final Future<String?> Function() _idTokenProvider;
  final http.Client _client;
  late final PersistentR2UploadQueue _uploadQueue;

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
    bool Function()? isCancelled,
    bool retainForMetadataCommit = false,
    String? idempotencyKey,
  }) async {
    final key = await _uploadQueue.upload(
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
    if (!retainForMetadataCommit) await _uploadQueue.acknowledge(key);
    return key;
  }

  /// Called only after the corresponding Firestore metadata commit succeeds.
  /// Until then, the staged file and completed R2 session remain recoverable.
  Future<void> acknowledgeUpload(String storageKey) =>
      _uploadQueue.acknowledge(storageKey);

  /// Explicitly aborts an in-flight persistent operation.
  Future<void> cancelUpload(String operationId) =>
      _uploadQueue.cancel(operationId);

  Future<void> discardUpload(String storageKey) async {
    final name = storageKey.split('/').last;
    final operationId = name.contains('.') ? name.substring(0, name.lastIndexOf('.')) : '';
    if (operationId.isNotEmpty) await _uploadQueue.cancel(operationId);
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

  Failure _mapWorkerError(http.Response response) {
    var message = 'The media service could not resolve this file.';
    try {
      final body = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
      final serverMessage = body['error'] as String?;
      if (serverMessage != null && serverMessage.isNotEmpty) message = serverMessage;
    } on Object {
      // Keep a safe generic message for non-JSON responses.
    }
    return _mapStatusError(response.statusCode, message);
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
