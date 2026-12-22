import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';

/// Subtle interior atmosphere. Auth keeps its own richer treatment.
class PubgetAtmosphere extends StatelessWidget {
  const PubgetAtmosphere({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: isDark
              ? const <Color>[
                  AppColors.royalNight,
                  AppColors.darkBackground,
                  AppColors.royalEmber,
                ]
              : const <Color>[
                  AppColors.royalPurplePale,
                  AppColors.lightBackground,
                  AppColors.lightSurfaceMuted,
                ],
        ),
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          // A fixed, direction-aware ambient glow in the top-start corner adds
          // handcrafted depth without any animation, so widget tests and
          // `pumpAndSettle` stay deterministic.
          gradient: RadialGradient(
            center: AlignmentDirectional.topStart,
            radius: 0.95,
            colors: <Color>[
              (isDark ? AppColors.royalPurple : AppColors.royalPurpleLight)
                  .withValues(alpha: isDark ? 0.22 : 0.14),
              Colors.transparent,
            ],
          ),
        ),
        child: child,
      ),
    );
  }
}

class PubgetSectionHeader extends StatelessWidget {
  const PubgetSectionHeader({
    required this.title,
    this.subtitle,
    this.actionLabel,
    this.onAction,
    this.icon,
    super.key,
  });

  final String title;
  final String? subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.md,
        AppSpacing.sm,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            width: 3,
            height: subtitle == null ? 18 : 36,
            margin: const EdgeInsetsDirectional.only(
              end: AppSpacing.sm,
              top: 2,
            ),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: <Color>[AppColors.goldLight, AppColors.goldDark],
              ),
              borderRadius: BorderRadius.circular(99),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    if (icon != null) ...[
                      Icon(icon, size: 18, color: AppColors.gold),
                      const SizedBox(width: AppSpacing.xs),
                    ],
                    Flexible(
                      child: Text(title, style: theme.textTheme.titleLarge),
                    ),
                  ],
                ),
                if (subtitle != null && subtitle!.isNotEmpty)
                  Text(subtitle!, style: theme.textTheme.bodySmall),
              ],
            ),
          ),
          if (actionLabel != null && onAction != null)
            TextButton(onPressed: onAction, child: Text(actionLabel!)),
        ],
      ),
    );
  }
}
