import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';

import '../../../core/widgets/pubget_states.dart';
import '../../../core/widgets/app_image_loader.dart';
import '../../../app/app_router.dart';
import '../../../core/links/pubget_links.dart';
import '../../authentication/providers/auth_provider.dart';
import '../../home/repositories/home_repository.dart';
import '../../social/models/public_profile.dart';
import '../../social/repositories/social_repository.dart';
import '../../groups/data/sticker_catalog.dart';
import '../../groups/widgets/sticker_picker_sheet.dart';

import '../data/kirari_repository.dart';
import '../data/kirari_playback_coordinator.dart';
import '../data/kirari_video_cache.dart';
import '../l10n/kirari_copy.dart';
import 'kirari_upload_page.dart';
import 'kirari_saved_page.dart';
import '../widgets/kirari_share_sheet.dart';

class KirariFeedPage extends StatefulWidget {
  const KirariFeedPage({super.key});

  @override
  State<KirariFeedPage> createState() => _KirariFeedPageState();
}

class _KirariFeedPageState extends State<KirariFeedPage>
    with WidgetsBindingObserver {
  static const _feedTypes = <String, String>{
    'For You': 'forYou',
    'Following': 'following',
    'Trending': 'trending',
  };

  late KirariRepository _repository;
  final KirariVideoCache _videoCache = KirariVideoCache();
  String _feedType = 'forYou';
  final List<KirariReel> _items = <KirariReel>[];
  final Set<String> _pendingActions = <String>{};
  VideoPlayerController? _controller;
  VideoPlayerController? _prefetchController;
  int? _prefetchIndex;
  KirariPlaybackReporter? _reporter;
  static double? _measuredMbps;
  static DateTime? _measuredAt;
  Timer? _reportTimer;
  Timer? _playbackWatchdog;
  DateTime? _bufferingSince;
  int _playbackRecoveryAttempts = 0;
  bool _recoveringPlayback = false;
  int _activeIndex = 0;
  int _activationGeneration = 0;
  int _feedGeneration = 0;
  bool _resumeAfterLifecycle = false;
  bool _isAppForeground = true;
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  String? _error;
  String? _playbackError;
  Map<String, dynamic>? _cursor;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _repository = context.read<KirariRepository>();
    if (_items.isEmpty && _loading) {
      unawaited(_load(reset: true));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _reportTimer?.cancel();
      _playbackWatchdog?.cancel();
      final controller = _controller;
      _isAppForeground = false;
      _resumeAfterLifecycle =
          _resumeAfterLifecycle || controller?.value.isPlaying == true;
      if (controller?.value.isPlaying == true) {
        unawaited(controller!.pause());
      }
    } else if (state == AppLifecycleState.resumed) {
      _isAppForeground = true;
      final controller = _controller;
      if (_resumeAfterLifecycle && controller != null &&
          controller.value.isInitialized) {
        _resumeAfterLifecycle = false;
        KirariPlaybackCoordinator.claim(controller);
        unawaited(controller.play());
        _startPlaybackWatchdog(controller, _activeIndex, _activationGeneration);
        _startReporter();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _activationGeneration++;
    _feedGeneration++;
    _reportTimer?.cancel();
    _playbackWatchdog?.cancel();
    final controller = _controller;
    _controller = null;
    controller?.removeListener(_onPlaybackValueChanged);
    if (controller != null) {
      KirariPlaybackCoordinator.release(controller);
      unawaited(controller.dispose());
    }
    final prefetch = _prefetchController;
    _prefetchController = null;
    if (prefetch != null) unawaited(prefetch.dispose());
    super.dispose();
  }

  Future<void> _load({required bool reset}) async {
    if (!reset && (_loadingMore || !_hasMore)) return;
    if (reset) _feedGeneration++;
    final generation = _feedGeneration;
    setState(() {
      if (reset) {
        _loading = true;
        _error = null;
        _items.clear();
        _cursor = null;
        _hasMore = true;
        _activeIndex = 0;
      } else {
        _loadingMore = true;
      }
    });
    try {
      final page = await _repository.getFeed(
        type: _feedType,
        cursor: reset ? null : _cursor,
      );
      if (!mounted || generation != _feedGeneration) return;
      setState(() {
        _items.addAll(page.items);
        _cursor = page.nextCursor;
        _hasMore = page.hasMore;
        _loading = false;
        _loadingMore = false;
      });
      if (reset && _items.isNotEmpty) {
        await _activate(_activeIndex);
      } else if (_items.isNotEmpty) {
        unawaited(_prefetchNext(_activeIndex + 1));
      }
    } catch (error) {
      if (!mounted || generation != _feedGeneration) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _error = KirariCopy.of(context).loadError;
      });
    }
  }

  Future<int> _adaptiveQuality(KirariReel reel) async {
    if (_measuredMbps == null || _measuredAt == null ||
        DateTime.now().difference(_measuredAt!) > const Duration(minutes: 5)) {
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
      final watch = Stopwatch()..start();
      try {
        final request = await client.getUrl(Uri.parse(reel.videoUrl))
            .timeout(const Duration(seconds: 4));
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-131071');
        final response = await request.close().timeout(const Duration(seconds: 5));
        var bytes = 0;
        await for (final chunk in response.timeout(const Duration(seconds: 5))) {
          bytes += chunk.length;
          if (bytes >= 131072) break;
        }
        watch.stop();
        _measuredMbps = response.statusCode == HttpStatus.partialContent && watch.elapsedMilliseconds > 0
            ? (bytes * 8 / (watch.elapsedMilliseconds / 1000)) / 1000000
            : 1.8;
        _measuredAt = DateTime.now();
      } catch (_) {
        _measuredMbps = 1.8;
        _measuredAt = DateTime.now();
      } finally {
        client.close(force: true);
      }
    }
    final speed = _measuredMbps ?? 1.8;
    if (speed < 1.5) return 360;
    if (speed > 5.0) return 720;
    return 540;
  }

  Future<VideoPlayerController> _makeController(KirariReel reel) async {
    Object? lastError;

    // Try durable local renditions before touching the network. This allows
    // previously cached videos to play in airplane mode or during outages.
    for (final quality in const <int>[540, 360, 720]) {
      VideoPlayerController? controller;
      try {
        final cached = await _videoCache.getCached(reelId: reel.id, quality: quality);
        if (cached == null) continue;
        controller = VideoPlayerController.file(cached);
        await controller.initialize().timeout(const Duration(seconds: 20));
        return controller;
      } catch (error) {
        lastError = error;
        if (controller != null) await controller.dispose();
      }
    }

    final preferred = await _adaptiveQuality(reel);
    final qualities = <int>{preferred, 540, 360, 720};
    final attemptedUrls = <String>{};
    for (final quality in qualities) {
      VideoPlayerController? controller;
      try {
        final cached = await _videoCache.getCached(reelId: reel.id, quality: quality);
        if (cached != null) {
          controller = VideoPlayerController.file(cached);
        } else {
          final url = await _repository.getPlaybackUrl(reel, quality: quality);
          if (url.isEmpty || !attemptedUrls.add(url)) continue;
          controller = VideoPlayerController.networkUrl(Uri.parse(url));
        }
        await controller.initialize().timeout(const Duration(seconds: 20));
        return controller;
      } catch (error) {
        lastError = error;
        if (controller != null) await controller.dispose();
      }
    }

    throw StateError('Kirari playback failed for all available renditions: $lastError');
  }

  Future<VideoPlayerController> _makeCachedController(KirariReel reel) {
    // Initialize the next controller from a cached file when available, or
    // directly from the adaptive network rendition. Never download an entire
    // next video before allowing the user to swipe to it.
    return _makeController(reel);
  }

  Future<void> _prefetchNext(int index) async {
    if (index < 0 ||
        index >= _items.length ||
        _prefetchController != null ||
        index != _activeIndex + 1) {
      return;
    }
    final reel = _items[index];
    VideoPlayerController? controller;
    try {
      controller = await _makeCachedController(reel);
      await controller.setLooping(true);
      await controller.pause();
      if (!mounted || index >= _items.length ||
          index != _activeIndex + 1 || _items[index].id != reel.id) {
        await controller.dispose();
        return;
      }
      _prefetchController = controller;
      _prefetchIndex = index;
    } catch (_) {
      if (controller != null) await controller.dispose();
      // Prefetch is opportunistic; the active item still has its own retry path.
    }
  }

  Future<void> _activate(int index) async {
    if (index < 0 || index >= _items.length) return;
    final generation = ++_activationGeneration;
    _playbackError = null;
    _reportTimer?.cancel();
    final previous = _controller;
    previous?.removeListener(_onPlaybackValueChanged);
    if (previous != null) {
      KirariPlaybackCoordinator.release(previous, resumePrevious: false);
    }
    _controller = null;
    _reporter = null;
    if (previous != null) await previous.dispose();
    if (!mounted || generation != _activationGeneration) return;
    VideoPlayerController? controller;
    if (_prefetchIndex == index) {
      controller = _prefetchController;
      _prefetchController = null;
      _prefetchIndex = null;
    } else {
      final unused = _prefetchController;
      _prefetchController = null;
      _prefetchIndex = null;
      if (unused != null) await unused.dispose();
    }
    final reel = _items[index];
    try {
      controller ??= await _makeController(reel);
      if (!mounted || generation != _activationGeneration) {
        await controller.dispose();
        return;
      }
      _controller = controller;
      controller.addListener(_onPlaybackValueChanged);
      setState(() => _activeIndex = index);
      if (!controller.value.isInitialized) {
        await controller.initialize().timeout(const Duration(seconds: 20));
      }
      if (!mounted || generation != _activationGeneration ||
          !identical(_controller, controller)) {
        await controller.dispose();
        return;
      }
      await controller.setLooping(true);
      if (_isAppForeground) {
        KirariPlaybackCoordinator.claim(controller);
        await controller.play();
        _resumeAfterLifecycle = false;
      } else {
        _resumeAfterLifecycle = true;
      }
      _startPlaybackWatchdog(controller, index, generation);
      if (controller.value.isPlaying) _cacheActiveReel(reel);
      final reporter = KirariPlaybackReporter(_repository, reel.id);
      try {
        await reporter.start();
        if (mounted && identical(_controller, controller)) {
          _reporter = reporter;
          if (_isAppForeground && controller.value.isPlaying) {
            _startReporter();
          }
        }
      } catch (_) {
        // Playback must remain available when analytics is temporarily offline.
      }
      if (!mounted || generation != _activationGeneration ||
          !identical(_controller, controller)) {
        await controller.dispose();
        return;
      }
      setState(() {});
      unawaited(_prefetchNext(index + 1));
    } catch (_) {
      if (mounted && generation == _activationGeneration &&
          identical(_controller, controller)) {
        _playbackWatchdog?.cancel();
        controller?.removeListener(_onPlaybackValueChanged);
        if (controller != null) {
          KirariPlaybackCoordinator.release(controller, resumePrevious: false);
        }
        _controller = null;
        setState(() => _playbackError = KirariCopy.of(context).playbackError);
      }
      if (controller != null) await controller.dispose();
    }
  }

  void _cacheActiveReel(KirariReel reel) {
    // Cache the active rendition in the background after playback has started.
    // Playback remains network-first so a slow download never blocks the
    // first frame on weak mobile connections.
    unawaited(() async {
      final quality = await _adaptiveQuality(reel);
      // Do not compete with active playback on a weak connection. Disk
      // caching is opportunistic and reserved for fast, stable links.
      if ((_measuredMbps ?? 0) < 5.0) return;
      final cached = await _videoCache.getCached(reelId: reel.id, quality: quality);
      if (cached != null) return;
      final url = await _repository.getPlaybackUrl(reel, quality: quality);
      if (url.isEmpty) return;
      await _videoCache.getOrDownload(
        reelId: reel.id,
        quality: quality,
        source: Uri.parse(url),
      );
    }().catchError((Object _) {
      // Cache is opportunistic; it must never interrupt active playback.
    }));
  }

  void _onPlaybackValueChanged() {
    final controller = _controller;
    if (controller == null || !mounted) return;
    if (controller.value.hasError) _schedulePlaybackRecovery(controller);
    if (!controller.value.isBuffering) _bufferingSince = null;
  }

  void _startPlaybackWatchdog(
    VideoPlayerController controller,
    int index,
    int generation,
  ) {
    _playbackWatchdog?.cancel();
    _bufferingSince = null;
    _playbackWatchdog = Timer.periodic(const Duration(seconds: 3), (_) {
      if (!mounted || generation != _activationGeneration ||
          !identical(_controller, controller)) {
        _playbackWatchdog?.cancel();
        return;
      }
      if (controller.value.hasError) {
        _schedulePlaybackRecovery(controller);
      } else if (controller.value.isBuffering) {
        _bufferingSince ??= DateTime.now();
        if (DateTime.now().difference(_bufferingSince!) >=
            const Duration(seconds: 15)) {
          _schedulePlaybackRecovery(controller);
        }
      } else {
        _bufferingSince = null;
      }
    });
  }

  void _schedulePlaybackRecovery(VideoPlayerController controller) {
    if (_recoveringPlayback || !mounted || !identical(_controller, controller)) {
      return;
    }
    if (_playbackRecoveryAttempts >= 2) {
      _playbackWatchdog?.cancel();
      setState(() => _playbackError = KirariCopy.of(context).playbackError);
      unawaited(controller.pause());
      return;
    }
    _recoveringPlayback = true;
    _playbackRecoveryAttempts++;
    final index = _activeIndex;
    _playbackWatchdog?.cancel();
    unawaited(() async {
      try {
        await Future<void>.delayed(
          Duration(milliseconds: 500 * _playbackRecoveryAttempts),
        );
        if (mounted && identical(_controller, controller)) {
          await _activate(index);
        }
      } finally {
        _recoveringPlayback = false;
      }
    }());
  }

  void _startReporter() {
    _reportTimer?.cancel();
    _reportTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      final controller = _controller;
      final reporter = _reporter;
      if (controller != null && reporter != null) {
        unawaited(reporter.report(controller));
      }
    });
  }

  Future<void> _switchFeed(String type) async {
    if (_feedType == type) return;
    _feedType = type;
    _feedGeneration++;
    _activationGeneration++;
    _resumeAfterLifecycle = false;
    final current = _controller;
    _controller = null;
    _reporter = null;
    _reportTimer?.cancel();
    _playbackWatchdog?.cancel();
    current?.removeListener(_onPlaybackValueChanged);
    if (current != null) {
      KirariPlaybackCoordinator.release(current, resumePrevious: false);
      await current.dispose();
    }
    final prefetch = _prefetchController;
    _prefetchController = null;
    _prefetchIndex = null;
    if (prefetch != null) await prefetch.dispose();
    if (!mounted) return;
    await _load(reset: true);
  }

  @override
  Widget build(BuildContext context) {
    final copy = KirariCopy.of(context);
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(copy.title),
        actions: [
          IconButton(
            tooltip: 'Saved videos',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const KirariSavedPage(),
              ),
            ),
            icon: const Icon(Icons.bookmarks_outlined),
          ),
          IconButton(
            tooltip: copy.create,
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const KirariUploadPage(),
              ),
            ),
            icon: const Icon(Icons.add_box_outlined),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(42),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: _feedTypes.entries.map((entry) {
              final selected = _feedType == entry.value;
              return TextButton(
                onPressed: () => _switchFeed(entry.value),
                child: Text(
                  switch (entry.value) {
                    'forYou' => copy.forYou,
                    'following' => copy.following,
                    _ => copy.trending,
                  },
                  style: TextStyle(
                    color: selected ? Colors.white : Colors.white60,
                    fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                  ),
                ),
              );
            }).toList(),
          ),
        ),
      ),
      body: _body(),
    );
  }

  Future<void> _runAction(
    String reelId,
    String kind, {
    int? index,
  }) async {
    final normalizedKind = switch (kind) {
      'like' || 'unlike' => 'like',
      'save' || 'unsave' => 'save',
      'not_interested' || 'undo_not_interested' => 'not_interested',
      _ => kind,
    };
    final pendingKey = '$reelId:$normalizedKind';
    if (!_pendingActions.add(pendingKey)) return;
    if (context.read<AuthProvider>().currentUser == null) {
      _pendingActions.remove(pendingKey);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(KirariCopy.of(context).signInRequired)),
        );
      }
      return;
    }
    KirariReel? previous;
    var actionKind = kind;
    if (index != null && index >= 0 && index < _items.length) {
      previous = _items[index];
      if (kind == 'like' || kind == 'unlike') {
        actionKind = previous.viewerLiked ? 'unlike' : 'like';
        _items[index] = previous.copyWith(
          viewerLiked: !previous.viewerLiked,
          likesCount: previous.viewerLiked
              ? (previous.likesCount > 0 ? previous.likesCount - 1 : 0)
              : previous.likesCount + 1,
        );
      } else if (kind == 'save' || kind == 'unsave') {
        actionKind = previous.viewerSaved ? 'unsave' : 'save';
        _items[index] = previous.copyWith(
          viewerSaved: !previous.viewerSaved,
        );
      }
      if (mounted) setState(() {});
    }
    try {
      await _repository.action(reelId, actionKind);
      if (!mounted) return;
      if (kind == 'not_interested' && index != null &&
          index >= 0 && index < _items.length) {
        await _stopPlayback();
        setState(() => _items.removeAt(index));
        if (_items.isEmpty) {
          await _load(reset: true);
        } else {
          final nextIndex = index.clamp(0, _items.length - 1);
          await _activate(nextIndex);
        }
      }
    } catch (_) {
      if (!mounted) return;
      if (previous != null && index != null && index < _items.length) {
        setState(() => _items[index] = previous!);
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(KirariCopy.of(context).actionError)),
      );
    } finally {
      _pendingActions.remove(pendingKey);
    }
  }

  Future<void> _stopPlayback() async {
    _feedGeneration++;
    _activationGeneration++;
    _resumeAfterLifecycle = false;
    final current = _controller;
    _controller = null;
    _reporter = null;
    _reportTimer?.cancel();
    _playbackWatchdog?.cancel();
    current?.removeListener(_onPlaybackValueChanged);
    if (current != null) {
      KirariPlaybackCoordinator.release(current, resumePrevious: false);
      await current.dispose();
    }
    final prefetch = _prefetchController;
    _prefetchController = null;
    _prefetchIndex = null;
    if (prefetch != null) await prefetch.dispose();
  }

  Future<void> _blockCreator(String creatorId) async {
    try {
      final result = await context.read<SocialRepository>().blockUser(
        otherUserId: creatorId,
      );
      if (!mounted) return;
      if (!result.isSuccess) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(KirariCopy.of(context).actionError)),
        );
        return;
      }
      await _stopPlayback();
      await _load(reset: true);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(KirariCopy.of(context).actionError)),
        );
      }
    }
  }

  Future<void> _giveRespect(String creatorId) async {
    var value = 5.0;
    final selected = await showDialog<int>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text(KirariCopy.of(context).giveRespect),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(value.round().toString(), style: Theme.of(context).textTheme.headlineMedium),
              Slider(
                min: 0, max: 7, divisions: 7, value: value,
                onChanged: (next) => update(() => value = next),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: Text(KirariCopy.of(context).cancel)),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, value.round()), child: Text(KirariCopy.of(context).give)),
          ],
        ),
      ),
    );
    if (selected == null) return;
    try {
      await _repository.giveCreatorRespect(creatorId: creatorId, value: selected);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(KirariCopy.of(context).actionError)),
        );
      }
    }
  }

  Widget _body() {
    final copy = KirariCopy.of(context);
    if (_loading && _items.isEmpty) {
      return const PubgetPageLoading();
    }
    if (_error != null && _items.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!, style: const TextStyle(color: Colors.white)),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () => _load(reset: true),
              child: Text(KirariCopy.of(context).retry),
            ),
          ],
        ),
      );
    }
    if (_items.isEmpty) {
      return Center(child: Text(KirariCopy.of(context).noVideos, style: const TextStyle(color: Colors.white)));
    }
    return PageView.builder(
      key: ValueKey(_feedType),
      scrollDirection: Axis.vertical,
      itemCount: _items.length + (_loadingMore ? 1 : 0),
      onPageChanged: (index) {
        if (index >= _items.length - 2 && _hasMore) {
          unawaited(_load(reset: false));
        }
        if (index < _items.length) {
          unawaited(_activate(index));
          final nextIndex = index + 1;
          if (nextIndex < _items.length) {
            final nextCover = _items[nextIndex].coverUrl.trim();
            if (nextCover.isNotEmpty) {
              unawaited(prefetchAppImage(context, nextCover, cacheWidth: 720));
            }
          }
        }
      },
      itemBuilder: (context, index) {
        if (index >= _items.length) {
          return const PubgetPageLoading();
        }
        final reel = _items[index];
        final active = index == _activeIndex;
        final controller = active ? _controller : null;
        return Stack(
          fit: StackFit.expand,
          children: [
            if (reel.coverUrl.isNotEmpty)
              AppImageLoader(imageUrl: reel.coverUrl, fit: BoxFit.cover, memCacheWidth: 1080)
            else
              const ColoredBox(color: Color(0xFF17131F)),
            if (controller?.value.isInitialized == true)
              FittedBox(
                fit: BoxFit.cover,
                child: SizedBox(
                  width: controller!.value.size.width,
                  height: controller.value.size.height,
                  child: VideoPlayer(controller),
                ),
              ),
            Positioned(
              left: 18,
              right: 84,
              bottom: 30,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  InkWell(
                    onTap: () => AppNavigation.go(context, PubgetLinks.profilePath(reel.creatorId)),
                    child: Text(
                      '@${reel.creatorUsername.isNotEmpty ? reel.creatorUsername : reel.creatorId}',
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(reel.caption,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 15)),
                ],
              ),
            ),
            Positioned(
              right: 12,
              bottom: 42,
              child: Column(
                children: [
                  IconButton(
                    color: reel.viewerLiked ? Colors.redAccent : Colors.white,
                    onPressed: () => _runAction(reel.id, 'like', index: index),
                    icon: Icon(
                      reel.viewerLiked ? Icons.favorite : Icons.favorite_border,
                      size: 30,
                    ),
                  ),
                  Text('${reel.likesCount}', style: const TextStyle(color: Colors.white)),
                  const SizedBox(height: 16),
                  IconButton(
                    color: reel.viewerSaved ? Colors.amber : Colors.white,
                    onPressed: () => _runAction(reel.id, 'save', index: index),
                    icon: Icon(
                      reel.viewerSaved ? Icons.bookmark : Icons.bookmark_border,
                      size: 28,
                    ),
                  ),
                  Text(
                    reel.viewerSaved ? 'Saved' : copy.save,
                    style: const TextStyle(color: Colors.white),
                  ),
                  const SizedBox(height: 16),
                  IconButton(
                    color: Colors.white,
                    tooltip: copy.comments,
                    onPressed: () => showModalBottomSheet<void>(
                      context: context, isScrollControlled: true,
                      builder: (_) => KirariCommentsSheet(
                        reel: reel,
                        repository: _repository,
                        currentUserId: context.read<AuthProvider>().currentUser?.id ?? '',
                      ),
                    ),
                    icon: const Icon(Icons.mode_comment_outlined, size: 26),
                  ),
                  Text('${reel.commentsCount}', style: const TextStyle(color: Colors.white)),
                  IconButton(
                    color: Colors.white,
                    tooltip: copy.giveRespect,
                    onPressed: () => _giveRespect(reel.creatorId),
                    icon: const Icon(Icons.volunteer_activism_outlined, size: 26),
                  ),
                  PopupMenuButton<String>(
                    iconColor: Colors.white,
                    onSelected: (value) async {
                      if (value == 'mute') {
                        try {
                          await _repository.setCreatorMute(creatorId: reel.creatorId, muted: true);
                          await _stopPlayback();
                          await _load(reset: true);
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(copy.muteCreator)),
                            );
                          }
                        } catch (_) {
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(copy.actionError)),
                            );
                          }
                        }
                      } else if (value == 'block') {
                        await _blockCreator(reel.creatorId);
                      } else {
                        await _runAction(reel.id, value, index: index);
                      }
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(value: 'not_interested', child: Text(copy.notInterested)),
                      PopupMenuItem(value: 'mute', child: Text(copy.muteCreator)),
                      PopupMenuItem(value: 'block', child: Text(copy.blockCreator)),
                      PopupMenuItem(value: 'report', child: Text(copy.report)),
                    ],
                  ),
                  IconButton(
                    color: Colors.white,
                    tooltip: copy.shareToPubget,
                    onPressed: () => KirariShareSheet.show(
                      context,
                      reelId: reel.id,
                      caption: reel.caption,
                    ),
                    icon: const Icon(Icons.send_outlined, size: 24),
                  ),
                  IconButton(
                    color: Colors.white,
                    tooltip: copy.share,
                    onPressed: () async {
                      final url = PubgetLinks.reel(reel.id);
                      final shared = await PubgetLinks.shareWithResult(
                        context,
                        url: url,
                        title: 'Pubget Reel',
                        type: 'kirari_reel',
                        text: PubgetLinks.editShareText(
                          caption: reel.caption,
                          url: url,
                        ),
                      );
                      if (shared &&
                          context.read<AuthProvider>().currentUser != null) {
                        await _runAction(reel.id, 'share', index: index);
                      }
                    },
                    icon: const Icon(Icons.share_outlined, size: 24),
                  ),
                  if (reel.audioId != null && reel.audioId!.isNotEmpty)
                    IconButton(
                      color: Colors.white,
                      tooltip: copy.audioLibrary,
                      onPressed: () => AppNavigation.go(context, PubgetLinks.audioPath(reel.audioId!)),
                      icon: const Icon(Icons.music_note, size: 26),
                    ),
                ],
              ),
            ),
            if (active && (controller == null || !controller.value.isInitialized))
              Center(
                child: _playbackError == null
                    ? const CircularProgressIndicator()
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _playbackError!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.white),
                          ),
                          const SizedBox(height: 12),
                          FilledButton(
                            onPressed: () {
            _playbackRecoveryAttempts = 0;
            _activate(index);
          },
                            child: Text(copy.retry),
                          ),
                        ],
                      ),
              ),
          ],
        );
      },
    );
  }
}

