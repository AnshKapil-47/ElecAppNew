import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../models/slip_design.dart';
import '../services/slip_data.dart';

/// Logical width of a slip. 384 px is the printable width of a 58 mm thermal
/// printer (48 mm at 203 dpi) and also scales cleanly onto A4.
const double slipLogicalWidth = 384;

/// Capture scale for Share / Android Print: 384 x 3 = 1152 px wide PNG.
const double slipPixelRatio = 3;

/// Bundled font (see pubspec.yaml); gives Devanagari the same look on every
/// phone instead of depending on what the phone has installed.
const String slipFontFamily = 'NotoSansDevanagari';

/// Punjabi letters come from this one (bundled too, same line height).
const String slipFontFallback = 'NotoSansGurmukhi';

// ---- layout constants (tools/web_builder/static/slip_preview.js mirrors these) ----
const double slipPad = 10; // outside padding
const double slipBoxPad = 10; // padding inside the dashed box
const double slipBoxStroke = 2;
const double slipFieldIndent = 20; // wrapped lines of a field are indented by this
const double slipPhotoW = 110, slipPhotoH = 130, slipSymbolSize = 110;
const double slipFontParty = 26,
    slipFontElection = 20,
    slipFontSmall = 16,
    slipFontSymbolLabel = 18,
    slipFontTitle = 24,
    slipFontField = 22,
    slipFontFooter = 20;
const double slipLineHeight = 1.4;

const _black = Color(0xFF000000);

/// Bold text (weight comes from the variable axis). Black only.
TextStyle slipStyle(double size) => TextStyle(
      fontFamily: slipFontFamily,
      fontFamilyFallback: const [slipFontFallback],
      fontSize: size,
      height: slipLineHeight,
      color: _black,
      fontWeight: FontWeight.w400,
      fontVariations: const [FontVariation('wght', 700)],
    );

/// Breaks [text] into lines that fit [width]; every line after the first is
/// indented by [indent] (hanging indent), so a long value is never cut off.
List<String> wrapHanging(String text, TextStyle style, double width,
    {double indent = slipFieldIndent}) {
  final lines = <String>[];
  var rest = text.trim();
  var first = true;
  while (rest.isNotEmpty) {
    final w = first ? width : width - indent;
    final tp = TextPainter(
      text: TextSpan(text: rest, style: style),
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
    )..layout(maxWidth: w);
    final multi = tp.computeLineMetrics().length > 1;
    var end = multi
        ? tp.getLineBoundary(const TextPosition(offset: 0)).end
        : rest.length;
    tp.dispose();
    if (end <= 0) end = 1; // never loop forever on a pathological value
    lines.add(rest.substring(0, end).trimRight());
    rest = rest.substring(end).trimLeft();
    first = false;
  }
  return lines;
}

/// One voter slip: white background, black only, large bold text. It is drawn
/// as a widget (so Hindi is shaped by Flutter's text engine) and then captured
/// as an image: 1:1 and thresholded for the thermal printer, or at 3x for Share
/// and Android Print. Layout: header, branding row (leader photo | party
/// symbol), title, dashed box with the voter fields, footer.
class SlipWidget extends StatelessWidget {
  const SlipWidget({
    super.key,
    required this.data,
    this.width = slipLogicalWidth,
    this.photoKey,
    this.symbolKey,
    this.style = SlipStyle.photo,
  });

  final SlipData data;

  /// [SlipStyle.photo] = header, photo, symbol, title, details, footer;
  /// [SlipStyle.details] = only the voter details box (compact).
  final SlipStyle style;

  /// Layout width in logical px (384 = 58 mm paper, 576 = 80 mm).
  final double width;

  /// Put on the leader photo / symbol so the printer code can dither exactly
  /// those areas (everything else is a sharp threshold).
  final GlobalKey? photoKey;
  final GlobalKey? symbolKey;

