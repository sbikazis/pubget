import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';

import '../../../app/app_back_button.dart';
import '../../../core/widgets/app_image_loader.dart';
import '../../../core/widgets/pubget_states.dart';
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

  Future<void> _reload() async {
    final next = context.read<KirariRepository>().getModerationQueue();
    setState(() => _future = next);
    await next;
  }

  Future<String?> _appealReviewNote(KirariCopy copy) async {
    final controller = TextEditingController();
    final note = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(copy.moderationReviewAppeal),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 1000,
          maxLines: 4,
          textDirection: Directionality.of(dialogContext),
          decoration: InputDecoration(
            labelText: copy.moderationReviewNote,
            border: const OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(copy.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text.trim()),
            child: Text(copy.moderationSubmitDecision),
          ),
        ],
      ),
    );
    controller.dispose();
    return note;
  }

  Future<void> _review(
    Map<String, dynamic> item,
    String decision,
    KirariCopy copy,
  ) async {
    final id = item['id'] as String? ?? '';
    if (id.isEmpty || _busyId != null) return;
    String? note;
    if (item['contentType'] == 'appeal') {
      note = await _appealReviewNote(copy);
      if (note == null || !mounted) return;
    }
    setState(() => _busyId = id);
    try {
      final repository = context.read<KirariRepository>();
      switch (item['contentType']) {
        case 'audio':
          await repository.reviewAudioTrack(
            audioId: item['audioId'] as String? ?? '',
            decision: decision,
          );
          break;
        case 'appeal':
          await repository.resolveKirariAppeal(
            appealId: item['appealId'] as String? ?? id,
            decision: decision,
            note: note,
          );
          break;
        default:
          await repository.reviewContent(
            reelId: item['reelId'] as String? ?? '',
            commentId: item['commentId'] as String?,
            decision: decision,
          );
          break;
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            decision == 'approved'
                ? copy.moderationApproved
                : decision == 'restricted'
                    ? copy.moderationRestricted
                    : copy.moderationRejected,
          ),
        ),
      );
      await _reload();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(copy.moderationReviewFailed)),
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
        actions: [
          IconButton(
            tooltip: copy.analyticsRefresh,
            onPressed: _busyId == null ? () => _reload() : null,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: FutureBuilder<List<Map<String, dynamic>>>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const PubgetPageLoading();
          }
          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      copy.moderationAccessRequired,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                    TextButton(
                      onPressed: _reload,
                      child: Text(copy.retry),
                    ),
                  ],
                ),
              ),
            );
          }
          final items = snapshot.data ?? const <Map<String, dynamic>>[];
          if (items.isEmpty) {
            return Center(
              child: Text(
                copy.moderationQueueEmpty,
                textAlign: TextAlign.center,
              ),
            );
          }
          return RefreshIndicator(
            onRefresh: _reload,
            child: ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(height: 16),
              itemBuilder: (context, index) {
                final item = items[index];
                final id = item['id'] as String? ?? '';
                final type = item['contentType'];
                final isComment = type == 'comment';
                final isAudio = type == 'audio';
                final isAppeal = type == 'appeal';
                final title = isAppeal
                    ? copy.moderationAppeal
                    : isComment
                        ? copy.moderationReportedComment
                        : isAudio
                            ? copy.moderationReportedAudio
                            : copy.moderationReportedVideo;
                final reason = item['reason'] as String? ?? '';
                final content = item['content'] as String? ?? '';
                final busy = _busyId == id;
                return Card(
                  clipBehavior: Clip.antiAlias,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 6),
                        if (reason.isNotEmpty)
                          Text('${copy.moderationReason}: $reason'),
                        if (isAppeal) ...[
                          const SizedBox(height: 6),
                          Text('${copy.moderationCreator}: ${item['creatorId'] as String? ?? copy.unknown}'),
                          if (item['evidenceUrl'] is String) ...[
                            const SizedBox(height: 6),
                            SelectableText(
                              '${copy.moderationEvidence}: ${item['evidenceUrl']}',
                              textDirection: Directionality.of(context),
                            ),
                          ],
                        ],
                        if (!isComment && !isAudio && item['videoPreviewUrl'] is String)
                          _ModerationVideoPreview(url: item['videoPreviewUrl'] as String)
                        else if (!isComment && !isAudio && item['coverPreviewUrl'] is String)
                          AppImageLoader(
                            imageUrl: item['coverPreviewUrl'] as String,
                            fit: BoxFit.cover,
                            errorWidget: const SizedBox.shrink(),
                          ),
                        if (content.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Text(content, textDirection: Directionality.of(context)),
                        ],
                        if (isAudio) ...[
                          const SizedBox(height: 6),
                          Text('${copy.moderationArtist}: ${item['artist'] as String? ?? copy.unknown}'),
                          Text('${copy.moderationLicense}: ${item['license'] as String? ?? copy.notProvided}'),
                          Text('${copy.moderationAttribution}: ${item['attribution'] as String? ?? copy.notProvided}'),
                          if (item['rightsHolder'] is String &&
                              (item['rightsHolder'] as String).isNotEmpty)
                            Text('${copy.moderationRightsHolder}: ${item['rightsHolder']}'),
                        ],
                        if (!isComment && !isAudio && !isAppeal)
                          Text('${copy.moderationCreator}: ${item['creatorId'] as String? ?? copy.unknown}'),
                        const SizedBox(height: 14),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton(
                              onPressed: _busyId == null
                                  ? () => _review(item, 'rejected', copy)
                                  : null,
                              child: Text(copy.moderationReject),
                            ),
                            if (!isAppeal)
                              OutlinedButton(
                                onPressed: _busyId == null
                                    ? () => _review(item, 'restricted', copy)
                                    : null,
                                child: Text(copy.moderationRestrict),
                              ),
                            FilledButton(
                              onPressed: _busyId == null
                                  ? () => _review(item, 'approved', copy)
                                  : null,
                              child: busy
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    )
                                  : Text(copy.moderationApprove),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          );
        },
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
    final copy = KirariCopy.of(context);
    if (_failed) return Center(child: Text(copy.moderationPreviewUnavailable));
    if (!_controller.value.isInitialized) {
      return const AspectRatio(
        aspectRatio: 9 / 16,
        child: PubgetPageLoading(),
      );
    }
    return AspectRatio(
      aspectRatio: _controller.value.aspectRatio,
      child: Stack(
        alignment: Alignment.center,
        children: [
          VideoPlayer(_controller),
          IconButton.filledTonal(
            onPressed: () => setState(() {
              _controller.value.isPlaying ? _controller.pause() : _controller.play();
            }),
            icon: Icon(_controller.value.isPlaying ? Icons.pause : Icons.play_arrow),
          ),
        ],
      ),
    );
  }
}
