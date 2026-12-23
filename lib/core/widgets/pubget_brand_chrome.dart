import 'package:flutter/material.dart';

import '../branding/pubget_logo.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import 'pubget_tooltip.dart';
import '../../core/theme/app_radius.dart';

/// Settings control: user-supplied Japanese emblem.
class PubgetLuxurySettingsButton extends StatelessWidget {
  const PubgetLuxurySettingsButton({
    required this.tooltip,
    required this.onPressed,
    this.size = 46,
    super.key,
  });

  final String tooltip;
  final VoidCallback onPressed;
  final double size;

  @override
  Widget build(BuildContext context) {
    return PubgetTooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        child: InkWell(
          key: const Key('home-settings'),
          onTap: onPressed,
          customBorder: const CircleBorder(),
          child: Ink(
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: AppColors.goldSheen.withValues(alpha: 0.78),
              ),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: AppColors.royalPurple.withValues(alpha: 0.35),
                  blurRadius: 8,
                ),
              ],
            ),
            child: ClipOval(
              child: Image.asset(
                PubgetLogo.settingsAsset,
                width: size,
                height: size,
                fit: BoxFit.cover,
                filterQuality: FilterQuality.high,
                errorBuilder: (_, _, _) => const ColoredBox(
                  color: AppColors.royalDusk,
                  child: Icon(
                    Icons.settings_outlined,
                    color: AppColors.goldPale,
                    size: 22,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Search control. Required in the Home top bar by Master Spec §4.1.
class PubgetLuxurySearchButton extends StatelessWidget {
  const PubgetLuxurySearchButton({
    required this.tooltip,
    required this.onPressed,
    this.size = 42,
    super.key,
  });

  final String tooltip;
  final VoidCallback onPressed;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PubgetTooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        child: InkWell(
          key: const Key('home-search'),
          onTap: onPressed,
          customBorder: const CircleBorder(),
          child: Ink(
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: scheme.surfaceContainerHighest,
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: Icon(
              Icons.search_rounded,
              size: size * 0.5,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

/// Dragon Store control. Required in the Home top bar by Master Spec §4.1 and
/// distinct from the coin chip, which only shows a balance.
class PubgetLuxuryStoreButton extends StatelessWidget {
  const PubgetLuxuryStoreButton({
    required this.tooltip,
    required this.onPressed,
    this.size = 42,
    super.key,
  });

  final String tooltip;
  final VoidCallback onPressed;
  final double size;

  @override
  Widget build(BuildContext context) {
    return PubgetTooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        child: InkWell(
          key: const Key('home-store'),
          onTap: onPressed,
          customBorder: const CircleBorder(),
          child: Ink(
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: <Color>[
                  AppColors.goldLight,
                  AppColors.gold,
                  AppColors.goldDark,
                ],
              ),
              border: Border.all(color: const Color(0xFFFFF6C8)),
            ),
            child: Icon(
              Icons.storefront_rounded,
              size: size * 0.5,
              color: AppColors.royalNight,
            ),
          ),
        ),
      ),
    );
  }
}

/// Notifications control.
///
/// Master Spec §4.1 calls for a unified icon set across the top bar plus
/// "الإشعارات + دائرة حمراء بعداد" — a red circle **with a count**. The
/// previous gold-gradient bell with an uncounted 8px dot satisfied neither:
/// it was a second gold-filled button competing with the Dragon Store for the
/// same attention, and a user with 40 unread saw the same dot as a user with
/// one. The bell now matches the search control, and the red counter carries
/// the emphasis the spec assigns it.
class PubgetLuxuryNotifyButton extends StatelessWidget {
  const PubgetLuxuryNotifyButton({
    required this.tooltip,
    required this.onPressed,
    this.badge = 0,
    this.size = 42,
    super.key,
  });

  final String tooltip;
  final VoidCallback onPressed;
  final int badge;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final glyph = size * 0.52;
    return PubgetTooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        child: InkWell(
          key: const Key('home-notifications'),
          onTap: onPressed,
          customBorder: const CircleBorder(),
          child: Ink(
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: scheme.surfaceContainerHighest,
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: Stack(
              alignment: Alignment.center,
              clipBehavior: Clip.none,
              children: <Widget>[
                CustomPaint(
                  size: Size(glyph, glyph),
                  painter: _LuxuryBellPainter(color: scheme.onSurfaceVariant),
                ),
                if (badge > 0)
                  PositionedDirectional(
                    top: 1,
                    end: 1,
                    child: Container(
                      constraints: const BoxConstraints(
                        minWidth: 16,
                        minHeight: 16,
                      ),
                      padding: EdgeInsetsDirectional.only(
                        start: badge > 9 ? 4 : 5,
                        end: badge > 9 ? 4 : 5,
                      ),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: const Color(0xFFB42318),
                        borderRadius: BorderRadius.circular(99),
                        border: Border.all(color: const Color(0xFF1A1028)),
                      ),
                      child: Text(
                        badge > 99 ? '99+' : '$badge',
                        textHeightBehavior: const TextHeightBehavior(
                          applyHeightToFirstAscent: false,
                          applyHeightToLastDescent: false,
                        ),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 9,
                          height: 1,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Japanese-inspired currency mark: dragon + katana with a gloss streak.
/// Use this everywhere a coin amount is shown.
class PubgetCoinIcon extends StatelessWidget {
  const PubgetCoinIcon({this.size = 22, super.key});

  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: Image.asset(
        PubgetLogo.coinAsset,
        width: size,
        height: size,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.high,
        errorBuilder: (_, _, _) => CustomPaint(
          size: Size(size, size),
          painter: const PubgetCoinPainter(),
        ),
      ),
    );
  }
}

class PubgetCoinAmount extends StatelessWidget {
  const PubgetCoinAmount({
    required this.amount,
    this.size = 18,
    this.color,
    super.key,
  });

  final int amount;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        PubgetCoinIcon(size: size),
        SizedBox(width: size * 0.28),
        Text(
          '$amount',
          style: Theme.of(context).textTheme.titleSmall?.copyWith(
            color: color ?? AppColors.goldPale,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.3,
          ),
        ),
      ],
    );
  }
}

/// Japanese-style coin plate: gold disc, dragon arc, katana.
class PubgetKatanaCoinChip extends StatelessWidget {
  const PubgetKatanaCoinChip({
    required this.balance,
    required this.tooltip,
    required this.onPressed,
    this.compact = false,
    super.key,
  });

  final int balance;
  final String tooltip;
  final VoidCallback onPressed;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const Key('home-coins'),
          onTap: onPressed,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: Ink(
            padding: EdgeInsetsDirectional.only(
              start: compact ? 3 : 4,
              end: compact ? AppSpacing.sm : AppSpacing.md,
              top: compact ? 3 : 4,
              bottom: compact ? 3 : 4,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.pill),
              gradient: const LinearGradient(
                colors: <Color>[
                  Color(0xFF3A2460),
                  Color(0xFF1A1028),
                ],
              ),
              border: Border.all(color: AppColors.goldSheen.withValues(alpha: 0.7)),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: AppColors.gold.withValues(alpha: 0.28),
                  blurRadius: 8,
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                PubgetCoinIcon(size: compact ? 22 : 34),
                SizedBox(width: compact ? 6 : AppSpacing.sm),
                Text(
                  '$balance',
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    color: AppColors.goldPale,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.4,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _LuxuryBellPainter extends CustomPainter {
  const _LuxuryBellPainter({required this.color});

  /// Stroke tint taken from the theme so the bell follows dark and light mode
  /// instead of carrying the dark-brown stroke it needed on a gold fill.
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final ink = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    final w = size.width;
    final h = size.height;
    final bell = Path()
      ..moveTo(w * 0.32, h * 0.38)
      ..quadraticBezierTo(w * 0.32, h * 0.16, w * 0.50, h * 0.14)
      ..quadraticBezierTo(w * 0.68, h * 0.16, w * 0.68, h * 0.38)
      ..quadraticBezierTo(w * 0.78, h * 0.62, w * 0.84, h * 0.72)
      ..lineTo(w * 0.16, h * 0.72)
      ..quadraticBezierTo(w * 0.22, h * 0.62, w * 0.32, h * 0.38)
      ..close();
    canvas.drawPath(bell, ink);
    canvas.drawArc(
      Rect.fromCenter(
        center: Offset(w * 0.50, h * 0.72),
        width: w * 0.42,
        height: h * 0.22,
      ),
      0.15,
      2.84,
      false,
      ink,
    );
    canvas.drawCircle(Offset(w * 0.50, h * 0.88), 1.15, ink);
    canvas.drawLine(
      Offset(w * 0.50, h * 0.10),
      Offset(w * 0.50, h * 0.16),
      ink,
    );
  }

  @override
  bool shouldRepaint(covariant _LuxuryBellPainter oldDelegate) =>
      oldDelegate.color != color;
}

class PubgetCoinPainter extends CustomPainter {
  const PubgetCoinPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.shortestSide / 2;
    final disc = Paint()
      ..shader = const RadialGradient(
        colors: <Color>[
          Color(0xFFFFF8D0),
          Color(0xFFFFF3B0),
          AppColors.goldLight,
          AppColors.gold,
          AppColors.goldDark,
        ],
        stops: <double>[0, 0.22, 0.48, 0.78, 1],
      ).createShader(Offset.zero & size);
    canvas.drawCircle(center, radius, disc);
    canvas.drawCircle(
      center,
      radius * 0.88,
      Paint()
        ..color = const Color(0xFF5A3A08)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9,
    );

    final dragon = Paint()
      ..color = AppColors.royalPurpleDark
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.35
      ..strokeCap = StrokeCap.round;
    final body = Path()
      ..moveTo(size.width * 0.22, size.height * 0.70)
      ..cubicTo(
        size.width * 0.06,
        size.height * 0.42,
        size.width * 0.28,
        size.height * 0.10,
        size.width * 0.52,
        size.height * 0.22,
      )
      ..cubicTo(
        size.width * 0.78,
        size.height * 0.34,
        size.width * 0.70,
        size.height * 0.62,
        size.width * 0.78,
        size.height * 0.52,
      );
    canvas.drawPath(body, dragon);
    canvas.drawCircle(
      Offset(size.width * 0.80, size.height * 0.48),
      1.5,
      Paint()..color = AppColors.royalPurpleDark,
    );
    canvas.drawLine(
      Offset(size.width * 0.78, size.height * 0.44),
      Offset(size.width * 0.86, size.height * 0.38),
      dragon,
    );

    final blade = Paint()
      ..shader = const LinearGradient(
        colors: <Color>[Color(0xFFF8F3E4), Color(0xFF8A6A20)],
      ).createShader(Offset.zero & size)
      ..strokeWidth = 1.45
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(size.width * 0.18, size.height * 0.78),
      Offset(size.width * 0.84, size.height * 0.30),
      blade,
    );
    canvas.drawLine(
      Offset(size.width * 0.20, size.height * 0.74),
      Offset(size.width * 0.28, size.height * 0.82),
      Paint()
        ..color = AppColors.royalPurple
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round,
    );

    final gloss = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: <Color>[
          Colors.white.withValues(alpha: 0.72),
          Colors.white.withValues(alpha: 0.0),
        ],
      ).createShader(Offset.zero & size)
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    canvas.drawLine(
      Offset(size.width * 0.22, size.height * 0.24),
      Offset(size.width * 0.62, size.height * 0.16),
      gloss,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Compact create action for a screen's app bar or corner.
///
/// Master Spec §4.2 keeps the bottom bar at five destinations with no centre
/// create button, so creation is offered per-screen instead of globally.
class PubgetCreateFab extends StatelessWidget {
  const PubgetCreateFab({
    required this.tooltip,
    required this.onPressed,
    this.size = 56,
    this.icon = Icons.add_rounded,
    this.gradient,
    super.key,
  });

  final String tooltip;
  final VoidCallback onPressed;
  final double size;
  final IconData icon;
  final List<Color>? gradient;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: tooltip,
      child: Tooltip(
        message: tooltip,
        child: Material(
          color: Colors.transparent,
          shape: const CircleBorder(),
          elevation: 8,
          child: InkWell(
            key: const Key('shell-create'),
            onTap: onPressed,
            customBorder: const CircleBorder(),
            child: Ink(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors:
                      gradient ??
                      const <Color>[
                        AppColors.goldPale,
                        AppColors.gold,
                        AppColors.royalPurple,
                      ],
                ),
                border: Border.all(color: AppColors.goldPale, width: 2),
              ),
              child: SizedBox.square(
                dimension: size,
                child: Icon(icon, size: size * 0.5, color: Colors.white),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class PubgetCenterCreateButton extends StatelessWidget {
  const PubgetCenterCreateButton({
    required this.tooltip,
    required this.onPressed,
    super.key,
  });

  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: tooltip,
      child: GestureDetector(
        key: const Key('shell-create-center'),
        onTap: onPressed,
        child: Container(
          width: 62,
          height: 62,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: <Color>[
                AppColors.goldPale,
                AppColors.gold,
                AppColors.royalPurple,
              ],
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: AppColors.royalPurple.withValues(alpha: 0.45),
                blurRadius: 16,
                offset: const Offset(0, 6),
              ),
            ],
            border: Border.all(color: AppColors.goldPale, width: 2),
          ),
          child: const Icon(Icons.add_rounded, size: 34, color: Colors.white),
        ),
      ),
    );
  }
}
