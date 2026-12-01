import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'secure_store.dart';

/// The two WhatsApp apps an Android phone can have.
enum WhatsAppApp {
  whatsapp('com.whatsapp', 'WhatsApp'),
  business('com.whatsapp.w4b', 'WhatsApp Business');

  const WhatsAppApp(this.package, this.label);
  final String package;
  final String label;

  static WhatsAppApp? byPackage(String? package) {
    for (final a in values) {
      if (a.package == package) return a;
    }
    return null;
  }
}

/// `91XXXXXXXXXX` for a normalised 10-digit Indian number.
String whatsAppPhone(String mobile10) => '91$mobile10';

/// The WhatsApp chat id the "jid" extra needs.
String whatsAppJid(String mobile10) => '${whatsAppPhone(mobile10)}@s.whatsapp.net';

/// The wa.me link that opens the chat with [text] typed in. (Handed to
/// WhatsApp, never opened by this app: the app has no INTERNET permission.)
String whatsAppLink(String mobile10, String text) =>
    'https://wa.me/${whatsAppPhone(mobile10)}?text=${Uri.encodeComponent(text)}';

/// WhatsApp click-to-chat link: opens the chat with [mobile10] (saved in the
/// contacts or not) with [text] typed in. Handed to WhatsApp only, never opened
/// by this app (no INTERNET permission).
String whatsAppClickToChat(String mobile10, String text) =>
    'https://api.whatsapp.com/send?phone=${whatsAppPhone(mobile10)}'
    '&text=${Uri.encodeComponent(text)}';

/// The greeting typed into a new chat when the dataset has no
/// `whatsapp_greeting` in `app_meta`.
const defaultWhatsAppGreeting = 'नमस्ते 🙏 आपकी मतदाता पर्ची';

/// WhatsApp could not be started in the way asked for.
class WhatsAppLaunchException implements Exception {
  WhatsAppLaunchException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// What became of the image launch scheduled by
/// [WhatsAppPlatform.openChatThenSend].
enum ScheduledSend {
  /// Nothing was scheduled (or it was already reported).
  none,

  /// The native timer ran and launched the image share.
  fired,

  /// The worker came back to the app before the timer ran; it was cancelled.
  cancelled,
}

/// The Android side (intents). A fake replaces it in tests.
abstract class WhatsAppPlatform {
  /// Which of the two WhatsApp apps are installed.
  Future<Set<WhatsAppApp>> installed();

  /// ACTION_SEND with the image (through our FileProvider) straight into the
  /// chat with [mobile10] (the "jid" extra). Nothing is sent automatically.
  Future<void> sendImageToChat(
      {required WhatsAppApp app, required String mobile10, required String imagePath});

  /// ACTION_SEND with the image; the worker picks the chat in WhatsApp.
  Future<void> sendImage({required WhatsAppApp app, required String imagePath});

  /// ACTION_VIEW of the wa.me [url] inside [app].
  Future<void> openLink({required WhatsAppApp app, required String url});

  /// ACTION_VIEW of the click-to-chat [url] inside [app].
  Future<void> openChat({required WhatsAppApp app, required String url});

  /// Schedules (natively, before leaving the app) the jid image share to
  /// [mobile10] after [delay], then opens the click-to-chat [url] inside [app].
  Future<void> openChatThenSend({
    required WhatsAppApp app,
    required String url,
    required String mobile10,
    required String imagePath,
    required Duration delay,
  });

