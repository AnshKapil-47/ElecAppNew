import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';

import '../models/slip_design.dart';
import '../models/voter.dart';
import '../services/app_services.dart';
import '../services/bluetooth_printer.dart';
import '../services/print_job.dart';
import '../services/slip_capture.dart';
import '../services/slip_data.dart';
import '../services/slip_output.dart';
import '../services/slip_pdf.dart';
import '../widgets/slip_style_toggle.dart';
import '../widgets/slip_widget.dart';
import '../widgets/voted_button.dart';
import 'printer_setup_screen.dart';

/// Preview of one or more voter slips, with Bluetooth Print, Print and Share.
///
/// Each slip is a [SlipWidget]; printing/sharing first captures every slip as an
/// image (so Hindi and Punjabi are rendered by Flutter, never drawn into the PDF as text).
class SlipScreen extends StatefulWidget {
  const SlipScreen({super.key, required this.voters, this.autoPrint = false});

  final List<Voter> voters;

  /// Print to the Bluetooth printer as soon as the screen is ready (the Print
  /// button of a voter card), then go back to the list when it worked.
  final bool autoPrint;

  @override
  State<SlipScreen> createState() => _SlipScreenState();
}

class _SlipScreenState extends State<SlipScreen> {
  late final List<GlobalKey> _keys =
      List.generate(widget.voters.length, (_) => GlobalKey());
  late final List<GlobalKey> _photoKeys =
      List.generate(widget.voters.length, (_) => GlobalKey());
  late final List<GlobalKey> _symbolKeys =
      List.generate(widget.voters.length, (_) => GlobalKey());
  late List<SlipData> _slips;
  PrinterSettings _settings = const PrinterSettings();
  SlipStyle _style = SlipStyle.photo;
  SlipLanguage _language = SlipLanguage.motherTongue;
  bool _styleLoaded = false;
  bool _started = false;
  String? _busy; // what we are doing, or null
  String _busyText = '';
  double? _progress;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final s = AppScope.of(context);
    _slips = _build(s);
    // Decode the slip images now so a slip is never captured before they are ready.
    _precache(context);
    _style = s.slipDesign.defaultStyle;
    _loadPrefs(s);
  }

  /// The slips in the chosen language.
  List<SlipData> _build(AppServices s) => [
        for (final v in widget.voters)
          SlipData.of(s.repository, v, design: s.slipDesign, language: _language)
      ];

  /// Printer, slip style and slip language as saved on this phone.
  Future<void> _loadSaved(AppServices s) async {
    final v = await s.printerSettings.load();
    final style = await s.printerSettings.loadStyle(s.slipDesign.defaultStyle);
    final language = await s.printerSettings.loadLanguage();
    if (!mounted) return;
    setState(() {
      _settings = v;
      _style = style;
      _language = language;
      _slips = _build(s);
      _styleLoaded = true;
    });
  }

  Future<void> _loadPrefs(AppServices s) async {
    await _loadSaved(s);
    if (!mounted) return;
    if (widget.autoPrint) {
      await WidgetsBinding.instance.endOfFrame; // lay out at the printer's width first
      if (mounted && _hasContent && await _printMain() && mounted) {
        Navigator.of(context).maybePop();
      }
    }
  }

  void _setStyle(SlipStyle v) {
    setState(() => _style = v);
    AppScope.of(context).printerSettings.saveStyle(v); // remembered on this device
  }

  void _setLanguage(SlipLanguage v) {
    final s = AppScope.of(context);
    setState(() {
      _language = v;
      _slips = _build(s);
    });
    s.printerSettings.saveLanguage(v);
  }

  bool get _full => _style == SlipStyle.photo;

  Future<void> _precache(BuildContext context) async {
    final d = AppScope.of(context).slipDesign;
    for (final bytes in [d.leaderPhoto, d.symbol]) {
      if (bytes != null) {
        await precacheImage(MemoryImage(bytes), context, onError: (_, _) {});
      }
    }
  }

  bool get _hasContent => _slips.any((s) => _full ? s.hasContent : s.fields.isNotEmpty);

  /// A slip is laid out at the printer's dot width: 384 (58 mm) or 576 (80 mm).
  double get _width => _settings.dots.toDouble();

  Future<List<SlipImage>> _captureAll() async {
    final images = <SlipImage>[];
    await _precache(context);
    await WidgetsBinding.instance.endOfFrame;
    final ratio = 1152 / _width; // Share / Android Print: 1152 px wide
    for (var i = 0; i < _keys.length; i++) {
      final png = await captureBoundaryPng(_keys[i], pixelRatio: ratio);
      images.add(SlipImage('slip_${_slips[i].rowId}.png', png));
      await Future<void>.delayed(Duration.zero); // keep the UI responsive
    }
    return images;
  }

  Future<void> _run(String what, Future<void> Function(AppServices s) job,
      {String? text}) async {
    final s = AppScope.of(context);
    setState(() {
      _busy = what;
      _busyText = text ?? (what == 'print' ? 'Preparing to print…' : 'Preparing to share…');
      _progress = null;
    });
    try {
      await job(s);
    } on BluetoothPrintException catch (e) {
      if (mounted) _snack(e.fullMessage, help: true);
    } catch (e, st) {
      // Error text and stack only (never voter data) so a failure can be found in logcat.
      if (kDebugMode) debugPrint('Slip $what failed: $e\n$st');
      if (mounted) _snack('Could not $what: $e');
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  void _snack(String message, {bool help = false}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
          content: Text(message),
          duration: const Duration(seconds: 10),
          action: help
              ? SnackBarAction(label: 'Printer help', onPressed: _openSetup)
              : null));
  }

  /// The message after a successful print, with a one-tap "Mark voted" (printing itself never
  /// marks anybody).
  void _printed(String message) {
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
          key: const ValueKey('printed'),
          content: Text(message),
          duration: const Duration(seconds: 10),
          persist: false, // closes by itself although it has a button
          action: markVotedAction(
              messenger, AppScope.of(context).voted, widget.voters)));
  }

  Future<void> _print() => _run('print', (s) async {
        final pngs = [for (final i in await _captureAll()) i.png];
        final done = await s.slipOutput.printPdf(
          (format) => buildSlipsPdfInBackground(pngs, format),
          name: pngs.length == 1 ? 'Voter slip' : '${pngs.length} voter slips',
        );
        if (done && mounted) _printed('Printed or saved as PDF.');
      });

  Future<void> _share() => _run('share', (s) async {
        await s.slipOutput.shareImages(await _captureAll());
      });

  Future<void> _openSetup() async {
    final s = AppScope.of(context);
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const PrinterSetupScreen()));
    if (mounted) await _loadSaved(s); // style and language can be changed there too
  }

  /// The main Print button: prints straight to the selected Bluetooth printer. With a saved printer it
  /// prints at once; otherwise the printer screen opens first, then it prints.
  /// Returns true when the slips were sent.
  Future<bool> _printMain() async {
    final s = AppScope.of(context);
    var settings = await s.printerSettings.load();
    if (!settings.hasPrinter) {
      if (!mounted) return false;
      await _openSetup();
      if (!mounted) return false;
      settings = await s.printerSettings.load();
      if (!settings.hasPrinter) return false;
    }
    var sent = false;
    if (settings.paperMm != _settings.paperMm) {
      setState(() => _settings = settings);
      await WidgetsBinding.instance.endOfFrame; // re-layout at the new width
    }
    await _run('bluetooth', (s) async {
      await _precache(context);
      await WidgetsBinding.instance.endOfFrame;
      final monos = [
        for (var i = 0; i < _keys.length; i++)
          await captureBoundaryMono(_keys[i],
              photoKey: _full ? _photoKeys[i] : null,
              symbolKey: _full ? _symbolKeys[i] : null,
              darkness: settings.darkness)
      ];
      if (mounted) setState(() => _busyText = 'Printing…');
      try {
        final msg = await sendSlips(s, settings, monos, onProgress: (sent, total) {
          if (!mounted) return;
          setState(() {
            _progress = sent / total;
            _busyText = 'Printing… ${(100 * sent / total).floor()}%';
          });
        });
        sent = true;
        final fresh = await s.printerSettings.load(); // remembers the connection method
        if (mounted) {
          setState(() => _settings = fresh);
          _printed(msg);
        }
      } on BluetoothPrintException catch (e) {
        if (!mounted) return;
        setState(() => _busy = null); // no progress bar behind the dialog
        switch (await _failureDialog(e, settings)) {
          case _Retry.compat:
            if (mounted) {
              setState(() {
                _busy = 'bluetooth';
                _busyText = 'Trying compatibility mode…';
                _progress = null;
              });
            }
            final compat = settings.copyWith(compat: true);
            try {
              final msg = await sendSlips(s, compat, monos);
              await s.printerSettings.save(compat); // it worked: keep it on
              sent = true;
              if (mounted) {
                setState(() => _settings = compat);
                _printed('$msg Compatibility mode worked and is now on.');
              }
            } on BluetoothPrintException catch (e2) {
              if (mounted) _snack(e2.fullMessage, help: true);
            }
          case _Retry.settings:
            await _openSetup();
          case _Retry.close:
            break;
        }
      }
    }, text: 'Connecting to the printer…');
    return sent;
  }

  /// Printing failed: say why; offer compatibility mode (when it could help) and the printer settings.
  Future<_Retry> _failureDialog(
      BluetoothPrintException e, PrinterSettings settings) async {
    final canCompat = !settings.compat &&
        (e.problem == PrinterProblem.unreachable || e.problem == PrinterProblem.writeFailed);
    final r = await showDialog<_Retry>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('print-failed'),
        title: const Text('Could not print'),
        content: SingleChildScrollView(child: Text(e.fullMessage)),
        actions: [
          if (canCompat)
            TextButton(
                key: const ValueKey('try-compat'),
                onPressed: () => Navigator.pop(ctx, _Retry.compat),
                child: const Text('Try compatibility mode')),
          TextButton(
              key: const ValueKey('open-printer-settings'),
              onPressed: () => Navigator.pop(ctx, _Retry.settings),
              child: const Text('Printer settings')),
        ],
      ),
    );
    return r ?? _Retry.close;
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.voters.length;
    final busy = _busy != null;
    return Scaffold(
      appBar: AppBar(
        title: Text(n == 1 ? 'Voter slip' : '$n voter slips'),
        actions: [
          IconButton(
            key: const ValueKey('printer-settings'),
            tooltip: 'Printer settings',
            icon: const Icon(Icons.settings_bluetooth),
            onPressed: busy ? null : _openSetup,
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Container(
              color: Colors.grey.shade300,
              width: double.infinity,
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    if (!_hasContent)
                      const Padding(
                        padding: EdgeInsets.all(24),
                        child: Text('This dataset has no printable fields set.'),
                      ),
                    for (var i = 0; i < n; i++)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 16),
                        // Scale the preview down on narrow screens; the capture
                        // below is always the full-size slip.
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Material(
                            elevation: 2,
                            color: Colors.white,
                            child: RepaintBoundary(
                              key: _keys[i],
                              child: SlipWidget(
                                data: _slips[i],
                                width: _width,
                                style: _style,
                                photoKey: _photoKeys[i],
                                symbolKey: _symbolKeys[i],
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (busy) ...[
                    LinearProgressIndicator(value: _progress),
                    const SizedBox(height: 8),
                    Text(_busyText),
                    const SizedBox(height: 8),
                  ],
                  SizedBox(
                    width: double.infinity,
                    child: SlipStyleToggle(
                      key: const ValueKey('slip-style'),
                      value: _style,
                      enabled: !busy && _styleLoaded,
                      onChanged: _setStyle,
                    ),
                  ),
                  const SizedBox(height: 4),
                  SizedBox(
                    width: double.infinity,
                    child: SlipLanguageToggle(
                      key: const ValueKey('slip-language'),
                      value: _language,
                      enabled: !busy && _styleLoaded,
                      onChanged: _setLanguage,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    key: const ValueKey('slip-voted'),
                    width: double.infinity,
                    child: VotedButton(voters: widget.voters),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      key: const ValueKey('print-main'),
                      onPressed: busy || !_hasContent ? null : _printMain,
                      icon: const Icon(Icons.print),
                      label: Text(n == 1 ? 'Print' : 'Print all'),
                      style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(52)),
                    ),
                  ),
                  InkWell(
                    key: const ValueKey('print-method'),
                    onTap: busy ? null : _openSetup,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(describePrinter(_settings),
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodySmall),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: busy || !_hasContent ? null : _share,
                          icon: const Icon(Icons.share),
                          label: const Text('Share'),
                          style: OutlinedButton.styleFrom(
                              minimumSize: const Size.fromHeight(48)),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: OutlinedButton.icon(
                          key: const ValueKey('print-other'),
                          onPressed: busy || !_hasContent ? null : _print,
                          icon: const Icon(Icons.picture_as_pdf),
                          label: const Text('Other printer / Save PDF',
                              textAlign: TextAlign.center),
                          style: OutlinedButton.styleFrom(
                              minimumSize: const Size.fromHeight(48)),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

enum _Retry { compat, settings, close }
