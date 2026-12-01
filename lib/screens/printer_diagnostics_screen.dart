import 'package:flutter/material.dart';

import '../services/app_services.dart';
import '../services/bluetooth_printer.dart';

/// Everything about Bluetooth on this phone, in plain lines, to be photographed when a printer
/// cannot be found or connected: Bluetooth on/off, permission, Android version, every paired
/// device with its type and class, the chosen printer and how the last connection went.
class PrinterDiagnosticsScreen extends StatefulWidget {
  const PrinterDiagnosticsScreen({super.key});

  @override
  State<PrinterDiagnosticsScreen> createState() =>
      _PrinterDiagnosticsScreenState();
}

class _PrinterDiagnosticsScreenState extends State<PrinterDiagnosticsScreen> {
  List<String>? _lines;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _load();
  }

  Future<void> _load() async {
    final s = AppScope.of(context);
    setState(() => _lines = null);
    List<String> lines;
    try {
      final d = await s.printer.diagnostics();
      final saved = await s.printerSettings.load();
      lines = d.lines(saved: saved, lastConnect: LastConnect.text);
    } on BluetoothPrintException catch (e) {
      lines = ['Could not read Bluetooth state:', e.message];
    } catch (e) {
      lines = ['Could not read Bluetooth state: $e'];
    }
    lines = [...lines, ...await _voiceLines(s)];
    if (mounted) setState(() => _lines = lines);
  }

  /// Voice search: recogniser apps found, the last result code, the language used.
  Future<List<String>> _voiceLines(AppServices s) async {
    try {
      final packages = await s.voice.recognizers();
      final r = s.voiceRunner;
      final offline = await s.searchSettings.loadPreferOffline();
      final remembered = await s.searchSettings.loadPackage();
      return [
        '',
        '--- Voice search ---',
        'Recognizer apps found: ${packages.isEmpty ? 'none' : packages.join(', ')}',
        'Remembered recognizer: ${remembered ?? '-'}',
        'Prefer offline: ${offline ? 'ON' : 'off'}',
        'Language used last: ${r.lastLanguage == null ? '-' : r.lastLanguage!.tag}',
        'Last result code: ${r.lastCode ?? '-'} (-1 ok, 0 canceled, 1 no match, 2 network, 3 audio, 4 server, 5 client)',
        if (r.lastAttempts.isEmpty)
          'Attempts: none yet (tap a mic on the search screen first)',
        for (final (i, a) in r.lastAttempts.indexed) 'Attempt ${i + 1}: $a',
      ];
    } catch (e) {
      return ['', '--- Voice search ---', 'Could not read voice state: $e'];
    }
  }

  @override
  Widget build(BuildContext context) {
    final lines = _lines;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Printer diagnostics'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: _load,
          ),
        ],
      ),
      body: lines == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Text(
                  'If printing still fails, take a photo of this whole screen '
                  '(scroll down if it does not fit).',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 12),
                for (final l in lines)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                      l,
                      key: const ValueKey('diag-line'),
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 14,
                        height: 1.3,
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}
