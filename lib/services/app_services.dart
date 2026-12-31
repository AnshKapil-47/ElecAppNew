import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/widgets.dart';

import '../l10n/app_text.dart';
import '../models/customer_config.dart';
import '../models/slip_design.dart';
import 'bluetooth_printer.dart';
import 'asset_copier.dart';
import 'auth_service.dart';
import 'encrypted_data_source.dart';
import 'mobile_numbers.dart';
import 'secure_store.dart';
import 'slip_output.dart';
import 'validity_guard.dart';
import 'voted_marks.dart';
import 'voice_input.dart';
import 'voter_repository.dart';
import 'whatsapp.dart';

/// Where the build script puts the (public) customer settings.
const customerConfigAsset = 'assets/bundled/customer.json';

/// The app's long-lived services, created once at startup.
class AppServices {
  AppServices({
    required this.customer,
    required this.repository,
    required this.auth,
    required this.data,
    required this.slipOutput,
    this.logo,
    this.splash,
    this.slipDesign = SlipDesign.empty,
    BluetoothPrinter? printer,
    PrinterSettingsStore? printerSettings,
    NumberStore? numberStore,
    WhatsAppService? whatsapp,
    VoiceInput? voice,
    SearchSettingsStore? searchSettings,
    TimePlatform? time,
    SecureStore? validityStore,
  }) : voice = voice ?? NoVoiceInput(),
       searchSettings =
           searchSettings ?? SearchSettingsStore(MemorySecureStore()),
       printer = printer ?? NoBluetoothPrinter(),
       printerSettings =
           printerSettings ?? PrinterSettingsStore(MemorySecureStore()),
       numberStore = numberStore ?? MemoryNumberStore(),
       whatsapp = whatsapp ?? WhatsAppService() {
    mobiles = MobileNumbers(repository, this.numberStore);
    voted = VotedMarks(repository, this.numberStore);
    auth
      ..onNumbersOpened = voted.load
      ..onNumbersClosed = voted.clear;
    validity = ValidityGuard(
      customer: customer,
      store: validityStore ?? MemorySecureStore(),
      time: time,
      onExpire: _expireAll,
      onExpiredFlag: (expired) => data.copyLocked = expired,
    );
  }

  /// The validity ran out: delete the copied encrypted database, the local store (added numbers,
  /// WhatsApp markers, "Voted" marks, reports), the saved keys and the temp files.
  Future<void> _expireAll() async {
    await auth.logout(); // closes the database and the numbers store, deletes the saved keys
    await numberStore.deleteAll();
    await data.wipe();
    await slipOutput.cleanUp();
  }

  /// Wires the real services. Throws [FormatException] when customer.json is
  /// missing or unusable (a build without customer data).
  static Future<AppServices> create() async {
    final String json;
    try {
      json = await rootBundle.loadString(customerConfigAsset);
    } catch (_) {
      throw const FormatException(
        'This build has no customer data (customer.json is missing).',
      );
    }
    final customer = CustomerConfig.fromJsonString(json);
    tr = textFor(customer.language); // one APK = English + one mother tongue
    // The logo is decoration: a missing or unreadable file never stops the app.
    Uint8List? logo;
    final logoName = customer.logo;
    if (logoName != null) {
      try {
        final bytes = await rootBundle.load('assets/bundled/$logoName');
        logo = bytes.buffer.asUint8List(
          bytes.offsetInBytes,
          bytes.lengthInBytes,
        );
      } catch (_) {
        logo = null;
      }
    }
    Uint8List? splash;
    final splashName = customer.photo1;
    if (splashName != null) {
      try {
        final bytes = await rootBundle.load('assets/bundled/$splashName');
        splash = bytes.buffer.asUint8List(
          bytes.offsetInBytes,
          bytes.lengthInBytes,
        );
      } catch (_) {
        splash = null; // no splash rather than a stopped app
      }
    }
    // Slip design images (leader photo, party symbol): optional, never fatal.
    Future<Uint8List?> asset(String? name) async {
      if (name == null) return null;
      try {
        final b = await rootBundle.load('assets/bundled/$name');
        return b.buffer.asUint8List(b.offsetInBytes, b.lengthInBytes);
      } catch (_) {
        return null;
      }
    }

    final slipDesign = customer.slip.withImages(
      leaderPhoto: await asset(customer.slip.leaderPhotoFile),
      symbol: await asset(customer.slip.symbolFile),
    );
    final printer = PlatformBluetoothPrinter();
    final repository = VoterRepository();
    final data = await AppStorageDataSource.create(
      customer,
      PlatformAssetCopier(),
    );
    final numberStore = await SqlNumberStore.create();
    // A different customer's APK installed over this one: its numbers go.
    await numberStore.wipeIfOtherDataset(customer.datasetId);
    final secure = KeystoreSecureStore();
    return AppServices(
      customer: customer,
      repository: repository,
      auth: AuthService(
        customer: customer,
        repository: repository,
        data: data,
        store: secure,
        numbers: numberStore,
      ),
      data: data,
      slipOutput: PlatformSlipOutput(),
      logo: logo,
      splash: splash,
      slipDesign: slipDesign,
      printer: printer,
      printerSettings: PrinterSettingsStore(secure),
      numberStore: numberStore,
      whatsapp: WhatsAppService(
        platform: ChannelWhatsAppPlatform(),
        settings: WhatsAppSettingsStore(secure),
        options: WhatsAppOptionsStore(secure),
      ),
      voice: PlatformVoiceInput(),
      searchSettings: SearchSettingsStore(secure),
      time: PlatformTime(),
      validityStore: secure,
    );
  }

  final CustomerConfig customer;
  final VoterRepository repository;
  final AuthService auth;
  final EncryptedDataSource data;
  final SlipOutput slipOutput;

  /// The customer's logo/photo (PNG or JPG bytes), or null.
  final Uint8List? logo;

  /// photo1: the full-screen splash image bytes, or null (no splash).
  final Uint8List? splash;

  /// Texts and images printed around the voter fields on a slip.
  final SlipDesign slipDesign;

  /// Bluetooth link to the thermal printer and the remembered printer choice.
  final BluetoothPrinter printer;
  final PrinterSettingsStore printerSettings;

  /// Numbers added on this device (encrypted, separate from the voter data) and
  /// the lookups that combine them with the dataset's own numbers.
  final NumberStore numberStore;
  late final MobileNumbers mobiles;

  /// Who is marked as "Voted" on this phone, and the reports of other phones.
  late final VotedMarks voted;

  /// Opens WhatsApp with a slip (the worker taps Send).
  final WhatsAppService whatsapp;

  /// Android's voice input (mic buttons) and the search choices kept on the device.
  final VoiceInput voice;
  final SearchSettingsStore searchSettings;

  /// Trusted time and the validity period (expiry, clock checks).
  late final ValidityGuard validity;

  /// The voice fallback chain (and what happened last, for the diagnostics screen).
  late final VoiceRunner voiceRunner = VoiceRunner(voice, searchSettings);
}

/// Gives widgets access to [AppServices].
class AppScope extends InheritedWidget {
  const AppScope({super.key, required this.services, required super.child});

  final AppServices services;

  static AppServices of(BuildContext context) {
    final scope = context.getInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'No AppScope above this context');
    return scope!.services;
  }

  @override
  bool updateShouldNotify(AppScope oldWidget) => services != oldWidget.services;
}
