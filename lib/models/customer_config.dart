import 'dart:convert';

import '../l10n/app_text.dart';
import 'slip_design.dart';

/// Used when customer.json has no (or an unusable) theme colour: the original
/// ElecSarthi indigo.
const int defaultThemeColor = 0xFF3949AB;

/// "fill" = BoxFit.cover (fills the screen, edges may be cropped);
/// "fit" = BoxFit.contain (whole image visible, the rest in the theme colour).
enum SplashFit { fill, fit }

/// `assets/bundled/customer.json`. Holds NO secret: only the public salt, the
/// customer's display name, which dataset (and version) is bundled, and the
/// branding (colour, logo file name).
class CustomerConfig {
  const CustomerConfig({
    required this.saltHex,
    required this.displayName,
    required this.datasetId,
    required this.datasetVersion,
    this.datasetName = '',
    this.themeColor = defaultThemeColor,
    this.logo,
    this.photo1,
    this.photo1Fit = SplashFit.fill,
    this.slip = SlipDesign.empty,
    this.language = AppLanguage.hi,
    required this.expiresAtText,
    required this.builtAtText,
  });

  /// 16 random bytes as 32 hex characters.
  final String saltHex;
  final String displayName;
  final String datasetId;
  final int datasetVersion;

  /// Shown on the login screen (before the encrypted data can be read).
  final String datasetName;

  /// Seed colour for the whole app, as 0xAARRGGBB.
  final int themeColor;

  /// photo2 (login photo, app bar logo, slip logo): file name inside
  /// `assets/bundled/` (e.g. `photo2.png`), or null. Old builds call it "logo".
  final String? logo;

  /// photo1: the full-screen splash image file name, or null (no splash).
  final String? photo1;

  /// How photo1 fills the screen.
  final SplashFit photo1Fit;

  /// The mother tongue shown next to English (`language`: hi | pa; missing = hi).
  final AppLanguage language;

  /// The slip design texts and image file names (all optional).
  final SlipDesign slip;

  /// `expires_at` exactly as written in customer.json (23:59:59 IST on the last valid day,
  /// e.g. 2026-12-31T23:59:59+05:30). Part of the data key, so it must stay a text.
  final String expiresAtText;

  /// `built_at`: when this APK was built. A phone clock earlier than this is wrong.
  final String builtAtText;

  DateTime get expiresAt => DateTime.parse(expiresAtText);
  DateTime get builtAt => DateTime.parse(builtAtText);

  /// The last valid day (the date part of [expiresAtText], i.e. the IST date).
  DateTime get validTill {
    final d = DateTime.parse(expiresAtText.substring(0, 10));
    return DateTime(d.year, d.month, d.day);
  }

  /// Throws [FormatException] when the file is unusable.
  factory CustomerConfig.fromJsonString(String source) {
    final Object? json;
    try {
      json = jsonDecode(source);
    } on FormatException {
      throw const FormatException('customer.json is not valid JSON');
    }
    if (json is! Map) {
      throw const FormatException('customer.json is not an object');
    }
    final Map<dynamic, dynamic> map = json;
    String text(String key) {
      final v = map[key];
      if (v is! String || v.trim().isEmpty) {
        throw FormatException('customer.json: "$key" is missing');
      }
      return v.trim();
    }

    final salt = text('salt').toLowerCase();
    if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(salt)) {
      throw const FormatException(
          'customer.json: "salt" must be 32 hex characters');
    }
    final version = map['dataset_version'];
    if (version is! int || version < 1) {
      throw const FormatException(
          'customer.json: "dataset_version" must be a whole number');
    }

    // Branding is optional and never stops the app: bad values fall back.
    var color = defaultThemeColor;
    final rawColor = map['theme_color'];
    if (rawColor is String &&
        RegExp(r'^#?[0-9a-fA-F]{6}$').hasMatch(rawColor.trim())) {
      color = 0xFF000000 | int.parse(rawColor.trim().replaceFirst('#', ''), radix: 16);
    }
    String? fileName(Object? raw) =>
        raw is String && RegExp(r'^[A-Za-z0-9_.-]+$').hasMatch(raw.trim())
            ? raw.trim()
            : null;
    final logo = fileName(map['photo2']) ?? fileName(map['logo']);
    final photo1 = fileName(map['photo1']);
    final fit = map['photo1_fit'] == 'fit' ? SplashFit.fit : SplashFit.fill;
    final rawName = map['dataset_name'];
    final expires = text('expires_at');
    final built = text('built_at');
    for (final (key, v) in [('expires_at', expires), ('built_at', built)]) {
      if (DateTime.tryParse(v) == null || v.length < 20) {
        throw FormatException('customer.json: "$key" is not a date and time');
      }
    }

    return CustomerConfig(
      saltHex: salt,
      displayName: text('display_name'),
      datasetId: text('dataset_id'),
      datasetVersion: version,
      datasetName: rawName is String ? rawName.trim() : '',
      themeColor: color,
      logo: logo,
      photo1: photo1,
      photo1Fit: fit,
      slip: SlipDesign.fromJson(map),
      language: AppLanguage.parse(map['language']),
      expiresAtText: expires,
      builtAtText: built,
    );
  }
}
