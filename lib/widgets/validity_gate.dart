import 'package:flutter/material.dart';

import '../services/app_services.dart';
import '../services/validity_guard.dart';
import 'branding.dart';

/// "31 Dec 2026" (the date of the end of the validity).
String formatValidTill(DateTime d) {
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
  ];
  return '${d.day} ${months[d.month - 1]} ${d.year}';
}

/// Sits above the whole app (MaterialApp.builder). While the phone's time cannot be trusted or the
/// validity has run out, it covers everything with a block screen; the app underneath cannot be
/// touched. It checks again on resume and every few minutes, and the block lifts by itself once
/// the clock is right.
class ValidityGate extends StatefulWidget {
  const ValidityGate({super.key, required this.child});
  final Widget child;

  @override
  State<ValidityGate> createState() => _ValidityGateState();
}

class _ValidityGateState extends State<ValidityGate> with WidgetsBindingObserver {
  ValidityGuard? _guard;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_guard != null) return;
    final g = AppScope.of(context).validity;
    _guard = g
      ..addListener(_changed)
      ..startTimer()
      ..check();
  }

  void _changed() {
    if (!mounted) return;
    if (_guard!.status != ValidityStatus.ok &&
        _guard!.status != ValidityStatus.unknown) {
      FocusManager.instance.primaryFocus?.unfocus();
    }
    setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _guard?.check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _guard
      ?..removeListener(_changed)
      ..stopTimer();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final status = _guard?.status ?? ValidityStatus.unknown;
    final blocked = status == ValidityStatus.autoTimeOff ||
        status == ValidityStatus.clockWrong ||
        status == ValidityStatus.expired;
    // Expired: the app (and anything it still holds in memory) is dropped; only this screen
    // is left. Time problems only hide the app (Offstage keeps its state, nothing is deleted).
    if (status == ValidityStatus.expired) return const ExpiredScreen();
    return Stack(
      children: [
        Offstage(
          offstage: blocked,
          child: ExcludeSemantics(
            excluding: blocked,
            child: AbsorbPointer(absorbing: blocked, child: widget.child),
          ),
        ),
        if (blocked) Positioned.fill(child: TimeBlockedScreen(status: status)),
      ],
    );
  }
}

/// "Turn on Automatic date & time" / "Phone date/time is incorrect": nothing is deleted.
class TimeBlockedScreen extends StatelessWidget {
  const TimeBlockedScreen({super.key, required this.status});
  final ValidityStatus status;

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final theme = Theme.of(context);
    final auto = status == ValidityStatus.autoTimeOff;
    return Scaffold(
      key: ValueKey(auto ? 'blocked-auto-time' : 'blocked-clock'),
      body: BrandBackground(
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(auto ? Icons.schedule : Icons.error_outline,
                      size: 64, color: theme.colorScheme.primary),
                  const SizedBox(height: 16),
                  Text(
                    auto
                        ? 'Automatic date & time चालू करें\nTurn on Automatic date & time'
                        : 'फ़ोन की तारीख़/समय ग़लत है\nPhone date/time is incorrect',
                    key: const ValueKey('blocked-title'),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    auto
                        ? 'ऐप चलाने के लिए फ़ोन की तारीख़ और समय अपने-आप सेट होना ज़रूरी है।\n'
                            'The app needs the phone\'s date and time to be set automatically.'
                        : 'सही तारीख़ और समय सेट करें (Automatic date & time चालू करें)। आपका डेटा सुरक्षित है, '
                            'समय सही होते ही ऐप अपने-आप खुल जाएगा।\n'
                            'Set the correct date and time (turn on Automatic date & time). Your data is '
                            'safe; the app opens by itself once the time is right.',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 24),
                  FilledButton.icon(
                    key: const ValueKey('time-open-settings'),
                    onPressed: s.validity.time.openDateSettings,
                    icon: const Icon(Icons.settings),
                    label: const Text('Open Date & time settings'),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    key: const ValueKey('time-check-again'),
                    onPressed: s.validity.check,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Check again'),
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The validity ran out: only this screen, no login, no data.
class ExpiredScreen extends StatelessWidget {
  const ExpiredScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final theme = Theme.of(context);
    return Scaffold(
      key: const ValueKey('expired-screen'),
      body: BrandBackground(
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (s.logo != null)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(16),
                      child: Image.memory(s.logo!,
                          key: const ValueKey('expired-photo'),
                          width: 180,
                          height: 180,
                          fit: BoxFit.contain,
                          errorBuilder: (_, _, _) => const SizedBox.shrink()),
                    )
                  else
                    LogoAvatar(name: s.customer.displayName, bytes: null, radius: 48),
                  const SizedBox(height: 18),
                  Text(s.customer.displayName,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
                  const SizedBox(height: 20),
                  Text(
                    'इस ऐप की वैधता समाप्त हो गई है',
                    key: const ValueKey('expired-title-hi'),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    "This app's validity has expired",
                    key: const ValueKey('expired-title-en'),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 14),
                  Text('समाप्ति तिथि / Expired on: ${formatValidTill(s.customer.validTill)}',
                      key: const ValueKey('expired-date'),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyLarge),
                  const SizedBox(height: 14),
                  Text('अपने प्रदाता से संपर्क करें\nContact your provider',
                      key: const ValueKey('expired-contact'),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
