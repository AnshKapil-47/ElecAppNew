import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Number of PBKDF2 rounds. Must equal `PBKDF2_ITERATIONS` in tools/encrypt_db.py.
const int pbkdf2Iterations = 200000;

/// Thrown by [normalizeMobile] for a number that is not exactly 10 digits.
class InvalidMobileException implements Exception {
  const InvalidMobileException();
  @override
  String toString() => 'Invalid mobile number';
}

/// Same rules as `normalize_mobile()` in tools/encrypt_db.py:
/// remove spaces, dashes, dots and brackets; drop a leading "+91"; digits only;
/// 12 digits starting "91" drop the "91"; 11 digits starting "0" drop the "0";
/// the result must be exactly 10 digits.
String normalizeMobile(String raw) {
  var s = raw.replaceAll(RegExp(r'[\s\-.()]'), '');
  if (s.startsWith('+91')) s = s.substring(3);
  if (s.isEmpty || !RegExp(r'^[0-9]+$').hasMatch(s)) {
    throw const InvalidMobileException();
  }
  if (s.length == 12 && s.startsWith('91')) {
    s = s.substring(2);
  } else if (s.length == 11 && s.startsWith('0')) {
    s = s.substring(1);
  }
  if (s.length != 10) throw const InvalidMobileException();
  return s;
}

List<int> _hexDecode(String hex) => [
      for (var i = 0; i < hex.length; i += 2)
        int.parse(hex.substring(i, i + 2), radix: 16)
    ];

String hexEncode(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

/// The database key: PBKDF2-HMAC-SHA256 over UTF-8 `mobile:password:expires_at` with
/// the salt from customer.json, 32 bytes. [expiresAt] is the exact `expires_at` text of
/// customer.json (e.g. 2026-12-31T23:59:59+05:30): editing that date in the APK makes the
/// data undecryptable. Identical to `derive_key()` in tools/encrypt_db.py. On Android it
/// runs natively through the cryptography_flutter plugin, which registers itself.
///
/// [expiresAt] is null ONLY for the small store of numbers added on the device, whose key
/// must survive a renewal (a new APK with a new date): `mobile:password`.
Future<Uint8List> deriveDatabaseKey({
  required String mobile,
  required String password,
  required String saltHex,
  required String? expiresAt,
  int iterations = pbkdf2Iterations,
}) async {
  final material = expiresAt == null
      ? '${normalizeMobile(mobile)}:$password'
      : '${normalizeMobile(mobile)}:$password:$expiresAt';
  final pbkdf2 = Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: iterations,
    bits: 256,
  );
  final key = await pbkdf2.deriveKeyFromPassword(
    password: material,
    nonce: _hexDecode(saltHex),
  );
  return Uint8List.fromList(await key.extractBytes());
}

/// The text given to SQLCipher as the password: a raw 256-bit key in the
/// x'...64 hex...' form, so SQLCipher does not derive a second time.
String sqlCipherKeyText(List<int> key) => "x'${hexEncode(key)}'";
