import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'upload_staging_store_contract.dart';

/// Native app-private staging with atomic temp-file rename.
final class FileUploadStagingStore implements UploadStagingStore {
  FileUploadStagingStore({Directory? directory}) : _providedDirectory = directory;
  final Directory? _providedDirectory;
  Directory? _directory;

  Future<Directory> _root() async {
    final root = _directory ??= _providedDirectory ??
        Directory('${(await getApplicationSupportDirectory()).path}/media_upload_queue');
    if (!await root.exists()) await root.create(recursive: true);
    return root;
  }

  Future<File> _file(String key) async {
    if (!RegExp(r'^[A-Za-z0-9_-]{36}\.upload$').hasMatch(key)) {
      throw ArgumentError.value(key, 'key', 'Invalid staged upload key.');
    }
    return File('${(await _root()).path}/$key');
  }

  @override
  Future<void> write(String key, List<int> bytes) async {
    final file = await _file(key);
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsBytes(bytes, flush: true);
    await temporary.rename(file.path);
  }

  @override
  Future<bool> exists(String key) async => (await _file(key)).exists();

  @override
  Future<int> length(String key) async => (await _file(key)).length();

  @override
  Stream<List<int>> read(String key, int start, int end) async* {
    yield* (await _file(key)).openRead(start, end);
  }

  @override
  Future<void> delete(String key) async {
    final file = await _file(key);
    if (await file.exists()) await file.delete();
  }

  @override
  Future<void> cleanup(Set<String> referencedKeys) async {
    final root = await _root();
    await for (final entity in root.list(followLinks: false)) {
      if (entity is File && !referencedKeys.contains(entity.uri.pathSegments.last)) {
        final modified = await entity.lastModified();
        if (DateTime.now().difference(modified) > const Duration(hours: 24)) {
          await entity.delete();
        }
      }
    }
  }
}

UploadStagingStore createUploadStagingStore() => FileUploadStagingStore();
