import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';

import '../../../core/widgets/pubget_atmosphere.dart';
import '../../../core/widgets/pubget_states.dart';
import '../../../app/app_back_button.dart';
import '../../../core/widgets/app_image_loader.dart';
import '../data/kirari_repository.dart';
import '../l10n/kirari_copy.dart';

class KirariModerationPage extends StatefulWidget {
  const KirariModerationPage({super.key});

  @override
  State<KirariModerationPage> createState() => _KirariModerationPageState();
}

class _KirariModerationPageState extends State<KirariModerationPage> {
  late Future<List<Map<String, dynamic>>> _future;
  String? _busyId;

  @override
  void initState() {
    super.initState();
    _future = context.read<KirariRepository>().getModerationQueue();
  }

  void _reload() {
    setState(() => _future = context.read<KirariRepository>().getModerationQueue());
  }

  Future<void> _review(Map<String, dynamic> item, String decision) async {
    final id = item['id'] as String? ?? '';
    if (id.isEmpty) return;
    setState(() => _busyId = id);
    try {
      await context.read<KirariRepository>().reviewContent(
        reelId: item['reelId'] as String? ?? '',
        commentId: item['commentId'] as String?,
        decision: decision,
      );
      if (!mounted) return;
      final copy = KirariCopy.of(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(decision == 'approved' ? copy.moderationApproved : copy.moderationRejected)),
      );
      _reload();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(KirariCopy.of(context).moderationReviewFailed)),
        );
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final copy = KirariCopy.of(context);
    return Scaffold(
      appBar: AppBar(
        leading: AppBackButton.maybeOf(context),
        title: Text(copy.moderationTitle),
        actions: [IconButton(onPressed: _reload, icon: const Icon(Icons.refresh))],
      ),
      body: PubgetAtmosphere(
        child: FutureBuilder<List<Map<String, dynamic>>>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const PubgetPageLoading();
          }
          if (snapshot.hasError) {
            return PubgetErrorState(
              message: copy.moderationAccessDenied,
              onRetry: _reload,
              retryLabel: copy.retry,
            );
          }
          final items = snapshot.data ?? const <Map<String, dynamic>>[];
          if (items.isEmpty) {
            return PubgetEmptyState(
              icon: Icons.gavel_outlined,
              title: copy.moderationTitle,
              message: copy.moderationEmpty,
            );
          }
          return RefreshIndicator(
            onRefresh: () async => _reload(),
            child: ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(height: 16),
              itemBuilder: (context, index) {
                final item = items[index];
                final id = item['id'] as String? ?? '';
                final isComment = item['contentType'] == 'comment';
                return Card(
                  clipBehavior: Clip.antiAlias,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(isComment ? copy.reportedComment : copy.reportedVideo,
                          style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 6),
                        Text('${copy.reasonLabel}: ${item['reason'] as String? ?? copy.communityReport}'),
                        if (isComment) ...[
                          const SizedBox(height: 10),
                          Text(item['content'] as String? ?? ''),
                        ] else ...[
                          if (item['videoPreviewUrl'] is String)
                            _ModerationVideoPreview(url: item['videoPreviewUrl'] as String)
                          else if (item['coverPreviewUrl'] is String)
                            AppImageLoader(imageUrl: item['coverPreviewUrl'] as String,
                              fit: BoxFit.cover, errorWidget: const SizedBox.shrink()),
                          const SizedBox(height: 10),
                          Text(item['content'] as String? ?? ''),
                          Text('${copy.creatorLabel}: ${item['creatorId'] as String? ?? copy.unknown}'),
                        ],
                        const SizedBox(height: 14),
                        Row(children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: _busyId == id ? null : () => _review(item, 'rejected'),
                              child: Text(copy.reject),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: FilledButton(
                              onPressed: _busyId == id ? null : () => _review(item, 'approved'),
                              child: _busyId == id
                                  ? const SizedBox(width: 18, height: 18,
                                      child: CircularProgressIndicator(strokeWidth: 2))
                                  : Text(copy.approve),
                            ),
                          ),
                        ]),
                      ],
                    ),
                  ),
                );
              },
            ),
          );
        },
        ),
      ),
    );
  }
}

class _ModerationVideoPreview extends StatefulWidget {
  const _ModerationVideoPreview({required this.url});
  final String url;

  @override
  State<_ModerationVideoPreview> createState() => _ModerationVideoPreviewState();
}

class _ModerationVideoPreviewState extends State<_ModerationVideoPreview> {
  late final VideoPlayerController _controller;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _controller = VideoPlayerController.networkUrl(Uri.parse(widget.url))
      ..initialize().then((_) {
        if (mounted) setState(() {});
      }).catchError((_) {
        if (mounted) setState(() => _failed = true);
      });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return Center(child: Text(KirariCopy.of(context).moderationPreviewUnavailable));
    }
    if (!_controller.value.isInitialized) {
      return const AspectRatio(
        aspectRatio: 9 / 16,
        child: PubgetPageLoading(),
      );
    }
    return AspectRatio(
      aspectRatio: _controller.value.aspectRatio,
      child: Stack(alignment: Alignment.center, children: [
        VideoPlayer(_controller),
        IconButton.filledTonal(
          onPressed: () => setState(() {
            _controller.value.isPlaying ? _controller.pause() : _controller.play();
          }),
          icon: Icon(_controller.value.isPlaying ? Icons.pause : Icons.play_arrow),
        ),
      ]),
    );
  }
}
