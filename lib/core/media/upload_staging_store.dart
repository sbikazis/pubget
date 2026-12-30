import 'upload_staging_store_memory.dart'
    if (dart.library.io) 'upload_staging_store_io.dart' as implementation;

/// Durable app-private byte staging on native platforms. Web uses a memory
/// implementation because browser local-storage quotas are not suitable for
/// large video/document payloads; the server session still remains resumable.
abstract interface class UploadStagingStore {
  Future<void> write(String key, List<int> bytes);
  Future<bool> exists(String key);
  Future<int> length(String key);
  Stream<List<int>> read(String key, int start, int end);
  Future<void> delete(String key);
  Future<void> cleanup(Set<String> referencedKeys);
}

UploadStagingStore createUploadStagingStore() =>
    implementation.createUploadStagingStore();
