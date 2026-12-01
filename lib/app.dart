import 'package:flutter/material.dart';

import 'screens/startup_screen.dart';
import 'services/app_services.dart';
import 'widgets/branding.dart';
import 'widgets/validity_gate.dart';
import 'widgets/whatsapp_resume_host.dart';

class ElecSarthiApp extends StatelessWidget {
  const ElecSarthiApp({super.key, required this.services});

  final AppServices services;

  @override
  Widget build(BuildContext context) {
    return AppScope(
      services: services,
      child: MaterialApp(
        title: 'ElecSarthi',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(services.customer.themeColor),
        builder: (context, child) => ValidityGate(
          child: WhatsAppResumeHost(child: child ?? const SizedBox.shrink()),
        ),
        home: const StartupScreen(),
      ),
    );
  }
}
