import 'pubget_links.dart';

/// A validated in-app destination from a stored notification or FCM payload.
///
/// Notification destinations are untrusted input: old documents, malformed
/// payloads and stale links must never be allowed to fall through to the
/// router's generic home fallback.
final class PubgetDeepLink {
  const PubgetDeepLink._({
    required this.path,
    this.legacyHighlightId,
    this.isLegacy = false,
  });

  final String path;
  final String? legacyHighlightId;
  final bool isLegacy;

  static const _legacyFeedSegments = <String>{'edits', 'reels'};
  static const _knownHost = 'pubget-aaf27.web.app';

  static const _staticPaths = <String>{
    '/home',
    '/anime',
    '/notifications',
    '/groups',
    '/friend-requests',
    '/store',
    '/edits',
    '/reels',
    '/events',
    '/achievements',
    '/search',
  };

  static const _queryEntityKeys = <String, String>{
    '/group': 'groupId',
    '/group-chat': 'groupId',
    '/group-requests': 'groupId',
    '/private-chat': 'chatId',
    '/profile': 'uid',
    '/store/item': 'itemId',
    '/anime/cast': 'animeId',
  };

  static const _typePaths = <String, Set<String>>{
    'group_message': {'/group-chat'},
    'group_chat': {'/group-chat'},
    'join_request': {'/group-requests'},
    'request_accepted': {'/group'},
    'request_rejected': {'/group'},
    'rank_promoted': {'/group'},
    'rank_demoted': {'/group'},
    'member_warning': {'/group'},
    'group_disbanded': {'/groups'},
    'private_message': {'/private-chat'},
    'friend_request': {'/friend-requests'},
    'friend_accepted': {'/profile'},
    'respect_received': {'/profile'},
    'kirari_published': {'/reel', '/kirari/reel'},
    'kirari_comment': {'/reel', '/kirari/reel'},
    'kirari_comment_reply': {'/reel', '/kirari/reel'},
    'kirari_like': {'/reel', '/kirari/reel'},
    'kirari_comment_like': {'/reel', '/kirari/reel'},
    'kirari_appeal_approved': {'/reel', '/kirari/reel'},
    'kirari_appeal_rejected': {'/reel', '/kirari/reel'},
    'kirari_mention': {'/reel', '/kirari/reel'},
    'kirari_moderation_update': {'/notifications'},
    'edit_published': {'/reel', '/edits'},
    'edit_failed': {'/reel', '/edits'},
    'edit_needs_review': {'/reel', '/edits'},
    'fan_work_liked': {'/fan-work'},
    'fan_work_commented': {'/fan-work'},
    'game_invite': {'/game', '/mafia'},
    'game_started': {'/game'},
    'game_completed': {'/game'},
    'achievement_unlocked': {'/achievements'},
    'event_starting': {'/event'},
    'event_ended': {'/event', '/events'},
    'event_result_available': {'/event', '/events'},
    'economy_reward': {'/store'},
    'economy_purchase': {'/store'},
  };

