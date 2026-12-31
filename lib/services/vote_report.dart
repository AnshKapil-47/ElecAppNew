import 'dart:convert';
import 'dart:io' show ZLibDecoder, ZLibEncoder;
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'mobile_numbers.dart';

/// Why a report message could not be read or added. [message] is for the user.
class ReportException implements Exception {
  const ReportException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The "Voted" marks of one phone as a text message.
///
/// `ES1:<base64>:END` holds: version (1 byte) | CRC-32 of the rest (4) | key id (8) | nonce (12) |
/// AES-256-GCM text + tag. Inside, zlib-compressed: a length, a small JSON header (phone id, the
/// worker's name, time, data fingerprint and version, number of marks) and the marked row numbers.
/// The key comes from the numbers key, which is the same on every phone of one customer (same
/// mobile number and password) and in no other customer's app. Nothing about a voter can be read
/// in the message.
class VoteReportCodec {
  VoteReportCodec(this.numbersKey);
  final Uint8List numbersKey;

  static const _version = 1;
  static const _head = 1 + 4 + 8;
  static const _nonce = 12, _tag = 16;

  /// WhatsApp cuts messages at 65,536 characters.
  static const maxMessage = 60000;

  static final _start = RegExp(r'ES1\s*:');
  static final _aes = AesGcm.with256bits();

  Future<List<int>> _derive(String use) async => (await Hmac.sha256()
          .calculateMac(utf8.encode(use), secretKey: SecretKey(numbersKey)))
      .bytes;

  Future<SecretKey> _key() async => SecretKey(await _derive('elecsarthi-report-v1'));
  Future<List<int>> _keyId() async =>
      (await _derive('elecsarthi-report-id')).sublist(0, 8);

  /// The message for [report]; [dataVersion] is shown when the data does not match.
  Future<String> encode(PhoneReport report, {required int dataVersion}) async {
    final header = utf8.encode(jsonEncode({
      'p': report.phoneId,
      'w': report.name,
      't': report.createdAt,
      'd': report.dataId,
      'v': dataVersion,
      'n': report.count,
    }));
    final plain = BytesBuilder()
      ..add([header.length >> 8, header.length & 255])
      ..add(header)
      ..add(report.marks);
    final random = Random.secure();
    final nonce = List.generate(_nonce, (_) => random.nextInt(256));
    final box = await _aes.encrypt(ZLibEncoder(level: 9).convert(plain.takeBytes()),
        secretKey: await _key(), nonce: nonce, aad: const [_version]);
    final body = [...await _keyId(), ...nonce, ...box.cipherText, ...box.mac.bytes];
    final crc = ByteData(4)..setUint32(0, crc32(body));
    final code =
        base64.encode([_version, ...crc.buffer.asUint8List(), ...body]);
    final text = 'ElecSarthi booth report\n'
        'Copy this whole message, then in the app: Booth results > Add a report.\n\n'
        'ES1:$code:END';
    if (text.length > maxMessage) {
      throw const ReportException(
          'This phone has too many marks for one WhatsApp message.');
    }
    return text;
  }

