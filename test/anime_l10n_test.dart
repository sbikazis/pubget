import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/errors/failure.dart';
import 'package:pubget/features/anime/l10n/anime_copy.dart';
import 'package:pubget/features/anime/l10n/anime_failure_copy.dart';
import 'package:pubget/features/anime/models/anime_models.dart';
import 'package:pubget/features/anime/models/anime_rating_models.dart';
import 'package:pubget/features/anime/widgets/anime_widgets.dart';

void main() {
  test('maps catalog terms to Arabic and keeps original titles', () {
    final copy = AnimeCopy.forLocale(const Locale('ar'));
    expect(copy.status('Finished Airing'), 'مكتمل');
    expect(copy.typeLabel('TV'), 'تلفزيون');
    expect(copy.genre('Action'), 'أكشن');
    expect(copy.season(AnimeSeason.fall), 'خريف');
    expect(copy.voiceLanguage('Japanese'), 'اليابانية / Japanese');
    expect(copy.nothingFound, 'لا يوجد أنمي');
    expect(copy.ui('Frieren'), 'Frieren');
  });

  test('English locale keeps Jikan term spelling', () {
    final copy = AnimeCopy.forLocale(const Locale('en'));
    expect(copy.status('Finished Airing'), 'Finished Airing');
    expect(copy.typeLabel('TV'), 'TV');
    expect(copy.genre('Action'), 'Action');
    expect(copy.voiceLanguage('Japanese'), 'Japanese');
    expect(copy.nothingFound, AnimeStrings.nothingFound);
  });

  testWidgets('score badge stacks A over M when the app has ratings', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: AnimeScoreBadge(
            malScore: 7.2,
            community: AnimeCommunityStats(
              animeId: '1',
              averageScore: 8.8,
              ratingCount: 3,
            ),
          ),
        ),
      ),
    );
    expect(find.byKey(const Key('score-badge-app')), findsOneWidget);
    expect(find.byKey(const Key('score-badge-mal')), findsOneWidget);
    expect(find.text('A'), findsOneWidget);
    expect(find.text('M'), findsOneWidget);
    expect(find.text('8.8'), findsOneWidget);
    expect(find.text('7.2'), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(const Key('score-badge-app'))).dy,
      lessThan(tester.getTopLeft(find.byKey(const Key('score-badge-mal'))).dy),
    );
  });

  testWidgets('score badge shows only M when N is 0', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: AnimeScoreBadge(malScore: 7.2),
        ),
      ),
    );
    expect(find.byKey(const Key('score-badge-app')), findsNothing);
    expect(find.byKey(const Key('score-badge-mal')), findsOneWidget);
    expect(find.text('M'), findsOneWidget);
    expect(find.text('A'), findsNothing);
  });
  test('failure copy is localized for English and Arabic', () {
    final english = AnimeCopy.forLocale(const Locale('en'));
    final arabic = AnimeCopy.forLocale(const Locale('ar'));

    expect(english.checkConnection, isNotEmpty);
    expect(arabic.checkConnection, isNotEmpty);
    expect(arabic.checkConnection, isNot(english.checkConnection));
    expect(arabic.tooManyRequests, isNot(english.tooManyRequests));
    expect(arabic.serviceUnavailable, isNot(english.serviceUnavailable));

    expect(
      animeFailureMessage(arabic, const NetworkError('developer message')),
      arabic.checkConnection,
    );
    expect(
      animeFailureMessage(arabic, const RateLimitedError('developer message')),
      arabic.tooManyRequests,
    );
    expect(
      animeFailureMessage(arabic, const PermissionError('developer message')),
      arabic.signInToSaveList,
    );
  });

}
