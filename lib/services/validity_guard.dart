import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/customer_config.dart';
import 'secure_store.dart';

/// What the app may do right now.
enum ValidityStatus {
  /// Not checked yet.
  unknown,

  /// Time is trustworthy and the APK is still valid.
  ok,

  /// "Automatic date & time" is OFF: the clock cannot be trusted.
  autoTimeOff,

  /// The phone clock is earlier than the last time seen (by more than 24 h) or earlier than
  /// the build time: it was set back.
  clockWrong,

  /// The validity ran out: the data was deleted from this phone.
  expired,
}

/// The phone's clock and its "Automatic date & time" switch.
abstract class TimePlatform {
  DateTime now();

  /// Settings.Global.AUTO_TIME (no permission needed).
  Future<bool> autoTimeEnabled();

  /// Opens Android's Date & time settings; false when that page cannot be opened.
  Future<bool> openDateSettings();
}

/// Real phone: the system clock and the settings, through our Kotlin channel.
class PlatformTime implements TimePlatform {
  static const _channel = MethodChannel('com.elecsarthi.elecsarthi/time');

  @override
  DateTime now() => DateTime.now();

  @override
  Future<bool> autoTimeEnabled() async {
    try {
      return (await _channel.invokeMethod<bool>('autoTime')) ?? true;
    } catch (e) {
      // The switch cannot be read (should not happen): do not lock people out.
      if (kDebugMode) debugPrint('AUTO_TIME could not be read: $e');
      return true;
    }
  }

  @override
  Future<bool> openDateSettings() async {
    try {
      return (await _channel.invokeMethod<bool>('openDateSettings')) ?? false;
    } catch (_) {
      return false;
    }
  }
}

/// A clock that is always trusted (tests and tools that do not care about time).
class SystemTime implements TimePlatform {
  @override
  DateTime now() => DateTime.now();
  @override
  Future<bool> autoTimeEnabled() async => true;
  @override
  Future<bool> openDateSettings() async => false;
}

/// Trusted time and the validity period of this APK.
///
/// [check] runs on every start, login and resume and every few minutes while the app is open:
///  0. this build already expired on this phone (flag in the secure store) -> expired;
///  1. "Automatic date & time" is off -> [ValidityStatus.autoTimeOff] (nothing is deleted);
///  2. the clock is more than 24 h earlier than the highest time ever seen, or earlier than the
///     build time -> [ValidityStatus.clockWrong] (nothing is deleted; it unlocks by itself once
///     the clock is right again);
///  3. the clock is past `expires_at` -> everything is deleted ([onExpire]), the flag is set so
///     this install never copies the data out of the APK again, and the status is expired.
/// A renewed APK has another `expires_at`: the flag of the old one no longer applies and the
/// data is copied again.
class ValidityGuard extends ChangeNotifier {
  ValidityGuard({
    required this.customer,
    required this.store,
    TimePlatform? time,
    this.onExpire,
    this.onExpiredFlag,
  }) : time = time ?? SystemTime();

  final CustomerConfig customer;
  final SecureStore store;
  final TimePlatform time;

  /// Deletes the data, the local store, the saved keys and the temp files.
  final Future<void> Function()? onExpire;

  /// Tells the data source to copy nothing (true) / copy again (false).
  final void Function(bool expired)? onExpiredFlag;

  static const lastSeenKey = 'last_seen_ms';
  static const expiredKey = 'expired_for';

  /// The phone clock may be this much behind the last time seen (time zone changes, NTP jumps).
  static const backwardTolerance = Duration(hours: 24);

  /// The build PC and the phone may disagree by a few minutes.
  static const builtAtTolerance = Duration(minutes: 10);

  ValidityStatus _status = ValidityStatus.unknown;
  ValidityStatus get status => _status;

  Future<ValidityStatus>? _running;
  Timer? _timer;

  void _set(ValidityStatus s) {
    if (s == _status) return;
    _status = s;
    notifyListeners();
  }

  Future<DateTime?> _lastSeen() async {
    final raw = await store.read(lastSeenKey);
    final ms = raw == null ? null : int.tryParse(raw);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  /// Runs all the rules. Safe to call often; concurrent calls share ONE run and all get its answer.
  Future<ValidityStatus> check() => _running ??= _checkOnce();

  Future<ValidityStatus> _checkOnce() async {
    try {
      _set(await _run());
    } finally {
      _running = null;
    }
    return _status;
  }

  Future<ValidityStatus> _run() async {
    // 0. already expired on this phone (for THIS build; a renewed APK has another date)
    final flagged = await store.read(expiredKey);
    if (flagged == customer.expiresAtText) {
      onExpiredFlag?.call(true);
      return ValidityStatus.expired;
    }
    if (flagged != null) {
      await store.delete(expiredKey); // renewal: this build is a new one
    }
    onExpiredFlag?.call(false);

    // 1. Automatic date & time
    if (!await time.autoTimeEnabled()) return ValidityStatus.autoTimeOff;

    // 2. the clock must not have been set back
    final now = time.now();
    final lastSeen = await _lastSeen();
    if (now.isBefore(customer.builtAt.subtract(builtAtTolerance)) ||
        (lastSeen != null && now.isBefore(lastSeen.subtract(backwardTolerance)))) {
      return ValidityStatus.clockWrong;
    }
    if (lastSeen == null || now.isAfter(lastSeen)) {
      await store.write(lastSeenKey, '${now.millisecondsSinceEpoch}');
    }

    // 3. expiry
    if (now.isAfter(customer.expiresAt)) {
      await expireNow();
      return ValidityStatus.expired;
    }
    return ValidityStatus.ok;
  }

  /// Deletes everything on this phone and remembers it.
  Future<void> expireNow() async {
    onExpiredFlag?.call(true); // no copy from the APK from now on, whatever happens next
    try {
      await onExpire?.call();
    } catch (e) {
      if (kDebugMode) debugPrint('Expiry clean-up problem: $e');
    }
    await store.write(expiredKey, customer.expiresAtText);
  }

  /// Checks again every [every] while the app is open.
  void startTimer({Duration every = const Duration(minutes: 3)}) {
    _timer?.cancel();
    _timer = Timer.periodic(every, (_) => check());
  }

  void stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  @override
  void dispose() {
    stopTimer();
    super.dispose();
  }
}
