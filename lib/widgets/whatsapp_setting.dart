import 'package:flutter/material.dart';

import '../services/app_services.dart';
import '../services/whatsapp.dart';

/// Settings block: which WhatsApp the "WhatsApp Slip" button opens when both
/// WhatsApp and WhatsApp Business are installed.
class WhatsAppSetting extends StatefulWidget {
  const WhatsAppSetting({super.key});

  @override
  State<WhatsAppSetting> createState() => _WhatsAppSettingState();
}

class _WhatsAppSettingState extends State<WhatsAppSetting> {
  Set<WhatsAppApp> _installed = const {};
  WhatsAppApp? _choice;
  WhatsAppOptions _opts = const WhatsAppOptions();
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final w = AppScope.of(context).whatsapp;
    () async {
      final installed = await w.platform.installed();
      final choice = await w.settings.load();
      final opts = await w.options.load();
      if (mounted) {
        setState(() {
          _installed = installed;
          _choice = choice;
          _opts = opts;
        });
      }
    }();
  }

  Future<void> _set(WhatsAppApp? app) async {
    setState(() => _choice = app);
    await AppScope.of(context).whatsapp.settings.save(app);
  }

  Future<void> _setMode(WhatsAppMode m) async {
    setState(() => _opts = WhatsAppOptions(mode: m, delaySeconds: _opts.delaySeconds));
    await AppScope.of(context).whatsapp.options.saveMode(m);
  }

  Future<void> _setDelay(int seconds) async {
    setState(() => _opts = WhatsAppOptions(mode: _opts.mode, delaySeconds: seconds));
    await AppScope.of(context).whatsapp.options.saveDelay(seconds);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final String note;
    if (_installed.isEmpty) {
      note = 'WhatsApp is not installed on this phone.';
    } else if (_installed.length == 1) {
      note = '${_installed.first.label} is used (the only one installed).';
    } else {
      note = 'Both are installed. Choose which one opens, or be asked each time.';
    }
    return Column(
      key: const ValueKey('whatsapp-setting'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('WhatsApp for slips', style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(note, style: theme.textTheme.bodySmall),
        if (_installed.length > 1) ...[
          const SizedBox(height: 8),
          SegmentedButton<WhatsAppApp?>(
            key: const ValueKey('whatsapp-choice'),
            emptySelectionAllowed: false,
            segments: const [
              ButtonSegment(value: null, label: Text('Ask')),
              ButtonSegment(value: WhatsAppApp.whatsapp, label: Text('WhatsApp')),
              ButtonSegment(
                  value: WhatsAppApp.business, label: Text('Business')),
            ],
            selected: {_choice},
            onSelectionChanged: (v) => _set(v.first),
          ),
        ],
        const SizedBox(height: 12),
        Text('WhatsApp mode', style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
            switch (_opts.mode) {
              WhatsAppMode.auto =>
                'A greeting opens the chat, then the slip image follows by itself. '
                    'Tap Send on each.',
              WhatsAppMode.onReturn =>
                'A greeting opens the chat. Come back to the app and the slip image '
                    'follows (2 s banner with Cancel).',
              WhatsAppMode.textOnly => 'The slip is typed into the chat as text.',
            },
            style: theme.textTheme.bodySmall),
        const SizedBox(height: 8),
        RadioGroup<WhatsAppMode>(
          key: const ValueKey('whatsapp-mode'),
          groupValue: _opts.mode,
          onChanged: (v) {
            if (v != null) _setMode(v);
          },
          child: Column(
            children: [
              for (final (m, label) in [
                (WhatsAppMode.auto, 'Greeting, then slip image automatically'),
                (WhatsAppMode.onReturn,
                    'Greeting, then slip image when I return to the app'),
                (WhatsAppMode.textOnly, 'Text slip only'),
              ])
                RadioListTile<WhatsAppMode>(
                  key: ValueKey('mode-${m.name}'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: m,
                  title: Text(label),
                ),
            ],
          ),
        ),
        if (_opts.mode == WhatsAppMode.auto) ...[
          const SizedBox(height: 8),
          Text('Image delay after greeting', style: theme.textTheme.titleSmall),
          const SizedBox(height: 6),
          SegmentedButton<int>(
            key: const ValueKey('whatsapp-delay'),
            segments: [
              for (final d in WhatsAppOptions.delays)
                ButtonSegment(value: d, label: Text('$d s')),
            ],
            selected: {_opts.delaySeconds},
            onSelectionChanged: (v) => _setDelay(v.first),
          ),
        ],
      ],
    );
  }
}
