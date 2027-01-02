import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';

import '../../../core/widgets/pubget_states.dart';
import '../../../app/app_back_button.dart';
import '../../../app/app_router.dart';
import '../../../core/links/pubget_links.dart';
import '../../../core/widgets/app_image_loader.dart';
import '../../authentication/providers/auth_provider.dart';
import '../data/kirari_repository.dart';
import '../data/kirari_playback_coordinator.dart';
import '../data/kirari_video_cache.dart';
import '../l10n/kirari_copy.dart';
import 'kirari_feed_page.dart';

class KirariReelDetailsPage extends StatefulWidget {
  const KirariReelDetailsPage({required this.reelId, super.key});
  final String reelId;

  @override
  State<KirariReelDetailsPage> createState() => _KirariReelDetailsPageState();
}

class _KirariReelDetailsPageState extends State<KirariReelDetailsPage>
    with WidgetsBindingObserver {
  final KirariVideoCache _videoCache = KirariVideoCache();
  int _loadGeneration = 0;
  bool _isForeground = true;
  bool _resumeAfterLifecycle = false;
  KirariReel? _reel;
  VideoPlayerController? _controller;
  bool _loading = true;
  String? _error;
  bool _likeBusy = false;
  bool _saveBusy = false;
  bool _appealBusy = false;
  Map<String, dynamic>? _appealStatus;

  Future<void> _toggleLike() async {
    final reel = _reel;
    if (reel == null || _likeBusy) return;
    final wasLiked = reel.viewerLiked;
    final nextCount = wasLiked
        ? (reel.likesCount > 0 ? reel.likesCount - 1 : 0)
        : reel.likesCount + 1;
    setState(() {
      _likeBusy = true;
      _reel = reel.copyWith(
        viewerLiked: !wasLiked,
        likesCount: nextCount,
      );
    });
    try {
      await context.read<KirariRepository>().action(
        reel.id,
        wasLiked ? 'unlike' : 'like',
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _reel = reel);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(KirariCopy.of(context).likeUpdateFailed)),
      );
    } finally {
      if (mounted) setState(() => _likeBusy = false);
    }
  }

  Future<void> _toggleSave() async {
    final reel = _reel;
    if (reel == null || _saveBusy) return;
    final wasSaved = reel.viewerSaved;
    setState(() {
      _saveBusy = true;
      _reel = reel.copyWith(viewerSaved: !wasSaved);
    });
    try {
      await context.read<KirariRepository>().action(
        reel.id,
        wasSaved ? 'unsave' : 'save',
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _reel = reel);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(KirariCopy.of(context).saveUpdateFailed)),
      );
    } finally {
      if (mounted) setState(() => _saveBusy = false);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final controller = _controller;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _isForeground = false;
      _resumeAfterLifecycle = _resumeAfterLifecycle ||
          controller?.value.isPlaying == true;
      if (controller?.value.isPlaying == true) unawaited(controller!.pause());
    } else if (state == AppLifecycleState.resumed) {
      _isForeground = true;
      if (_resumeAfterLifecycle && controller != null &&
          controller.value.isInitialized) {
        _resumeAfterLifecycle = false;
        KirariPlaybackCoordinator.claim(controller);
        unawaited(controller.play());
      }
    }
  }

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    VideoPlayerController? controller;
    try {
      final reel = await context.read<KirariRepository>().getReel(widget.reelId);
      if (reel.videoUrl.isNotEmpty) controller = await _createController(reel);
      if (!mounted || generation != _loadGeneration) {
        await controller?.dispose();
        return;
      }
      await controller?.setLooping(true);
      setState(() {
        _reel = reel;
        _controller = controller;
        _loading = false;
        _error = null;
      });
      if (_isForeground && controller != null) {
        KirariPlaybackCoordinator.claim(controller);
        await controller.play();
      }
      else _resumeAfterLifecycle = true;
    } catch (error) {
      if (controller != null) {
        KirariPlaybackCoordinator.release(controller);
        if (identical(_controller, controller)) _controller = null;
        await controller.dispose();
      }
      if (!mounted || generation != _loadGeneration) return;
      final copy = KirariCopy.of(context);
      final unavailable = error is FirebaseFunctionsException &&
          error.code == 'not-found';
      setState(() {
        _loading = false;
        _error = unavailable ? copy.reelUnavailable : copy.loadError;
      });
    }
  }

  Future<VideoPlayerController> _createController(KirariReel reel) async {
    Object? lastError;
    for (final quality in const <int>[540, 360, 720]) {
      VideoPlayerController? controller;
      try {
        final cached = await _videoCache.getCached(
          reelId: reel.id,
          quality: quality,
        );
        if (cached != null) {
          controller = VideoPlayerController.file(cached);
        } else {
          final url = await context.read<KirariRepository>().getPlaybackUrl(
            reel,
            quality: quality,
          );
          if (url.isEmpty) continue;
          controller = VideoPlayerController.networkUrl(Uri.parse(url));
        }
        await controller.initialize().timeout(const Duration(seconds: 20));
        return controller;
      } catch (error) {
        lastError = error;
        await controller?.dispose();
      }
    }
    throw StateError('Unable to initialize Kirari reel playback: $lastError');
  }

  Future<void> _loadAppealStatus() async {
    if (!mounted) return;
    setState(() => _appealBusy = true);
    try {
      final status = await context.read<KirariRepository>().getKirariAppealStatus(widget.reelId);
      if (mounted) setState(() => _appealStatus = status);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(KirariCopy.of(context).appealLoadError)),
        );
      }
    } finally {
      if (mounted) setState(() => _appealBusy = false);
    }
  }

  Future<void> _showAppealDialog() async {
    final copy = KirariCopy.of(context);
    final reasonController = TextEditingController();
    final evidenceController = TextEditingController();
    await _loadAppealStatus();
    if (!mounted) return;
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final status = _appealStatus;
        final statusText = status == null
            ? ''
            : status['status'] == 'pending'
                ? copy.appealPending
                : status['status'] == 'approved' || status['status'] == 'rejected'
                    ? copy.appealResolved
                    : copy.appealNone;
        return AlertDialog(
          title: Text(copy.appealTitle),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (statusText.isNotEmpty) ...[
                  Text(statusText),
                  if (status?['reviewNote'] is String &&
                      (status!['reviewNote'] as String).isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(status['reviewNote'] as String),
                    ),
                  const SizedBox(height: 12),
                ],
                TextField(
                  controller: reasonController,
                  maxLength: 1000,
                  maxLines: 4,
                  decoration: InputDecoration(
                    labelText: copy.appealReason,
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: evidenceController,
                  maxLength: 500,
                  decoration: InputDecoration(
                    labelText: copy.appealEvidence,
                    border: const OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(copy.cancel),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(copy.appealSubmit),
            ),
          ],
        );
      },
    );
    final reason = reasonController.text.trim();
    final evidence = evidenceController.text.trim();
    reasonController.dispose();
    evidenceController.dispose();
    if (result != true || !mounted || reason.isEmpty) return;
    setState(() => _appealBusy = true);
    try {
      await context.read<KirariRepository>().submitKirariAppeal(
        reelId: widget.reelId,
        reason: reason,
        evidenceUrl: evidence.isEmpty ? null : evidence,
      );
      await _loadAppealStatus();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(copy.appealPending)),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(copy.appealSubmitError)),
        );
      }
    } finally {
      if (mounted) setState(() => _appealBusy = false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _loadGeneration++;
    final controller = _controller;
    _controller = null;
    if (controller != null) {
      KirariPlaybackCoordinator.release(controller);
      unawaited(controller.dispose());
    }
    super.dispose();
  }

  /// Identity is optional for public reels. A missing provider means "guest",
  /// never a crash — the same rule the Worker uses for public reads.
  String _viewerId() {
    try {
      return context.read<AuthProvider>().currentUser?.id ?? '';
    } on Object {
      return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final copy = KirariCopy.of(context);
    final reel = _reel;
    final controller = _controller;
    // Ownership is decided by the server: `appealEligible` is only true for
    // the owner, so the UI must not require an AuthProvider just to render.
    final canAppeal = reel?.appealEligible == true;
    final appealStatus = _appealStatus?['status'] as String?;
    return Scaffold(
      appBar: AppBar(
        title: Text(copy.title),
        leading: AppBackButton.maybeOf(context),
        actions: [
          if (canAppeal)
            IconButton(
              tooltip: copy.appeal,
              icon: const Icon(Icons.gavel_outlined),
              onPressed: _appealBusy ? null : _showAppealDialog,
            ),
          IconButton(
            tooltip: 'Share',
            onPressed: reel == null ? null : () => PubgetLinks.share(
              context, url: PubgetLinks.reel(reel.id), title: 'Kirari video', type: 'kirari',
            ),
            icon: const Icon(Icons.ios_share),
          ),
        ],
      ),
      body: _loading
          ? const PubgetPageLoading()
          : reel == null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error ?? copy.loadError),
                      const SizedBox(height: 12),
                      FilledButton(onPressed: _load, child: Text(copy.retry)),
                    ],
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.only(bottom: 28),
                  children: [
                    AspectRatio(
                      aspectRatio: 9 / 16,
                      child: GestureDetector(
                        onTap: () {
                          if (controller == null) return;
                          setState(() {
                            if (controller.value.isPlaying) {
                              controller.pause();
                            } else {
                              controller.play();
                            }
                          });
                        },
                        child: ColoredBox(
                          color: Colors.black,
                          child: Stack(fit: StackFit.expand, children: [
                            if (reel.coverUrl.isNotEmpty)
                              AppImageLoader(imageUrl: reel.coverUrl, fit: BoxFit.cover),
                            if (controller?.value.isInitialized == true)
                              FittedBox(
                                fit: BoxFit.cover,
                                child: SizedBox(
                                  width: controller!.value.size.width,
                                  height: controller.value.size.height,
                                  child: VideoPlayer(controller),
                                ),
                              ),
                            if (controller == null || !controller.value.isPlaying)
                              Center(
                                child: controller == null && reel.videoUrl.isEmpty
                                    ? const Icon(Icons.block, color: Colors.white, size: 58)
                                    : const Icon(Icons.play_circle_fill, color: Colors.white, size: 58),
                              ),
                          ]),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          InkWell(
                            onTap: () => AppNavigation.go(context, PubgetLinks.profilePath(reel.creatorId)),
                            child: Row(children: [
                              CircleAvatar(
                                backgroundImage: reel.creatorAvatarUrl.isNotEmpty
                                    ? NetworkImage(reel.creatorAvatarUrl)
                                    : null,
                                child: reel.creatorAvatarUrl.isEmpty
                                    ? const Icon(Icons.person_outline)
                                    : null,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  '@${reel.creatorUsername.isNotEmpty ? reel.creatorUsername : reel.creatorId}',
                                  style: Theme.of(context).textTheme.titleMedium,
                                ),
                              ),
                            ]),
                          ),
                          if (reel.state.isNotEmpty) ...[
                            const SizedBox(height: 12),
                            Row(children: [
                              Icon(
                                reel.appealEligible
                                    ? Icons.report_problem_outlined
                                    : Icons.check_circle_outline,
                                size: 18,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '${copy.reelStateLabel}: ${copy.moderationLabel(reel.state)}',
                              ),
                            ]),
                            if (reel.moderationReason.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: Text(
                                  reel.moderationReason,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ),
                          ],
                          if (reel.caption.isNotEmpty) ...[
                            const SizedBox(height: 14),
                            Text(reel.caption, style: Theme.of(context).textTheme.bodyLarge),
                          ],
                          if (reel.mentionMetadata.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              children: [
                                for (final mention in reel.mentionMetadata)
                                  ActionChip(
                                    avatar: const Icon(Icons.alternate_email, size: 16),
                                    label: Text(mention['username'] as String? ?? KirariCopy.of(context).genericUser),
                                    onPressed: mention['id'] is String
                                        ? () => AppNavigation.go(context, PubgetLinks.profilePath(mention['id'] as String))
                                        : null,
                                  ),
                              ],
                            ),
                          ],
                          if (reel.animeTitles.isNotEmpty ||
                              reel.characterNames.isNotEmpty ||
                              reel.hashtags.isNotEmpty ||
                              reel.contentCategory != 'anime_edit') ...[
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                Chip(label: Text(KirariCopy.of(context).categoryLabel(reel.contentCategory))),
                                for (var animeIndex = 0; animeIndex < reel.animeTitles.length; animeIndex++)
                                  ActionChip(
                                    avatar: const Icon(Icons.movie_outlined, size: 16),
                                    label: Text(reel.animeTitles[animeIndex]),
                                    onPressed: animeIndex < reel.animeIds.length
                                        ? () => AppNavigation.go(
                                              context,
                                              PubgetLinks.animePath(reel.animeIds[animeIndex]),
                                            )
                                        : null,
                                  ),
                                for (var characterIndex = 0; characterIndex < reel.characterNames.length; characterIndex++)
                                  ActionChip(
                                    avatar: const Icon(Icons.person_outline, size: 16),
                                    label: Text(reel.characterNames[characterIndex]),
                                    onPressed: characterIndex < reel.characterIds.length
                                        ? () => AppNavigation.go(
                                              context,
                                              PubgetLinks.characterPath(reel.characterIds[characterIndex]),
                                            )
                                        : null,
                                  ),
                                for (final tag in reel.hashtags)
                                  ActionChip(
                                    avatar: const Icon(Icons.tag, size: 16),
                                    label: Text('#$tag'),
                                    onPressed: () => AppNavigation.go(
                                      context,
                                      PubgetLinks.hashtagTagPath(tag),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                          if (reel.audioId != null) ...[
                            const SizedBox(height: 12),
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.music_note),
                              title: Text(reel.audioAttribution['title'] as String? ?? KirariCopy.of(context).originalAudioTitle),
                              subtitle: Text([
                                reel.audioAttribution['artist'] as String? ?? '',
                                reel.audioAttribution['license'] as String? ?? '',
                                reel.audioAttribution['attribution'] as String? ?? '',
                              ].where((value) => value.isNotEmpty).join(' · ')),
                              onTap: () => AppNavigation.go(context, PubgetLinks.audioPath(reel.audioId!)),
                            ),
                          ],
                          if (canAppeal && appealStatus != null) ...[
                            const SizedBox(height: 12),
                            Text(
                              appealStatus == 'pending'
                                  ? copy.appealPending
                                  : appealStatus == 'approved' ||
                                          appealStatus == 'rejected'
                                      ? copy.appealResolved
                                      : copy.appealNone,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                          const SizedBox(height: 14),
                          Wrap(spacing: 8, children: [
                            OutlinedButton.icon(
                              onPressed: _likeBusy ? null : _toggleLike,
                              icon: Icon(
                                reel.viewerLiked ? Icons.favorite : Icons.favorite_border,
                                color: reel.viewerLiked ? Colors.red : null,
                              ),
                              label: Text('${reel.likesCount}'),
                            ),
                            OutlinedButton.icon(
                              onPressed: () => showModalBottomSheet<void>(
                                context: context, isScrollControlled: true,
                                builder: (_) => KirariCommentsSheet(
                                  reel: reel,
                                  repository: context.read<KirariRepository>(),
                                  currentUserId: _viewerId(),
                                ),
                              ),
                              icon: const Icon(Icons.mode_comment_outlined), label: Text('${reel.commentsCount}'),
                            ),
                            OutlinedButton.icon(
                              onPressed: _saveBusy ? null : _toggleSave,
                              icon: Icon(
                                reel.viewerSaved ? Icons.bookmark : Icons.bookmark_border,
                              ),
                              label: Text(reel.viewerSaved ? copy.saved : copy.save),
                            ),
                          ]),
                        ],
                      ),
                    ),
                  ],
                ),
    );
  }
}
