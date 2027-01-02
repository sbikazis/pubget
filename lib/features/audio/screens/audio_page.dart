import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/app_back_button.dart';
import '../../../app/app_router.dart';
import '../../../core/links/pubget_links.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/app_image_loader.dart';
import '../../../core/widgets/pubget_avatar.dart';
import '../../../core/widgets/pubget_states.dart';
import '../../edits/l10n/edit_copy.dart';
import '../../edits/models/edit_models.dart';
import '../../edits/repositories/edits_repository.dart';
import '../../edits/widgets/reel_metadata.dart';
import '../../kirari/data/kirari_repository.dart';
import '../../kirari/l10n/kirari_copy.dart';
import '../../social/models/public_profile.dart';
import '../../social/repositories/profile_repository.dart';

/// Canonical `/audio/:audioId` surface.
///
/// Audio pages resolve approved Kirari audio documents and combine their
/// ownership/usage metadata with the published Reels that reference the id.
class AudioPage extends StatefulWidget {
  const AudioPage({required this.audioId, super.key});

  static const routePath = '/audio';

  final String audioId;

  @override
  State<AudioPage> createState() => _AudioPageState();
}

class _AudioPageState extends State<AudioPage> {
  List<Edit> _reels = const <Edit>[];
  List<KirariReel> _kirariReels = const <KirariReel>[];
  PublicProfile? _creator;
  Edit? _originalReel;
  KirariAudioTrack? _audioTrack;
  var _loading = true;
  String? _error;
  var _kirariLoadFailed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<KirariAudioTrack?> _loadAudioTrack() async {
    try {
      return await context.read<KirariRepository>().getAudioTrack(widget.audioId);
    } on HttpException catch (error) {
      // A legacy Edits audio ID may have no Kirari catalog document. Other
      // failures remain visible instead of being mistaken for an empty track.
      if (error.message.contains('(404)')) return null;
      rethrow;
    }
  }

  Future<void> _load() async {
    if (mounted) setState(() { _loading = true; _error = null; });
    try {
      var kirariLoadFailed = false;
      final kirariReelsFuture = context
          .read<KirariRepository>()
          .getReelsByAudio(widget.audioId)
          .catchError((Object _) {
        kirariLoadFailed = true;
        return <KirariReel>[];
      });
      final audioTrackFuture = _loadAudioTrack().catchError((Object _) {
        kirariLoadFailed = true;
        return null;
      });
      final results = await Future.wait([
        context.read<EditsRepository>().getEditsByAudio(widget.audioId),
        kirariReelsFuture,
        audioTrackFuture,
      ]);
      final result = results[0] as dynamic;
      final kirariReels = results[1] as List<KirariReel>;
      final audioTrack = results[2] as KirariAudioTrack?;
      if (!mounted) return;
      final reels = result.valueOrNull ?? const <Edit>[];
      if (result.failureOrNull != null &&
          kirariLoadFailed && kirariReels.isEmpty && audioTrack == null) {
        throw StateError('Audio content could not be loaded from either source.');
      }
      final original = _oldest(reels);
      PublicProfile? creator;
      final creatorId = audioTrack?.creatorId ?? original?.displayCreatorId;
      if (creatorId != null) {
        try {
          final profiles = context.read<ProfileRepository>();
          creator = (await profiles.getPublicProfile(creatorId)).valueOrNull;
        } catch (_) {
          // Creator profile is supplemental; the canonical audio record remains visible.
        }
      }
      if (!mounted) return;
      setState(() {
        _reels = reels;
        _kirariReels = kirariReels;
        _originalReel = original;
        _audioTrack = audioTrack;
        _creator = creator;
        _kirariLoadFailed = kirariLoadFailed;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load this audio track. Please retry.';
      });
    }
  }

