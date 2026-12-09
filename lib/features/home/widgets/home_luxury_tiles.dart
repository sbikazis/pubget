import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../../../app/app_router.dart';
import '../../../core/l10n/app_strings.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../../edits/models/edit_models.dart';
import '../../groups/models/group_models.dart';
import '../../social/models/public_profile.dart';

enum HomeGroupFinish { gold, silver, rising }

/// Home images never show the raw broken-image glyph or a spinning indicator.
/// Both fallbacks stay inside the purple/gold identity and respect the theme.
Widget _groupImage(BuildContext context, String? reference, IconData icon) {
  final scheme = Theme.of(context).colorScheme;
  final fallback = ColoredBox(
    color: scheme.surfaceContainerHighest,
    child: Center(child: Icon(icon, color: scheme.onSurfaceVariant)),
  );
  final placeholder = ColoredBox(
    color: scheme.surfaceContainerHighest,
    child: const SizedBox.expand(),
  );
  if (reference == null || reference.isEmpty) return fallback;
  return ClipRRect(
    borderRadius: BorderRadius.circular(AppRadius.md),
    child: AppImageLoader(
      imageUrl: reference,
      fit: BoxFit.cover,
      memCacheWidth: 420,
      placeholder: placeholder,
      errorWidget: fallback,
    ),
  );
}

class HomeSquareGroupCard extends StatelessWidget {
  const HomeSquareGroupCard({
    required this.group,
    required this.finish,
    super.key,
  });

  final Group group;
  final HomeGroupFinish finish;

