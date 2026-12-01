import 'dart:math' as math;
import 'dart:typed_data';

/// A rectangle in pixels (left, top, right, bottom exclusive).
class PixelRect {
  const PixelRect(this.left, this.top, this.right, this.bottom);
  final int left, top, right, bottom;
}

/// A 1-bit image: 1 = black. Rows are packed MSB first, [rowBytes] per row.
class MonoImage {
  MonoImage(this.width, this.height)
      : rowBytes = (width + 7) >> 3,
        bits = Uint8List(((width + 7) >> 3) * height);

  final int width;
  final int height;
  final int rowBytes;
  final Uint8List bits;

  bool isBlack(int x, int y) =>
      (bits[y * rowBytes + (x >> 3)] & (0x80 >> (x & 7))) != 0;

  void set(int x, int y, bool black) {
    final i = y * rowBytes + (x >> 3);
    final m = 0x80 >> (x & 7);
    if (black) {
      bits[i] |= m;
    } else {
      bits[i] &= ~m;
    }
  }

  int get blackCount {
    var n = 0;
    for (final b in bits) {
      n += _popcount[b];
    }
    return n;
  }

  /// Rows [from, to) as their own image.
  MonoImage rows(int from, int to) {
    final out = MonoImage(width, to - from);
    out.bits.setRange(0, out.bits.length, bits, from * rowBytes);
    return out;
  }

  static final List<int> _popcount = List<int>.generate(256, (v) {
    var c = 0;
    for (var b = v; b != 0; b >>= 1) {
      c += b & 1;
    }
    return c;
  });
}

/// Print darkness. Software side: the black/white threshold and the photo
/// brightness are shifted. (The optional printer density command is separate.)
class Darkness {
  const Darkness(this.threshold, this.ditherBias);
  final int threshold; // luma below this prints black
  final int ditherBias; // subtracted from photo luma before dithering
  static const normal = Darkness(128, 0);
  static const dark = Darkness(160, 28);
}

/// Converts captured RGBA pixels to a 1-bit image: a sharp threshold for text
/// and lines everywhere, then Floyd-Steinberg dithering inside each of
/// [ditherRegions] (the leader photo and the party symbol) only.
MonoImage toMono(Uint8List rgba, int width, int height,
    {List<PixelRect> ditherRegions = const [],
    Darkness darkness = Darkness.normal}) {
  assert(rgba.length >= width * height * 4);
  final luma = Uint8List(width * height);
  for (var i = 0; i < width * height; i++) {
    final a = rgba[i * 4 + 3];
    // composite on white
    int c(int v) => (v * a + 255 * (255 - a)) ~/ 255;
    luma[i] =
        (c(rgba[i * 4]) * 299 + c(rgba[i * 4 + 1]) * 587 + c(rgba[i * 4 + 2]) * 114) ~/
            1000;
  }
  final out = MonoImage(width, height);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      if (luma[y * width + x] < darkness.threshold) out.set(x, y, true);
    }
  }
  for (final r in ditherRegions) {
    _floydSteinberg(luma, width, height, r, out, darkness);
  }
  return out;
}

void _floydSteinberg(Uint8List luma, int width, int height, PixelRect r,
    MonoImage out, Darkness darkness) {
  final left = math.max(0, r.left), top = math.max(0, r.top);
  final right = math.min(width, r.right), bottom = math.min(height, r.bottom);
  final w = right - left, h = bottom - top;
  if (w <= 0 || h <= 0) return;
  // error diffusion stays inside the region
  var cur = List<double>.filled(w + 2, 0), next = List<double>.filled(w + 2, 0);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final old = (luma[(top + y) * width + left + x] - darkness.ditherBias)
              .clamp(0, 255)
              .toDouble() +
          cur[x + 1];
      final black = old < 128;
      out.set(left + x, top + y, black);
      final err = old - (black ? 0 : 255);
      cur[x + 2] += err * 7 / 16;
      next[x] += err * 3 / 16;
      next[x + 1] += err * 5 / 16;
      next[x + 2] += err * 1 / 16;
    }
    final t = cur;
    cur = next;
    next = t;
    next.fillRange(0, next.length, 0);
  }
}

/// ESC/POS command bytes for the 58/80 mm "mobile printers".
class EscPos {
  EscPos._();

