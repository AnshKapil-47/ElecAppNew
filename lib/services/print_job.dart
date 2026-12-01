import 'app_services.dart';
import 'bluetooth_printer.dart';
import 'escpos.dart';

/// The one place that sends finished 1-bit slips to the printer: always straight over Bluetooth to the
/// selected printer, remembering which connection method worked. Returns a short sentence for the screen.
Future<String> sendSlips(
  AppServices s,
  PrinterSettings settings,
  List<MonoImage> slips, {
  PrintProgress? onProgress,
}) async {
  final connected =
      await printSlipsOverBluetooth(s.printer, settings, slips, onProgress: onProgress);
  if (connected.method != settings.method) {
    await s.printerSettings.save(settings.copyWith(method: connected.method));
  }
  final name = settings.name.isEmpty ? 'the printer' : settings.name;
  return 'Sent to $name.';
}

/// The line under the Print button, e.g. "Printer: MTP-II".
String describePrinter(PrinterSettings s) {
  if (!s.hasPrinter) return 'Printer: not chosen yet';
  final name = s.name.trim().isEmpty ? 'selected printer' : s.name.trim();
  return 'Printer: $name';
}
