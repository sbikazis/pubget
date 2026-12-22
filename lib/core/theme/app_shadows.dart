import 'package:flutter/material.dart';

import 'app_colors.dart';

abstract final class AppShadows {
  static const lightCard = <BoxShadow>[
    BoxShadow(
      color: AppColors.lightShadow,
      blurRadius: 18,
      offset: Offset(0, 8),
    ),
  ];

  static const darkCard = <BoxShadow>[
    BoxShadow(
      color: AppColors.darkShadow,
      blurRadius: 20,
      offset: Offset(0, 8),
    ),
  ];

  static List<BoxShadow> focus(Color color) => <BoxShadow>[
    BoxShadow(
      color: color.withValues(alpha: 0.22),
      blurRadius: 0,
      spreadRadius: 3,
    ),
  ];

  static List<BoxShadow> goldGlow(Brightness brightness) => <BoxShadow>[
    BoxShadow(
      color: AppColors.gold.withValues(
        alpha: brightness == Brightness.dark ? 0.22 : 0.16,
      ),
      blurRadius: 18,
      offset: const Offset(0, 8),
    ),
  ];

  /// Two-layer ambient + key shadow gives elevated surfaces real depth
  /// without the muddy single-blur look (§1.3 Elevation).
  static List<BoxShadow> elevated(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    return <BoxShadow>[
      BoxShadow(
        color: (isDark ? AppColors.darkShadow : AppColors.lightShadow)
            .withValues(alpha: isDark ? 0.5 : 1),
        blurRadius: 28,
        spreadRadius: -4,
        offset: const Offset(0, 12),
      ),
      BoxShadow(
        color: (isDark ? AppColors.darkShadow : AppColors.lightShadow)
            .withValues(alpha: isDark ? 0.35 : 0.7),
        blurRadius: 8,
        offset: const Offset(0, 2),
      ),
    ];
  }
}
