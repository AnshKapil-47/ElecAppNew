import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'app.dart';
import 'services/app_services.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // cryptography_flutter registers itself, so PBKDF2 runs natively on Android.

  // Last line of defence: an unexpected error in a callback is logged and the
  // app keeps running instead of being killed. Screens handle their own
  // expected errors (bad file, missing columns...) with messages.
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    if (kDebugMode) debugPrint('Flutter error: ${details.exceptionAsString()}');
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    if (kDebugMode) debugPrint('Unhandled error: $error\n$stack');
    return true;
  };
  // Show a calm message instead of the red error screen in release builds.
  if (kReleaseMode) {
    ErrorWidget.builder = (details) => const Material(
          child: Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text('Something went wrong on this screen. '
                  'Go back and try again.',
                  textAlign: TextAlign.center),
            ),
          ),
        );
  }

  final AppServices services;
  try {
    services = await AppServices.create();
  } catch (e) {
    runApp(MaterialApp(
      home: Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('ElecSarthi could not start.\n\n$e',
                textAlign: TextAlign.center),
          ),
        ),
      ),
    ));
    return;
  }
  runApp(ElecSarthiApp(services: services));
}
