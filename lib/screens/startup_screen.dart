import 'dart:async';

import 'package:flutter/material.dart';

import '../models/customer_config.dart';
import '../services/app_services.dart';
import '../services/validity_guard.dart';
import '../widgets/branding.dart';
import 'login_screen.dart';
import 'search_screen.dart';

/// Decides where to go on launch: a saved login opens the data straight away,
/// otherwise the login screen.
class StartupScreen extends StatefulWidget {
  const StartupScreen(
      {super.key,
      this.splashDuration = const Duration(seconds: 2),
      this.fadeIn = const Duration(milliseconds: 400),
      this.fadeOut = const Duration(milliseconds: 600)});

  /// How long photo1 (the splash) stays on screen once it is fully visible.
  final Duration splashDuration;

  /// photo1 fades in from the theme colour over this long.
  final Duration fadeIn;

  /// The next screen fades in over photo1 (crossfade) over this long.
  final Duration fadeOut;

  @override
  State<StartupScreen> createState() => _StartupScreenState();
}

class _StartupScreenState extends State<StartupScreen> {
  bool _started = false;
  String? _error;

  // photo1 splash: decoded first (no flicker), then shown for splashDuration.
  ImageProvider? _splash;
  bool _splashVisible = false; // image decoded, fading in
  bool _splashFading = false; // splash fading out over the base screen
  bool _splashDone = false; // overlay removed
  Timer? _splashTimer;
  bool _splashTimerFired = false;
  Future<Widget?>? _pending;