  /// Reads the first report in [text]. Throws [ReportException].
  Future<({PhoneReport report, int dataVersion})> decode(String text) async {
    final start = _start.firstMatch(text);
    if (start == null) {
      throw const ReportException('No report found. In WhatsApp, press and hold the report message, '
          'tap Copy, then come back and tap "Add a report" again.');
    }
    final rest = text.substring(start.end).replaceAll(RegExp(r'\s'), '');
    final end = rest.indexOf(':');
    if (end < 0 || !rest.startsWith(':END', end)) {
      throw const ReportException('This report is incomplete. Copy the whole WhatsApp message '
          '(tap "Read more" first if it is long) and try again.');
    }
    const damaged = ReportException(
        'This report is damaged. Ask the worker to send it again.');
    final Uint8List bytes;
    try {
      bytes = base64.decode(rest.substring(0, end));
    } on FormatException {
      throw damaged;
    }
    if (bytes.length < _head + _nonce + _tag) throw damaged;
    final body = Uint8List.sublistView(bytes, 5);
    if (ByteData.sublistView(bytes, 1, 5).getUint32(0) != crc32(body)) throw damaged;
    if (bytes[0] != _version) {
      throw const ReportException('This report was made with a different app version. '
          'Install the same app on both phones.');
    }
    final id = await _keyId();
    for (var i = 0; i < id.length; i++) {
      if (body[i] != id[i]) {
        throw const ReportException(
            "This report belongs to another customer's app. It was not added.");
      }
    }
    try {
      final clear = await _aes.decrypt(
          SecretBox(body.sublist(8 + _nonce, body.length - _tag),
              nonce: body.sublist(8, 8 + _nonce), mac: Mac(body.sublist(body.length - _tag))),
          secretKey: await _key(),
          aad: const [_version]);
      final plain = Uint8List.fromList(ZLibDecoder().convert(clear));
      final split = 2 + (plain[0] << 8 | plain[1]);
      final j = jsonDecode(utf8.decode(plain.sublist(2, split))) as Map<String, Object?>;
      final marks = plain.sublist(split);
      if (unpackRows(marks).length != j['n']) throw damaged;
      return (
        report: PhoneReport(
            phoneId: j['p'] as String,
            name: j['w'] as String,
            createdAt: j['t'] as int,
            dataId: j['d'] as String,
            count: j['n'] as int,
            marks: marks),
        dataVersion: j['v'] as int,
      );
    } on ReportException {
      rethrow;
    } catch (_) {
      throw damaged; // changed on purpose, or not our content
    }
  }
}

/// Row numbers as bytes, the smaller of: 0 + the distances between them (7 bits per byte), or
/// 1 + one bit per row.
Uint8List packRows(Iterable<int> rows) {
  final sorted = rows.toSet().toList()..sort();
  if (sorted.isEmpty) return Uint8List.fromList([0]);
  final steps = BytesBuilder()..addByte(0);
  var before = 0;
  for (final r in sorted) {
    var d = r - before;
    before = r;
    while (d > 127) {
      steps.addByte(d & 127 | 128);
      d >>= 7;
    }
    steps.addByte(d);
  }
  final bitmap = 2 + (sorted.last >> 3);
  if (steps.length <= bitmap) return steps.takeBytes();
  final out = Uint8List(bitmap)..[0] = 1;
  for (final r in sorted) {
    out[1 + (r >> 3)] |= 1 << (r & 7);
  }
  return out;
}

/// The row numbers in [bytes] (see [packRows]). Throws [FormatException] when unusable.
List<int> unpackRows(Uint8List bytes) {
  if (bytes.isEmpty) return const [];
  final out = <int>[];
  if (bytes[0] == 1) {
    for (var i = 1; i < bytes.length; i++) {
      for (var b = 0; b < 8; b++) {
        if (bytes[i] & (1 << b) != 0) out.add((i - 1) * 8 + b);
      }
    }
    return out;
  }
  if (bytes[0] != 0) throw const FormatException('Unknown list of marks');
  var row = 0, value = 0, shift = 0;
  for (var i = 1; i < bytes.length; i++) {
    value |= (bytes[i] & 127) << shift;
    if (bytes[i] & 128 != 0) {
      shift += 7;
      if (shift > 35) throw const FormatException('Bad row number');
    } else {
      out.add(row += value);
      value = shift = 0;
    }
  }
  if (shift != 0) throw const FormatException('Cut off');
  return out;
}

/// The usual CRC-32 (zip, PNG): finds a message that was changed or cut on the way.
int crc32(List<int> bytes) {
  var c = 0xFFFFFFFF;
  for (final b in bytes) {
    c ^= b;
    for (var k = 0; k < 8; k++) {
      c = c & 1 != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
    }
  }
  return c ^ 0xFFFFFFFF;
}
