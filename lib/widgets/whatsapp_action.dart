import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';

import '../models/voter.dart';
import '../services/app_services.dart';
import '../services/slip_capture.dart';
import '../services/slip_data.dart';
import '../services/whatsapp.dart';
import 'slip_widget.dart';

/// WhatsApp green (the brand accent for the WhatsApp buttons).
const whatsAppGreen = Color(0xFF128C7E);

/// A short text version of the slip, used when the image cannot be attached.
String whatsAppSlipText(SlipData slip) {
  final lines = <String>[
    if (slip.title.isNotEmpty) slip.title,
    for (final f in slip.fields.take(5)) '${f.label}: ${f.value}',
  ];
  return lines.join('\n');
}

/// The text slip typed into the chat: header (party / election), every
/// printable field as `*Label* : value` (WhatsApp bold), then the footer.
/// Text is exactly what the app shows (Hindi stays Hindi). A `*` in a value is
/// dropped so it cannot break the bold marks.
String whatsAppTextSlip(SlipData slip) {
  String clean(String t) => t.replaceAll('*', '').trim();
  final lines = <String>[
    if (slip.party.trim().isNotEmpty) '*${clean(slip.party)}*',
    if (slip.election.trim().isNotEmpty) '*${clean(slip.election)}*',
  ];
  if (lines.isNotEmpty && slip.fields.isNotEmpty) lines.add('');
  for (final f in slip.fields) {
    lines.add('*${clean(f.label)}* : ${clean(f.value)}');
  }
  if (slip.footer.trim().isNotEmpty) {
    if (lines.isNotEmpty) lines.add('');
    lines.add(clean(slip.footer));
  }
  return lines.join('\n');
}