  /// Set while the encrypted data is being copied out of the APK.
  bool _installing = false;
  int _copied = 0;
  int _total = -1;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final s = AppScope.of(context);
    if (s.splash != null) {
      _pending = _prepare(s);
      _showSplash(s);
    } else {
      _route(s);
    }
  }

  @override
  void dispose() {
    _splashTimer?.cancel();
    super.dispose();
  }

  Future<void> _showSplash(AppServices s) async {
    final provider = MemoryImage(s.splash!);
    var ok = true;
    // Decode BEFORE showing, so the photo appears at once and never flickers.
    // (The photo is drawn edge to edge behind the status bar; the bars are NOT hidden:
    // Android shows a "Viewing full screen" pop-up over the photo the first time they are.)
    await precacheImage(provider, context, onError: (_, _) => ok = false);
    if (!mounted) return;
    if (!ok) {
      setState(() => _splashDone = true);
      _route(s); // an unreadable photo1 never stops the app: no splash
      return;
    }
    // Warm the login photo now so the crossfade at the end does not stutter.
    if (s.logo != null) {
      unawaited(precacheImage(MemoryImage(s.logo!), context, onError: (_, _) {}));
    }
    if (!mounted) return;
    setState(() {
      _splash = provider;
      _splashVisible = true;
    });
    // The 2 s hold starts when the fade-in has finished (see _startHold).
  }

  /// photo1 is now fully visible: hold it for splashDuration, then move on.
  void _startHold() {
    if (_splashTimer != null || !mounted) return;
    final s = AppScope.of(context);
    _splashTimer = Timer(widget.splashDuration, () {
      if (!mounted) return;
      _splashTimerFired = true;
      _revealIfNeeded();
      _route(s);
    });
  }

  /// The data work (slip clean-up, first-launch copy, saved login). It runs while the
  /// splash is showing, so the next screen is ready the moment the splash ends.
  Future<Widget?> _prepare(AppServices s) async {
    try {
      // Expired: everything was deleted and nothing may be copied out of the APK again; the
      // expired screen (ValidityGate) is all there is. A wrong clock only blocks the screen.
      if (await s.validity.check() == ValidityStatus.expired) return null;
      await s.slipOutput.cleanUp(); // slip PNGs from earlier shares
      // First launch, or an updated APK with other data: copy the ENCRYPTED
      // file out of the APK (it stays encrypted). Must come before the login,
      // because the login proves the password by opening that file.
      await s.data.ensureInstalled(onProgress: (copied, total) {
        if (!mounted) return;
        setState(() {
          _installing = true;
          _copied = copied;
          _total = total;
        });
        _revealIfNeeded();
      });
      return await s.auth.restoreSession()
          ? const SearchScreen()
          : const LoginScreen();
    } catch (e) {
      if (mounted) {
        setState(() {
          _installing = false;
          _error = '$e';
        });
        _revealIfNeeded();
      }
      return null;
    }
  }

  /// Once the splash time is up: if the next thing to show is the "Preparing your
  /// data" screen (or an error), fade the splash out to reveal it.
  void _revealIfNeeded() {
    if (_splashTimerFired &&
        !_splashFading &&
        _splash != null &&
        (_installing || _error != null)) {
      setState(() => _splashFading = true);
    }
  }

  Future<void> _route(AppServices s) async {
    if (_error != null) setState(() => _error = null);
    final pending = _pending ?? _prepare(s);
    _pending = null;
    final next = await pending;
    if (next == null) return;
    if (!mounted) return;
    final route = _splash == null
        ? MaterialPageRoute<void>(builder: (_) => next)
        // The new screen fades in over the (still opaque) splash: a crossfade.
        : PageRouteBuilder<void>(
            transitionDuration: widget.fadeOut,
            reverseTransitionDuration: Duration.zero,
            pageBuilder: (_, _, _) => next,
            transitionsBuilder: (_, a, _, child) =>
                FadeTransition(opacity: a, child: child),
          );
    Navigator.of(context).pushReplacement(route);
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final base = _base();
    if (services.splash == null || _splashDone) return base;
    final customer = services.customer;
    final theme = Color(customer.themeColor);
    return Stack(
      key: const ValueKey('splash'),
      fit: StackFit.expand,
      children: [
        base,
        IgnorePointer(
          child: AnimatedOpacity(
            opacity: _splashFading ? 0 : 1,
            duration: widget.fadeOut,
            onEnd: () {
              if (_splashFading && mounted) setState(() => _splashDone = true);
            },
            // The same colour as the native launch screen: no flash between them.
            child: ColoredBox(
              color: theme,
              child: SizedBox.expand(
                child: _splashVisible
                    ? TweenAnimationBuilder<double>(
                        tween: Tween(begin: 0.0, end: 1.0),
                        duration: widget.fadeIn,
                        onEnd: _startHold,
                        builder: (_, o, child) => Opacity(opacity: o, child: child),
                        child: _fadeInStart(customer),
                      )
                    : null,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _fadeInStart(CustomerConfig customer) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 1.0, end: 1.05),
      duration: widget.fadeIn + widget.splashDuration,
      builder: (_, scale, child) => Transform.scale(scale: scale, child: child),
      child: Image(
        key: const ValueKey('splash-image'),
        image: _splash!,
        fit: customer.photo1Fit == SplashFit.fit ? BoxFit.contain : BoxFit.cover,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
      ),
    );
  }

  Widget _base() {
    if (_error != null) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, size: 56),
                const SizedBox(height: 12),
                const Text('ElecSarthi could not start',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                Text(_error!, textAlign: TextAlign.center),
                const SizedBox(height: 16),
                FilledButton(
                    onPressed: () => _route(AppScope.of(context)),
                    child: const Text('Try again')),
              ],
            ),
          ),
        ),
      );
    }
    if (_installing) {
      final value = _total > 0 ? (_copied / _total).clamp(0.0, 1.0) : null;
      return Scaffold(
        body: BrandedLoading(
          title: 'Preparing your data',
          detail: 'Only the first time. Please keep the app open.',
          progress: value,
          percentText: value == null
              ? '${(_copied / (1024 * 1024)).toStringAsFixed(0)} MB'
              : '${(value * 100).floor()}%',
        ),
      );
    }
    return const Scaffold(body: BrandedLoading(title: 'Opening…'));
  }
}
