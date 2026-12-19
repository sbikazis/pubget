import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:pubget/core/media/legacy_media_resolver.dart';
import 'package:pubget/features/kirari/data/kirari_repository.dart';

class _RecordingClient extends http.BaseClient {
  _RecordingClient(this.body);

  final String body;
  http.BaseRequest? lastRequest;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    lastRequest = request;
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode(body)),
      200,
      headers: const <String, String>{'content-type': 'application/json'},
    );
  }
}

void main() {
  group('Kirari data contracts', () {
    test('reel mapping retains renditions and audio attribution', () {
      final reel = KirariReel.fromMap({
        'id': 'reel-1',
        'creatorId': 'creator-1',
        'caption': 'Anime edit',
        'playbackUrl': 'https://cdn.example/video-540.mp4',
        'coverUrl': 'https://cdn.example/cover.jpg',
        'durationSeconds': 42,
        'likesCount': 12,
        'commentsCount': 3,
        'audioId': 'audio-1',
        'audioAttribution': {
          'title': 'Original soundtrack',
          'artist': 'Artist',
          'license': 'CC-BY-4.0',
          'attribution': 'Credit Artist',
        },
        'renditions': {
          '360': {'path': 'kirari-processed/u/r/360.mp4'},
          '540': {'path': 'kirari-processed/u/r/540.mp4'},
          '720': {'path': 'kirari-processed/u/r/720.mp4'},
        },
      });

      expect(reel.id, 'reel-1');
      expect(reel.durationSeconds, 42);
      expect(reel.renditionPaths.keys, containsAll(['360', '540', '720']));
      expect(reel.audioAttribution['license'], 'CC-BY-4.0');
      expect(reel.audioId, 'audio-1');
    });

    test('audio mapping preserves license and attribution', () {
      final track = KirariAudioTrack.fromMap({
        'id': 'audio-1',
        'title': 'Original soundtrack',
        'artist': 'Artist',
        'license': 'CC-BY-4.0',
        'licenseUrl': 'https://creativecommons.org/licenses/by/4.0/',
        'sourceUrl': 'https://artist.example/source',
        'rightsHolder': 'Artist Studio',
        'sourceCreatorId': 'artist-1',
        'attribution': 'Credit Artist',
      }, 'https://cdn.example/audio.mp3');

      expect(track.id, 'audio-1');
      expect(track.license, 'CC-BY-4.0');
      expect(track.licenseUrl, 'https://creativecommons.org/licenses/by/4.0/');
      expect(track.sourceUrl, 'https://artist.example/source');
      expect(track.rightsHolder, 'Artist Studio');
      expect(track.sourceCreatorId, 'artist-1');
      expect(track.attribution, 'Credit Artist');
      expect(track.audioUrl, 'https://cdn.example/audio.mp3');
    });

    test('feed page retains pagination cursor and has-more state', () {
      final page = KirariFeedPageResult(
        const [],
        hasMore: true,
        nextCursor: const {'afterId': 'reel-8', 'afterScore': 77.5},
      );

      expect(page.hasMore, isTrue);
      expect(page.nextCursor?['afterId'], 'reel-8');
      expect(page.nextCursor?['afterScore'], 77.5);
    });

    test('guest public reads omit credentials and never request a token', () async {
      final client = _RecordingClient('{"items":[]}');
      final repository = FirebaseKirariRepository(
        legacyResolver: LegacyMediaResolver(
          call: (data) async => throw StateError('legacy resolver must not be used'),
        ),
        httpClient: client,
        workerUrl: 'https://worker.test',
        idTokenProvider: () async => throw StateError('guest must not request a token'),
      );

      final tracks = await repository.getAudioLibrary();
      expect(tracks, isEmpty);
      expect(client.lastRequest, isNotNull);
      expect(client.lastRequest!.headers.containsKey('Authorization'), isFalse);
      expect(client.lastRequest!.url.path, '/callables/getKirariAudioLibrary');
    });

    test('sticker comments send only the validated catalog key', () async {
      final client = _RecordingClient('{"ok":true}');
      final repository = FirebaseKirariRepository(
        legacyResolver: LegacyMediaResolver(
          call: (data) async => throw StateError('legacy resolver must not be used'),
        ),
        httpClient: client,
        workerUrl: 'https://worker.test',
        idTokenProvider: () async => 'token',
      );

      await repository.addComment(
        'reel-1',
        '',
        parentId: 'parent-1',
        stickerKey: 'reactions/heart',
      );

      final request = client.lastRequest!;
      expect(request.url.path, '/callables/addKirariComment');
      final bytes = await request.finalize().toList();
      final body = jsonDecode(utf8.decode(bytes.expand((chunk) => chunk).toList()))
          as Map<String, dynamic>;
      expect(body['stickerKey'], 'reactions/heart');
      expect(body['parentId'], 'parent-1');
      expect(body['text'], '');
    });

    test('owner reel mapping retains the moderation state and appeal eligibility', () {
      final reel = KirariReel.fromMap({
        'id': 'reel-1',
        'creatorId': 'creator-1',
        'state': 'restricted',
        'moderationStatus': 'restricted',
        'moderationReason': 'rights review',
        'appealEligible': true,
      });
      expect(reel.state, 'restricted');
      expect(reel.moderationReason, 'rights review');
      expect(reel.appealEligible, isTrue);
      expect(reel.copyWith().appealEligible, isTrue);
    });

    test('owner reel reads carry optional identity and keep restricted reels metadata-only', () async {
      final client = _RecordingClient(jsonEncode({
        'id': 'reel-1',
        'creatorId': 'owner',
        'state': 'restricted',
        'moderationStatus': 'restricted',
        'moderationReason': 'rights review',
        'appealEligible': true,
        'renditions': {'540': {'path': 'kirari/owner/reel-1/540.mp4'}},
      }));
      final repository = FirebaseKirariRepository(
        legacyResolver: LegacyMediaResolver(
          call: (data) async => throw StateError('legacy resolver must not be used'),
        ),
        httpClient: client,
        workerUrl: 'https://worker.test',
        idTokenProvider: () async => 'owner-token',
      );

      final reel = await repository.getReel('reel-1');

      expect(client.lastRequest!.headers['Authorization'], 'Bearer owner-token');
      expect(reel.state, 'restricted');
      expect(reel.appealEligible, isTrue);
      expect(reel.videoUrl, isEmpty);
      expect(reel.coverUrl, isEmpty);
    });

    test('anime-tagged public reads omit credentials and preserve entity filters', () async {
      final client = _RecordingClient('{"items":[]}');
      final repository = FirebaseKirariRepository(
        legacyResolver: LegacyMediaResolver(
          call: (data) async => throw StateError('legacy resolver must not be used'),
        ),
        httpClient: client,
        workerUrl: 'https://worker.test',
        idTokenProvider: () async => throw StateError('guest must not request a token'),
      );

      final reels = await repository.getReelsByEntity(
        entityType: 'anime',
        entityId: 'jikan:21',
      );
      expect(reels, isEmpty);
      expect(client.lastRequest!.url.path, '/callables/getKirariReelsByEntity');
      expect(client.lastRequest!.headers.containsKey('Authorization'), isFalse);
      final request = client.lastRequest! as http.Request;
      expect(jsonDecode(request.body), {
        'entityType': 'anime',
        'entityId': 'jikan:21',
        'limit': 12,
      });
    });

    test('private reads fail locally when no identity is available', () async {
      final client = _RecordingClient('{"items":[]}');
      final repository = FirebaseKirariRepository(
        legacyResolver: LegacyMediaResolver(
          call: (data) async => throw StateError('legacy resolver must not be used'),
        ),
        httpClient: client,
        workerUrl: 'https://worker.test',
        idTokenProvider: () async => null,
      );

      await expectLater(repository.getSavedReels(), throwsStateError);
      expect(client.lastRequest, isNull);
    });
  });
}
