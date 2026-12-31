import 'package:flutter/material.dart';

import '../l10n/app_text.dart';
import '../models/slip_design.dart';
import '../services/app_services.dart';
import '../services/bluetooth_printer.dart';
import '../services/print_job.dart';
import '../services/slip_capture.dart';
import '../services/slip_data.dart';
import '../services/voice_input.dart';
import '../widgets/slip_style_toggle.dart';
import '../widgets/slip_widget.dart';
import '../widgets/whatsapp_setting.dart';
import 'printer_diagnostics_screen.dart';

final RegExp _mac = RegExp(r'^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$');

/// Pick the Bluetooth printer (once), set paper width / darkness / compatibility mode,
/// and print a test slip. Lists EVERY paired device (likely printers first) and always says
/// the real reason when nothing can be listed (permission, Bluetooth off, nothing paired).
class PrinterSetupScreen extends StatefulWidget {
  const PrinterSetupScreen({super.key});

  @override
  State<PrinterSetupScreen> createState() => _PrinterSetupScreenState();
}

class _PrinterSetupScreenState extends State<PrinterSetupScreen>
    with WidgetsBindingObserver {
  PrinterSettings _settings = const PrinterSettings();
  SlipStyle _style = SlipStyle.photo;
  SlipLanguage _language = SlipLanguage.motherTongue;
  VoiceLanguage _voiceLang = VoiceLanguage.native;
  bool _fuzzy = true;
  bool _preferOffline = false;
  bool _supported = true;
  BtPermission? _perm;
  bool? _btOn;
  List<PairedPrinter>? _devices;
  String? _listError;
  bool _loading = false;
  bool _choosing = false; // showing the list although a printer is saved
  bool _printing = false;
  double? _progress;
  String? _status;
  bool _started = false;
  final _manual = TextEditingController();
  String? _manualError;

  final _slipKey = GlobalKey();
  final _photoKey = GlobalKey();
  final _symbolKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _manual.dispose();
    super.dispose();
  }

  /// Back from the app settings / Bluetooth settings: look again.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _started && (_showList)) {
      _refresh(ask: false);
    }
  }

  bool get _showList => !_settings.hasPrinter || _choosing;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _init();
  }

  Future<void> _init() async {
    final s = AppScope.of(context);
    final saved = await s.printerSettings.load();
    if (!mounted) return;
    final style = await s.printerSettings.loadStyle(s.slipDesign.defaultStyle);
    final language = await s.printerSettings.loadLanguage();
    if (!mounted) return;
    final lang = await s.searchSettings.loadLanguage();
    final fuzzy = await s.searchSettings.loadFuzzy();
    final offline = await s.searchSettings.loadPreferOffline();
    if (!mounted) return;
    setState(() {
      _preferOffline = offline;
      _settings = saved;
      _style = style;
      _language = language;
      _voiceLang = lang;
      _fuzzy = fuzzy;
    });
    for (final bytes in [s.slipDesign.leaderPhoto, s.slipDesign.symbol]) {
      if (bytes != null) {
        await precacheImage(MemoryImage(bytes), context, onError: (_, _) {});
      }
    }
    if (!saved.hasPrinter) await _refresh(ask: true);
  }

  Future<void> _save(PrinterSettings v) async {
    setState(() => _settings = v);
    await AppScope.of(context).printerSettings.save(v);
  }

  /// Looks at Bluetooth, the permission and the paired devices, in that order, so the screen
  /// can always say what is actually wrong. With [ask] the permission dialog is shown.
  Future<void> _refresh({required bool ask}) async {
    final printer = AppScope.of(context).printer;
    setState(() {
      _loading = true;
      _listError = null;
    });
    try {
      _supported = await printer.isSupported();
      if (!_supported) {
        _devices = null;
        return;
      }
      var perm = await printer.permissionState();
      if (perm == BtPermission.denied && ask) {
        perm = await printer.requestPermission();
      }
      _perm = perm;
      if (perm != BtPermission.granted) {
        _devices = null;
        return;
      }
      _btOn = await printer.isEnabled();
      if (_btOn != true) {
        _devices = null;
        return;
      }
      _devices = sortPairedDevices(await printer.pairedDevices());
    } on BluetoothPrintException catch (e) {
      _devices = null;
      _listError = e.fullMessage;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _choose(String name, String address) async {
    await _save(_settings.copyWith(address: address, name: name, method: null));
    if (mounted) setState(() => _choosing = false);
  }

  void _useManual() {
    final v = _manual.text.trim().toUpperCase();
    if (!_mac.hasMatch(v)) {
      setState(() => _manualError = 'Type the address like 00:11:22:33:44:55');
      return;
    }
    setState(() => _manualError = null);
    _choose('Printer $v', v);
  }

  Future<void> _testPrint() async {
    final s = AppScope.of(context);
    setState(() {
      _printing = true;
      _progress = null;
      _status = 'Connecting to the printer…';
    });
    try {
      await WidgetsBinding.instance.endOfFrame;
      final mono = await captureBoundaryMono(
        _slipKey,
        photoKey: _photoKey,
        symbolKey: _symbolKey,
        darkness: _settings.darkness,
      );
      final msg = await sendSlips(
        s,
        _settings,
        [mono],
        onProgress: (sent, total) {
          if (!mounted) return;
          setState(() {
            _progress = sent / total;
            _status = 'Printing… ${(100 * sent / total).floor()}%';
          });
        },
      );
      final fresh = await s.printerSettings
          .load(); // remembers the connection method
      if (mounted) {
        setState(() {
          _settings = fresh;
          _status = 'Test slip: $msg';
        });
      }
    } on BluetoothPrintException catch (e) {
      if (mounted) setState(() => _status = e.fullMessage);
    } catch (e) {
      if (mounted) setState(() => _status = 'Could not print: $e');
    } finally {
      if (mounted) setState(() => _printing = false);
    }
  }

  SlipData _sample(AppServices s) {
    final d = s.slipDesign;
    final t = d.textsIn(_language);
    final own = tr.sampleSlipLabels;
    return SlipData(
      party: t.party,
      election: t.election,
      leaderName: t.leaderName,
      voteTime: t.voteTime,
      title: t.title,
      symbolCaption: _language.texts.symbolCaption,
      footer: t.footer,
      leaderPhoto: d.leaderPhoto,
      symbol: d.symbol,
      rowId: 0,
      fields: [
        for (final (column, label, value, native) in [
          ('serial_no', 'Voter Serial No', '25', '25'),
          ('ward_no', 'Ward No', '1', '1'),
          ('voter_id', 'Id Card', 'ABC1234567', 'ABC1234567'),
          ('name_hi', 'Name', 'SAMPLE VOTER', tr.sampleVoter),
          (
            'relative_name_hi',
            'Relative Name',
            'SAMPLE RELATIVE WITH A LONG NAME',
            tr.sampleRelative
          ),
          ('age', 'Age', '42', '42'),
          ('gender_en', 'Sex', 'Female', tr.genderFemale),
          ('ps_no', 'Booth No', '7', '7'),
          (
            'polling_station',
            'Booth',
            'Government School, Sector 22',
            tr.sampleBooth
          ),
        ])
          _language == SlipLanguage.english
              ? SlipField(label, value)
              : SlipField(own[column]!, native),
      ],
    );
  }

  // ------------------------------------------------------------------ pieces

  Widget _card(
    String key,
    String title,
    String text,
    List<Widget> buttons, {
    bool error = true,
  }) {
    final theme = Theme.of(context);
    final color = error
        ? theme.colorScheme.errorContainer
        : theme.colorScheme.secondaryContainer;
    final on = error
        ? theme.colorScheme.onErrorContainer
        : theme.colorScheme.onSecondaryContainer;
    return Container(
      key: ValueKey(key),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: theme.textTheme.titleSmall?.copyWith(
              color: on,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(text, style: TextStyle(color: on)),
          if (buttons.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 4, children: buttons),
          ],
        ],
      ),
    );
  }

  /// The real reason the list is empty, with the button that fixes it.
  List<Widget> _statusCards() {
    final printer = AppScope.of(context).printer;
    if (_loading) return const [];
    if (!_supported) {
      return [
        _card(
          'status-unsupported',
          'No Bluetooth',
          'This phone has no Bluetooth, so it cannot print to a Bluetooth printer. '
              'Use "Other printer / Save PDF" on the slip screen.',
          const [],
        ),
      ];
    }
    if (_perm == BtPermission.denied) {
      return [
        _card(
          'status-permission',
          'Bluetooth permission needed',
          'To see your paired printers the app needs the "Nearby devices" permission.',
          [
            FilledButton(
              key: const ValueKey('allow-permission'),
              onPressed: () => _refresh(ask: true),
              child: const Text('Allow'),
            ),
          ],
        ),
      ];
    }
    if (_perm == BtPermission.permanentlyDenied) {
      return [
        _card(
          'status-permission-blocked',
          'Bluetooth permission is blocked',
          'The phone will not ask again. Open the app settings, then Permissions > '
              'Nearby devices > Allow, and come back here.',
          [
            FilledButton(
              key: const ValueKey('open-app-settings'),
              onPressed: printer.openAppSettings,
              child: const Text('Open app settings'),
            ),
          ],
        ),
      ];
    }
    if (_btOn == false) {
      return [
        _card(
          'status-bt-off',
          'Bluetooth is off',
          'Switch Bluetooth on, then come back here.',
          [
            FilledButton(
              onPressed: printer.openBluetoothSettings,
              child: const Text('Open Bluetooth settings'),
            ),
          ],
        ),
      ];
    }
    if (_listError != null) {
      return [
        _card(
          'printer-problem',
          'Could not read the paired devices',
          _listError!,
          [
            FilledButton(
              onPressed: () => _refresh(ask: false),
              child: const Text('Try again'),
            ),
          ],
        ),
      ];
    }
    if (_devices != null && _devices!.isEmpty) {
      return [
        _card(
          'status-none-paired',
          'Android reports 0 paired devices',
          'Permission is OK and Bluetooth is on, but the phone lists no paired device. '
              'Pair the printer in the phone Bluetooth settings (PIN 0000 or 1234), '
              'then tap Refresh. You can also type the printer address below.',
          [
            FilledButton(
              onPressed: printer.openBluetoothSettings,
              child: const Text('Open Bluetooth settings'),
            ),
          ],
          error: false,
        ),
      ];
    }
    return const [];
  }

  Widget _deviceTile(PairedPrinter d) {
    final theme = Theme.of(context);
    return ListTile(
      key: ValueKey('paired-${d.address}'),
      leading: Icon(d.likelyPrinter ? Icons.print : Icons.bluetooth),
      title: Text(d.displayName),
      subtitle: Text(
        '${d.address}  ·  ${d.type}${d.hasSpp ? '  ·  serial port' : ''}',
      ),
      trailing: d.likelyPrinter
          ? Chip(
              label: const Text('Likely printer'),
              visualDensity: VisualDensity.compact,
              backgroundColor: theme.colorScheme.primaryContainer,
            )
          : null,
      selected: d.address == _settings.address,
      onTap: () => _choose(d.displayName, d.address),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final theme = Theme.of(context);
    final showList = _showList;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Bluetooth printer'),
        actions: [
          IconButton(
            key: const ValueKey('diagnostics'),
            tooltip: 'Diagnostics',
            icon: const Icon(Icons.info_outline),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const PrinterDiagnosticsScreen(),
              ),
            ),
          ),
        ],
      ),
      // not a lazy ListView: the sample slip must always exist to be captured
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.primaryContainer,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                'First pair the printer in the phone Bluetooth settings '
                '(PIN is usually 0000 or 1234). Then choose it here, once.',
                style: TextStyle(color: theme.colorScheme.onPrimaryContainer),
              ),
            ),
            const SizedBox(height: 16),
            if (!showList)
              ListTile(
                key: const ValueKey('chosen-printer'),
                leading: const Icon(Icons.print),
                title: Text(
                  _settings.name.isEmpty ? 'Printer' : _settings.name,
                ),
                subtitle: Text(
                  '${_settings.address ?? ''}${_settings.method == null ? '' : '  ·  connects via ${_settings.method!.name}'}',
                ),
                trailing: TextButton(
                  key: const ValueKey('change-printer'),
                  onPressed: _printing
                      ? null
                      : () {
                          setState(() => _choosing = true);
                          _refresh(ask: true);
                        },
                  child: const Text('Change printer'),
                ),
              )
            else ...[
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Paired Bluetooth devices',
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('refresh'),
                    tooltip: 'Refresh',
                    onPressed: _loading ? null : () => _refresh(ask: true),
                    icon: const Icon(Icons.refresh),
                  ),
                  IconButton(
                    key: const ValueKey('open-bt-settings'),
                    tooltip: 'Open Bluetooth settings',
                    onPressed: s.printer.openBluetoothSettings,
                    icon: const Icon(Icons.settings_bluetooth),
                  ),
                ],
              ),
              if (_loading) const LinearProgressIndicator(),
              ..._statusCards(),
              for (final d in _devices ?? const <PairedPrinter>[])
                _deviceTile(d),
              ExpansionTile(
                key: const ValueKey('manual-address'),
                tilePadding: EdgeInsets.zero,
                title: const Text('Printer not in the list?'),
                children: [
                  TextField(
                    key: const ValueKey('manual-field'),
                    controller: _manual,
                    textCapitalization: TextCapitalization.characters,
                    decoration: InputDecoration(
                      labelText: 'Printer address (MAC)',
                      hintText: '00:11:22:33:44:55',
                      errorText: _manualError,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton(
                      key: const ValueKey('use-manual'),
                      onPressed: _useManual,
                      child: const Text('Use this address'),
                    ),
                  ),
                ],
              ),
            ],
            const Divider(height: 32),
            Text('Paper width', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            SegmentedButton<int>(
              key: const ValueKey('paper-width'),
              segments: const [
                ButtonSegment(value: 58, label: Text('58 mm (384 dots)')),
                ButtonSegment(value: 80, label: Text('80 mm (576 dots)')),
              ],
              selected: {_settings.paperMm},
              onSelectionChanged: (v) =>
                  _save(_settings.copyWith(paperMm: v.first)),
            ),
            SwitchListTile(
              key: const ValueKey('dark-switch'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Dark printing'),
              subtitle: const Text(
                'Blacker text. Use if the print looks faint.',
              ),
              value: _settings.dark,
              onChanged: (v) => _save(_settings.copyWith(dark: v)),
            ),
            SwitchListTile(
              key: const ValueKey('compat-switch'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Compatibility mode'),
              subtitle: const Text(
                'Turn on only if the printer prints garbage or nothing. Slower.',
              ),
              value: _settings.compat,
              onChanged: (v) => _save(_settings.copyWith(compat: v)),
            ),
            const Divider(height: 32),
            Text('Slip style', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Used by the Print buttons on the voter cards and family "Print all". '
              'The WhatsApp image always has the photo.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            SlipStyleToggle(
              key: const ValueKey('default-slip-style'),
              value: _style,
              onChanged: (v) {
                setState(() => _style = v);
                s.printerSettings.saveStyle(v);
              },
            ),
            const SizedBox(height: 16),
            Text('Slip language', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Used for every slip: Bluetooth, PDF, Share and WhatsApp.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            SlipLanguageToggle(
              key: const ValueKey('default-slip-language'),
              value: _language,
              onChanged: (v) {
                setState(() => _language = v);
                s.printerSettings.saveLanguage(v);
              },
            ),
            const Divider(height: 32),
            Text('Search', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Voice search language (the mic buttons on the search screen)',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            SegmentedButton<VoiceLanguage>(
              key: const ValueKey('voice-language-setting'),
              showSelectedIcon: false,
              segments: [
                ButtonSegment(
                  value: VoiceLanguage.native,
                  label: Text(tr.nativeName),
                ),
                const ButtonSegment(
                  value: VoiceLanguage.english,
                  label: Text('English'),
                ),
              ],
              selected: {_voiceLang},
              onSelectionChanged: (v) {
                setState(() => _voiceLang = v.first);
                s.searchSettings.saveLanguage(v.first);
              },
            ),
            SwitchListTile(
              key: const ValueKey('voice-offline-switch'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Voice: Prefer offline'),
              subtitle: const Text(
                'Off (recommended): the voice recogniser uses internet or its offline pack, '
                'whichever it has. On: asks for the offline pack first (retries without it if that fails).',
              ),
              value: _preferOffline,
              onChanged: (v) {
                setState(() => _preferOffline = v);
                s.searchSettings.savePreferOffline(v);
              },
            ),
            SwitchListTile(
              key: const ValueKey('fuzzy-switch'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Similar-sounding names'),
              subtitle: Text(
                'Also find ${tr.similarExample} when you type ${tr.similarTyped}, Suneel for Sunil. Exact matches come first.',
              ),
              value: _fuzzy,
              onChanged: (v) {
                setState(() => _fuzzy = v);
                s.repository.fuzzy = v;
                s.searchSettings.saveFuzzy(v);
              },
            ),
            const Divider(height: 32),
            const WhatsAppSetting(),
            const Divider(height: 32),
            Text('Sample slip', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Container(
              color: Colors.grey.shade300,
              padding: const EdgeInsets.all(12),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Material(
                  elevation: 2,
                  color: Colors.white,
                  child: RepaintBoundary(
                    key: _slipKey,
                    child: SlipWidget(
                      data: _sample(s),
                      style: _style,
                      width: _settings.dots.toDouble(),
                      photoKey: _photoKey,
                      symbolKey: _symbolKey,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            if (_printing) LinearProgressIndicator(value: _progress),
            if (_status != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(_status!, key: const ValueKey('print-status')),
              ),
            FilledButton.icon(
              key: const ValueKey('test-print'),
              onPressed: _printing || !_settings.hasPrinter ? null : _testPrint,
              icon: const Icon(Icons.print),
              label: const Text('Test print'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
