import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/app_back_button.dart';
import '../../../app/app_router.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/app_image_loader.dart';
import '../../../core/widgets/pubget_states.dart';
import '../../edits/l10n/edit_copy.dart';
import '../../edits/models/edit_models.dart';
import '../../edits/repositories/edits_repository.dart';
import '../../edits/widgets/reel_metadata.dart';
import '../../kirari/data/kirari_repository.dart';
import '../../../core/links/pubget_links.dart';

/// Canonical hashtag surface for legacy Edits and paginated Kirari content.
class HashtagPage extends StatefulWidget {
  const HashtagPage({required this.tag, super.key});

  static const routePath = '/hashtag';

  final String tag;

  @override
  State<HashtagPage> createState() => _HashtagPageState();
}

class _HashtagPageState extends State<HashtagPage> {
  List<Edit> _reels = const <Edit>[];
  List<KirariReel> _kirariReels = const <KirariReel>[];
  Map<String, dynamic> _context = const <String, dynamic>{};
  Map<String, dynamic>? _cursor;
  var _loading = true;
  var _loadingMore = false;
  var _hasMore = false;
  String? _error;

  String get _normalizedTag =>
      widget.tag.trim().replaceFirst(RegExp(r'^#+'), '').toLowerCase();

  @override
  void initState() {
    super.initState();
    unawaited(_load(reset: true));
  }

  Future<void> _load({required bool reset}) async {
    if (!reset && (_loadingMore || !_hasMore)) return;
    if (reset) {
      setState(() {
        _loading = true;
        _error = null;
        _cursor = null;
        _kirariReels = const <KirariReel>[];
        _context = const <String, dynamic>{};
      });
    } else {
      setState(() { _loadingMore = true; _error = null; });
    }

    List<Edit> legacy = _reels;
    if (reset) {
      try {
        final result = await context.read<EditsRepository>()
            .getEditsByHashtag(_normalizedTag);
        legacy = result.valueOrNull ?? const <Edit>[];
      } catch (_) {
        legacy = const <Edit>[];
      }
    }
    if (!mounted) return;

    try {
      final kirari = await context.read<KirariRepository>().getHashtagFeed(
        hashtag: _normalizedTag,
        cursor: reset ? null : _cursor,
      );
      if (!mounted) return;
      setState(() {
        _reels = legacy;
        final known = _kirariReels.map((item) => item.id).toSet();
        _kirariReels = reset
            ? kirari.items
            : [..._kirariReels, ...kirari.items.where((item) => !known.contains(item.id))];
        _cursor = kirari.nextCursor;
        _hasMore = kirari.hasMore;
        _context = kirari.context;
        _loading = false;
        _loadingMore = false;
        _error = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _reels = legacy;
        _loading = false;
        _loadingMore = false;
        _error = 'Could not load Kirari hashtag videos. Please retry.';
      });
    }
  }

  List<Map<String, dynamic>> get _relatedHashtags {
    final raw = _context['relatedHashtags'];
    if (raw is! List) return const <Map<String, dynamic>>[];
    return raw.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final copy = EditCopy.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text('#$_normalizedTag'),
        leading: AppBackButton.maybeOf(context),
      ),
      body: _loading
          ? const PubgetPageLoading()
          : _error != null && _reels.isEmpty && _kirariReels.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error!, textAlign: TextAlign.center),
                      const SizedBox(height: AppSpacing.sm),
                      FilledButton.icon(
                        onPressed: () => _load(reset: true),
                        icon: const Icon(Icons.refresh),
                        label: const Text('Retry'),
                      ),
                    ],
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  children: <Widget>[
                    Text(
                      '#$_normalizedTag',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    ReelChip(
                      key: const Key('hashtag-usage'),
                      label: _context['complete'] == true
                          ? copy.usedInReels(
                              (_context['reelCount'] is num
                                  ? (_context['reelCount'] as num).toInt()
                                  : 0) + _reels.length,
                            )
                          : '${copy.usedInReels(
                              (_context['reelCount'] is num
                                  ? (_context['reelCount'] as num).toInt()
                                  : 0) + _reels.length,
                            )}+',
                      icon: Icons.tag,
                      highlighted: true,
                    ),
                    if (_relatedHashtags.isNotEmpty) ...<Widget>[
                      const SizedBox(height: AppSpacing.md),
                      Text('Related hashtags',
                          style: Theme.of(context).textTheme.titleMedium),
                      const SizedBox(height: AppSpacing.xs),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final tag in _relatedHashtags)
                            if (tag['id'] is String && (tag['id'] as String).isNotEmpty)
                              ActionChip(
                                label: Text('#${tag['label'] ?? tag['id']}'),
                                onPressed: () => AppNavigation.go(
                                  context,
                                  '/hashtag/${Uri.encodeComponent(tag['id'] as String)}',
                                ),
                              ),
                        ],
                      ),
                    ],
                    const SizedBox(height: AppSpacing.lg),
                    if (_reels.isEmpty && _kirariReels.isEmpty)
                      PubgetEmptyState(
                        title: copy.noHashtagReels,
                        message: copy.noHashtagReelsBody,
                        icon: Icons.tag,
                      )
                    else ...<Widget>[
                      if (_reels.isNotEmpty)
                        Wrap(
                          spacing: AppSpacing.sm,
                          runSpacing: AppSpacing.sm,
                          children: [
                            for (final reel in _reels)
                              ReelThumbnailTile(edit: reel),
                          ],
                        ),
                      if (_kirariReels.isNotEmpty) ...<Widget>[
                        const SizedBox(height: AppSpacing.lg),
                        Text('Kirari videos',
                            style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: AppSpacing.sm),
                        for (final reel in _kirariReels)
                          ListTile(
                            leading: reel.coverUrl.isEmpty
                                ? const Icon(Icons.movie)
                                : AppImageLoader(
                                    imageUrl: reel.coverUrl,
                                    width: 56,
                                    height: 76,
                                    fit: BoxFit.cover,
                                  ),
                            title: Text(
                              reel.caption.isEmpty ? 'Kirari video' : reel.caption,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text('@${reel.creatorUsername.isNotEmpty ? reel.creatorUsername : reel.creatorId}'),
                            onTap: () => AppNavigation.go(
                              context,
                              PubgetLinks.reelPath(reel.id),
                            ),
                          ),
                      ],
                    ],
                    if (_error != null) ...<Widget>[
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                        child: Text(_error!, textAlign: TextAlign.center),
                      ),
                      Center(
                        child: TextButton(
                          onPressed: () => _load(reset: true),
                          child: const Text('Retry'),
                        ),
                      ),
                    ],
                    if (_hasMore)
                      Center(
                        child: TextButton.icon(
                          onPressed: _loadingMore ? null : () => _load(reset: false),
                          icon: _loadingMore
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.expand_more),
                          label: Text(_loadingMore ? 'Loading…' : 'Load more'),
                        ),
                      ),
                  ],
                ),
    );
  }
}
