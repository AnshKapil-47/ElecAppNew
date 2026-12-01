import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

const _mm = PdfPageFormat.mm;

/// Widest a slip is drawn on paper: 88 mm, so two fit side by side on A4.
const double slipPaperWidth = 88 * _mm;

/// Puts the slip PNGs into a PDF. **No text is drawn into the PDF**: each slip
/// is an image, so Hindi conjuncts and matras are exactly as Flutter shaped
/// them.
///
/// * Normal pages (A4, Letter…): slips flow left-to-right, top-to-bottom, and
///   continue on new pages. Two columns on A4.
/// * Narrow pages (e.g. a 58 mm paper size): one slip per row, scaled to fit.
/// * Roll paper (infinite height): one page per slip.
Future<Uint8List> buildSlipsPdf(List<Uint8List> slipPngs, PdfPageFormat format,
    {bool compress = true}) async {
  final doc = pw.Document(
      title: 'ElecSarthi voter slips', creator: 'ElecSarthi', compress: compress);
  final narrow = format.width < 120 * _mm;
  final margin = narrow ? 2 * _mm : 12 * _mm;
  final slipWidth = math.min(slipPaperWidth, format.width - 2 * margin);
  final images = [for (final b in slipPngs) (pw.MemoryImage(b), _aspect(b))];

  // Explicit width AND height (from the PNG's shape): an image given only a
  // width would keep its native pixel height and overflow the page.
  pw.Widget slip((pw.MemoryImage, double) img) => pw.Container(
        width: slipWidth,
        height: slipWidth * img.$2,
        decoration: pw.BoxDecoration(
          border: pw.Border.all(color: PdfColors.grey600, width: 0.5),
        ),
        child: pw.Image(img.$1,
            width: slipWidth, height: slipWidth * img.$2, fit: pw.BoxFit.fill),
      );

  if (format.height.isInfinite) {
    for (final img in images) {
      doc.addPage(pw.Page(
        pageFormat: PdfPageFormat(format.width, slipWidth * img.$2 + 2 * margin),
        margin: pw.EdgeInsets.all(margin),
        build: (_) => slip(img),
      ));
    }
  } else {
    doc.addPage(pw.MultiPage(
      pageFormat: format,
      margin: pw.EdgeInsets.all(margin),
      build: (_) => [
        pw.Wrap(
          spacing: 6 * _mm,
          runSpacing: 6 * _mm,
          children: [for (final img in images) slip(img)],
        ),
      ],
    ));
  }
  return doc.save();
}

/// height / width of a PNG, read from its header.
double _aspect(Uint8List png) {
  final d = ByteData.sublistView(png);
  final w = d.getUint32(16);
  final h = d.getUint32(20);
  return w == 0 ? 1 : h / w;
}

/// [buildSlipsPdf] on a background isolate (decoding big PNGs is slow on
/// cheap phones and would freeze the UI).
Future<Uint8List> buildSlipsPdfInBackground(
        List<Uint8List> slipPngs, PdfPageFormat format) =>
    Isolate.run(() => buildSlipsPdf(slipPngs, format));