  @override
  Widget build(BuildContext context) {
    final copy = AppStrings.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final image = _groupImage(context, group.imageUrl, Icons.groups_outlined);
    final title = Text(
      group.name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.titleSmall?.copyWith(
        fontWeight: FontWeight.w800,
        color: scheme.onSurface,
      ),
    );
    final meta = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          copy.membersCount(group.membersCount),
          maxLines: 1,
          style: theme.textTheme.labelSmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        Text(
          copy.groupTypeLabel(group.type.name),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelSmall?.copyWith(
            fontWeight: FontWeight.w700,
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );

    return SizedBox(
      width: 168,
      child: Semantics(
        button: true,
        label: '${group.name}, ${copy.membersCount(group.membersCount)}',
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () =>
                AppNavigation.go(context, '/group?groupId=${group.id}'),
            borderRadius: BorderRadius.circular(AppRadius.lg),
            child: Ink(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppRadius.lg),
                color: scheme.surface,
                gradient: switch (finish) {
                  HomeGroupFinish.gold => LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: <Color>[scheme.secondaryContainer, scheme.surface],
                  ),
                  HomeGroupFinish.rising => LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: <Color>[scheme.primaryContainer, scheme.surface],
                  ),
                  HomeGroupFinish.silver => null,
                },
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: scheme.shadow.withValues(alpha: 0.18),
                    blurRadius: 12,
                    offset: const Offset(0, 5),
                  ),
                ],
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: switch (finish) {
                // Promoted: hero image with a pinned sponsor badge.
                HomeGroupFinish.gold => Padding(
                  padding: const EdgeInsets.all(8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Expanded(
                        child: Stack(
                          fit: StackFit.expand,
                          children: <Widget>[
                            image,
                            Align(
                              alignment: AlignmentDirectional.topStart,
                              child: Icon(
                                Icons.workspace_premium_outlined,
                                color: scheme.secondary,
                                size: 20,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                      title,
                      meta,
                    ],
                  ),
                ),
                // Recommended: compact horizontal identity card.
                HomeGroupFinish.silver => Padding(
                  padding: const EdgeInsets.all(10),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: <Widget>[
                      ClipRRect(
                        borderRadius: BorderRadius.circular(AppRadius.md),
                        child: SizedBox(width: 62, height: 62, child: image),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            title,
                            const SizedBox(height: 4),
                            meta,
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                // Rising: ranked card with a trend marker instead of a sponsor.
                HomeGroupFinish.rising => Padding(
                  padding: const EdgeInsets.all(8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Expanded(
                        child: Stack(
                          fit: StackFit.expand,
                          children: <Widget>[
                            image,
                            Align(
                              alignment: AlignmentDirectional.topStart,
                              child: Icon(
                                Icons.trending_up,
                                color: scheme.primary,
                                size: 20,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                      title,
                      meta,
                    ],
                  ),
                ),
              },
            ),
          ),
        ),
      ),
    );
  }
}

class HomePersonCard extends StatelessWidget {
  const HomePersonCard({required this.person, super.key});

  final PublicProfile person;

  @override
  Widget build(BuildContext context) {
    final copy = AppStrings.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final name = person.primaryName(fallback: copy.pubgetUser);
    final handle = person.distinctHandle;
    return SizedBox(
      width: 156,
      child: Semantics(
        button: true,
        label: '$name, ${copy.fansCount(person.fansCount)}',
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () =>
                AppNavigation.go(context, '/profile?uid=${person.uid}'),
            borderRadius: BorderRadius.circular(AppRadius.lg),
            child: Ink(
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppRadius.lg),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: <Color>[
                    scheme.secondaryContainer,
                    scheme.primaryContainer,
                  ],
                ),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: Column(
                children: <Widget>[
                  PubgetAvatar(
                    imageUrl: person.avatarUrl,
                    name: name,
                    size: PubgetAvatarSize.medium,
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: scheme.onSurface,
                    ),
                  ),
                  if (handle != null)
                    Text(
                      handle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  Text(
                    copy.fansCount(person.fansCount),
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class HomeEditPreviewCard extends StatefulWidget {
  const HomeEditPreviewCard({required this.edit, super.key});

  final Edit edit;

  @override
  State<HomeEditPreviewCard> createState() => _HomeEditPreviewCardState();
}

class _HomeEditPreviewCardState extends State<HomeEditPreviewCard> {
  VideoPlayerController? _player;
  var _ready = false;

  @override
  void initState() {
    super.initState();
    final url = widget.edit.videoUrl.trim();
    if (url.isEmpty) return;
    final controller = VideoPlayerController.networkUrl(Uri.parse(url));
    _player = controller;
    controller.setVolume(0);
    controller.setLooping(false);
    controller
        .initialize()
        .then((_) {
          if (!mounted) return;
          setState(() => _ready = true);
          controller.play();
          controller.addListener(_clipFirstSecond);
        })
        .catchError((_) {
          if (mounted) setState(() => _ready = false);
        });
  }

  void _clipFirstSecond() {
    final player = _player;
    if (player == null || !player.value.isInitialized) return;
    if (player.value.position >= const Duration(seconds: 1)) {
      player.pause();
      player.seekTo(Duration.zero);
      player.play();
    }
  }

  @override
  void dispose() {
    _player?.removeListener(_clipFirstSecond);
    _player?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final edit = widget.edit;
    final title = edit.caption.trim().isNotEmpty
        ? edit.caption
        : edit.animeTag.trim().isNotEmpty
        ? edit.animeTag
        : AppStrings.of(context).sectionEdits;
    return SizedBox(
      width: 168,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => AppNavigation.go(context, '/edits'),
          borderRadius: BorderRadius.circular(AppRadius.lg),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.lg),
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                if (_ready && _player != null)
                  FittedBox(
                    fit: BoxFit.cover,
                    child: SizedBox(
                      width: _player!.value.size.width,
                      height: _player!.value.size.height,
                      child: VideoPlayer(_player!),
                    ),
                  )
                else if (edit.thumbnailUrl.isNotEmpty)
                  AppImageLoader(
                    imageUrl: edit.thumbnailUrl,
                    fit: BoxFit.cover,
                    memCacheWidth: 480,
                  )
                else
                  ColoredBox(
                    color: Theme.of(
                      context,
                    ).colorScheme.surfaceContainerHighest,
                    child: const Icon(Icons.movie_filter_outlined),
                  ),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: <Color>[Colors.transparent, Color(0xCC140C22)],
                    ),
                  ),
                ),
                Positioned(
                  left: 10,
                  right: 10,
                  bottom: 10,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelLarge?.copyWith(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: <Widget>[
                          const Icon(
                            Icons.favorite,
                            size: 14,
                            color: Color(0xFFFF8A9B),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '${edit.likesCount}',
                            style: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(color: Colors.white),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class HomeHorizontalStrip extends StatelessWidget {
  const HomeHorizontalStrip({
    required this.height,
    required this.itemCount,
    required this.itemBuilder,
    super.key,
  });

  final double height;
  final int itemCount;
  final NullableIndexedWidgetBuilder itemBuilder;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        scrollDirection: Axis.horizontal,
        itemCount: itemCount,
        separatorBuilder: (_, _) => const SizedBox(width: AppSpacing.sm),
        itemBuilder: itemBuilder,
      ),
    );
  }
}