  /// Returns null for malformed, external, unsupported or type-mismatched links.
  ///
  /// [notificationType] is optional for backwards compatibility with legacy
  /// callers. When supplied, known notification types are constrained to their
  /// registered destination family.
  static PubgetDeepLink? parse(
    String raw, {
    String? notificationType,
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(
      trimmed.startsWith('/') ? 'https://local$trimmed' : trimmed,
    );
    if (uri == null || uri.hasFragment || uri.userInfo.isNotEmpty) return null;
    if (uri.hasScheme &&
        (uri.scheme != 'https' ||
            !{'local', _knownHost}.contains(uri.host.toLowerCase()))) {
      return null;
    }
    if (uri.hasAuthority &&
        !{'local', _knownHost}.contains(uri.host.toLowerCase())) {
      return null;
    }

    final segments = <String>[
      for (final segment in uri.pathSegments)
        if (segment.isNotEmpty) segment,
    ];
    if (segments.isEmpty) return null;

    String? path;
    String? legacyHighlight;
    var legacy = false;

    if (segments.length == 3 &&
        segments[0] == 'kirari' &&
        segments[1] == 'reel') {
      if (segments[2].trim().isEmpty) return null;
      path = '/kirari/reel/${Uri.encodeComponent(segments[2])}';
    } else if (segments.length == 3 &&
        segments[0] == 'anime' &&
        segments[1] == 'character') {
      if (segments[2].trim().isEmpty) return null;
      path = '/anime/character/${Uri.encodeComponent(segments[2])}';
    } else if (segments.length == 2 && segments.first == 'audio') {
      if (segments[1].trim().isEmpty) return null;
      path = '/audio/${Uri.encodeComponent(segments[1])}';
    } else if (segments.length == 2 && segments.first == 'hashtag') {
      if (segments[1].trim().isEmpty) return null;
      path = '/hashtag/${Uri.encodeComponent(segments[1])}';
    } else if (segments.length == 2 && segments.first == 'reel') {
      if (segments[1].trim().isEmpty) return null;
      path = PubgetLinks.reelPath(segments[1]);
    } else if (segments.length == 1 &&
        _legacyFeedSegments.contains(segments.first)) {
      final highlight = _singleValue(uri, 'highlight');
      if (highlight != null) {
        path = PubgetLinks.reelPath(highlight);
        legacyHighlight = highlight;
        legacy = true;
      } else if (uri.queryParameters.isEmpty) {
        path = '/${segments.first}';
      }
    } else if (segments.length == 2 && segments.first == 'fan-work') {
      if (segments[1].trim().isEmpty) return null;
      path = '/fan-work/${Uri.encodeComponent(segments[1])}';
    } else if (segments.length == 2 && segments.first == 'work') {
      if (segments[1].trim().isEmpty) return null;
      path = '/work/${Uri.encodeComponent(segments[1])}';
    } else if (segments.length == 2 && segments.first == 'event') {
      if (segments[1].trim().isEmpty) return null;
      path = PubgetLinks.eventPath(segments[1]);
    } else if (segments.length == 2 && segments.first == 'game') {
      if (segments[1].trim().isEmpty) return null;
      path = PubgetLinks.gamePath(segments[1]);
    } else if (segments.length == 2 && segments.first == 'mafia') {
      if (segments[1].trim().isEmpty) return null;
      path = PubgetLinks.mafiaPath(segments[1]);
    } else if (segments.length == 2 && segments.first == 'anime') {
      if (segments[1].trim().isEmpty) return null;
      path = PubgetLinks.animePath(segments[1]);
    } else if (segments.length == 2 && segments.first == 'profile') {
      if (segments[1].trim().isEmpty) return null;
      path = PubgetLinks.profilePath(segments[1]);
    } else if (segments.length == 2 &&
        (segments.first == 'group' || segments.first == 'g')) {
      if (segments[1].trim().isEmpty) return null;
      path = PubgetLinks.groupPath(segments[1]);
    } else if (segments.length == 2 && segments.first == 'store') {
      if (segments[1].trim().isEmpty || segments[1] == 'item') return null;
      path = PubgetLinks.storeItemPath(segments[1]);
    } else {
      final candidate = '/${segments.join('/')}';
      if (_staticPaths.contains(candidate)) {
        path = candidate;
      } else if (_queryEntityKeys.containsKey(candidate) &&
          _singleValue(uri, _queryEntityKeys[candidate]!) != null) {
        path = candidate;
      } else if (candidate == '/anime/cast' &&
          _singleValue(uri, 'animeId') != null) {
        path = candidate;
      } else if (candidate == '/store/item' &&
          _singleValue(uri, 'itemId') != null) {
        path = candidate;
      }
    }

    if (path == null || path.isEmpty) return null;
    final allowedPaths = _typePaths[notificationType];
    final routeFamily = _routeFamily(path);
    if (allowedPaths != null && !allowedPaths.contains(routeFamily)) return null;

    final query = uri.hasQuery && !legacy ? '?' : null;
    final normalized = '$path${query == null ? '' : query + uri.query}';
    return PubgetDeepLink._(
      path: normalized,
      legacyHighlightId: legacyHighlight,
      isLegacy: legacy,
    );
  }

  static String _routeFamily(String path) {
    final segments = Uri.parse(path).pathSegments;
    if (segments.isEmpty) return '/';
    if (segments.length >= 2 &&
        (segments.first == 'kirari' && segments[1] == 'reel')) {
      return '/kirari/reel';
    }
    if (segments.first == 'reel' ||
        segments.first == 'event' ||
        segments.first == 'game' ||
        segments.first == 'mafia' ||
        segments.first == 'fan-work' ||
        segments.first == 'work' ||
        segments.first == 'anime' ||
        segments.first == 'group' ||
        segments.first == 'profile' ||
        segments.first == 'store') {
      if (segments.first == 'anime' &&
          segments.length >= 2 &&
          segments[1] == 'character') {
        return '/anime/character';
      }
      return '/${segments.first}';
    }
    return '/${segments.join('/')}';
  }

  static String? _singleValue(Uri uri, String key) {
    final values = uri.queryParametersAll[key];
    if (values == null || values.length != 1) return null;
    final value = values.single.trim();
    return value.isEmpty ? null : value;
  }
}
