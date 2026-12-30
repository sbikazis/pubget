import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/errors/failure.dart';
import 'package:pubget/core/media/media_compressor.dart';
import 'package:pubget/core/media/media_kind.dart';
import 'package:pubget/core/media/media_storage_provider.dart';
import 'package:pubget/core/media/media_upload_service.dart';

void main() {
  test('an ambiguous upload timeout is not replayed with a new object key', () async {
    final storage = _TimeoutStorageProvider();
    final service = MediaUploadService(
      provider: storage,
      compressor: const DefaultMediaCompressor(),
    );

    final result = await service.upload(
      ownerUid: 'alice',
      kind: MediaKind.image,
      bytes: Uint8List.fromList(<int>[
        71, 73, 70, 56, 57, 97, 1, 0, 1, 0, 0, 0, 0,
      ]),
      claimedContentType: 'image/gif',
      fileName: 'tiny.gif',
    );

    expect(result.failureOrNull, isA<TimeoutError>());
    expect(storage.uploadCalls, 1);
  });
}

final class _TimeoutStorageProvider implements MediaStorageProvider {
  int uploadCalls = 0;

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
    uploadCalls++;
    throw const TimeoutError('ambiguous upload response timeout');
  }

  @override
  Future<void> delete(String storageKey) async {}

  @override
  Future<String> resolveUrl(String storageKey) async => 'https://cdn.example/$storageKey';
}
