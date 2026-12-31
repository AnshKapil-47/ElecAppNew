import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import '../models/slip_design.dart';
import 'escpos.dart';
import 'secure_store.dart';

/// Why a Bluetooth print failed. The messages are shown to the user as they are.
enum PrinterProblem {
  unsupported,
  bluetoothOff,
  permissionDenied,
  permissionPermanentlyDenied,
  notPaired,
  unreachable,
  writeFailed,
}

class BluetoothPrintException implements Exception {
  const BluetoothPrintException(this.problem, [this.detail = '']);
  final PrinterProblem problem;

  /// Technical detail (which connection methods failed and why); shown small and in diagnostics.
  final String detail;

  String get message => switch (problem) {
        PrinterProblem.unsupported =>
          'This phone has no Bluetooth, so it cannot print to a Bluetooth printer.',
        PrinterProblem.bluetoothOff =>
          'Bluetooth is off. Turn Bluetooth on and try again.',
        PrinterProblem.permissionDenied =>
          'Bluetooth permission was denied. Allow "Nearby devices" when the phone asks.',
        PrinterProblem.permissionPermanentlyDenied =>
          'Bluetooth permission is blocked. Open the app settings and allow '
              '"Nearby devices" (Permissions > Nearby devices > Allow).',
        PrinterProblem.notPaired =>
          'No printer is chosen. Pair the printer in the phone Bluetooth settings, '
              'then choose it in the printer screen.',
        PrinterProblem.unreachable =>
          'Could not connect to the printer. Check that it is switched on, '
              'close to the phone, and not connected to another phone.',
        PrinterProblem.writeFailed =>
          'The connection to the printer was lost while printing. Check the '
              'printer (battery, paper) and try again.',
      };

  /// The message plus the technical detail, for the screen.
  String get fullMessage => detail.isEmpty ? message : '$message\n($detail)';

  @override
  String toString() => fullMessage;
}

/// Names that usually belong to a thermal printer (case-insensitive). Used ONLY to list likely
/// printers first and mark them: no device is ever hidden.
final RegExp _printerName = RegExp(
    r'printer|mtp|mpt|pt-|pt\d|pos|bluetooth|rpp|rp\d|thermal|receipt|zj-|zjiang|goojprt|'
    r'xprinter|xp-|hprt|sunmi|epson|peripage|phomemo',
    caseSensitive: false);

bool isLikelyPrinterName(String name) => _printerName.hasMatch(name);

/// A bonded (paired) device exactly as Android reports it.
class PairedPrinter {
  const PairedPrinter(
    this.name,
    this.address, {
    this.type = 'unknown',
    this.majorClass = -1,
    this.deviceClass = -1,
    this.bondState = 'bonded',
    this.hasSpp = false,
    this.uuidCount = 0,
  });

  final String name;
  final String address;

  /// classic | LE | dual | unknown
  final String type;
  final int majorClass;
  final int deviceClass;
  final String bondState;

  /// The device advertises the serial-port (SPP) service.
  final bool hasSpp;
  final int uuidCount;

  String get displayName => name.trim().isEmpty ? '(no name)' : name;

  bool get likelyPrinter => isLikelyPrinterName(name);

  factory PairedPrinter.fromMap(Map<Object?, Object?> m) => PairedPrinter(
        '${m['name'] ?? ''}',
        '${m['address'] ?? ''}',
        type: '${m['type'] ?? 'unknown'}',
        majorClass: (m['majorClass'] as num?)?.toInt() ?? -1,
        deviceClass: (m['deviceClass'] as num?)?.toInt() ?? -1,
        bondState: '${m['bondState'] ?? 'bonded'}',
        hasSpp: m['hasSpp'] == true,
        uuidCount: (m['uuidCount'] as num?)?.toInt() ?? 0,
      );
}

