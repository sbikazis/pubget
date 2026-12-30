import 'dart:typed_data';

import 'upload_staging_store_contract.dart';

/// In-memory staging adapter used by Flutter Web and deterministic tests.
final class MemoryUploadStagingStore implements UploadStagingStore {
  final Map<String, Uint8List> _files = {};

  @override
  Future<void> write(String key, List<int> bytes) async {
    _files[key] = Uint8List.fromList(bytes);
  }

  @override
  Future<bool> exists(String key) async => _files.containsKey(key);

  @override
  Future<int> length(String key) async => _files[key]?.length ?? 0;

  @override
  Stream<List<int>> read(String key, int start, int end) async* {
    final bytes = _files[key];
    if (bytes == null) throw StateError('Staged upload file is missing.');
    yield bytes.sublist(start, end);
  }

  @override
  Future<void> delete(String key) async {
    _files.remove(key);
  }

  @override
  Future<void> cleanup(Set<String> referencedKeys) async {
    _files.removeWhere((key, _) => !referencedKeys.contains(key));
  }
}

UploadStagingStore createUploadStagingStore() => MemoryUploadStagingStore();
