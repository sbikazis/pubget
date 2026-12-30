import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pubget/core/errors/failure.dart';
import 'package:pubget/core/media/media_kind.dart';
import 'package:pubget/core/media/r2_media_storage_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pubget/core/media/upload_staging_store_memory.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('R2MediaStorageProvider persistent multipart queue', () {
    late MemoryUploadStagingStore staging;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      staging = MemoryUploadStagingStore();
    });

    test('stages bytes, uploads a multipart session, and reuses completed operation after restart', () async {
      final prefs = await SharedPreferences.getInstance();
      const bytes = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
      String? operationId;
      var partRequests = 0;
      var completed = false;
      final client = MockClient((request) async {
        if (request.method == 'POST' && request.url.path == '/media/multipart') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          operationId = body['operationId'] as String;
          expect(body['kind'], 'image');
          expect(body['sizeBytes'], bytes.length);
          return http.Response(jsonEncode({
            'operationId': operationId,
            'key': 'images/alice/$operationId.png',
            'uploadId': 'upload-1',
            'status': completed ? 'completed' : 'uploading',
            'parts': completed ? [{'partNumber': 1, 'etag': 'etag-1'}] : [],
          }), completed ? 200 : 201);
        }
        if (request.method == 'PUT' && request.url.path.endsWith('/1')) {
          partRequests++;
          expect(request.bodyBytes, Uint8List.fromList(bytes));
          return http.Response(jsonEncode({'partNumber': 1, 'etag': 'etag-1'}), 201);
        }
        if (request.method == 'POST' && request.url.path.endsWith('/complete')) {
          completed = true;
          return http.Response(jsonEncode({'status': 'completed'}), 201);
        }
        if (request.method == 'GET' && request.url.path.contains('/media/multipart/')) {
          return http.Response(jsonEncode({
            'status': completed ? 'completed' : 'uploading',
            'parts': completed ? [{'partNumber': 1, 'etag': 'etag-1'}] : [],
          }), 200);
        }
        return http.Response('unexpected ${request.method} ${request.url}', 500);
      });

      final provider = R2MediaStorageProvider(
        workerUrl: 'https://media.example.workers.dev',
        idTokenProvider: () async => 'test-token',
        client: client,
        preferences: prefs,
        stagingStore: staging,
      );
      final key = await provider.upload(
        ownerUid: 'alice',
        kind: MediaKind.image,
        bytes: Uint8List.fromList(bytes),
        contentType: 'image/png',
        extension: 'png',
        retainForMetadataCommit: true,
      );
      expect(key, 'images/alice/$operationId.png');
      expect(partRequests, 1);
      expect(completed, isTrue);
      expect(await staging.length('$operationId.upload'), bytes.length);

      // Re-instantiating the provider simulates a process restart. The same
      // source fingerprint reuses the completed server operation and key.
      final restarted = R2MediaStorageProvider(
        workerUrl: 'https://media.example.workers.dev',
        idTokenProvider: () async => 'test-token',
        client: client,
        preferences: prefs,
        stagingDirectory: staging,
      );
      final replay = await restarted.upload(
        ownerUid: 'alice',
        kind: MediaKind.image,
        bytes: Uint8List.fromList(bytes),
        contentType: 'image/png',
        extension: 'png',
        retainForMetadataCommit: true,
      );
      expect(replay, key);
      expect(partRequests, 1);

      await restarted.acknowledgeUpload(key);
      expect(await staging.exists('$operationId.upload'), isFalse);
    });

    test('reconciles a part accepted by R2 when its response is lost', () async {
      final prefs = await SharedPreferences.getInstance();
      const bytes = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
      String? operationId;
      var partRequests = 0;
      var partAccepted = false;
      var completed = false;
      final client = MockClient((request) async {
        if (request.method == 'POST' && request.url.path == '/media/multipart') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          operationId = body['operationId'] as String;
          return http.Response(jsonEncode({
            'key': 'images/alice/$operationId.png',
            'uploadId': 'upload-2',
            'status': 'uploading',
            'parts': partAccepted ? [{'partNumber': 1, 'etag': 'etag-1'}] : [],
          }), 201);
        }
        if (request.method == 'PUT' && request.url.path.endsWith('/1')) {
          partRequests++;
          partAccepted = true;
          // Simulate R2 accepting the part while the response is lost upstream.
          return http.Response('upstream timeout', 503);
        }
        if (request.method == 'GET' && request.url.path == '/media/multipart/$operationId') {
          return http.Response(jsonEncode({
            'status': 'uploading',
            'parts': [{'partNumber': 1, 'etag': 'etag-1'}],
          }), 200);
        }
        if (request.method == 'POST' && request.url.path.endsWith('/complete')) {
          completed = true;
          return http.Response(jsonEncode({'status': 'completed'}), 201);
        }
        return http.Response('unexpected request', 500);
      });
      final provider = R2MediaStorageProvider(
        workerUrl: 'https://media.example.workers.dev',
        idTokenProvider: () async => 'test-token',
        client: client,
        preferences: prefs,
        stagingStore: staging,
      );

      final key = await provider.upload(
        ownerUid: 'alice',
        kind: MediaKind.image,
        bytes: Uint8List.fromList(bytes),
        contentType: 'image/png',
        extension: 'png',
      );

      expect(key, 'images/alice/$operationId.png');
      expect(partRequests, 1);
      expect(completed, isTrue);
    });

    test('cancellation before transfer clears the staged operation', () async {
      final prefs = await SharedPreferences.getInstance();
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        return http.Response('unexpected request', 500);
      });
      final provider = R2MediaStorageProvider(
        workerUrl: 'https://media.example.workers.dev',
        idTokenProvider: () async => 'test-token',
        client: client,
        preferences: prefs,
        stagingStore: staging,
      );

      await expectLater(
        provider.upload(
          ownerUid: 'alice',
          kind: MediaKind.image,
          bytes: Uint8List.fromList([1, 2, 3]),
          contentType: 'image/png',
          extension: 'png',
          isCancelled: () => true,
        ),
        throwsA(isA<CancelledError>()),
      );
      expect(requests, 0);
    });

    test('sends conversation scope and resolves URLs with the current token', () async {
      late Map<String, dynamic> uploadBody;
      late Uri resolveUri;
      final client = MockClient((request) async {
        if (request.method == 'POST' && request.url.path == '/media/multipart') {
          uploadBody = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(jsonEncode({
            'key': 'groups/g1/alice/123e4567-e89b-42d3-a456-426614174000.png',
            'uploadId': 'upload-1',
            'status': 'completed',
            'parts': [],
          }), 200);
        }
        if (request.method == 'GET' && request.url.path == '/resolve') {
          resolveUri = request.url;
          return http.Response(jsonEncode({
            'url': 'https://media.example.workers.dev/media/signed',
            'expiresAt': 123456,
          }), 200);
        }
        return http.Response('unexpected', 500);
      });
      final provider = R2MediaStorageProvider(
        workerUrl: 'https://media.example.workers.dev',
        idTokenProvider: () async => 'test-token',
        client: client,
        preferences: await SharedPreferences.getInstance(),
        stagingDirectory: staging,
      );
      final key = await provider.upload(
        ownerUid: 'alice',
        kind: MediaKind.image,
        bytes: Uint8List.fromList([1, 2, 3]),
        contentType: 'image/png',
        extension: 'png',
        scopeType: 'groups',
        scopeId: 'g1',
      );
      expect(uploadBody['scopeType'], 'groups');
      expect(uploadBody['scopeId'], 'g1');
      expect(key, startsWith('groups/g1/alice/'));
      expect(await provider.resolveUrl(key), 'https://media.example.workers.dev/media/signed');
      expect(resolveUri.queryParameters['key'], key);
    });
  });
}
