import 'upload_staging_store_contract.dart';
import 'upload_staging_store_memory.dart'
    if (dart.library.io) 'upload_staging_store_io.dart' as implementation;

export 'upload_staging_store_contract.dart';

/// Native platforms use app-private files; web uses an in-memory fallback
/// because browser local-storage quotas are unsuitable for large media files.
UploadStagingStore createUploadStagingStore() =>
    implementation.createUploadStagingStore();