  /// What became of the scheduled image launch (reported once).
  Future<ScheduledSend> takeScheduledState();
}

/// No WhatsApp (used where there is no Android).
class NoWhatsAppPlatform implements WhatsAppPlatform {
  static WhatsAppLaunchException get _no =>
      WhatsAppLaunchException('WhatsApp is not available.');
  @override
  Future<Set<WhatsAppApp>> installed() async => {};
  @override
  Future<void> sendImageToChat(
          {required WhatsAppApp app,
          required String mobile10,
          required String imagePath}) async =>
      throw _no;
  @override
  Future<void> sendImage(
          {required WhatsAppApp app, required String imagePath}) async =>
      throw _no;
  @override
  Future<void> openLink({required WhatsAppApp app, required String url}) async =>
      throw _no;
  @override
  Future<void> openChat({required WhatsAppApp app, required String url}) async =>
      throw _no;
  @override
  Future<void> openChatThenSend(
          {required WhatsAppApp app,
          required String url,
          required String mobile10,
          required String imagePath,
          required Duration delay}) async =>
      throw _no;
  @override
  Future<ScheduledSend> takeScheduledState() async => ScheduledSend.none;
}

class ChannelWhatsAppPlatform implements WhatsAppPlatform {
  ChannelWhatsAppPlatform([MethodChannel? channel])
      : _c = channel ?? const MethodChannel(channelName);

  static const channelName = 'com.elecsarthi.elecsarthi/whatsapp';
  final MethodChannel _c;

  Future<void> _call(String method, Map<String, Object?> args) async {
    try {
      await _c.invokeMethod<void>(method, args);
    } on PlatformException catch (e) {
      throw WhatsAppLaunchException(e.message ?? e.code);
    } on MissingPluginException {
      throw WhatsAppLaunchException('WhatsApp is not available.');
    }
  }

  @override
  Future<Set<WhatsAppApp>> installed() async {
    try {
      final r = await _c.invokeListMethod<String>('installed') ?? const [];
      return {for (final pkg in r) ?WhatsAppApp.byPackage(pkg)};
    } on PlatformException {
      return {};
    } on MissingPluginException {
      return {};
    }
  }

  @override
  Future<void> sendImageToChat(
          {required WhatsAppApp app,
          required String mobile10,
          required String imagePath}) =>
      _call('sendToChat', {
        'package': app.package,
        'jid': whatsAppJid(mobile10),
        'path': imagePath,
      });

  @override
  Future<void> sendImage({required WhatsAppApp app, required String imagePath}) =>
      _call('sendImage', {'package': app.package, 'path': imagePath});

  @override
  Future<void> openLink({required WhatsAppApp app, required String url}) =>
      _call('openLink', {'package': app.package, 'url': url});

  @override
  Future<void> openChat({required WhatsAppApp app, required String url}) =>
      _call('openChat', {'package': app.package, 'url': url});

  @override
  Future<void> openChatThenSend({
    required WhatsAppApp app,
    required String url,
    required String mobile10,
    required String imagePath,
    required Duration delay,
  }) =>
      _call('openChatThenSend', {
        'package': app.package,
        'url': url,
        'jid': whatsAppJid(mobile10),
        'path': imagePath,
        'delayMs': delay.inMilliseconds,
      });

  @override
  Future<ScheduledSend> takeScheduledState() async {
    try {
      final r = await _c.invokeMethod<String>('scheduledState');
      return ScheduledSend.values.firstWhere((e) => e.name == r,
          orElse: () => ScheduledSend.none);
    } on PlatformException {
      return ScheduledSend.none;
    } on MissingPluginException {
      return ScheduledSend.none;
    }
  }
}

/// How a "WhatsApp Slip" ended.
enum WhatsAppOutcome {
  /// WhatsApp opened in the voter's chat with the slip attached (one step: the
  /// chat already existed).
  chat,

  /// The direct chat did not work: WhatsApp opened with the slip, the worker
  /// picks the chat.
  imageOnly,

  /// The image could not be handed over: the chat opened with a short text.
  textOnly,

  /// No WhatsApp on the phone.
  notInstalled,

  /// The worker closed the "which WhatsApp" question.
  cancelled,

  /// Nothing worked.
  failed,

  /// Click-to-chat opened the voter's chat with the text slip typed in.
  textChat,