/// Draws the slip of [voter] off screen (the same widget as the slip screen) and
/// returns the share-quality PNG (1152 px wide).
Future<Uint8List> renderSlipPng(BuildContext context, Voter voter) async {
  final s = AppScope.of(context);
  final settings = await s.printerSettings.load();
  if (!context.mounted) throw StateError('The screen was closed.');
  final width = settings.dots.toDouble();
  final data = SlipData.of(s.repository, voter, design: s.slipDesign);
  final key = GlobalKey();
  for (final bytes in [s.slipDesign.leaderPhoto, s.slipDesign.symbol]) {
    if (bytes != null) {
      await precacheImage(MemoryImage(bytes), context, onError: (_, _) {});
      if (!context.mounted) throw StateError('The screen was closed.');
    }
  }
  // The slip must really be painted to be captured (a widget drawn outside the
  // screen, or at opacity 0, is skipped by Flutter). So it sits on screen at
  // opacity 1/255: invisible to the eye, ignored by touches, removed right after.
  final entry = OverlayEntry(
    builder: (_) => Positioned(
      left: 0,
      top: 0,
      width: width,
      height: 8000, // taller than any slip; the slip keeps its own height
      child: IgnorePointer(
        child: Opacity(
          opacity: 0.004,
          child: Align(
            alignment: Alignment.topLeft,
            child: Material(
              color: Colors.white,
              child: RepaintBoundary(
                key: key,
                child: SlipWidget(data: data, width: width),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  Overlay.of(context, rootOverlay: true).insert(entry);
  try {
    await WidgetsBinding.instance.endOfFrame;
    await WidgetsBinding.instance.endOfFrame;
    return await captureBoundaryPng(key, pixelRatio: 1152 / width);
  } finally {
    entry.remove();
  }
}

/// Asks which WhatsApp to use when both are installed.
Future<WhatsAppApp?> askWhichWhatsApp(
        BuildContext context, List<WhatsAppApp> installed) =>
    showDialog<WhatsAppApp>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Send with which WhatsApp?'),
        children: [
          for (final a in installed)
            SimpleDialogOption(
              key: ValueKey('pick-${a.package}'),
              onPressed: () => Navigator.pop(ctx, a),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(a.label, style: const TextStyle(fontSize: 16)),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 8),
            child: Text('Remembered. You can change it in Printer settings.',
                style: Theme.of(ctx).textTheme.bodySmall),
          ),
        ],
      ),
    );

/// The message to show after [outcome], or null when WhatsApp simply opened.
String? whatsAppOutcomeMessage(WhatsAppOutcome outcome, String mobile10) =>
    switch (outcome) {
      WhatsAppOutcome.chat ||
      WhatsAppOutcome.cancelled ||
      WhatsAppOutcome.busy ||
      WhatsAppOutcome.textChat ||
      WhatsAppOutcome.greetingThenOnReturn ||
      WhatsAppOutcome.greetingThenImage =>
        null,
      WhatsAppOutcome.imageOnly =>
        'WhatsApp could not open the chat directly. Pick the chat of '
            '+91 $mobile10 and send the slip.',
      WhatsAppOutcome.textOnly =>
        'The slip image could not be attached. The chat opened with a short '
            'text version instead.',
      WhatsAppOutcome.notInstalled =>
        'WhatsApp is not installed on this phone. Install WhatsApp or '
            'WhatsApp Business to send slips.',
      WhatsAppOutcome.failed => 'Could not open WhatsApp.',
    };

/// The greeting of this dataset (`app_meta` `whatsapp_greeting`) or the default.
String whatsAppGreeting(AppServices s) {
  final g = s.repository.meta.whatsappGreeting;
  return g.isEmpty ? defaultWhatsAppGreeting : g;
}

/// Opens WhatsApp for the voter with [mobile10] (the worker taps Send; nothing
/// is sent by the app):
///  - this number's chat not opened yet: the greeting in the chat, then the slip
///    image (mode B by itself after the delay, mode A when the worker returns),
///  - chat already opened: the slip image straight into the chat (one step),
///  - mode "Text slip only": the text slip.
/// Returns true when the chat was opened from here.
Future<bool> sendWhatsAppSlip(
    BuildContext context, Voter voter, String mobile10) async {
  final s = AppScope.of(context);
  final messenger = ScaffoldMessenger.of(context);
  void say(String text) => messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 8)));
  if (s.whatsapp.busy) return false;
  try {
    messenger.hideCurrentSnackBar();
    final slip = SlipData.of(s.repository, voter, design: s.slipDesign);
    final opened = await s.mobiles.chatOpened(mobile10);
    if (!context.mounted) return false;
    final outcome = await s.whatsapp.startSlip(
      rowId: voter.rowId,
      mobile10: mobile10,
      textSlip: whatsAppTextSlip(slip),
      greeting: whatsAppGreeting(s),
      chatOpened: opened,
      renderImage: () async {
        if (!context.mounted) throw StateError('The screen was closed.');
        return renderSlipPng(context, voter);
      },
      choose: (installed) async =>
          context.mounted ? askWhichWhatsApp(context, installed) : null,
    );
    final msg = whatsAppOutcomeMessage(outcome, mobile10);
    if (msg != null) say(msg);
    final nowOpened = outcome == WhatsAppOutcome.textChat ||
        outcome == WhatsAppOutcome.greetingThenImage ||
        outcome == WhatsAppOutcome.greetingThenOnReturn;
    if (nowOpened) {
      try {
        await s.mobiles.markChatOpened(mobile10);
      } catch (_) {
        // only a convenience
      }
    }
    return nowOpened || outcome == WhatsAppOutcome.chat;
  } catch (e) {
    // Error text only (never voter data).
    if (kDebugMode) debugPrint('WhatsApp slip failed: $e');
    say('Could not prepare the slip for WhatsApp.');
    return false;
  }
}

/// "Send slip image again": the image share straight into the chat of
/// [mobile10] (for when WhatsApp showed the contact picker, or the worker
/// cancelled). Falls back to the image-only share, then the short text link.
Future<void> sendWhatsAppSlipImage(
    BuildContext context, Voter voter, String mobile10) async {
  final s = AppScope.of(context);
  final messenger = ScaffoldMessenger.of(context);
  void say(String text) => messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 8)));
  if (s.whatsapp.busy) return;
  try {
    messenger.hideCurrentSnackBar();
    final outcome = await s.whatsapp.sendImageNow(
      rowId: voter.rowId,
      mobile10: mobile10,
      textSlip: whatsAppSlipText(SlipData.of(s.repository, voter, design: s.slipDesign)),
      renderImage: () async {
        if (!context.mounted) throw StateError('The screen was closed.');
        return renderSlipPng(context, voter);
      },
      choose: (installed) async =>
          context.mounted ? askWhichWhatsApp(context, installed) : null,
    );
    final msg = whatsAppOutcomeMessage(outcome, mobile10);
    if (msg != null) say(msg);
  } catch (e) {
    if (kDebugMode) debugPrint('WhatsApp slip image failed: $e');
    say('Could not prepare the slip for WhatsApp.');
  }
}
