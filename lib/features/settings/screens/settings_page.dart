import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/app_back_button.dart';
import '../../../app/app_router.dart';
import '../../../core/l10n/app_strings.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../../authentication/providers/auth_provider.dart';
import '../../authentication/providers/onboarding_provider.dart';
import '../../notifications/widgets/notification_preferences_card.dart';
import '../../kirari/data/kirari_repository.dart';
import '../settings_provider.dart';
import '../widgets/language_picker.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({this.appVersion = '1.0.2+18', super.key});

  final String appVersion;

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    final auth = context.watch<AuthProvider>();
    final profile = context.watch<OnboardingProvider>().profile;
    final copy = AppStrings.of(context);
    return Scaffold(
      appBar: AppBar(
        leading: AppBackButton.maybeOf(context),
        title: Text(copy.settings)),
      body: ListView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        children: <Widget>[
          Text(copy.account, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: AppSpacing.sm),
          PubgetCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(copy.signedInAs),
                  subtitle: Text(
                    profile?.email ?? auth.currentUser?.email ?? '—',
                  ),
                ),
                PubgetTextButton(
                  onPressed: () => AppNavigation.go(context, '/profile/edit'),
                  semanticLabel: copy.openPrivacyAndProfile,
                  child: Text(copy.privacyAndProfile),
                ),
                PubgetTextButton(
                  onPressed: auth.currentUser == null ||
                          auth.currentUser!.email.trim().isEmpty
                      ? null
                      : () async {
                          await auth.sendPasswordResetEmail(
                            email: auth.currentUser!.email,
                          );
                          if (!context.mounted) return;
                          PubgetSnackbars.showInfo(
                            context,
                            AppStrings.of(context).passwordResetSent,
                          );
                        },
                  semanticLabel: copy.sendPasswordResetEmail,
                  child: Text(copy.sendPasswordReset),
                ),
                PubgetSecondaryButton(
                  onPressed: () => _signOut(context),
                  semanticLabel: copy.signOut,
                  child: Text(copy.signOut),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          Text(copy.language, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: AppSpacing.sm),
          const PubgetCard(child: SettingsLanguageRadios()),
          const SizedBox(height: AppSpacing.xl),
          const NotificationPreferencesCard(),
          const SizedBox(height: AppSpacing.xl),
          Text(copy.recommendations, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: AppSpacing.sm),
          PubgetCard(
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(copy.kirariResetTitle),
              subtitle: Text(copy.kirariResetDescription),
              trailing: IconButton(
                tooltip: copy.kirariResetAction,
                onPressed: auth.currentUser == null
                    ? null
                    : () => _resetKirariRecommendations(context, copy),
                icon: const Icon(Icons.restart_alt),
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          Text(copy.appearance, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: AppSpacing.sm),
          PubgetCard(
            child: Column(
              children: <Widget>[
                for (final mode in ThemeMode.values)
                  RadioListTile<ThemeMode>(
                    contentPadding: EdgeInsets.zero,
                    title: Text(_themeLabel(copy, mode)),
                    value: mode,
                    groupValue: settings.themeMode,
                    onChanged: (value) {
                      if (value != null) settings.setThemeMode(value);
                    },
                  ),
              ],
            ),
          ),
          if (settings.failure != null) ...[
            const SizedBox(height: AppSpacing.md),
            PubgetErrorState(
              message: settings.failure!,
              onRetry: settings.load,
            ),
          ],
          const SizedBox(height: AppSpacing.xl),
          Text(copy.help, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: AppSpacing.sm),
          PubgetCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                PubgetTextButton(
                  onPressed: () => AppNavigation.go(context, '/guide'),
                  semanticLabel: copy.openGuide,
                  child: Text(copy.guide),
                ),
                PubgetTextButton(
                  onPressed: () => AppNavigation.go(context, '/terms'),
                  semanticLabel: copy.openTerms,
                  child: Text(copy.terms),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          Text(copy.about, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: AppSpacing.sm),
          PubgetCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(copy.version),
                  subtitle: Text(appVersion),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static Future<void> _resetKirariRecommendations(
    BuildContext context,
    AppStrings copy,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(copy.kirariResetConfirmTitle),
        content: Text(copy.kirariResetConfirmBody),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(copy.kirariResetCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(copy.kirariResetAction),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    try {
      await context.read<KirariRepository>().resetRecommendationProfile();
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(copy.kirariResetSuccess)),
      );
    } catch (_) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(copy.kirariResetFailure)),
      );
    }
  }

  static String _themeLabel(AppStrings copy, ThemeMode mode) => switch (mode) {
    ThemeMode.system => copy.themeSystem,
    ThemeMode.light => copy.themeLight,
    ThemeMode.dark => copy.themeDark,
  };

  static Future<void> _signOut(BuildContext context) async {
    await context.read<AuthProvider>().signOut();
    if (!context.mounted) return;
    await AppNavigation.go(context, '/login');
  }
}
