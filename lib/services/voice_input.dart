import 'dart:async';

import 'package:flutter/services.dart';

import '../l10n/app_text.dart';
import 'secure_store.dart';

/// Language of the voice input (Hindi = hi-IN, Punjabi = pa-IN, English = en-IN). An app has
/// English and its own mother tongue ([native]).
enum VoiceLanguage {
  hindi('hi-IN', 'हिं'),
  punjabi('pa-IN', 'ਪੰ'),
  english('en-IN', 'EN');

  const VoiceLanguage(this.tag, this.short);
  final String tag;
  final String short;

  /// The mother tongue of this app.
  static VoiceLanguage get native => switch (tr.language) {
    AppLanguage.hi => VoiceLanguage.hindi,
    AppLanguage.pa => VoiceLanguage.punjabi,
  };

  /// The saved choice: English or (also for a language this app does not have) [native].
  static VoiceLanguage parse(Object? v) =>
      v == 'english' ? VoiceLanguage.english : native;
}

enum VoiceOutcome { ok, cancelled, noMatch, network, unavailable, failed }

class VoiceResult {
  const VoiceResult(this.outcome, [this.text = '', this.code]);
  final VoiceOutcome outcome;
  final String text;

  /// The raw Android result code (-1 = RESULT_OK, 0 = canceled, 1..5 = no match / network /
  /// audio / server / client error), for the diagnostics screen.
  final int? code;
}

/// Android's own voice input (RecognizerIntent, handled by another app, normally the Google
/// app): our app needs no RECORD_AUDIO and no INTERNET permission.
abstract class VoiceInput {
  /// True when a speech recogniser is installed (otherwise the mic buttons are hidden).
  Future<bool> isAvailable();

  /// Package names of every app that handles ACTION_RECOGNIZE_SPEECH.
  Future<List<String>> recognizers();

  /// One attempt. [package] null = the phone's default recogniser; [preferOffline] adds
  /// EXTRA_PREFER_OFFLINE.
  Future<VoiceResult> listen(
    VoiceLanguage language, {
    bool preferOffline = false,
    String? package,
  });

  /// Opens a settings page for the fix dialog; false when it could not be opened.
  Future<bool> openGoogleAppSettings();
  Future<bool> openVoiceSettings();
  Future<bool> openGoogleAppStore();
}

class NoVoiceInput implements VoiceInput {
  @override
  Future<bool> isAvailable() async => false;
  @override
  Future<List<String>> recognizers() async => const [];
  @override
  Future<VoiceResult> listen(
    VoiceLanguage language, {
    bool preferOffline = false,
    String? package,
  }) async => const VoiceResult(VoiceOutcome.unavailable);
  @override
  Future<bool> openGoogleAppSettings() async => false;
  @override
  Future<bool> openVoiceSettings() async => false;
  @override
  Future<bool> openGoogleAppStore() async => false;
}

class PlatformVoiceInput implements VoiceInput {
  static const _channel = MethodChannel('com.elecsarthi.elecsarthi/voice');