  /// Mode B: the greeting chat opened; the slip image follows by itself.
  greetingThenImage,

  /// Mode A: the greeting chat opened; the slip image follows when the worker
  /// returns to the app.
  greetingThenOnReturn,

  /// Another send was still in progress; this tap was ignored.
  busy,
}

/// How "WhatsApp Slip" works for a number whose chat is not open yet.
enum WhatsAppMode {
  /// B (default): greeting, then the slip image after a delay, launched by the
  /// app by itself.
  auto,

  /// A: greeting, then the slip image when the worker returns to the app.
  onReturn,

  /// The text slip only.
  textOnly;

  static WhatsAppMode byName(String? name) =>
      values.firstWhere((e) => e.name == name, orElse: () => auto);
}

/// The WhatsApp mode and the delay between the greeting and the image.
class WhatsAppOptions {
  const WhatsAppOptions({this.mode = WhatsAppMode.auto, this.delaySeconds = 3});
  final WhatsAppMode mode;
  final int delaySeconds;

  static const delays = [2, 3, 4, 5];
  Duration get delay => Duration(seconds: delaySeconds);
}

/// Saves [WhatsAppOptions] in the secure store.
class WhatsAppOptionsStore {
  WhatsAppOptionsStore(this._store);
  final SecureStore _store;
  static const modeKey = 'whatsapp_mode';
  static const delayKey = 'whatsapp_delay';

  Future<WhatsAppOptions> load() async {
    final d = int.tryParse(await _store.read(delayKey) ?? '');
    return WhatsAppOptions(
      mode: WhatsAppMode.byName(await _store.read(modeKey)),
      delaySeconds: WhatsAppOptions.delays.contains(d) ? d! : 3,
    );
  }

  Future<void> saveMode(WhatsAppMode m) => _store.write(modeKey, m.name);
  Future<void> saveDelay(int seconds) => _store.write(
      delayKey, '${WhatsAppOptions.delays.contains(seconds) ? seconds : 3}');
}

/// Remembers which WhatsApp the worker chose when both are installed.
class WhatsAppSettingsStore {
  WhatsAppSettingsStore(this._store);
  final SecureStore _store;
  static const _key = 'whatsapp_app';

  Future<WhatsAppApp?> load() async => WhatsAppApp.byPackage(await _store.read(_key));
  Future<void> save(WhatsAppApp? app) async => app == null
      ? _store.delete(_key)
      : _store.write(_key, app.package);
}

/// Asks the worker which WhatsApp to use; null = cancelled.
typedef ChooseWhatsApp = Future<WhatsAppApp?> Function(List<WhatsAppApp> installed);

/// A slip image waiting to be shared into a chat (mode A, or mode B when the
/// worker came back before the timer ran).
class PendingImage {
  PendingImage(this.app, this.mobile10, this.path) : created = DateTime.now();
  final WhatsAppApp app;
  final String mobile10;
  final String path;
  final DateTime created;
}

/// Opens a voter's WhatsApp chat and hands over the slip (the worker taps Send).
class WhatsAppService {
  WhatsAppService({
    WhatsAppPlatform? platform,
    WhatsAppSettingsStore? settings,
    WhatsAppOptionsStore? options,
    Future<Directory> Function()? temporaryDirectory,
    this.grace = const Duration(seconds: 30),
    this.imageGrace = const Duration(minutes: 5),
  })  : platform = platform ?? NoWhatsAppPlatform(),
        settings = settings ?? WhatsAppSettingsStore(MemorySecureStore()),
        options = options ?? WhatsAppOptionsStore(MemorySecureStore()),
        _temporaryDirectory = temporaryDirectory ?? getTemporaryDirectory;

  final WhatsAppPlatform platform;
  final WhatsAppSettingsStore settings;
  final WhatsAppOptionsStore options;
  final Future<Directory> Function() _temporaryDirectory;

