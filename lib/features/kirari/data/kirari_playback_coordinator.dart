import 'dart:async';

import 'package:video_player/video_player.dart';

/// Keeps Kirari playback exclusive across feed and reel-detail routes.
class KirariPlaybackCoordinator {
  KirariPlaybackCoordinator._();

  static final List<VideoPlayerController> _stack =
      <VideoPlayerController>[];

  static void claim(VideoPlayerController controller) {
    _stack.remove(controller);
    final previous = _stack.isEmpty ? null : _stack.last;
    if (previous != null && !identical(previous, controller) &&
        previous.value.isPlaying) {
      unawaited(previous.pause());
    }
    _stack.add(controller);
  }

  static void release(
    VideoPlayerController controller, {
    bool resumePrevious = true,
  }) {
    final wasActive = _stack.isNotEmpty && identical(_stack.last, controller);
    _stack.remove(controller);
    if (!wasActive || !resumePrevious || _stack.isEmpty) return;
    final previous = _stack.last;
    if (previous.value.isInitialized && !previous.value.isPlaying) {
      unawaited(previous.play());
    }
  }
}
