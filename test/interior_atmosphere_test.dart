import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:pubget/core/widgets/pubget_atmosphere.dart';
import 'package:pubget/features/kirari/data/kirari_repository.dart';
import 'package:pubget/features/kirari/screens/kirari_analytics_page.dart';
import 'package:pubget/features/kirari/screens/kirari_saved_page.dart';

/// §1.3 — every interior screen shares one ambient surface so the app reads as
/// a single product, not a collection of unrelated pages.
class _FakeAtmosphereRepository extends Fake implements KirariRepository {
  @override
  Future<KirariAnalytics> getCreatorAnalytics({int limit = 5}) async {
    return KirariAnalytics.fromMap(<dynamic, dynamic>{
      'overview': <dynamic, dynamic>{
        'reelCount': 0,
        'impressions': 0,
        'views': 0,
        'completionRate': 0,
      },
      'scope': <dynamic, dynamic>{
        'reelCount': 0,
        'maxReels': 200,
        'truncated': false,
      },
      'items': const <dynamic>[],
      'topReels': const <dynamic>[],
      'trending': const <dynamic>[],
      'unavailableMetrics': const <dynamic>[],
      'generatedAt': 1,
    });
  }

  @override
  Future<KirariFeedPageResult> getSavedReels({
    int limit = 30,
    Map<String, dynamic>? cursor,
  }) async {
    return const KirariFeedPageResult(
      <KirariReel>[],
      hasMore: false,
    );
  }
}

Future<void> _pump(WidgetTester tester, Widget page) async {
  await tester.pumpWidget(
    Provider<KirariRepository>.value(
      value: _FakeAtmosphereRepository(),
      child: MaterialApp(home: page),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('kirari analytics renders inside the shared atmosphere', (
    tester,
  ) async {
    await _pump(tester, const KirariAnalyticsPage());

    expect(find.byType(PubgetAtmosphere), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('kirari saved renders inside the shared atmosphere', (
    tester,
  ) async {
    await _pump(tester, const KirariSavedPage());

    expect(find.byType(PubgetAtmosphere), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
