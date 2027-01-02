import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:pubget/features/kirari/data/kirari_repository.dart';
import 'package:pubget/features/kirari/providers/kirari_upload_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeKirariRepository extends Fake implements KirariRepository {
  int starts = 0;
  int sourceUploads = 0;
  int finalizes = 0;
  bool failFinalizeAfterServerCommit = false;

  @override
  Future<KirariUploadSession> startUpload({
    required String caption,
    required List<String> hashtags,
    required String idempotencyKey,
    Map<String, dynamic> editSettings = const {},
    String? audioId,
    bool allowOriginalAudioReuse = false,
    List<String> animeIds = const [],
    List<String> characterIds = const [],
    List<String> mentions = const [],
    List<Map<String, String>> animeMetadata = const [],
    List<Map<String, String>> characterMetadata = const [],
    List<Map<String, String>> mentionMetadata = const [],
    String contentCategory = 'anime_edit',
    String? groupId,
    String? eventId,
  }) async {
    starts++;
    return const KirariUploadSession(reelId: 'reel-1', storagePath: 'kirari/u/reel-1/source.mp4');
  }

  @override
  Future<void> uploadSource({
    required String storagePath,
    required XFile video,
    required void Function(double progress) onProgress,
  }) async {
    sourceUploads++;
    onProgress(0.5);
    onProgress(1);
  }

  @override
  Future<void> finalizeUpload(String reelId) async {
    finalizes++;
    if (failFinalizeAfterServerCommit) throw const SocketException('response lost after commit');
  }

  @override
  Future<KirariReel> getReel(String reelId) async => const KirariReel(
    id: 'reel-1', creatorId: 'u', caption: 'test', videoUrl: '',
    coverUrl: '', durationSeconds: 5, likesCount: 0, commentsCount: 0,
    state: 'published',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('publishing is queued, persisted and completed by the app-scoped manager', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final directory = await Directory.systemTemp.createTemp('kirari-manager-');
    final source = File('${directory.path}/source.mp4');
    await source.writeAsBytes([0, 1, 2, 3]);
    final repository = _FakeKirariRepository();
    final manager = KirariUploadManager(repository: repository, uidProvider: () => 'u', preferences: prefs);

    await manager.enqueue(
      video: XFile(source.path),
      idempotencyKey: 'kirari-idempotent-1',
      payload: {
        'caption': 'test',
        'hashtags': <String>['anime'],
        'editSettings': <String, dynamic>{'durationSeconds': 5},
      },
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(repository.starts, 1);
    expect(repository.sourceUploads, 1);
    expect(repository.finalizes, 1);
    expect(manager.jobs.single.phase, KirariUploadPhase.published);
    expect(prefs.getString(KirariUploadManager.queueKey), contains('kirari-idempotent-1'));

    manager.dispose();
    await directory.delete(recursive: true);
  });

  test('restores interrupted uploading job and resumes from durable source', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final directory = await Directory.systemTemp.createTemp('kirari-restore-');
    final source = File('${directory.path}/source.mp4');
    await source.writeAsBytes([0, 1, 2, 3]);
    await prefs.setString(KirariUploadManager.queueKey, '''
      [{
        "id":"job-1",
        "idempotencyKey":"kirari-resume-1",
        "ownerUid":"u",
        "sourcePath":"${source.path}",
        "payload":{"caption":"restored","hashtags":[]},
        "phase":"uploading",
        "progress":0.4
      }]
    ''');

    final repository = _FakeKirariRepository();
    final manager = KirariUploadManager(repository: repository, uidProvider: () => 'u', preferences: prefs);
    await manager.restore();
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(repository.starts, 1);
    expect(repository.sourceUploads, 1);
    expect(repository.finalizes, 1);
    expect(manager.jobs.single.phase, KirariUploadPhase.published);

    manager.dispose();
    await directory.delete(recursive: true);
  });

  test('reconciles a finalize response lost after server publication', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final directory = await Directory.systemTemp.createTemp('kirari-finalize-');
    final source = File('${directory.path}/source.mp4');
    await source.writeAsBytes([0, 1, 2, 3]);
    final repository = _FakeKirariRepository()..failFinalizeAfterServerCommit = true;
    final manager = KirariUploadManager(repository: repository, uidProvider: () => 'u', preferences: prefs);

    await manager.enqueue(
      video: XFile(source.path),
      idempotencyKey: 'kirari-finalize-ambiguous-1',
      payload: {'caption': 'test', 'hashtags': <String>[]},
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(repository.finalizes, 1);
    expect(manager.jobs.single.phase, KirariUploadPhase.published);
    expect(manager.jobs.single.error, isNull);

    manager.dispose();
    await directory.delete(recursive: true);
  });

  test('does not resume a queued upload under another signed-in account', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final directory = await Directory.systemTemp.createTemp('kirari-owner-');
    final source = File('${directory.path}/source.mp4');
    await source.writeAsBytes([0, 1, 2, 3]);
    await prefs.setString(KirariUploadManager.queueKey, '''
      [{
        "id":"job-owner",
        "idempotencyKey":"kirari-owner-key-1",
        "ownerUid":"owner-a",
        "sourcePath":"${source.path}",
        "payload":{"caption":"private draft","hashtags":[]},
        "phase":"queued",
        "progress":0
      }]
    ''');
    var currentUid = 'owner-b';
    final auth = StreamController<String?>.broadcast();
    final repository = _FakeKirariRepository();
    final manager = KirariUploadManager(
      repository: repository,
      uidProvider: () => currentUid,
      authChanges: () => auth.stream,
      preferences: prefs,
    );
    await manager.attachLifecycle();
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(repository.starts, 0);
    expect(manager.jobs.single.phase, KirariUploadPhase.failed);

    currentUid = 'owner-a';
    auth.add(currentUid);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(repository.starts, 1);
    expect(manager.jobs.single.phase, KirariUploadPhase.published);

    manager.dispose();
    await auth.close();
    await directory.delete(recursive: true);
  });
}