class KirariCommentsSheet extends StatefulWidget {
  const KirariCommentsSheet({required this.reel, required this.repository, required this.currentUserId, super.key});
  final KirariReel reel;
  final KirariRepository repository;
  final String currentUserId;

  @override
  State<KirariCommentsSheet> createState() => _KirariCommentsSheetState();
}

class _KirariCommentsSheetState extends State<KirariCommentsSheet> {
  final _controller = TextEditingController();
  List<Map<String, dynamic>> _comments = const [];
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = false;
  bool _sending = false;
  String? _pendingCommentKey;
  String? _pendingCommentPayload;
  int _commentKeySequence = 0;
  List<PublicProfile> _mentions = <PublicProfile>[];
  String? _nextCursor;
  String? _error;
  String? _replyToId;
  String? _replyToAuthor;

  bool get _isReelCreator => widget.currentUserId.isNotEmpty && widget.currentUserId == widget.reel.creatorId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final page = await widget.repository.getCommentsPage(widget.reel.id);
      if (mounted) {
        setState(() {
          _comments = page.items;
          _nextCursor = page.nextCursor;
          _hasMore = page.hasMore;
          _loading = false;
          _error = null;
        });
      }
    } catch (_) {
      if (mounted) setState(() { _loading = false; _error = 'Could not load comments.'; });
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore || _nextCursor == null) return;
    setState(() => _loadingMore = true);
    try {
      final page = await widget.repository.getCommentsPage(
        widget.reel.id,
        before: _nextCursor,
      );
      if (!mounted) return;
      setState(() {
        final knownIds = _comments.map((item) => item['id']).toSet();
        _comments = [
          ..._comments,
          ...page.items.where((item) => !knownIds.contains(item['id'])),
        ];
        _nextCursor = page.nextCursor;
        _hasMore = page.hasMore;
        _error = null;
      });
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not load more comments. Please retry.');
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  String _commentIdempotencyKey(String payload) {
    if (_pendingCommentKey == null || _pendingCommentPayload != payload) {
      _pendingCommentKey =
          'comment_${DateTime.now().microsecondsSinceEpoch}_${++_commentKeySequence}';
      _pendingCommentPayload = payload;
    }
    return _pendingCommentKey!;
  }

  Future<void> _chooseMention() async {
    if (_sending || _mentions.length >= 20) return;
    final repository = context.read<HomeRepository>();
    final controller = TextEditingController();
    var searching = false;
    var results = <PublicProfile>[];
    final selected = await showModalBottomSheet<PublicProfile>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, updateSheet) => SafeArea(
          child: Padding(
            padding: EdgeInsets.only(
              left: 16, right: 16, top: 12,
              bottom: MediaQuery.of(context).viewInsets.bottom + 12,
            ),
            child: SizedBox(
              height: MediaQuery.of(context).size.height * .65,
              child: Column(
                children: [
                  TextField(
                    controller: controller,
                    autofocus: true,
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      labelText: KirariCopy.of(context).searchPeople,
                      suffixIcon: IconButton(
                        icon: const Icon(Icons.search),
                        onPressed: () async {
                          final query = controller.text.trim();
                          if (query.isEmpty) return;
                          updateSheet(() => searching = true);
                          final result = await repository.search(query);
                          if (!sheetContext.mounted) return;
                          updateSheet(() {
                            results = result.valueOrNull?.people ?? <PublicProfile>[];
                            searching = false;
                          });
                        },
                      ),
                    ),
                    onSubmitted: (query) async {
                      if (query.trim().isEmpty) return;
                      updateSheet(() => searching = true);
                      final result = await repository.search(query.trim());
                      if (!sheetContext.mounted) return;
                      updateSheet(() {
                        results = result.valueOrNull?.people ?? <PublicProfile>[];
                        searching = false;
                      });
                    },
                  ),
                  if (searching) const LinearProgressIndicator(),
                  Expanded(
                    child: ListView.builder(
                      itemCount: results.length,
                      itemBuilder: (context, index) {
                        final profile = results[index];
                        return ListTile(
                          title: Text(profile.primaryName()),
                          subtitle: Text(profile.username == null ? profile.uid : '@${profile.username}'),
                          onTap: () => Navigator.of(sheetContext).pop(profile),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    controller.dispose();
    if (!mounted || selected == null ||
        _mentions.any((item) => item.uid == selected.uid)) return;
    setState(() => _mentions = [..._mentions, selected]);
  }

  Future<void> _send() async {
    final text = _controller.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      await widget.repository.addComment(
        widget.reel.id,
        text,
        idempotencyKey: _commentIdempotencyKey('text:$text|parent:$_replyToId|mentions:${_mentions.map((profile) => profile.uid).join(',')}'),
        parentId: _replyToId,
        mentions: _mentions.map((profile) => profile.uid).toList(),
      );
      _controller.clear();
      if (mounted) {
        setState(() {
          _replyToId = null;
          _replyToAuthor = null;
          _mentions = <PublicProfile>[];
          _pendingCommentKey = null;
          _pendingCommentPayload = null;
        });
      }
      await _load();
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not send comment. Please retry.');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _sendSticker() async {
    if (_sending) return;
    final key = await StickerPickerSheet.show(context);
    // The picker may return a user-created sticker key. Kirari comments use
    // the original Pubget catalog only; the server enforces the same allowlist.
    if (key == null || stickerByKey(key) == null || !mounted) return;
    setState(() => _sending = true);
    try {
      await widget.repository.addComment(
        widget.reel.id,
        '',
        idempotencyKey: _commentIdempotencyKey('sticker:$key|parent:$_replyToId|mentions:${_mentions.map((profile) => profile.uid).join(',')}'),
        parentId: _replyToId,
        stickerKey: key,
        mentions: _mentions.map((profile) => profile.uid).toList(),
      );
      if (mounted) {
        setState(() {
          _replyToId = null;
          _replyToAuthor = null;
          _mentions = <PublicProfile>[];
          _pendingCommentKey = null;
          _pendingCommentPayload = null;
        });
      }
      await _load();
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not send comment. Please retry.');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final copy = KirariCopy.of(context);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * .72,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Row(children: [
                  Expanded(child: Text(copy.comments, style: Theme.of(context).textTheme.titleLarge)),
                  IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
                ]),
              ),
              Expanded(
                child: _loading
                    ? const PubgetPageLoading()
                    : _comments.isEmpty
                        ? Center(child: Text(copy.noCommentsYet))
                        : ListView.builder(
                            itemCount: _comments.length + (_hasMore ? 1 : 0),
                            itemBuilder: (context, index) {
                              if (index == _comments.length) {
                                return Center(
                                  child: TextButton.icon(
                                    onPressed: _loadingMore ? null : _loadMore,
                                    icon: _loadingMore
                                        ? const SizedBox(
                                            width: 16, height: 16,
                                            child: CircularProgressIndicator(strokeWidth: 2),
                                          )
                                        : const Icon(Icons.expand_more),
                                    label: Text(_loadingMore ? copy.loading : copy.loadMoreComments),
                                  ),
                                );
                              }
                              final item = _comments[index];
                              final deleted = item['status'] == 'deleted';
                              final commentId = item['id'] as String? ?? '';
                              final authorId = item['authorId'] as String? ?? '';
                              final stickerKey = item['stickerKey'] as String?;
                              final sticker = stickerKey == null
                                  ? null : stickerByKey(stickerKey);
                              return ListTile(
                                contentPadding: EdgeInsets.only(
                                  left: item['parentId'] == null ? 16 : 36,
                                  right: 16,
                                ),
                                title: deleted
                                    ? Text(copy.commentRemoved)
                                    : sticker != null
                                        ? Semantics(
                                            label: '${copy.stickerComment}: ${sticker.name}',
                                            child: StickerMark(stickerKey: sticker.key),
                                          )
                                        : Text(item['text'] as String? ?? ''),
                                subtitle: Wrap(
                                  spacing: 8,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text('@$authorId'),
                                    if (item['pinned'] == true)
                                      Chip(
                                        visualDensity: VisualDensity.compact,
                                        label: Text(copy.pinnedComment),
                                      ),
                                    if (item['creatorComment'] == true)
                                      const Chip(
                                        visualDensity: VisualDensity.compact,
                                        label: Text(copy.creator),
                                      ),
                                  ],
                                ),
                                onTap: deleted || authorId.isEmpty
                                    ? null
                                    : () => AppNavigation.go(
                                          context,
                                          PubgetLinks.profilePath(authorId),
                                        ),
                                trailing: deleted ? null : Wrap(
                                  children: [
                                    IconButton(
                                      tooltip: item['viewerLiked'] == true
                                          ? 'Unlike comment'
                                          : 'Like comment',
                                      color: item['viewerLiked'] == true
                                          ? Colors.redAccent
                                          : null,
                                      icon: Icon(
                                        item['viewerLiked'] == true
                                            ? Icons.favorite
                                            : Icons.favorite_border,
                                        size: 19,
                                      ),
                                      onPressed: () async {
                                        final wasLiked = item['viewerLiked'] == true;
                                        final previousCount = (item['likesCount'] as num?)?.toInt() ?? 0;
                                        setState(() {
                                          _comments[index] = {
                                            ...item,
                                            'viewerLiked': !wasLiked,
                                            'likesCount': wasLiked
                                                ? (previousCount > 0 ? previousCount - 1 : 0)
                                                : previousCount + 1,
                                          };
                                        });
                                        try {
                                          await widget.repository.commentAction(
                                            widget.reel.id,
                                            commentId,
                                            wasLiked ? 'unlike' : 'like',
                                          );
                                          await _load();
                                        } catch (_) {
                                          if (mounted) {
                                            setState(() {
                                              _comments[index] = item;
                                              _error = 'Could not update comment like. Please retry.';
                                            });
                                          }
                                        }
                                      },
                                    ),
                                    Text((item['likesCount'] ?? 0).toString()),
                                    IconButton(
                                      tooltip: 'Reply',
                                      icon: const Icon(Icons.reply, size: 19),
                                      onPressed: () => setState(() { _replyToId = commentId; _replyToAuthor = authorId; }),
                                    ),
                                    PopupMenuButton<String>(
                                      onSelected: (kind) async {
                                        try {
                                          await widget.repository.commentAction(widget.reel.id, commentId, kind);
                                          await _load();
                                        } catch (_) {
                                          if (mounted) setState(() => _error = 'Could not update comment. Please retry.');
                                        }
                                      },
                                      itemBuilder: (_) => [
                                        if (_isReelCreator)
                                          PopupMenuItem(
                                            value: item['pinned'] == true ? 'unpin' : 'pin',
                                            child: Text(item['pinned'] == true ? copy.unpinComment : copy.pinComment),
                                          ),
                                        if (authorId == widget.currentUserId || _isReelCreator)
                                          PopupMenuItem(value: 'delete', child: Text(copy.deleteComment)),
                                        PopupMenuItem(value: 'report', child: Text(copy.reportComment)),
                                      ],
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
              ),
              if (_error != null) Padding(padding: const EdgeInsets.all(8), child: Text(_error!)),
              if (_replyToId != null)
                ListTile(
                  dense: true,
                  title: Text(copy.replyingTo(_replyToAuthor ?? '')),
                  trailing: IconButton(
                    onPressed: () => setState(() { _replyToId = null; _replyToAuthor = null; }),
                    icon: const Icon(Icons.close),
                  ),
                ),
              if (_mentions.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Wrap(
                    spacing: 6,
                    children: [
                      for (final profile in _mentions)
                        InputChip(
                          label: Text('@${profile.username ?? profile.uid}'),
                          onDeleted: _sending
                              ? null
                              : () => setState(() => _mentions = _mentions
                                  .where((item) => item.uid != profile.uid)
                                  .toList()),
                        ),
                    ],
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                child: Row(children: [
                  IconButton(
                    tooltip: copy.mentions,
                    onPressed: _sending || _mentions.length >= 20 ? null : _chooseMention,
                    icon: const Icon(Icons.person_add_alt_1_outlined),
                  ),
                  IconButton(
                    tooltip: copy.sendSticker,
                    onPressed: _sending ? null : _sendSticker,
                    icon: const Icon(Icons.emoji_emotions_outlined),
                  ),
                  Expanded(child: TextField(
                    controller: _controller,
                    maxLength: 500,
                    decoration: InputDecoration(hintText: copy.addComment, counterText: ''),
                  )),
                  IconButton(onPressed: _sending ? null : _send, icon: _sending
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.send)),
                ]),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
