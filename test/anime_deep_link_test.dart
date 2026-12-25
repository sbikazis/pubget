import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/app/app_route.dart';
import 'package:pubget/app/app_router.dart';

void main() {
  test('route parser maps /anime/{id} deep links', () async {
    final parser = AppRouteInformationParser();
    final route = await parser.parseRouteInformation(
      RouteInformation(uri: Uri.parse('/anime/52991?ref=share')),
    );
    expect(route, isA<ParameterizedRoute>());
    final parameterized = route as ParameterizedRoute;
    expect(parameterized.path, '/anime/details');
    expect(parameterized.parameters['animeId'], '52991');
    expect(parameterized.parameters['ref'], 'share');
  });

  test('route parser maps hub, genre, season, and browse paths', () async {
    final parser = AppRouteInformationParser();
    final hub = await parser.parseRouteInformation(
      RouteInformation(uri: Uri.parse('/anime')),
    );
    expect((hub as ParameterizedRoute).path, '/anime');

    final genre = await parser.parseRouteInformation(
      RouteInformation(uri: Uri.parse('/anime/genre?genreId=1&name=Action')),
    );
    expect((genre as ParameterizedRoute).path, '/anime/genre');
    expect(genre.parameters['genreId'], '1');

    final season = await parser.parseRouteInformation(
      RouteInformation(uri: Uri.parse('/anime/season?year=2026&season=winter')),
    );
    expect((season as ParameterizedRoute).path, '/anime/season');
  });

  test('route parser maps ratings, characters, and my-anime paths', () async {
    final parser = AppRouteInformationParser();
    final ratings = await parser.parseRouteInformation(
      RouteInformation(uri: Uri.parse('/anime/ratings')),
    );
    expect((ratings as ParameterizedRoute).path, '/anime/ratings');
    final characters = await parser.parseRouteInformation(
      RouteInformation(uri: Uri.parse('/anime/characters')),
    );
    expect((characters as ParameterizedRoute).path, '/anime/characters');
    final me = await parser.parseRouteInformation(
      RouteInformation(uri: Uri.parse('/anime/me?uid=alice')),
    );
    expect((me as ParameterizedRoute).path, '/anime/me');
    expect(me.parameters['uid'], 'alice');
  });

  test('anime hub subpaths resolve to registered page keys', () async {
    final parser = AppRouteInformationParser();

    Future<ParameterizedRoute> parse(String raw) async =>
        (await parser.parseRouteInformation(
              RouteInformation(uri: Uri.parse(raw)),
            ))
            as ParameterizedRoute;

    final character = await parse('/anime/character/c1');
    expect(character.path, '/anime/character');
    expect(character.parameters['characterId'], 'c1');

    final favorites = await parse('/anime/characters/favorites?uid=u1');
    expect(favorites.path, '/anime/characters/favorites');
    expect(favorites.parameters['uid'], 'u1');

    final pubgetRatings = await parse('/anime/ratings/pubget');
    expect(pubgetRatings.path, '/anime/ratings/pubget');

    final studio = await parse('/anime/studio?studioId=21&name=Kyoto');
    expect(studio.path, '/anime/studio');
    expect(studio.parameters['studioId'], '21');

    final updated = await parse('/anime/updated');
    expect(updated.path, '/anime/updated');
  });

  test('Kirari catalog reel links bypass the legacy edits resolver', () async {
    final parser = AppRouteInformationParser();
    final route = await parser.parseRouteInformation(
      RouteInformation(uri: Uri.parse('/kirari/reel/reel-42')),
    );
    expect(route, isA<ParameterizedRoute>());
    final reel = route as ParameterizedRoute;
    expect(reel.path, '/kirari/reel');
    expect(reel.parameters['reelId'], 'reel-42');
  });

  test('route parser preserves the full cast browser destination', () async {
    final parser = AppRouteInformationParser();
    final route = await parser.parseRouteInformation(
      RouteInformation(uri: Uri.parse('/anime/cast?animeId=52991')),
    );
    expect(route, isA<ParameterizedRoute>());
    final cast = route as ParameterizedRoute;
    expect(cast.path, '/anime/cast');
    expect(cast.parameters['animeId'], '52991');
  });


  test('Anime Hub destinations resolve only to their registered route keys', () {
    final cases = <String, String>{
      '/anime/browse?kind=trending': '/anime/browse',
      '/anime/genre?genreId=1&name=Action': '/anime/genre',
      '/anime/season?year=2026&season=winter': '/anime/season',
      '/anime/studio?studioId=21&name=Kyoto': '/anime/studio',
      '/anime/updated': '/anime/updated',
      '/anime/library': '/anime/library',
      '/anime/ratings': '/anime/ratings',
      '/anime/ratings/pubget': '/anime/ratings/pubget',
      '/anime/characters': '/anime/characters',
      '/anime/characters/favorites?uid=u1': '/anime/characters/favorites',
      '/anime/me?uid=u1': '/anime/me',
      '/anime/cast?animeId=52991': '/anime/cast',
      '/anime/52991': '/anime/details',
      '/anime/character/10': '/anime/character',
      '/kirari/reel/reel-42': '/kirari/reel',
    };

    for (final entry in cases.entries) {
      final route = AppRouter.routeFromString(entry.key);
      expect(route, isA<ParameterizedRoute>(), reason: entry.key);
      expect((route as ParameterizedRoute).path, entry.value, reason: entry.key);
    }
  });

  test('malformed Anime Hub entity links fail closed', () {
    for (final path in [
      '/anime/cast',
      '/anime/cast/extra?animeId=52991',
      '/anime/character',
      '/anime/character/10/extra',
      '/anime/characters/favorites/extra',
      '/anime/ratings/pubget/extra',
    ]) {
      final route = AppRouter.routeFromString(path);
      expect((route as ParameterizedRoute).path, '/unknown', reason: path);
    }
  });

  test(
    'pending anime deep link is restored after the guard allows it',
    () async {
      var authenticated = false;
      final delegate = AppRouterDelegate(
        homePage: const Text('Splash'),
        parameterizedPages: <String, ParameterizedPageBuilder>{
          '/anime/details': (parameters) =>
              Text('Anime ${parameters['animeId']}'),
          '/login': (_) => const Text('Login'),
        },
        initialRoute: const ParameterizedRoute(
          path: '/anime/details',
          parameters: {'animeId': '52991'},
        ),
        routeGuard: (path) {
          if (path == '/anime/details' && !authenticated) return '/login';
          return null;
        },
      );

      expect(
        (delegate.currentConfiguration as ParameterizedRoute).path,
        '/login',
      );
      authenticated = true;
      await delegate.setNewRoutePath(const ParameterizedRoute(path: '/login'));
      expect(
        (delegate.currentConfiguration as ParameterizedRoute).path,
        '/anime/details',
      );
      expect(
        (delegate.currentConfiguration as ParameterizedRoute)
            .parameters['animeId'],
        '52991',
      );
    },
  );

  testWidgets('invalid anime id still routes to the details page', (
    tester,
  ) async {
    final delegate = AppRouterDelegate(
      homePage: const Text('Splash'),
      parameterizedPages: <String, ParameterizedPageBuilder>{
        '/anime/details': (parameters) =>
            Text('id:${parameters['animeId'] ?? ''}'),
      },
      initialRoute: const ParameterizedRoute(
        path: '/anime/details',
        parameters: {'animeId': ''},
      ),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Router(
          routerDelegate: delegate,
          routeInformationParser: AppRouteInformationParser(),
        ),
      ),
    );
    expect(find.text('id:'), findsOneWidget);
  });
}
