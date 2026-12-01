import 'secure_store.dart';

/// Slows down guessing: the first [freeAttempts] wrong tries are free, then the
/// wait before the next try doubles each time (30 s, 1 min, 2 min ... 15 min).
/// The counters live in the secure store so closing the app does not reset them.
/// (A speed bump only: the real protection is the 200,000-round key derivation
/// and a strong password.)
class LoginThrottle {
  LoginThrottle(this._store, {DateTime Function()? now})
      : _now = now ?? DateTime.now;

  static const freeAttempts = 5;
  static const _failKey = 'login_failures';
  static const _untilKey = 'login_locked_until';

  final SecureStore _store;
  final DateTime Function() _now;

  /// How long the user must still wait, or null when a try is allowed.
  Future<Duration?> remaining() async {
    final raw = await _store.read(_untilKey);
    final until = raw == null ? null : DateTime.tryParse(raw);
    if (until == null) return null;
    final left = until.difference(_now());
    return left > Duration.zero ? left : null;
  }

  /// Wait imposed after the [failures]-th wrong try in a row.
  static Duration waitAfter(int failures) {
    if (failures < freeAttempts) return Duration.zero;
    final doublings = (failures - freeAttempts).clamp(0, 5);
    final seconds = 30 * (1 << doublings);
    return Duration(seconds: seconds > 900 ? 900 : seconds);
  }

  Future<void> recordFailure() async {
    final failures = (int.tryParse(await _store.read(_failKey) ?? '') ?? 0) + 1;
    await _store.write(_failKey, '$failures');
    final wait = waitAfter(failures);
    if (wait > Duration.zero) {
      await _store.write(_untilKey, _now().add(wait).toIso8601String());
    }
  }

  Future<void> reset() async {
    await _store.delete(_failKey);
    await _store.delete(_untilKey);
  }
}
