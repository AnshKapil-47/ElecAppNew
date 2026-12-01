import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../services/app_services.dart';

/// The whole app's theme from the customer's colour. `ColorScheme.fromSeed`
/// builds every pair of colours from fixed lightness steps, so text on primary,
/// containers and surfaces keeps good contrast whatever colour was chosen.
ThemeData buildTheme(int seedColor) {
  final seeded = ColorScheme.fromSeed(seedColor: Color(seedColor));
  // fromSeed alone turns a bright colour like saffron into brown. Keep the
  // customer's own colour as the primary, and pick the text colour on it by
  // contrast (see brandPrimary).
  final (primary, onPrimary) = brandPrimary(Color(seedColor));
  final scheme = seeded.copyWith(primary: primary, onPrimary: onPrimary);
  const radius = BorderRadius.all(Radius.circular(14));
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.primary,
      foregroundColor: scheme.onPrimary,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: scheme.surfaceContainerLowest,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surface,
      border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(28), borderSide: BorderSide.none),
      enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(28), borderSide: BorderSide.none),
      focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(28),
          borderSide: BorderSide(color: scheme.primary, width: 2)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: const RoundedRectangleBorder(borderRadius: radius),
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: const RoundedRectangleBorder(borderRadius: radius),
      ),
    ),
    chipTheme: ChipThemeData(
      shape: const StadiumBorder(),
      side: BorderSide.none,
      backgroundColor: scheme.primaryContainer,
      selectedColor: scheme.secondaryContainer,
      labelStyle: TextStyle(color: scheme.onPrimaryContainer),
      iconTheme: IconThemeData(color: scheme.onPrimaryContainer),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}

double _contrast(Color a, Color b) {
  final l1 = a.computeLuminance(), l2 = b.computeLuminance();
  final hi = l1 > l2 ? l1 : l2, lo = l1 > l2 ? l2 : l1;
  return (hi + 0.05) / (lo + 0.05);
}

/// [color] darkened (keeping its hue) until it reads on [background] with a
/// contrast of at least 4.5:1; for coloured text on a light tinted badge.
Color readableOn(Color color, Color background) {
  var c = color;
  final hsl = HSLColor.fromColor(color);
  for (var step = 0; step <= 40 && _contrast(c, background) < 4.5; step++) {
    c = hsl.withLightness((hsl.lightness - step * 0.02).clamp(0.0, 1.0)).toColor();
  }
  return c;
}

const Color _lightText = Color(0xFFFFFFFF);
const Color _darkText = Color(0xFF1B1B1F);

/// The customer's colour as the app's primary colour, with readable text on it
/// (contrast at least 4.5:1, WCAG AA):
///  * a colour that already works with white text is used as it is;
///  * one that needs only a little darkening (e.g. a bright blue) is darkened
///    just enough, keeping its hue, and gets white text;
///  * a light/bright colour (saffron, yellow) is kept exactly and gets dark text.
(Color primary, Color onPrimary) brandPrimary(Color seed) {
  if (_contrast(_lightText, seed) >= 4.5) return (seed, _lightText);
  final hsl = HSLColor.fromColor(seed);
  for (var step = 1; step <= 12; step++) {
    final darker =
        hsl.withLightness((hsl.lightness - step * 0.01).clamp(0.0, 1.0)).toColor();
    if (_contrast(_lightText, darker) >= 4.5) return (darker, _lightText);
  }
  if (_contrast(_darkText, seed) >= 4.5) return (seed, _darkText);
  return (seed, _contrast(_lightText, seed) >= _contrast(_darkText, seed) ? _lightText : _darkText);
}

/// First visible letter of [name], for the avatar circles.
String initialOf(String name) {
  final t = name.trim();
  return t.isEmpty ? '?' : t.characters.first.toUpperCase();
}

/// A round logo/photo. Without a logo: a coloured circle with the first letter.
class LogoAvatar extends StatelessWidget {
  const LogoAvatar({
    super.key,
    required this.name,
    this.bytes,
    this.radius = 20,
    this.ring = false,
  });