/// Every device, none removed: likely printers first (keeping Android's order inside each
/// group; devices without a name go last), then the others sorted by name.
List<PairedPrinter> sortPairedDevices(List<PairedPrinter> devices) {
  final printers = [for (final d in devices) if (d.likelyPrinter) d];
  final others = [for (final d in devices) if (!d.likelyPrinter) d]
    ..sort((a, b) {
      if (a.name.isEmpty != b.name.isEmpty) return a.name.isEmpty ? 1 : -1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
  return [...printers, ...others];
}

/// Permission state for Bluetooth (Android 12+ "Nearby devices"; always granted before).
enum BtPermission { granted, denied, permanentlyDenied }

BtPermission parsePermission(Object? v) => switch (v) {
      'granted' => BtPermission.granted,
      'permanentlyDenied' => BtPermission.permanentlyDenied,
      _ => BtPermission.denied,
    };

/// What the "i" panel shows.
class PrinterDiagnostics {
  const PrinterDiagnostics({
    this.androidRelease = '',
    this.sdk = 0,
    this.phone = '',
    this.supported = false,
    this.enabled = false,
    this.permission = BtPermission.denied,
    this.connectGranted = false,
    this.scanGranted = false,
    this.bonded = const [],
    this.error = '',
  });

  final String androidRelease;
  final int sdk;
  final String phone;
  final bool supported;
  final bool enabled;
  final BtPermission permission;
  final bool connectGranted;
  final bool scanGranted;
  final List<PairedPrinter> bonded;
  final String error;

  factory PrinterDiagnostics.fromMap(Map<Object?, Object?> m) =>
      PrinterDiagnostics(
        androidRelease: '${m['androidRelease'] ?? ''}',
        sdk: (m['sdk'] as num?)?.toInt() ?? 0,
        phone: '${m['phone'] ?? ''}',
        supported: m['supported'] == true,
        enabled: m['enabled'] == true,
        permission: parsePermission(m['permission']),
        connectGranted: m['connectGranted'] == true,
        scanGranted: m['scanGranted'] == true,
        bonded: [
          for (final e in (m['bonded'] as List?) ?? const [])
            if (e is Map) PairedPrinter.fromMap(e),
        ],
        error: '${m['error'] ?? ''}',
      );

  static String hex(int v) =>
      v < 0 ? '-' : '0x${v.toRadixString(16).padLeft(4, '0')}';

  /// Plain text lines, one fact per line, for the screen (and to be photographed).
  List<String> lines({PrinterSettings? saved, String lastConnect = ''}) => [
        'Phone: ${phone.isEmpty ? '?' : phone}',
        'Android: $androidRelease (API $sdk)',
        'Bluetooth in this phone: ${supported ? 'yes' : 'NO'}',
        'Bluetooth is: ${enabled ? 'ON' : 'OFF'}',
        'Permission (Nearby devices): ${permission.name}',
        'CONNECT granted: ${connectGranted ? 'yes' : 'NO'}   SCAN granted: ${scanGranted ? 'yes' : 'no'}',
        'Paired (bonded) devices: ${bonded.length}',
        if (error.isNotEmpty) 'Error reading devices: $error',
        for (final d in bonded)
          '- ${d.displayName}  ${d.address}\n'
              '  type ${d.type}, class major ${hex(d.majorClass)} / ${hex(d.deviceClass)}, '
              'bond ${d.bondState}, SPP ${d.hasSpp ? 'yes' : 'no'} (${d.uuidCount} services)',
        if (saved != null && saved.hasPrinter)
          'Chosen printer: ${saved.name} ${saved.address}',
        if (saved != null && saved.hasPrinter)
          'Connection method that worked: ${saved.method?.name ?? 'none yet'}',
        if (lastConnect.isNotEmpty) 'Last connection: $lastConnect',
      ];
}

/// How to open the serial (SPP) link, in the order the app falls back through them.
enum ConnectMethod {
  /// createRfcommSocketToServiceRecord(SPP)
  secure,

  /// createInsecureRfcommSocketToServiceRecord(SPP)
  insecure,

  /// createRfcommSocket(1): the reflection fallback many cheap printers need
  reflection,
}

/// The outcome of the latest connection attempt, kept for the diagnostics panel.
class LastConnect {
  static String text = '';
}

/// What worked (or failed), for diagnostics.
class ConnectResult {
  const ConnectResult(this.method, this.log);
  final ConnectMethod method;
  final List<String> log;
  String get summary => '${method.name} (${log.length + 1} attempt(s))';
}

/// The phone's classic Bluetooth (SPP) link to a printer. The real one is
/// Kotlin code in MainActivity (no extra package, no INTERNET permission);
/// tests use a fake.
abstract class BluetoothPrinter {
  /// True when this phone has Bluetooth at all.
  Future<bool> isSupported();

  Future<BtPermission> permissionState();

  /// Shows the system permission dialog when needed; returns the state afterwards.
  Future<BtPermission> requestPermission();

  Future<bool> isEnabled();

  /// EVERY bonded device, unfiltered. Throws [BluetoothPrintException]
  /// (bluetoothOff, permissionDenied...).
  Future<List<PairedPrinter>> pairedDevices();

  Future<PrinterDiagnostics> diagnostics();

  Future<void> openAppSettings();
  Future<void> openBluetoothSettings();

  /// ONE connection attempt with [method]; throws [BluetoothPrintException] on failure.
  /// The native side cancels discovery first, times out, and closes what it opened.
  Future<void> open(String address, ConnectMethod method);

  /// Writes [bytes] and waits until they are handed to the printer.
  Future<void> write(Uint8List bytes);

  Future<void> close();
}

/// Tries [preferred] (the method that worked last time for this printer) first, then the
/// others in the fixed order secure, insecure, reflection; when all fail it waits a moment
/// and goes through them once more. Stops at once for problems a retry cannot fix
/// (Bluetooth off, permission). Remember [ConnectResult.method] for next time.
Future<ConnectResult> connectWithFallback(
  BluetoothPrinter printer,
  String address, {
  ConnectMethod? preferred,
  int rounds = 2,
  Duration pause = const Duration(milliseconds: 800),
}) async {
  final order = <ConnectMethod>[
    ?preferred,
    for (final m in ConnectMethod.values)
      if (m != preferred) m,
  ];
  final log = <String>[];
  for (var round = 0; round < rounds; round++) {
    if (round > 0 && pause > Duration.zero) await Future<void>.delayed(pause);
    for (final m in order) {
      try {
        await printer.open(address, m);
        final ok = ConnectResult(m, log);
        LastConnect.text = 'connected with ${ok.summary}'
            '${log.isEmpty ? '' : '; failed before: ${log.join('; ')}'}';
        return ok;
      } on BluetoothPrintException catch (e) {
        if (e.problem != PrinterProblem.unreachable) {
          LastConnect.text = 'stopped: ${e.problem.name}';
          await printer.close();
          rethrow;
        }
        log.add('round ${round + 1}: ${e.detail.isEmpty ? m.name : e.detail}');
      }
    }
  }
  await printer.close();
  LastConnect.text = 'FAILED: ${log.join('; ')}';
  throw BluetoothPrintException(PrinterProblem.unreachable, log.join('; '));
}

/// Used when the platform has no Bluetooth (and as the test default).
class NoBluetoothPrinter implements BluetoothPrinter {
  static const _no = BluetoothPrintException(PrinterProblem.unsupported);
  @override
  Future<bool> isSupported() async => false;
  @override
  Future<BtPermission> permissionState() async => BtPermission.denied;
  @override
  Future<BtPermission> requestPermission() async => BtPermission.denied;
  @override
  Future<bool> isEnabled() async => false;
  @override
  Future<List<PairedPrinter>> pairedDevices() => throw _no;
  @override
  Future<PrinterDiagnostics> diagnostics() async => const PrinterDiagnostics();
  @override
  Future<void> openAppSettings() async {}
  @override
  Future<void> openBluetoothSettings() async {}
  @override
  Future<void> open(String address, ConnectMethod method) => throw _no;
  @override
  Future<void> write(Uint8List bytes) => throw _no;
  @override
  Future<void> close() async {}
}

class PlatformBluetoothPrinter implements BluetoothPrinter {
  PlatformBluetoothPrinter([MethodChannel? channel])
      : _c = channel ?? const MethodChannel('com.elecsarthi.elecsarthi/printer');
  final MethodChannel _c;

  Future<T> _call<T>(String method, [Object? args]) async {
    try {
      final r = await _c.invokeMethod<T>(method, args);
      return r as T;
    } on PlatformException catch (e) {
      throw BluetoothPrintException(_problem(e), e.message ?? '');
    } on MissingPluginException {
      throw const BluetoothPrintException(PrinterProblem.unsupported);
    }
  }

  static PrinterProblem _problem(PlatformException e) => switch (e.code) {
        'NO_BLUETOOTH' => PrinterProblem.unsupported,
        'BT_OFF' => PrinterProblem.bluetoothOff,
        'NO_PERMISSION' => e.message == 'permanentlyDenied'
            ? PrinterProblem.permissionPermanentlyDenied
            : PrinterProblem.permissionDenied,
        'NOT_PAIRED' => PrinterProblem.notPaired,
        'CONNECT_FAILED' => PrinterProblem.unreachable,
        _ => PrinterProblem.writeFailed,
      };

  @override
  Future<bool> isSupported() => _call<bool>('isSupported');

  @override
  Future<BtPermission> permissionState() async =>
      parsePermission(await _call<String>('permissionState'));

  @override
  Future<BtPermission> requestPermission() async =>
      parsePermission(await _call<String>('requestPermission'));

  @override
  Future<bool> isEnabled() => _call<bool>('bluetoothEnabled');

  @override
  Future<List<PairedPrinter>> pairedDevices() async {
    final list = await _call<List<Object?>>('pairedDevices');
    return [
      for (final e in list)
        if (e is Map) PairedPrinter.fromMap(e),
    ];
  }

  @override
  Future<PrinterDiagnostics> diagnostics() async =>
      PrinterDiagnostics.fromMap(await _call<Map<Object?, Object?>>('diagnostics'));

  @override
  Future<void> openAppSettings() => _call<bool>('openAppSettings');

  @override
  Future<void> openBluetoothSettings() => _call<bool>('openBluetoothSettings');

  @override
  Future<void> open(String address, ConnectMethod method) =>
      _call<String>('open', {'address': address, 'method': method.name});

  @override
  Future<void> write(Uint8List bytes) => _call<void>('write', {'bytes': bytes});

  @override
  Future<void> close() async {
    try {
      await _c.invokeMethod<void>('close');
    } catch (_) {}
  }
}

/// The chosen printer and how to talk to it. Saved on the phone (not secret).
class PrinterSettings {
  const PrinterSettings({
    this.address,
    this.name = '',
    this.paperMm = 58,
    this.dark = false,
    this.compat = false,
    this.method,
  });

  final String? address;
  final String name;

  /// 58 (384 dots) or 80 (576 dots).
  final int paperMm;
  final bool dark;

  /// Compatibility mode: ESC * bit image instead of GS v 0.
  final bool compat;

  /// The connection method that worked last time for this printer.
  final ConnectMethod? method;

  bool get hasPrinter => address != null && address!.isNotEmpty;
  int get dots => dotsForPaper(paperMm);
  Darkness get darkness => dark ? Darkness.dark : Darkness.normal;

  PrinterSettings copyWith({
    Object? address = _keep,
    String? name,
    int? paperMm,
    bool? dark,
    bool? compat,
    Object? method = _keep,
  }) =>
      PrinterSettings(
        address: identical(address, _keep) ? this.address : address as String?,
        name: name ?? this.name,
        paperMm: paperMm ?? this.paperMm,
        dark: dark ?? this.dark,
        compat: compat ?? this.compat,
        method: identical(method, _keep) ? this.method : method as ConnectMethod?,
      );

  static const _keep = Object();

  Map<String, Object?> toJson() => {
        'address': address,
        'name': name,
        'paper_mm': paperMm,
        'dark': dark,
        'compat': compat,
        'method': method?.name,
      };

  factory PrinterSettings.fromJson(Object? json) {
    if (json is! Map) return const PrinterSettings();
    final addr = json['address'];
    return PrinterSettings(
      address: addr is String && addr.isNotEmpty ? addr : null,
      name: json['name'] is String ? json['name'] as String : '',
      paperMm: json['paper_mm'] == 80 ? 80 : 58,
      dark: json['dark'] == true,
      compat: json['compat'] == true,
      method: [
        for (final m in ConnectMethod.values)
          if (m.name == json['method']) m
      ].firstOrNull,
    );
  }
}

/// Remembers the [PrinterSettings] between runs.
class PrinterSettingsStore {
  PrinterSettingsStore(this._store);
  final SecureStore _store;
  static const _key = 'printer_settings';

  Future<PrinterSettings> load() async {
    try {
      final raw = await _store.read(_key);
      if (raw == null) return const PrinterSettings();
      return PrinterSettings.fromJson(jsonDecode(raw));
    } catch (_) {
      return const PrinterSettings();
    }
  }

  Future<void> save(PrinterSettings s) =>
      _store.write(_key, jsonEncode(s.toJson()));

  static const _styleKey = 'slip_style';

  /// The slip style the worker chose last (shared by the slip screen, the
  /// card's Print button and family "Print all"); [fallback] = the customer's
  /// default until a choice was made.
  Future<SlipStyle> loadStyle(SlipStyle fallback) async {
    try {
      return SlipStyle.parse(await _store.read(_styleKey), fallback);
    } catch (_) {
      return fallback;
    }
  }

  Future<void> saveStyle(SlipStyle style) => _store.write(_styleKey, style.name);

  static const _languageKey = 'slip_language';

  /// The language of every slip that leaves the phone (Bluetooth, PDF, Share, WhatsApp): the
  /// worker's last choice, the mother tongue until then.
  Future<SlipLanguage> loadLanguage() async {
    try {
      return SlipLanguage.parse(await _store.read(_languageKey));
    } catch (_) {
      return SlipLanguage.motherTongue;
    }
  }

  Future<void> saveLanguage(SlipLanguage language) =>
      _store.write(_languageKey, language.name);
}

/// Progress of a Bluetooth print.
typedef PrintProgress = void Function(int sentBytes, int totalBytes);

/// Sends [slips] to the printer in [settings]. Connection: remembered method first, then the
/// fallbacks. Small chunks with short pauses (these printers have tiny buffers). Always closes
/// the connection. Returns how it connected, so the caller can remember the method.
Future<ConnectResult> printSlipsOverBluetooth(
  BluetoothPrinter printer,
  PrinterSettings settings,
  List<MonoImage> slips, {
  PrintProgress? onProgress,
  int chunkSize = 512,
  Duration chunkDelay = const Duration(milliseconds: 15),
  Duration settle = const Duration(milliseconds: 600),
  Duration retryPause = const Duration(milliseconds: 800),
}) async {
  if (!settings.hasPrinter) {
    throw const BluetoothPrintException(PrinterProblem.notPaired);
  }
  final cmds = buildPrintJob(slips,
      compat: settings.compat, dark: settings.dark, feedLines: 4);
  final total = cmds.fold<int>(0, (a, c) => a + c.length);
  var state = await printer.permissionState();
  if (state != BtPermission.granted) state = await printer.requestPermission();
  if (state != BtPermission.granted) {
    throw BluetoothPrintException(state == BtPermission.permanentlyDenied
        ? PrinterProblem.permissionPermanentlyDenied
        : PrinterProblem.permissionDenied);
  }
  final connected = await connectWithFallback(printer, settings.address!,
      preferred: settings.method, pause: retryPause);
  try {
    var sent = 0;
    for (final piece in chunkBytes(cmds, chunkSize)) {
      await printer.write(piece);
      sent += piece.length;
      onProgress?.call(sent, total);
      if (chunkDelay > Duration.zero) await Future<void>.delayed(chunkDelay);
    }
    // let the printer finish its buffer before the link is dropped
    if (settle > Duration.zero) await Future<void>.delayed(settle);
  } finally {
    await printer.close();
  }
  return connected;
}
