import 'dart:typed_data';

import '../models/customer_config.dart';
import 'encrypted_data_source.dart';
import 'key_derivation.dart';
import 'login_throttle.dart';
import 'mobile_numbers.dart';
import 'secure_store.dart';
import 'voter_repository.dart';

/// The one message shown for a wrong mobile number OR a wrong password.
const invalidCredentialsMessage = 'Invalid mobile number or password';

sealed class LoginResult {
  const LoginResult();
}

class LoginOk extends LoginResult {
  const LoginOk();
}

/// Wrong mobile or password (never says which). [wait] is set when this
/// failure started a waiting period.
class LoginInvalid extends LoginResult {
  const LoginInvalid({this.wait});
  final Duration? wait;
}

/// Too many wrong tries: try again after [wait].
class LoginLocked extends LoginResult {
  const LoginLocked(this.wait);
  final Duration wait;
}

/// Not a credentials problem (data file missing or unusable).
class LoginDataProblem extends LoginResult {
  const LoginDataProblem(this.message);
  final String message;
}

typedef KeyDeriver = Future<Uint8List> Function(
    {required String mobile,
    required String password,
    required String saltHex,
    required String? expiresAt});

/// Login, saved session and logout.
///
/// The database key is derived from mobile + password and is never stored
/// unless the database opened with it. The saved key lives only in the
/// Keystore-backed [SecureStore]; logout deletes it.
class AuthService {
  AuthService({
    required this.customer,
    required this.repository,
    required this.data,
    required this.store,
    LoginThrottle? throttle,
    KeyDeriver? deriveKey,
    this.numbers,
  })  : throttle = throttle ?? LoginThrottle(store),
        _derive = deriveKey ?? _defaultDerive;

  final CustomerConfig customer;
  final VoterRepository repository;
  final EncryptedDataSource data;
  final SecureStore store;
  final LoginThrottle throttle;
  final KeyDeriver _derive;

  /// The store of mobile numbers added on the device (null in tests that do not
  /// need it). Its key is derived at login like the data key (own, build-proof
  /// salt) and kept in the Keystore the same way; logout deletes it.
  final NumberStore? numbers;

  /// Called after the numbers store was opened (with its key) and before it is closed: the
  /// "Voted" marks live in the same store.
  Future<void> Function(Uint8List key)? onNumbersOpened;
  void Function()? onNumbersClosed;

  static const _numbersKeyName = 'numbers_key';
  static const _keyName = 'db_key';
  static const _datasetKey = 'db_dataset_id';

  static Future<Uint8List> _defaultDerive(
          {required String mobile,
          required String password,
          required String saltHex,
          required String? expiresAt}) =>
      deriveDatabaseKey(
          mobile: mobile,
          password: password,
          saltHex: saltHex,
          expiresAt: expiresAt);

  /// Opens the dataset with the saved key. False means "show the login screen".
  Future<bool> restoreSession() async {
    final keyHex = await store.read(_keyName);
    final savedId = await store.read(_datasetKey);
    if (keyHex == null) return false;
    final numbersKeyHex = numbers == null ? null : await store.read(_numbersKeyName);
    if (numbers != null && numbersKeyHex == null) {
      // A session saved before numbers existed: log in once more.
      await _forgetSession();
      return false;
    }
    if (savedId != customer.datasetId) {
      // A different customer's APK was installed over this one. (The stored
      // data copy was already replaced by EncryptedDataSource.ensureInstalled.)
      await _forgetSession();
      return false;
    }
    final path = await data.encryptedPath();
    if (path == null) return false;
    try {
      await repository.open(path,
          key: _hexToBytes(keyHex), onFileChanged: data.fileChanged);
      if (!_isThisCustomersData()) {
        await repository.close();
        await _forgetSession();
        return false;
      }
      await _openNumbers(_hexToBytes(numbersKeyHex ?? ''));
      return true;
    } catch (_) {
      await _forgetSession();
      return false;
    }
  }

  Future<LoginResult> login(String mobile, String password) async {
    final wait = await throttle.remaining();
    if (wait != null) return LoginLocked(wait);

    Future<LoginResult> invalid() async {
      await throttle.recordFailure();
      return LoginInvalid(wait: await throttle.remaining());
    }

    final Uint8List key;
    try {
      key = await _derive(
          mobile: mobile,
          password: password,
          saltHex: customer.saltHex,
          expiresAt: customer.expiresAtText);
    } on InvalidMobileException {
      return invalid();
    }

    final path = await data.encryptedPath();
    if (path == null) {
      return const LoginDataProblem(
          'The customer data is not installed on this phone.');
    }
    try {
      await repository.open(path, key: key, onFileChanged: data.fileChanged);
    } on DatasetKeyException {
      return invalid();
    } on DatasetOpenException catch (e) {
      return LoginDataProblem(e.message);
    }
    if (!_isThisCustomersData()) {
      await repository.close();
      return const LoginDataProblem(
          'The installed data does not belong to this app.');
    }
    await throttle.reset();
    if (numbers != null) {
      try {
        final nKey = await _derive(
            mobile: mobile,
            password: password,
            saltHex: await numbersSaltHex(customer.datasetId),
            expiresAt: null); // survives a renewal
        await store.write(_numbersKeyName, _bytesToHex(nKey));
        await _openNumbers(nKey);
      } catch (_) {
        // The numbers are an extra: never let them stop a login.
      }
    }
    await store.write(_keyName, _bytesToHex(key));
    await store.write(_datasetKey, customer.datasetId);
    return const LoginOk();
  }

  /// Closes the database and deletes the saved key.
  Future<void> logout() async {
    onNumbersClosed?.call();
    await numbers?.close();
    await repository.close();
    await _forgetSession();
  }

  bool _isThisCustomersData() => repository.dataset?.id == customer.datasetId;

  Future<void> _openNumbers(Uint8List key) async {
    final n = numbers;
    if (n == null || key.isEmpty) return;
    try {
      await n.open(key: key, datasetId: customer.datasetId);
      await onNumbersOpened?.call(key);
    } catch (_) {
      // Unreadable numbers store: the app works without it.
    }
  }

  Future<void> _forgetSession() async {
    onNumbersClosed?.call();
    await numbers?.close();
    await store.delete(_numbersKeyName);
    await store.delete(_keyName);
    await store.delete(_datasetKey);
  }

  static String _bytesToHex(List<int> b) => hexEncode(b);

  static Uint8List _hexToBytes(String hex) => Uint8List.fromList([
        for (var i = 0; i + 1 < hex.length; i += 2)
          int.parse(hex.substring(i, i + 2), radix: 16)
      ]);
}