  @override
  Future<bool> isAvailable() async {
    try {
      return (await _channel.invokeMethod<bool>('available')) ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<List<String>> recognizers() async {
    try {
      return (await _channel.invokeListMethod<String>('recognizers')) ??
          const [];
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<VoiceResult> listen(
    VoiceLanguage language, {
    bool preferOffline = false,
    String? package,
  }) async {
    try {
      final r = await _channel.invokeMapMethod<String, Object?>('listen', {
        'language': language.tag,
        'preferOffline': preferOffline,
        'package': package,
      });
      final status = '${r?['status']}';
      final text = '${r?['text'] ?? ''}';
      final raw = r?['code'];
      final code = raw is int ? raw : null;
      return switch (status) {
        'ok' when text.trim().isNotEmpty => VoiceResult(
          VoiceOutcome.ok,
          text,
          code,
        ),
        'ok' || 'no_match' => VoiceResult(VoiceOutcome.noMatch, '', code),
        'cancelled' => VoiceResult(VoiceOutcome.cancelled, '', code),
        'network' => VoiceResult(VoiceOutcome.network, '', code),
        'unavailable' => VoiceResult(VoiceOutcome.unavailable, '', code),
        _ => VoiceResult(VoiceOutcome.failed, '', code),
      };
    } catch (_) {
      return const VoiceResult(VoiceOutcome.failed);
    }
  }

  Future<bool> _open(String kind) async {
    try {
      return (await _channel.invokeMethod<bool>('open', {'kind': kind})) ??
          false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> openGoogleAppSettings() => _open('google_app_settings');
  @override
  Future<bool> openVoiceSettings() => _open('voice_settings');
  @override
  Future<bool> openGoogleAppStore() => _open('google_app_store');
}

/// One try of the fallback chain, kept for the diagnostics screen.
class VoiceAttempt {
  const VoiceAttempt(this.package, this.preferOffline, this.outcome, this.code);
  final String? package;
  final bool preferOffline;
  final VoiceOutcome outcome;
  final int? code;

  @override
  String toString() =>
      '${package ?? 'default recogniser'}, offline ${preferOffline ? 'preferred' : 'not forced'}'
      ' -> ${outcome.name}${code == null ? '' : ' (code $code)'}';
}

/// Voice input with a fallback chain, because recognisers differ a lot between phones:
///  1. the remembered recogniser, or the phone's default, WITHOUT EXTRA_PREFER_OFFLINE (the
///     recogniser uses online or offline, whichever it has); when "Voice: prefer offline" is on,
///     offline first and, if that fails, once more without it;
///  2. every other recogniser app on the phone, one after the other; the first that works is
///     remembered;
///  3. otherwise the caller shows the help dialog.
/// Silence ("no match") ends the chain at once: the recogniser worked, nothing was said.
class VoiceRunner {
  VoiceRunner(this.input, this.settings);
  final VoiceInput input;
  final SearchSettingsStore settings;

  List<VoiceAttempt> lastAttempts = const [];
  VoiceLanguage? lastLanguage;
  int? lastCode;

  Future<VoiceResult> run(VoiceLanguage language) async {
    final attempts = <VoiceAttempt>[];
    lastAttempts = attempts;
    lastLanguage = language;
    lastCode = null;
    final preferOffline = await settings.loadPreferOffline();
    final remembered = await settings.loadPackage();
    final packages = await input.recognizers();
    final first = remembered != null && packages.contains(remembered)
        ? remembered
        : null;

    final plan = <(String?, bool)>[(first, preferOffline)];
    if (preferOffline) plan.add((first, false));
    // another recogniser only helps when the phone has more than one
    if (packages.length > 1 || (first != null && packages.isNotEmpty)) {
      for (final p in packages) {
        if (p != first) plan.add((p, false));
      }
    }

    VoiceResult? last;
    for (final (pkg, offline) in plan) {
      final r = await input.listen(
        language,
        preferOffline: offline,
        package: pkg,
      );
      attempts.add(VoiceAttempt(pkg, offline, r.outcome, r.code));
      lastCode = r.code;
      if (r.outcome == VoiceOutcome.ok) {
        if (pkg != null && pkg != remembered) await settings.savePackage(pkg);
        return r;
      }
      if (r.outcome == VoiceOutcome.noMatch) return r;
      last = r;
    }
    return last ?? const VoiceResult(VoiceOutcome.unavailable);
  }
}

/// The friendly message for a voice input that heard nothing (null = nothing to say).
String? voiceMessage(VoiceOutcome o) => switch (o) {
  VoiceOutcome.ok => null,
  VoiceOutcome.noMatch || VoiceOutcome.cancelled || VoiceOutcome.failed =>
    '${tr.voiceNotHeard}\nCouldn\'t hear, try again',
  VoiceOutcome.network =>
    'No internet and no offline speech pack.\nDownload the offline ${tr.englishName}/English speech pack in '
        'Google app → Settings → Voice for offline voice search',
  VoiceOutcome.unavailable => 'Voice input is not available on this phone.',
};

/// True when the chain ended in a failure that the help dialog can explain (not just silence).
bool voiceNeedsHelp(VoiceOutcome o) =>
    o == VoiceOutcome.cancelled ||
    o == VoiceOutcome.network ||
    o == VoiceOutcome.failed ||
    o == VoiceOutcome.unavailable;

/// What the worker chose for searching (kept on the device).
class SearchSettingsStore {
  SearchSettingsStore(this._store);
  final SecureStore _store;
  static const _langKey = 'voice_language';
  static const _fuzzyKey = 'fuzzy_names';
  static const _offlineKey = 'voice_prefer_offline';
  static const _packageKey = 'voice_package';

  Future<VoiceLanguage> loadLanguage() async {
    try {
      return VoiceLanguage.parse(await _store.read(_langKey));
    } catch (_) {
      return VoiceLanguage.native;
    }
  }

  Future<void> saveLanguage(VoiceLanguage l) => _store.write(_langKey, l.name);

  /// "Similar-sounding names": on by default.
  Future<bool> loadFuzzy() async {
    try {
      return (await _store.read(_fuzzyKey)) != 'off';
    } catch (_) {
      return true;
    }
  }

  Future<void> saveFuzzy(bool on) => _store.write(_fuzzyKey, on ? 'on' : 'off');

  /// "Voice: Prefer offline": off by default (an offline pack that is not installed makes some
  /// recognisers fail).
  Future<bool> loadPreferOffline() async {
    try {
      return (await _store.read(_offlineKey)) == 'on';
    } catch (_) {
      return false;
    }
  }

  Future<void> savePreferOffline(bool on) =>
      _store.write(_offlineKey, on ? 'on' : 'off');

  /// The recogniser app that worked last (when it was not the default one).
  Future<String?> loadPackage() async {
    try {
      final v = await _store.read(_packageKey);
      return v == null || v.isEmpty ? null : v;
    } catch (_) {
      return null;
    }
  }

  Future<void> savePackage(String p) => _store.write(_packageKey, p);
}
