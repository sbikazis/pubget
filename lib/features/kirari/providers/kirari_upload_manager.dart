import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/kirari_repository.dart';

enum KirariUploadPhase { queued, uploading, processing, preparing, published, failed, cancelled }

class KirariUploadJob {
  KirariUploadJob({
    required this.id,
    required this.idempotencyKey,
    required this.ownerUid,
    required this.sourcePath,
    required this.payload,
    this.coverPath,
    this.reelId,
    this.storagePath,
    this.phase = KirariUploadPhase.queued,
    this.progress = 0,
    this.error,
    this.updatedAt,
  });

  final String id;
  final String idempotencyKey;
  final String ownerUid;
  final String sourcePath;
  final String? coverPath;
  final Map<String, dynamic> payload;
  String? reelId;
  String? storagePath;
  KirariUploadPhase phase;
  double progress;
  String? error;
  DateTime? updatedAt;

  bool get active => phase == KirariUploadPhase.queued ||
      phase == KirariUploadPhase.uploading ||
      phase == KirariUploadPhase.processing ||
      phase == KirariUploadPhase.preparing;

  Map<String, dynamic> toJson() => {
    'id': id, 'idempotencyKey': idempotencyKey, 'ownerUid': ownerUid, 'sourcePath': sourcePath,
    'coverPath': coverPath, 'payload': payload, 'reelId': reelId,
    'storagePath': storagePath, 'phase': phase.name, 'progress': progress,
    'error': error, 'updatedAt': updatedAt?.toIso8601String(),
  };

  factory KirariUploadJob.fromJson(Map<String, dynamic> value) {
    final phase = KirariUploadPhase.values.firstWhere(
      (item) => item.name == value['phase'],
      orElse: () => KirariUploadPhase.failed,
    );
    return KirariUploadJob(
      id: value['id'] as String? ?? '',
      idempotencyKey: value['idempotencyKey'] as String? ?? '',
      ownerUid: value['ownerUid'] as String? ?? '',
      sourcePath: value['sourcePath'] as String? ?? '',
      coverPath: value['coverPath'] as String?,
      payload: value['payload'] is Map
          ? Map<String, dynamic>.from(value['payload'] as Map)
          : <String, dynamic>{},
      reelId: value['reelId'] as String?,
      storagePath: value['storagePath'] as String?,
      phase: phase == KirariUploadPhase.uploading
          ? KirariUploadPhase.queued : phase,
      progress: (value['progress'] as num?)?.toDouble() ?? 0,
      error: value['error'] as String?,
      updatedAt: DateTime.tryParse(value['updatedAt'] as String? ?? ''),
    );
  }
}

/// App-scoped, single-flight Kirari publishing queue. Queue metadata and the
/// durable source path are persisted before any network request starts.
class KirariUploadManager extends ChangeNotifier with WidgetsBindingObserver {
  KirariUploadManager({
    required KirariRepository repository,
    required String Function() uidProvider,
    Stream<String?> Function()? authChanges,
    SharedPreferences? preferences,
  }) : _repository = repository,
       _uidProvider = uidProvider,
       _authChanges = authChanges,
       _preferences = preferences;

  static const queueKey = 'kirari_upload_queue_v1';
  final KirariRepository _repository;
  final String Function() _uidProvider;
  final Stream<String?> Function()? _authChanges;
  StreamSubscription<String?>? _authSubscription;
  SharedPreferences? _preferences;
  final List<KirariUploadJob> _jobs = [];
  bool _restored = false;
  bool _pumping = false;
  bool _disposed = false;
  bool _expanded = false;
  Future<void> _writeQueue = Future<void>.value();

  List<KirariUploadJob> get jobs => List.unmodifiable(_jobs);
  List<KirariUploadJob> get visibleJobs => _jobs.where((j) =>
      j.phase != KirariUploadPhase.cancelled && (j.phase != KirariUploadPhase.published ||
      DateTime.now().difference(j.updatedAt ?? DateTime.now()).inMinutes < 3)
  ).toList(growable: false);
  bool get hasVisibleJobs => visibleJobs.isNotEmpty;
  bool get expanded => _expanded;
  KirariUploadJob? get primaryJob => visibleJobs.isEmpty ? null : visibleJobs.first;

  void _notify() { if (!_disposed) notifyListeners(); }

  Future<SharedPreferences?> _prefs() async {
    try { return _preferences ??= await SharedPreferences.getInstance(); }
    catch (_) { return null; }
  }

