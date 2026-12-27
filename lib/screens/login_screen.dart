import 'dart:async';

import 'package:flutter/material.dart';

import '../services/app_services.dart';
import '../services/auth_service.dart';
import '../services/validity_guard.dart';
import '../widgets/branding.dart';
import '../widgets/mobile_input.dart';
import 'navigation.dart';
import 'search_screen.dart';

/// Branded login: the customer's logo, name and dataset, then mobile + password.
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _mobile = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  bool _hidden = true;
  String? _error;
  Timer? _tick;
  DateTime? _waitUntil;

  @override
  void initState() {
    super.initState();
    _mobile.addListener(_changed);
    _password.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// The Login button needs the 10 mobile digits and a password.
  bool get _complete => _mobile.text.length == 10 && _password.text.isNotEmpty;

  @override
  void dispose() {
    _tick?.cancel();
    _mobile.dispose();
    _password.dispose();
    super.dispose();
  }

  Duration get _waitLeft {
    final until = _waitUntil;
    if (until == null) return Duration.zero;
    final left = until.difference(DateTime.now());
    return left > Duration.zero ? left : Duration.zero;
  }

  void _startWait(Duration wait) {
    _waitUntil = DateTime.now().add(wait);
    _tick?.cancel();
    _tick = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return;
      if (_waitLeft == Duration.zero) t.cancel();
      setState(() {});
    });
  }

  static String _waitText(Duration d) {
    final s = d.inSeconds + 1;
    return s >= 60 ? '${s ~/ 60} min ${s % 60} sec' : '$s sec';
  }

  Future<void> _login() async {
    if (_busy || _waitLeft > Duration.zero || !_complete) return;
    FocusScope.of(context).unfocus();
    final services = AppScope.of(context);
    // trusted time first: a blocked app (time off / wrong / expired) shows its own screen
    if (await services.validity.check() != ValidityStatus.ok) return;
    if (!mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final result = await services.auth.login(_mobile.text, _password.text);
    if (!mounted) return;
    switch (result) {
      case LoginOk():
        _password.clear();
        goToRoot(context, const SearchScreen());
        return;
      case LoginInvalid(:final wait):
        if (wait != null) _startWait(wait);
        setState(() {
          _busy = false;
          _error = invalidCredentialsMessage;
        });
      case LoginLocked(:final wait):
        _startWait(wait);
        setState(() {
          _busy = false;
          _error = null;
        });
      case LoginDataProblem(:final message):
        setState(() {
          _busy = false;
          _error = message;
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final customer = services.customer;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final waiting = _waitLeft > Duration.zero;

    if (_busy) {
      return Scaffold(
        body: ValueListenableBuilder<double?>(
          valueListenable: services.repository.indexing,
          builder: (_, progress, _) => progress == null
              ? const BrandedLoading(
                  title: 'Logging in…',
                  detail: 'Checking your mobile number and password',
                )
              : BrandedLoading(
                  title: 'Preparing search',
                  detail: 'Only the first time. Please keep the app open.',
                  progress: progress,
                  percentText: '${(progress * 100).floor()}%',
                ),
        ),
      );
    }

    return Scaffold(
      resizeToAvoidBottomInset: true,
      body: BrandBackground(
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: LoginPhoto(
                          name: customer.displayName, bytes: services.logo),
                    ),
                    const SizedBox(height: 18),
                    Text(customer.displayName,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                            color: scheme.onPrimaryContainer)),
                    if (customer.datasetName.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(customer.datasetName,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleSmall?.copyWith(
                              color: scheme.onPrimaryContainer
                                  .withValues(alpha: 0.85))),
                    ],
                    const SizedBox(height: 24),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            TextField(
                              controller: _mobile,
                              keyboardType: TextInputType.number,
                              inputFormatters: const [MobileInputFormatter()],
                              textInputAction: TextInputAction.next,
                              enableIMEPersonalizedLearning: false,
                              autocorrect: false,
                              enableSuggestions: false,
                              decoration: const InputDecoration(
                                labelText: 'Mobile number',
                                hintText: '10 digits',
                                prefixIcon: Icon(Icons.phone_android),
                              ),
                            ),
                            const SizedBox(height: 14),
                            TextField(
                              controller: _password,
                              obscureText: _hidden,
                              autocorrect: false,
                              enableSuggestions: false,
                              textInputAction: TextInputAction.done,
                              onSubmitted: (_) => _login(),
                              decoration: InputDecoration(
                                labelText: 'Password',
                                prefixIcon: const Icon(Icons.lock_outline),
                                suffixIcon: IconButton(
                                  tooltip:
                                      _hidden ? 'Show password' : 'Hide password',
                                  icon: Icon(_hidden
                                      ? Icons.visibility
                                      : Icons.visibility_off),
                                  onPressed: () =>
                                      setState(() => _hidden = !_hidden),
                                ),
                              ),
                            ),
                            if (_error != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 12),
                                child: Text(_error!,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(color: scheme.error)),
                              ),
                            if (waiting)
                              Padding(
                                padding: const EdgeInsets.only(top: 12),
                                child: Text(
                                    'Too many wrong tries. Try again in ${_waitText(_waitLeft)}.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(color: scheme.error)),
                              ),
                            const SizedBox(height: 18),
                            FilledButton(
                              onPressed: waiting || _busy || !_complete ? null : _login,
                              style: FilledButton.styleFrom(
                                  minimumSize: const Size.fromHeight(50)),
                              child: const Text('Login'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
