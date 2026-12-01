import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../widgets/slip_widget.dart';
import 'escpos.dart';

/// Renders the [RepaintBoundary] behind [key] to PNG bytes.
///
/// The boundary must be on screen's widget tree and laid out (it does not have
/// to be visible). [pixelRatio] 3 gives a crisp 1152 px wide slip.
Future<Uint8List> captureBoundaryPng(GlobalKey key,
    {double pixelRatio = slipPixelRatio}) async {
  final object = key.currentContext?.findRenderObject();
  if (object is! RenderRepaintBoundary) {
    throw StateError('The slip is not on screen yet.');
  }
  // In debug mode a boundary that has not been painted cannot be captured.
  // debugNeedsPaint only exists in debug builds: reading it in profile/release
  // throws a LateInitializationError, so it must stay behind kDebugMode.
  if (kDebugMode && object.debugNeedsPaint) {
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await WidgetsBinding.instance.endOfFrame;
  }
  final ui.Image image = await object.toImage(pixelRatio: pixelRatio);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw StateError('Could not encode the slip image.');
    return data.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

/// Captures the slip behind [boundary] exactly 1:1 (one slip pixel = one printer
/// dot, so the layout width must already be the printer's dot width) and turns
/// it into a 1-bit image: sharp threshold, dithering only inside the leader
/// photo and symbol areas ([photoKey], [symbolKey]).
Future<MonoImage> captureBoundaryMono(
  GlobalKey boundary, {
  GlobalKey? photoKey,
  GlobalKey? symbolKey,
  Darkness darkness = Darkness.normal,
}) async {
  final object = boundary.currentContext?.findRenderObject();
  if (object is! RenderRepaintBoundary) {
    throw StateError('The slip is not on screen yet.');
  }
  if (kDebugMode && object.debugNeedsPaint) {
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await WidgetsBinding.instance.endOfFrame;
  }
  PixelRect? rectOf(GlobalKey? key) {
    final ro = key?.currentContext?.findRenderObject();
    if (ro is! RenderBox || !ro.hasSize) return null;
    final topLeft = ro.localToGlobal(Offset.zero, ancestor: object);
    return PixelRect(topLeft.dx.round(), topLeft.dy.round(),
        (topLeft.dx + ro.size.width).round(), (topLeft.dy + ro.size.height).round());
  }

  final regions = [?rectOf(photoKey), ?rectOf(symbolKey)];
  final ui.Image image = await object.toImage(pixelRatio: 1);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) throw StateError('Could not read the slip image.');
    return toMono(data.buffer.asUint8List(), image.width, image.height,
        ditherRegions: regions, darkness: darkness);
  } finally {
    image.dispose();
  }
}

/// Encodes a 1-bit image as a black-and-white PNG (for checking what will print).
Future<Uint8List> monoToPng(MonoImage mono) async {
  final px = Uint8List(mono.width * mono.height * 4);
  for (var y = 0; y < mono.height; y++) {
    for (var x = 0; x < mono.width; x++) {
      final v = mono.isBlack(x, y) ? 0 : 255;
      final i = (y * mono.width + x) * 4;
      px[i] = v;
      px[i + 1] = v;
      px[i + 2] = v;
      px[i + 3] = 255;
    }
  }
  final c = Completer<ui.Image>();
  ui.decodeImageFromPixels(px, mono.width, mono.height, ui.PixelFormat.rgba8888, c.complete);
  final img = await c.future;
  try {
    final d = await img.toByteData(format: ui.ImageByteFormat.png);
    return d!.buffer.asUint8List();
  } finally {
    img.dispose();
  }
}