  Future<void> attachLifecycle() async {
    WidgetsBinding.instance.addObserver(this);
    _authSubscription ??= _authChanges?.call().listen((uid) {
      for (final job in _jobs) {
        if (job.ownerUid == uid && job.error == 'Sign in with the account that created this upload to resume it.') {
          job.phase = KirariUploadPhase.queued;
          job.error = null;
        } else if (uid != null && uid.isNotEmpty && job.ownerUid != uid && job.active) {
          job.phase = KirariUploadPhase.failed;
          job.error = 'Sign in with the account that created this upload to resume it.';
        }
      }
      unawaited(_persist());
      _notify();
      unawaited(_reconcile());
      unawaited(_pump());
    });
    await restore();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_reconcile());
      unawaited(_pump());
    }
  }

  Future<void> restore() async {
    if (_restored) return;
    _restored = true;
    final prefs = await _prefs();
    final raw = prefs?.getString(queueKey);
    if (raw != null) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded.whereType<Map>()) {
            final job = KirariUploadJob.fromJson(Map<String, dynamic>.from(item));
            if (job.id.isEmpty || job.idempotencyKey.isEmpty || job.ownerUid.isEmpty) continue;
            if (job.phase == KirariUploadPhase.uploading) {
              job.phase = KirariUploadPhase.queued;
            }
            final currentUid = _uidProvider();
            if (currentUid.isNotEmpty && job.ownerUid != currentUid && job.active) {
              job.phase = KirariUploadPhase.failed;
              job.error = 'Sign in with the account that created this upload to resume it.';
            }
            if (job.active && job.phase == KirariUploadPhase.queued &&
                !await File(job.sourcePath).exists()) {
              job.phase = KirariUploadPhase.failed;
              job.error = 'The saved source video is missing. Select it again to retry safely.';
            }
            _jobs.add(job);
          }
        }
      } catch (_) {
        // Keep the queue recoverable; malformed records are ignored individually
        // on the next persist rather than replayed with incomplete metadata.
      }
    }
    _notify();
    unawaited(_reconcile());
    unawaited(_pump());
  }

  Future<void> _persist() {
    final snapshot = jsonEncode(_jobs.map((j) => j.toJson()).toList());
    final write = _writeQueue.then((_) async {
      final prefs = await _prefs();
      await prefs?.setString(queueKey, snapshot);
    });
    _writeQueue = write.catchError((_) {});
    return write;
  }

  Future<String> enqueue({
    required XFile video,
    XFile? cover,
    required String idempotencyKey,
    required Map<String, dynamic> payload,
  }) async {
    await restore();
    final ownerUid = _uidProvider();
    if (ownerUid.isEmpty) throw StateError('Sign in before publishing a Kirari video.');
    for (final existing in _jobs) {
      if (existing.ownerUid == ownerUid && existing.idempotencyKey == idempotencyKey) {
        return existing.id;
      }
    }
    final id = 'kirari-job-${DateTime.now().microsecondsSinceEpoch}';
    final job = KirariUploadJob(
      id: id, idempotencyKey: idempotencyKey, ownerUid: ownerUid, sourcePath: video.path,
      coverPath: cover?.path, payload: Map<String, dynamic>.from(payload),
    );
    _jobs.add(job);
    await _persist();
    _notify();
    unawaited(_pump());
    return id;
  }

  void setExpanded(bool value) { _expanded = value; _notify(); }

  Future<void> retry(String id) async {
    final job = _find(id);
    if (job == null) return;
    if (job.ownerUid != _uidProvider()) {
      job.phase = KirariUploadPhase.failed;
      job.error = 'Sign in with the account that created this upload to resume it.';
      await _persist();
      _notify();
      return;
    }
    if (job.phase == KirariUploadPhase.failed && job.reelId != null &&
        !await File(job.sourcePath).exists()) {
      try {
        final reel = await _repository.getReel(job.reelId!);
        if (reel.state == 'published') {
          job.phase = KirariUploadPhase.published;
          job.error = null;
          job.updatedAt = DateTime.now();
          await _persist();
          _notify();
          return;
        }
        if (reel.state == 'processing' || reel.state == 'preparing') {
          job.phase = reel.state == 'preparing'
              ? KirariUploadPhase.preparing : KirariUploadPhase.processing;
          job.error = null;
          await _persist();
          _notify();
          unawaited(_reconcile());
          return;
        }
        if (reel.state != 'failed') {
          throw StateError('The saved source video is missing. Select it again to resume this upload.');
        }
        job.phase = KirariUploadPhase.processing;
        job.error = null;
        await _repository.retryProcessing(job.reelId!);
        await _persist();
        _notify();
        unawaited(_reconcile());
        return;
      } catch (error) {
        job.phase = KirariUploadPhase.failed;
        job.error = error.toString();
      }
    } else {
      job.phase = KirariUploadPhase.queued;
      job.progress = 0;
      job.error = null;
    }
    await _persist();
    _notify();
    unawaited(_pump());
  }

  Future<void> cancel(String id) async {
    final job = _find(id);
    if (job == null) return;
    if (job.phase == KirariUploadPhase.processing ||
        job.phase == KirariUploadPhase.preparing ||
        job.phase == KirariUploadPhase.published) return;
    job.phase = KirariUploadPhase.cancelled;
    job.error = null;
    await _persist();
    _notify();
    final reelId = job.reelId;
    if (reelId != null && job.ownerUid == _uidProvider()) {
      try {
        await _repository.cancelUpload(reelId);
        _jobs.remove(job);
        await _persist();
        _notify();
      } catch (error) {
        job.error = 'Cancellation will be retried when the connection returns: $error';
        await _persist();
        _notify();
      }
    }
  }

  Future<void> dismiss(String id) async {
    _jobs.removeWhere((j) => j.id == id && !j.active);
    await _persist();
    _notify();
  }

  KirariUploadJob? _find(String id) {
    for (final job in _jobs) { if (job.id == id) return job; }
    return null;
  }

  Future<void> _reconcile() async {
    for (final job in _jobs.where((j) =>
        j.ownerUid == _uidProvider() && j.phase == KirariUploadPhase.cancelled &&
        j.reelId != null).toList()) {
      try {
        await _repository.cancelUpload(job.reelId!);
        _jobs.remove(job);
        await _persist();
      } catch (_) {
        // Keep the cancelled record so the next resume retries remote cleanup.
      }
    }
    for (final job in _jobs.where((j) =>
        j.ownerUid == _uidProvider() && j.reelId != null &&
        (j.phase == KirariUploadPhase.processing || j.phase == KirariUploadPhase.preparing))) {
      await _poll(job, maxChecks: 300);
    }
    if (!_disposed) unawaited(_pump());
  }

  Future<void> _pump() async {
    if (_pumping || _disposed || _jobs.any((job) =>
        job.ownerUid == _uidProvider() && (
        job.phase == KirariUploadPhase.processing ||
        job.phase == KirariUploadPhase.preparing))) return;
    _pumping = true;
    try {
      for (final job in _jobs) {
        if (_disposed) break;
        if (job.ownerUid != _uidProvider()) continue;
        if (job.phase == KirariUploadPhase.processing ||
            job.phase == KirariUploadPhase.preparing) break;
        if (job.phase == KirariUploadPhase.queued) {
          await _run(job);
        }
      }
    } finally {
      _pumping = false;
    }
  }

  Future<void> _run(KirariUploadJob job) async {
    if (job.phase == KirariUploadPhase.cancelled) return;
    try {
      if (job.ownerUid != _uidProvider()) {
        throw StateError('Sign in with the account that created this upload to resume it.');
      }
      final source = File(job.sourcePath);
      if (!await source.exists()) throw StateError('Saved source video is missing.');
      if (job.reelId == null || job.storagePath == null) {
        final p = job.payload;
        final session = await _repository.startUpload(
          caption: p['caption'] as String? ?? '',
          hashtags: (p['hashtags'] as List? ?? const []).cast<String>(),
          idempotencyKey: job.idempotencyKey,
          editSettings: p['editSettings'] is Map
              ? Map<String, dynamic>.from(p['editSettings'] as Map) : const {},
          audioId: p['audioId'] as String?,
          allowOriginalAudioReuse: p['allowOriginalAudioReuse'] == true,
          animeIds: (p['animeIds'] as List? ?? const []).cast<String>(),
          characterIds: (p['characterIds'] as List? ?? const []).cast<String>(),
          mentions: (p['mentions'] as List? ?? const []).cast<String>(),
          animeMetadata: _stringMaps(p['animeMetadata']),
          characterMetadata: _stringMaps(p['characterMetadata']),
          mentionMetadata: _stringMaps(p['mentionMetadata']),
          contentCategory: p['contentCategory'] as String? ?? 'anime_edit',
        );
        job.reelId = session.reelId;
        job.storagePath = session.storagePath;
        await _persist();
        if (job.phase == KirariUploadPhase.cancelled) {
          await _repository.cancelUpload(session.reelId);
          _jobs.remove(job);
          await _persist();
          _notify();
          return;
        }
      }
      final storagePath = job.storagePath!;
      job.phase = KirariUploadPhase.uploading;
      job.error = null;
      await _persist();
      _notify();

      final coverPath = job.coverPath;
      if (coverPath != null && await File(coverPath).exists()) {
        await _repository.uploadCover(
          storagePath: storagePath.replaceFirst('/source.mp4', '/cover-source.jpg'),
          image: XFile(coverPath),
        );
        if (job.phase == KirariUploadPhase.cancelled) return;
      }
      await _repository.uploadSource(
        storagePath: storagePath,
        video: XFile(job.sourcePath),
        onProgress: (value) {
          job.progress = value.clamp(0, 1).toDouble();
          job.updatedAt = DateTime.now();
          _notify();
          unawaited(_persist());
        },
      );
      if (job.phase == KirariUploadPhase.cancelled) return;
      job.phase = KirariUploadPhase.processing;
      job.progress = 1;
      job.updatedAt = DateTime.now();
      await _persist();
      _notify();
      await _repository.finalizeUpload(job.reelId!);
      await _poll(job, maxChecks: 300);
    } catch (error) {
      if (job.phase == KirariUploadPhase.cancelled) return;
      // Finalize may have succeeded server-side while its response was lost.
      // Reconcile the authoritative reel before exposing a retryable failure.
      final reelId = job.reelId;
      if (reelId != null) {
        try {
          final reel = await _repository.getReel(reelId);
          if (reel.state == 'published') {
            job.phase = KirariUploadPhase.published;
            job.error = null;
            job.updatedAt = DateTime.now();
            await _persist();
            _notify();
            return;
          }
          if (reel.state == 'processing' || reel.state == 'preparing') {
            job.phase = reel.state == 'preparing'
                ? KirariUploadPhase.preparing : KirariUploadPhase.processing;
            job.error = null;
            job.updatedAt = DateTime.now();
            await _persist();
            _notify();
            await _poll(job, maxChecks: 300);
            return;
          }
          if (reel.state == 'failed' || reel.state == 'rejected' ||
              reel.state == 'deleted') {
            job.error = reel.moderationReason.isNotEmpty
                ? reel.moderationReason : error.toString();
          }
        } catch (_) {
          // Preserve the original transport/processing failure below.
        }
      }
      job.phase = KirariUploadPhase.failed;
      job.error ??= error.toString();
      job.updatedAt = DateTime.now();
      await _persist();
      _notify();
    }
  }

  List<Map<String, String>> _stringMaps(dynamic value) {
    if (value is! List) return const [];
    return value.whereType<Map>().map((item) => item.map(
      (key, value) => MapEntry(key.toString(), value?.toString() ?? ''),
    )).toList();
  }

  Future<void> _poll(KirariUploadJob job, {required int maxChecks}) async {
    final reelId = job.reelId;
    if (reelId == null) return;
    for (var i = 0; i < maxChecks && !_disposed && job.ownerUid == _uidProvider(); i++) {
      try {
        final reel = await _repository.getReel(reelId);
        switch (reel.state) {
          case 'published':
            job.phase = KirariUploadPhase.published;
            job.error = null;
            job.updatedAt = DateTime.now();
            await _persist();
            _notify();
            return;
          case 'preparing':
            job.phase = KirariUploadPhase.preparing;
            break;
          case 'processing':
          case 'uploading':
            job.phase = KirariUploadPhase.processing;
            break;
          case 'failed':
          case 'rejected':
          case 'deleted':
            job.phase = KirariUploadPhase.failed;
            job.error = reel.moderationReason.isNotEmpty
                ? reel.moderationReason : 'Video processing failed.';
            job.updatedAt = DateTime.now();
            await _persist();
            _notify();
            return;
          default:
            job.phase = KirariUploadPhase.processing;
            break;
        }
        job.updatedAt = DateTime.now();
        await _persist();
        _notify();
      } catch (_) {
        // A transient read failure must not turn a server-owned job into failed.
      }
      if (i + 1 < maxChecks) await Future<void>.delayed(const Duration(seconds: 2));
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _authSubscription?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