  /// The temporary slip image is deleted this long after it was handed to
  /// WhatsApp (WhatsApp copies it when its preview opens). Also removed on
  /// startup and logout with the other slip images.
  final Duration grace;

  /// While the image still has to be shared (greeting phase) its file is kept
  /// this long.
  final Duration imageGrace;
  final Map<String, Timer> _timers = {};

  bool _busy = false;

  /// True while a send is being prepared (taps are ignored meanwhile).
  bool get busy => _busy;

  /// The image waiting to be shared when the worker returns (mode A / B backup).
  PendingImage? pending;

  /// Picks the WhatsApp to use, or null when none is installed / the worker
  /// cancelled ([cancelled] tells which).
  Future<({WhatsAppApp? app, bool cancelled, bool none})> pickApp(
      ChooseWhatsApp choose) async {
    final installed = await platform.installed();
    if (installed.isEmpty) return (app: null, cancelled: false, none: true);
    if (installed.length == 1) {
      return (app: installed.first, cancelled: false, none: false);
    }
    final saved = await settings.load();
    if (saved != null && installed.contains(saved)) {
      return (app: saved, cancelled: false, none: false);
    }
    final ordered = [for (final a in WhatsAppApp.values) if (installed.contains(a)) a];
    final chosen = await choose(ordered);
    if (chosen == null) return (app: null, cancelled: true, none: false);
    await settings.save(chosen);
    return (app: chosen, cancelled: false, none: false);
  }

  /// The main "WhatsApp Slip" action.
  ///
  /// - Mode text only: click-to-chat with [textSlip].
  /// - [chatOpened] (this number's chat was opened before): the image share
  ///   with the jid straight away, one step.
  /// - Otherwise the greeting (click-to-chat), then the image: by itself after
  ///   the delay (mode B) or when the worker returns (mode A).
  ///
  /// [renderImage] draws the slip image; it is called first (so it is ready),
  /// only when an image is needed. Falls back to the old share sheet when the
  /// link cannot be opened. Nothing is sent automatically.
  Future<WhatsAppOutcome> startSlip({
    required int rowId,
    required String mobile10,
    required String textSlip,
    required String greeting,
    required bool chatOpened,
    required Future<Uint8List> Function() renderImage,
    required ChooseWhatsApp choose,
  }) async {
    if (_busy) return WhatsAppOutcome.busy;
    _busy = true;
    try {
      final opts = await options.load();
      final pick = await pickApp(choose);
      if (pick.none) return WhatsAppOutcome.notInstalled;
      final app = pick.app;
      if (app == null) return WhatsAppOutcome.cancelled;

      if (opts.mode == WhatsAppMode.textOnly) {
        try {
          await platform.openChat(
              app: app, url: whatsAppClickToChat(mobile10, textSlip));
          return WhatsAppOutcome.textChat;
        } on WhatsAppLaunchException {
          return _shareSheet(app, await _render(renderImage, rowId));
        }
      }

      // The image first, so it is ready for the second step.
      final path = await _render(renderImage, rowId);
      if (path == null) return WhatsAppOutcome.failed;

      if (chatOpened) {
        // One step: the chat exists, jid share with the image.
        return _directShare(app, mobile10, path, textSlip);
      }

      final url = whatsAppClickToChat(mobile10, greeting);
      try {
        pending = PendingImage(app, mobile10, path);
        if (opts.mode == WhatsAppMode.auto) {
          await platform.openChatThenSend(
              app: app,
              url: url,
              mobile10: mobile10,
              imagePath: path,
              delay: opts.delay);
          _scheduleDelete(path, imageGrace);
          return WhatsAppOutcome.greetingThenImage;
        }
        await platform.openChat(app: app, url: url);
        _scheduleDelete(path, imageGrace);
        return WhatsAppOutcome.greetingThenOnReturn;
      } on WhatsAppLaunchException {
        pending = null;
        return _shareSheet(app, path);
      }
    } finally {
      _busy = false;
    }
  }

