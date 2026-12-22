import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/theme/app_colors.dart';
import 'package:pubget/core/theme/app_radius.dart';
import 'package:pubget/core/theme/app_shadows.dart';
import 'package:pubget/core/theme/app_theme.dart';
import 'package:pubget/core/widgets/pubget_atmosphere.dart';
import 'package:pubget/core/widgets/pubget_card.dart';
import 'package:pubget/core/widgets/pubget_states.dart';

/// §1.3 — a single, deliberate visual language shared by every surface.
void main() {
  for (final theme in <ThemeData>[AppTheme.light, AppTheme.dark]) {
    final label = theme.brightness == Brightness.dark ? 'dark' : 'light';

    test('$label theme defines a coherent component vocabulary', () {
      expect(theme.cardTheme.shape, isA<RoundedRectangleBorder>());
      expect(theme.dialogTheme.shape, isA<RoundedRectangleBorder>());
      expect(theme.floatingActionButtonTheme.backgroundColor, AppColors.gold);
      expect(theme.tabBarTheme.indicatorColor, AppColors.gold);
      expect(theme.progressIndicatorTheme.color, AppColors.gold);
      expect(theme.appBarTheme.elevation, 0);
      expect(theme.appBarTheme.shape, isA<Border>());
      expect(theme.navigationBarTheme.height, 72);
      expect(theme.useMaterial3, isTrue);
    });
  }

  test('elevated shadows use a two-layer ambient + key stack', () {
    for (final brightness in <Brightness>[Brightness.light, Brightness.dark]) {
      final shadows = AppShadows.elevated(brightness);
      expect(shadows, hasLength(2));
      expect(shadows[0].blurRadius, greaterThan(shadows[1].blurRadius));
    }
  });

  testWidgets('atmosphere renders a directional glow in RTL and LTR', (
    tester,
  ) async {
    for (final direction in <TextDirection>[
      TextDirection.rtl,
      TextDirection.ltr,
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: Directionality(
            textDirection: direction,
            child: const Scaffold(
              body: PubgetAtmosphere(child: Center(child: Text('content'))),
            ),
          ),
        ),
      );
      expect(find.text('content'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('cards and state emblems render without overflow', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(420, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        home: const Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: <Widget>[
                PubgetCard(
                  highlighted: true,
                  child: SizedBox(height: 80, child: Text('highlighted')),
                ),
                PubgetEmptyState(title: 'Nothing here'),
              ],
            ),
          ),
        ),
      ),
    );

    expect(find.text('highlighted'), findsOneWidget);
    expect(find.text('Nothing here'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(AppRadius.lg, 16);
  });
}