  @override
  Widget build(BuildContext context) {
    const scaler = TextScaler.noScaling;
    final inner = width - 2 * slipPad;
    final boxInner = inner - 2 * (slipBoxPad + slipBoxStroke) - 6; // 6 px safety so text never touches the border

    Widget text(String s, double size, {TextAlign align = TextAlign.center}) =>
        Text(s, textAlign: align, textScaler: scaler, style: slipStyle(size));

    Widget column(List<Widget> children) => Expanded(
          child: Column(mainAxisSize: MainAxisSize.min, children: children),
        );

    final full = style == SlipStyle.photo;
    final leader = !full || (data.leaderPhoto == null && data.leaderName.isEmpty)
        ? null
        : column([
            if (data.leaderPhoto != null)
              SizedBox(
                key: photoKey,
                width: slipPhotoW,
                height: slipPhotoH,
                child: _SlipImage(bytes: data.leaderPhoto!, fit: BoxFit.cover),
              ),
            if (data.leaderName.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: text(data.leaderName, slipFontSmall),
              ),
          ]);
    final symbol = !full || (data.symbol == null && data.voteTime.isEmpty)
        ? null
        : column([
            if (data.symbol != null) ...[
              SizedBox(
                key: symbolKey,
                width: slipSymbolSize,
                height: slipSymbolSize,
                child: _SlipImage(bytes: data.symbol!, fit: BoxFit.contain),
              ),
              text(data.symbolCaption, slipFontSymbolLabel),
            ],
            if (data.voteTime.isNotEmpty) text(data.voteTime, slipFontSmall),
          ]);

    return Container(
      width: width,
      color: Colors.white,
      padding: const EdgeInsets.all(slipPad),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (full && data.party.isNotEmpty) text(data.party, slipFontParty),
          if (full && data.election.isNotEmpty) text(data.election, slipFontElection),
          if (leader != null || symbol != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [?leader, ?symbol],
              ),
            ),
          if (full && data.title.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: text(data.title, slipFontTitle),
            ),
          if (data.fields.isNotEmpty)
            CustomPaint(
              painter: const _DashedBorder(),
              child: Padding(
                padding: const EdgeInsets.all(slipBoxPad + slipBoxStroke),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final f in data.fields)
                      for (final (i, line) in wrapHanging(
                              '${f.label} : ${f.value}',
                              slipStyle(slipFontField),
                              boxInner)
                          .indexed)
                        Padding(
                          padding: EdgeInsets.only(
                              left: i == 0 ? 0 : slipFieldIndent),
                          child: Text(line,
                              softWrap: false,
                              textScaler: scaler,
                              style: slipStyle(slipFontField)),
                        ),
                  ],
                ),
              ),
            ),
          if (full && data.footer.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: text(data.footer, slipFontFooter),
            ),
        ],
      ),
    );
  }
}

class _SlipImage extends StatelessWidget {
  const _SlipImage({required this.bytes, required this.fit});
  final Uint8List bytes;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) => ColorFiltered(
        // greyscale: the slip never shows colour, even in Share / Android Print
        colorFilter: _grey,
        child: Image.memory(
          bytes,
          fit: fit,
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        ),
      );

  static const _grey = ColorFilter.matrix(<double>[
    0.2126, 0.7152, 0.0722, 0, 0, //
    0.2126, 0.7152, 0.0722, 0, 0,
    0.2126, 0.7152, 0.0722, 0, 0,
    0, 0, 0, 1, 0,
  ]);
}

class _DashedBorder extends CustomPainter {
  const _DashedBorder();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = _black
      ..style = PaintingStyle.stroke
      ..strokeWidth = slipBoxStroke;
    const dash = 8.0, gap = 5.0;
    final rect = Rect.fromLTWH(slipBoxStroke / 2, slipBoxStroke / 2,
        size.width - slipBoxStroke, size.height - slipBoxStroke);
    final path = Path()..addRect(rect);
    for (final m in path.computeMetrics()) {
      var d = 0.0;
      while (d < m.length) {
        canvas.drawPath(m.extractPath(d, (d + dash).clamp(0, m.length)), paint);
        d += dash + gap;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorder old) => false;
}
