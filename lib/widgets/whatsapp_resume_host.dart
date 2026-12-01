import 'package:flutter/material.dart';

import '../services/app_services.dart';

/// Mode A (and mode B when the worker came back before the timer ran): when the
/// worker returns to the app after the greeting chat, shows a 2-second
/// "Sending slip image…" banner with Cancel, then shares the slip image into
/// that chat. The app is in front then, so Android allows the launch.
class WhatsAppResumeHost extends StatefulWidget {
  const WhatsAppResumeHost({super.key, required this.child});
  final Widget child;

  @override
  State<WhatsAppResumeHost> createState() => _WhatsAppResumeHostState();
}

class _WhatsAppResumeHostState extends State<WhatsAppResumeHost>
    with WidgetsBindingObserver {
  bool _showing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) onResumed();
  }

  /// Runs when the app comes back to the front (also called by tests).
  Future<void> onResumed() async {
    if (_showing) return;
    final whatsapp = AppScope.of(context).whatsapp;
    final pending = await whatsapp.pendingOnResume();
    if (pending == null || !mounted) return;
    _showing = true;
    final messenger = ScaffoldMessenger.of(context);
    final controller = messenger.showSnackBar(SnackBar(
      key: const ValueKey('whatsapp-sending-image'),
      content: const Text('Sending slip image…'),
      duration: const Duration(seconds: 2),
      persist: false, // a snack bar with an action would otherwise stay
      action: SnackBarAction(label: 'Cancel', onPressed: () {}),
    ));
    final reason = await controller.closed;
    _showing = false;
    if (reason == SnackBarClosedReason.action) {
      whatsapp.cancelPending();
    } else if (identical(whatsapp.pending, pending)) {
      await whatsapp.sendPending();
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