  static Uint8List init() => Uint8List.fromList([0x1B, 0x40]); // ESC @

  /// ESC d n: print and feed n lines.
  static Uint8List feed(int lines) =>
      Uint8List.fromList([0x1B, 0x64, lines.clamp(0, 255)]);

  /// ESC 7 n1 n2 n3: heating dots / time / interval (print density) on the
  /// common 58 mm mobile printers. Only sent when "Dark" is chosen.
  static Uint8List density({required bool dark}) => Uint8List.fromList(
      dark ? [0x1B, 0x37, 11, 160, 2] : [0x1B, 0x37, 7, 120, 2]);

  /// GS v 0: raster bit image, one band. [band] must be at most 255*256 rows.
  static Uint8List rasterBand(MonoImage band) {
    final h = band.height;
    final out = BytesBuilder(copy: false)
      ..add([
        0x1D, 0x76, 0x30, 0x00, //
        band.rowBytes & 0xFF, (band.rowBytes >> 8) & 0xFF,
        h & 0xFF, (h >> 8) & 0xFF,
      ])
      ..add(band.bits);
    return out.toBytes();
  }

  /// Compatibility mode for printers without GS v 0: ESC * m=33 (24-dot
  /// double density) stripes, each followed by a line feed. The caller sets the
  /// line spacing to 24 dots first ([lineSpacing24]) and resets it afterwards.
  static Uint8List lineSpacing24() => Uint8List.fromList([0x1B, 0x33, 24]);
  static Uint8List lineSpacingDefault() => Uint8List.fromList([0x1B, 0x32]);

  static Uint8List bitImageStripe(MonoImage image, int top) {
    final w = image.width;
    final out = BytesBuilder(copy: false)
      ..add([0x1B, 0x2A, 33, w & 0xFF, (w >> 8) & 0xFF]);
    for (var x = 0; x < w; x++) {
      for (var k = 0; k < 3; k++) {
        var b = 0;
        for (var bit = 0; bit < 8; bit++) {
          final y = top + k * 8 + bit;
          if (y < image.height && image.isBlack(x, y)) b |= 0x80 >> bit;
        }
        out.addByte(b);
      }
    }
    out.addByte(0x0A);
    return out.toBytes();
  }
}

/// Paper widths: dots across for each paper size.
int dotsForPaper(int paperMm) => paperMm == 80 ? 576 : 384;

/// Everything to send for [slips], as ordered commands. Each element is one
/// self-contained command (init, a raster band, a feed...), so the sender can
/// chunk and pace them.
///
/// * [compat] uses ESC * stripes instead of GS v 0.
/// * [bandRows] keeps each raster command small (the printers have small buffers).
/// * [feedLines] blank lines after every slip (tear bar, no cutter: never a cut).
List<Uint8List> buildPrintJob(
  List<MonoImage> slips, {
  bool compat = false,
  bool dark = false,
  bool sendDensity = true,
  int bandRows = 48,
  int feedLines = 4,
}) {
  final cmds = <Uint8List>[EscPos.init()];
  if (dark && sendDensity) cmds.add(EscPos.density(dark: true));
  for (final slip in slips) {
    if (compat) {
      cmds.add(EscPos.lineSpacing24());
      for (var y = 0; y < slip.height; y += 24) {
        cmds.add(EscPos.bitImageStripe(slip, y));
      }
      cmds.add(EscPos.lineSpacingDefault());
    } else {
      for (var y = 0; y < slip.height; y += bandRows) {
        cmds.add(EscPos.rasterBand(slip.rows(y, math.min(slip.height, y + bandRows))));
      }
    }
    cmds.add(EscPos.feed(feedLines));
  }
  return cmds;
}

/// Splits commands into pieces of at most [chunk] bytes (a command may be split
/// across pieces: the printer just sees a byte stream).
Iterable<Uint8List> chunkBytes(List<Uint8List> commands, int chunk) sync* {
  final buf = BytesBuilder(copy: false);
  for (final c in commands) {
    var offset = 0;
    while (offset < c.length) {
      final take = math.min(chunk - buf.length, c.length - offset);
      buf.add(Uint8List.sublistView(c, offset, offset + take));
      offset += take;
      if (buf.length == chunk) yield buf.takeBytes();
    }
  }
  if (buf.length > 0) yield buf.takeBytes();
}
