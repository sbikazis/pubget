/// Platform-independent contract for staged upload payloads.
abstract interface class UploadStagingStore {
  Future<void> write(String key, List<int> bytes);
  Future<bool> exists(String key);
  Future<int> length(String key);
  Stream<List<int>> read(String key, int start, int end);
  Future<void> delete(String key);
  Future<void> cleanup(Set<String> referencedKeys);
}
