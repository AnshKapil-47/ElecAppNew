import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

/// One captured slip, ready to share.
class SlipImage {
  const SlipImage(this.fileName, this.png);
  final String fileName;
  final Uint8List png;
}

/// Where finished slips go: the Android print dialog or the share sheet.
/// (An interface so tests can replace the platform parts.)
abstract class SlipOutput {
  /// Opens the print dialog. [build] makes the PDF for the paper size the user
  /// picks (it may be called again if they change it). True when it was printed (or saved as
  /// PDF), false when the worker closed the dialog.
  Future<bool> printPdf(Future<Uint8List> Function(PdfPageFormat format) build,
      {required String name});

  /// Opens the share sheet (WhatsApp, …) with the slip PNGs attached.
  Future<void> shareImages(List<SlipImage> images);

  /// Opens the share sheet with a text (the booth report).
  Future<void> shareText(String text);

  /// Deletes slip PNGs left in the temp folder by earlier shares.
  Future<void> cleanUp();
}

/// Hands the slip PNGs to the share sheet. (Replaceable in tests.)
typedef ShareFiles = Future<void> Function(List<String> paths);

Future<void> _sharePlusFiles(List<String> paths) async {
  await SharePlus.instance.share(ShareParams(
    files: [for (final path in paths) XFile(path, mimeType: 'image/png')],
    title: 'Voter slip',
  ));
}

class PlatformSlipOutput implements SlipOutput {
  PlatformSlipOutput({
    Future<Directory> Function()? temporaryDirectory,
    ShareFiles? shareFiles,
    this.shareGrace = const Duration(seconds: 20),
  })  : _temporaryDirectory = temporaryDirectory ?? getTemporaryDirectory,
        _shareFiles = shareFiles ?? _sharePlusFiles;

  final Future<Directory> Function() _temporaryDirectory;
  final ShareFiles _shareFiles;

  /// How long the images are kept after the share sheet returns. The receiving
  /// app (WhatsApp...) reads the file right after the user picks it; this gives
  /// it time to do that before the file is deleted.
  final Duration shareGrace;
  Timer? _cleanupTimer;

  Future<Directory> _slipDir() async {
    final tmp = await _temporaryDirectory();
    return Directory(p.join(tmp.path, 'slips'));
  }

  @override
  Future<bool> printPdf(Future<Uint8List> Function(PdfPageFormat format) build,
          {required String name}) =>
      Printing.layoutPdf(onLayout: build, name: name);

  /// Saves the PNGs into a temp folder (replacing earlier ones) and returns
  /// their paths.
  Future<List<String>> saveImages(List<SlipImage> images) async {
    final dir = await _slipDir();
    if (await dir.exists()) await dir.delete(recursive: true);
    await dir.create(recursive: true);
    final paths = <String>[];
    for (final img in images) {
      final f = File(p.join(dir.path, img.fileName));
      await f.writeAsBytes(img.png, flush: true);
      paths.add(f.path);
    }
    return paths;
  }

  @override
  Future<void> shareImages(List<SlipImage> images) async {
    _cleanupTimer?.cancel(); // a newer share owns the folder now
    final paths = await saveImages(images);
    try {
      await _shareFiles(paths);
    } finally {
      // The slip images (voter data) must not stay on the phone: delete them
      // right after sharing, even when sharing failed.
      _cleanupTimer = Timer(shareGrace, cleanUp);
    }
  }

  @override
  Future<void> shareText(String text) async {
    await SharePlus.instance.share(ShareParams(text: text));
  }

  @override
  Future<void> cleanUp() async {
    _cleanupTimer?.cancel();
    try {
      final dir = await _slipDir();
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }
}
