import 'package:flutter/services.dart';

typedef CopyProgress = void Function(int copied, int total);

/// Copies a bundled asset to a file, byte for byte, without loading it into
/// memory. (An interface so tests can use a fake.)
abstract class AssetCopier {
  /// Copies [asset] to [destPath] (written as `<dest>.part`, then renamed).
  /// Returns the number of bytes copied. [total] is -1 when unknown.
  Future<int> copy({
    required String asset,
    required String destPath,
    CopyProgress? onProgress,
  });
}

class AssetCopyException implements Exception {
  AssetCopyException(this.message, {this.missing = false});
  final String message;

  /// The asset is not in this APK at all.
  final bool missing;
  @override
  String toString() => message;
}

/// Android implementation: MainActivity streams the asset out of the APK on a
/// background thread (see MainActivity.kt).
class PlatformAssetCopier implements AssetCopier {
  PlatformAssetCopier() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'progress') {
        final a = Map<Object?, Object?>.from(call.arguments as Map);
        _listener?.call((a['copied'] as num).toInt(), (a['total'] as num).toInt());
      }
    });
  }

  static const _channel = MethodChannel('com.elecsarthi.elecsarthi/bundled');
  CopyProgress? _listener;

  @override
  Future<int> copy({
    required String asset,
    required String destPath,
    CopyProgress? onProgress,
  }) async {
    _listener = onProgress;
    try {
      final n = await _channel
          .invokeMethod<int>('copyAsset', {'asset': asset, 'dest': destPath});
      return n ?? 0;
    } on PlatformException catch (e) {
      throw AssetCopyException(e.message ?? 'Copy failed',
          missing: e.code == 'NO_ASSET');
    } finally {
      _listener = null;
    }
  }
}
