import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/widgets/pubget_states.dart';
import '../../../core/l10n/app_strings.dart';
import '../../../core/widgets/pubget_bottom_sheet.dart';
import '../../kirari/data/kirari_repository.dart';

/// A licensed track chosen in [AudioPickerSheet].
final class PickedAudio {
  const PickedAudio({
    required this.audioId,
    required this.name,
    required this.displayName,
  });

  final String audioId;
  final String name;
  final String displayName;
}

/// Paginated view of the server's approved, reusable audio library.
class AudioPickerSheet extends StatefulWidget {
  const AudioPickerSheet({super.key});

  static Future<PickedAudio?> show(BuildContext context) {
    return PubgetBottomSheet.present<PickedAudio>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const AudioPickerSheet(),
    );
  }

  @override
  State<AudioPickerSheet> createState() => _AudioPickerSheetState();
}

class _AudioPickerSheetState extends State<AudioPickerSheet> {
  final List<KirariAudioTrack> _tracks = <KirariAudioTrack>[];
  String? _cursor;
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = false;
  String? _error;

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
        _tracks.clear();
      });
    } else {
      setState(() {
        _loadingMore = true;
        _error = null;
      });
    }
    try {
      final page = await context.read<KirariRepository>().getAudioLibraryPage(
        limit: 30,
        before: reset ? null : _cursor,
      );
      if (!mounted) return;
      setState(() {
        final known = _tracks.map((track) => track.id).toSet();
        _tracks.addAll(
          page.tracks.where((track) => track.id.isNotEmpty && !known.contains(track.id)),
        );
        _cursor = page.nextCursor;
        _hasMore = page.hasMore;
        _loading = false;
        _loadingMore = false;
        _error = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _error = 'Could not load the audio library. Please retry.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    return SafeArea(
      child: SizedBox(
        height: 520,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                strings.pick('Pick audio', 'اختيار صوت'),
                style: Theme.of(context).textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
            ),
            Expanded(
              child: _loading && _tracks.isEmpty
                  ? const PubgetPageLoading()
                  : _error != null && _tracks.isEmpty
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(_error!, textAlign: TextAlign.center),
                              const SizedBox(height: 12),
                              TextButton(
                                onPressed: () => _load(reset: true),
                                child: Text(strings.pick('Retry', 'إعادة المحاولة')),
                              ),
                            ],
                          ),
                        )
                      : _tracks.isEmpty
                          ? Center(
                              child: Text(
                                strings.pick(
                                  'No audio is available yet.',
                                  'لا توجد أصوات متاحة حاليًا.',
                                ),
                              ),
                            )
                          : ListView.separated(
                              itemCount: _tracks.length + (_hasMore || _error != null ? 1 : 0),
                              separatorBuilder: (_, _) => const Divider(height: 1),
                              itemBuilder: (context, index) {
                                if (index >= _tracks.length) {
                                  if (_error != null) {
                                    return TextButton(
                                      onPressed: _loadingMore
                                          ? null
                                          : () => _load(reset: false),
                                      child: Text(strings.pick(
                                        'Could not load more. Retry',
                                        'تعذر تحميل المزيد. أعد المحاولة',
                                      )),
                                    );
                                  }
                                  return TextButton(
                                    onPressed: _loadingMore
                                        ? null
                                        : () => _load(reset: false),
                                    child: _loadingMore
                                        ? const SizedBox(
                                            width: 18,
                                            height: 18,
                                            child: CircularProgressIndicator(strokeWidth: 2),
                                          )
                                        : Text(strings.pick('Load more audio', 'تحميل المزيد')),
                                  );
                                }
                                final track = _tracks[index];
                                final artist = track.artist.trim();
                                return ListTile(
                                  leading: const Icon(Icons.audiotrack_outlined),
                                  title: Text(track.title),
                                  subtitle: artist.isEmpty ? null : Text(artist),
                                  onTap: () => Navigator.of(context).pop(
                                    PickedAudio(
                                      audioId: track.id,
                                      name: track.title,
                                      displayName: artist.isEmpty
                                          ? track.title
                                          : '${track.title} — $artist',
                                    ),
                                  ),
                                );
                              },
                            ),
            ),
          ],
        ),
      ),
    );
  }
}