  Future<void> _reportAudio() async {
    final reason = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        final controller = TextEditingController();
        return AlertDialog(
          title: const Text('Report audio'),
          content: TextField(
            controller: controller,
            maxLength: 200,
            decoration: const InputDecoration(hintText: 'Describe the rights or content issue'),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, controller.text.trim()),
              child: const Text('Submit report'),
            ),
          ],
        );
      },
    );
    if (reason == null || reason.isEmpty || !mounted) return;
    try {
      await context.read<KirariRepository>().reportAudioTrack(widget.audioId, reason: reason);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Audio report submitted.')),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not submit the audio report. Please retry.')),
        );
      }
    }
  }

  Edit? _oldest(List<Edit> reels) {
    Edit? oldest;
    for (final reel in reels) {
      final stamp = reel.publishedAt ?? reel.createdAt;
      final oldestStamp = oldest?.publishedAt ?? oldest?.createdAt;
      if (oldest == null ||
          (stamp != null &&
              (oldestStamp == null || stamp.isBefore(oldestStamp)))) {
        oldest = reel;
      }
    }
    return oldest;
  }

  @override
  Widget build(BuildContext context) {
    final copy = EditCopy.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(copy.audio),
        leading: AppBackButton.maybeOf(context),
      ),
      body: _loading
          ? const PubgetPageLoading()
          : _error != null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error!, textAlign: TextAlign.center),
                      const SizedBox(height: AppSpacing.sm),
                      FilledButton.icon(
                        onPressed: _load,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Retry'),
                      ),
                    ],
                  ),
                )
              : ListView(
              padding: const EdgeInsets.all(AppSpacing.md),
              children: <Widget>[
                _header(copy),
                if (_kirariLoadFailed) ...<Widget>[
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    copy.audioPartialLoadError,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                const SizedBox(height: AppSpacing.lg),
                if (_reels.isEmpty && _kirariReels.isEmpty)
                  PubgetEmptyState(
                    title: copy.noAudioReels,
                    message: copy.noAudioReelsBody,
                    icon: Icons.music_off_outlined,
                  )
                else ...<Widget>[
                  Text(
                    copy.relatedReels,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Wrap(
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.sm,
                    children: <Widget>[
                      for (final reel in _reels) ReelThumbnailTile(edit: reel),
                      for (final reel in _kirariReels)
                        InkWell(
                          key: ValueKey('kirari-audio-${reel.id}'),
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => AppNavigation.go(
                            context,
                            PubgetLinks.reelPath(reel.id),
                          ),
                          child: SizedBox(
                            width: 112,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(12),
                                  child: AspectRatio(
                                    aspectRatio: 9 / 16,
                                    child: reel.coverUrl.isEmpty
                                        ? const ColoredBox(
                                            color: Colors.black12,
                                            child: Icon(Icons.movie_outlined),
                                          )
                                        : AppImageLoader(
                                            imageUrl: reel.coverUrl,
                                            fit: BoxFit.cover,
                                            errorWidget: const ColoredBox(
                                              color: Colors.black12,
                                              child: Icon(Icons.movie_outlined),
                                            ),
                                          ),
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  reel.caption.isEmpty ? KirariCopy.of(context).title : reel.caption,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ],
            ),
    );
  }

  Widget _header(EditCopy copy) {
    final creatorName = _creator?.primaryName(fallback: '') ?? _audioTrack?.artist ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            const Icon(Icons.music_note, size: 28),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                _audioTrack?.title ?? copy.originalAudio,
                style: Theme.of(context).textTheme.headlineSmall,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        ReelChip(
          key: const Key('audio-usage'),
          label: copy.usedInReels((_audioTrack?.usageCount ?? 0) > 0
              ? _audioTrack!.usageCount
              : _reels.length + _kirariReels.length),
          icon: Icons.movie_outlined,
          highlighted: true,
        ),
        if (_audioTrack != null) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          OutlinedButton.icon(
            key: const Key('report-kirari-audio'),
            onPressed: _reportAudio,
            icon: const Icon(Icons.flag_outlined),
            label: const Text('Report audio'),
          ),
          const SizedBox(height: AppSpacing.sm),
          FilledButton.icon(
          key: const Key('use-kirari-audio'),
          onPressed: () => AppNavigation.go(
            context,
            '/reels/upload?audioId=${Uri.encodeComponent(widget.audioId)}',
          ),
          icon: const Icon(Icons.music_note),
          label: Text(copy.useAudio),
          ),
        ],
        if (_kirariReels.isNotEmpty) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          Builder(builder: (context) {
            final attribution = _kirariReels.first.audioAttribution;
            final title = _audioTrack?.title ?? attribution['title'] as String? ?? '';
            final artist = _audioTrack?.artist ?? attribution['artist'] as String? ?? '';
            final license = _audioTrack?.license ?? attribution['license'] as String? ?? '';
            final credit = _audioTrack?.attribution ?? attribution['attribution'] as String? ?? '';
            final sourceCreatorId = _audioTrack?.creatorId ?? attribution['sourceCreatorId'] as String?;
            return ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.verified_outlined),
              title: Text(title.isEmpty ? KirariCopy.of(context).originalAudio : title),
              subtitle: Text([artist, license, credit].where((value) => value.isNotEmpty).join(' · ')),
              onTap: sourceCreatorId == null
                  ? null
                  : () => AppNavigation.go(context, PubgetLinks.profilePath(sourceCreatorId)),
            );
          }),
        ],
        if (_originalReel != null) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          InkWell(
            key: const Key('audio-source-creator'),
            borderRadius: BorderRadius.circular(16),
            onTap: () => AppNavigation.go(
              context,
              PubgetLinks.profilePath(_originalReel!.displayCreatorId),
            ),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.xs),
              child: Row(
                children: <Widget>[
                  PubgetAvatar(
                    imageUrl: _creator?.avatarUrl,
                    name: creatorName,
                    size: PubgetAvatarSize.medium,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          creatorName.isEmpty
                              ? copy.creatorFallback
                              : creatorName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        Text(
                          copy.audioSource,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  const Icon(Icons.chevron_right),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: ReelChip(
              key: const Key('audio-original-reel'),
              label: copy.openOriginalReel,
              icon: Icons.play_circle_outline,
              onTap: () => AppNavigation.go(
                context,
                PubgetLinks.reelPath(_originalReel!.id),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