  /// "Send slip image again": the jid image share straight into the chat.
  Future<WhatsAppOutcome> sendImageNow({
    required int rowId,
    required String mobile10,
    required String textSlip,
    required Future<Uint8List> Function() renderImage,
    required ChooseWhatsApp choose,
  }) async {
    if (_busy) return WhatsAppOutcome.busy;
    _busy = true;
    try {
      final pick = await pickApp(choose);
      if (pick.none) return WhatsAppOutcome.notInstalled;
      final app = pick.app;
      if (app == null) return WhatsAppOutcome.cancelled;
      final path = await _render(renderImage, rowId);
      if (path == null) return WhatsAppOutcome.failed;
      return _directShare(app, mobile10, path, textSlip);
    } finally {
      _busy = false;
    }
  }

  /// Chat (jid) -> image only -> wa.me text link.
  Future<WhatsAppOutcome> _directShare(
      WhatsAppApp app, String mobile10, String path, String textSlip) async {
    _scheduleDelete(path, grace);
    try {
      await platform.sendImageToChat(app: app, mobile10: mobile10, imagePath: path);
      return WhatsAppOutcome.chat;
    } on WhatsAppLaunchException {
      // fall through
    }
    try {
      await platform.sendImage(app: app, imagePath: path);
      return WhatsAppOutcome.imageOnly;
    } on WhatsAppLaunchException {
      // fall through
    }
    try {
      await platform.openLink(app: app, url: whatsAppLink(mobile10, textSlip));
      return WhatsAppOutcome.textOnly;
    } on WhatsAppLaunchException {
      return WhatsAppOutcome.failed;
    }
  }

  /// The old share sheet: the worker picks the chat.
  Future<WhatsAppOutcome> _shareSheet(WhatsAppApp app, String? path) async {
    if (path == null) return WhatsAppOutcome.failed;
    _scheduleDelete(path, grace);
    try {
      await platform.sendImage(app: app, imagePath: path);
      return WhatsAppOutcome.imageOnly;
    } on WhatsAppLaunchException {
      return WhatsAppOutcome.failed;
    }
  }

  /// Called when the worker is back in the app: the image that still has to be
  /// shared, or null. (Mode B: only when the timer did not run.)
  Future<PendingImage?> pendingOnResume() async {
    final state = await platform.takeScheduledState();
    final p0 = pending;
    if (p0 == null) return null;
    if (state == ScheduledSend.fired ||
        DateTime.now().difference(p0.created) > imageGrace) {
      pending = null;
      return null;
    }
    return p0;
  }

  /// Shares the pending image into its chat (the app is in front: allowed).
  Future<WhatsAppOutcome> sendPending() async {
    final p0 = pending;
    pending = null;
    if (p0 == null) return WhatsAppOutcome.failed;
    return _directShare(p0.app, p0.mobile10, p0.path, '');
  }

  /// The worker cancelled the pending image.
  void cancelPending() {
    final p0 = pending;
    pending = null;
    if (p0 != null) _scheduleDelete(p0.path, grace);
  }

  /// Draws and saves the slip image; null when that fails.
  Future<String?> _render(Future<Uint8List> Function() render, int rowId) async {
    try {
      return await _saveImage(await render(), rowId);
    } catch (_) {
      return null;
    }
  }

  Future<String> _saveImage(Uint8List png, int rowId) async {
    final dir = Directory(p.join((await _temporaryDirectory()).path, 'slips'));
    await dir.create(recursive: true);
    final f = File(p.join(dir.path, 'whatsapp_$rowId.png'));
    await f.writeAsBytes(png, flush: true);
    return f.path;
  }

  void _scheduleDelete(String path, Duration after) {
    _timers.remove(path)?.cancel();
    _timers[path] = Timer(after, () async {
      _timers.remove(path);
      try {
        final f = File(path);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    });
  }
}