  final String name;
  final Uint8List? bytes;
  final double radius;

  /// A white ring and soft shadow (for the large logo on the login screen).
  final bool ring;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fallback = CircleAvatar(
      radius: radius,
      backgroundColor: scheme.primaryContainer,
      child: Text(initialOf(name),
          style: TextStyle(
              fontSize: radius * 0.9,
              fontWeight: FontWeight.w700,
              color: scheme.onPrimaryContainer)),
    );
    Widget avatar = fallback;
    if (bytes != null) {
      avatar = ClipOval(
        child: SizedBox(
          width: radius * 2,
          height: radius * 2,
          child: Image.memory(
            bytes!,
            fit: BoxFit.cover,
            // decode no bigger than needed (cheap phones, big photos)
            cacheWidth: (radius * 2 * MediaQuery.devicePixelRatioOf(context)).round(),
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => fallback,
          ),
        ),
      );
    }
    if (!ring) return avatar;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Colors.white,
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: 0.18),
              blurRadius: 14,
              offset: const Offset(0, 5)),
        ],
      ),
      child: avatar,
    );
  }
}

/// photo2 on the login screen: a large SQUARE photo (about 60% of the screen
/// width) with slightly rounded corners and a soft shadow. The whole photo is
/// shown (BoxFit.contain), never cropped. Without a photo: the initial-letter
/// circle, as before.
class LoginPhoto extends StatelessWidget {
  const LoginPhoto({super.key, required this.name, this.bytes});

  final String name;
  final Uint8List? bytes;

  static const double radius = 16;

  @override
  Widget build(BuildContext context) {
    if (bytes == null) {
      return LogoAvatar(name: name, radius: 62, ring: true);
    }
    final width = MediaQuery.sizeOf(context).width;
    final side = (width * 0.6).clamp(160.0, 320.0);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return Container(
      key: const ValueKey('login-photo'),
      width: side,
      height: side,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: 0.22),
              blurRadius: 18,
              offset: const Offset(0, 6)),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Image.memory(
          bytes!,
          fit: BoxFit.contain,
          cacheWidth: (side * dpr).round(),
          gaplessPlayback: true,
          errorBuilder: (_, _, _) =>
              LogoAvatar(name: name, radius: side / 2 - 8),
        ),
      ),
    );
  }
}

/// Soft diagonal gradient in the theme colour (login and loading screens).
class BrandBackground extends StatelessWidget {
  const BrandBackground({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            scheme.primaryContainer,
            Color.alphaBlend(
                scheme.primaryContainer.withValues(alpha: 0.35), scheme.surface),
            scheme.surface,
          ],
          stops: const [0, 0.55, 1],
        ),
      ),
      child: child,
    );
  }
}

/// Branded waiting screen: logo, a message and a progress bar
/// ("Preparing your data", "Logging in…", "Opening…").
class BrandedLoading extends StatelessWidget {
  const BrandedLoading({
    super.key,
    required this.title,
    this.detail,
    this.progress,
    this.showProgress = true,
    this.percentText,
  });

  final String title;
  final String? detail;

  /// 0..1, or null for an endless bar.
  final double? progress;
  final bool showProgress;
  final String? percentText;

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final theme = Theme.of(context);
    return BrandBackground(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LogoAvatar(
                  name: services.customer.displayName,
                  bytes: services.logo,
                  radius: 52,
                  ring: true),
              const SizedBox(height: 16),
              Text(services.customer.displayName,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleLarge
                      ?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 28),
              Text(title,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w600)),
              if (detail != null) ...[
                const SizedBox(height: 6),
                Text(detail!,
                    textAlign: TextAlign.center, style: theme.textTheme.bodyMedium),
              ],
              if (showProgress) ...[
                const SizedBox(height: 20),
                SizedBox(
                  width: 220,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: LinearProgressIndicator(value: progress, minHeight: 8),
                  ),
                ),
              ],
              if (percentText != null) ...[
                const SizedBox(height: 8),
                Text(percentText!),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
