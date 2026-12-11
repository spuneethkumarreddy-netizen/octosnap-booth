import 'dart:io';

import 'package:flutter/services.dart';

import 'canon_helper.dart';

/// Canon EOS DSLR / mirrorless.
/// - Android: USB Host + PTP (MethodChannel 'octosnap/dslr', CanonPtpCamera.kt).
/// - Windows: OctoSnap Camera helper (OctoSnapCamera.exe, Canon EDSDK) over HTTP on 127.0.0.1:5514.
class Dslr {
  static const _ch = MethodChannel('octosnap/dslr');

  static bool get supported => Platform.isAndroid || Platform.isWindows;
  static bool get _win => Platform.isWindows;

  /// Opens the camera; asks USB permission the first time (Android). Returns the model name.
  static Future<String> connect() async {
    if (_win) return CanonHelper.instance.connect();
    return (await _ch.invokeMethod<String>('connect')) ?? 'Canon camera';
  }

  static Future<void> startLiveView() => _win ? CanonHelper.instance.startLiveView() : _ch.invokeMethod('startLiveView');

  /// One live-view JPEG, or null when the camera isn't ready yet.
  static Future<Uint8List?> liveFrame() =>
      _win ? CanonHelper.instance.liveFrame() : _ch.invokeMethod<Uint8List>('liveFrame');

  /// Fires the shutter and returns the full-resolution JPEG.
  static Future<Uint8List> capture() async {
    if (_win) return CanonHelper.instance.capture();
    final b = await _ch.invokeMethod<Uint8List>('capture');
    if (b == null) throw 'Camera returned no photo';
    return b;
  }

  /// Photo taken with the CAMERA'S OWN shutter button (sent to the phone/PC), or null if none.
  static Future<Uint8List?> pollExternal() =>
      _win ? CanonHelper.instance.pollExternal() : _ch.invokeMethod<Uint8List>('pollExternal');

  /// Last "photo did not arrive" problem (Windows helper), shown on screen. Null = fine.
  static String? get lastProblem => _win ? CanonHelper.instance.lastProblem : null;

  /// Short status for the header chip, e.g. "Canon EOS R10 · 82%". Null = no camera.
  static Future<String?> chip() async {
    try {
      if (_win) {
        final s = await CanonHelper.instance.status(timeout: const Duration(milliseconds: 800));
        if (s == null || s['connected'] != true) return null;
        final b = s['battery'];
        return '${s['model'] ?? 'Canon'}${b != null ? ' · ${b == 'AC' ? 'AC' : '$b%'}' : ''}';
      }
      if (Platform.isAndroid) {
        return (await _ch.invokeMethod<bool>('isConnected')) == true ? 'Canon (USB)' : null;
      }
    } catch (_) {}
    return null;
  }

  static Future<bool> isConnected() async {
    if (_win) return CanonHelper.instance.isConnected();
    return (await _ch.invokeMethod<bool>('isConnected')) ?? false;
  }

  static Future<void> close() async {
    try {
      if (_win) {
        await CanonHelper.instance.close();
      } else {
        await _ch.invokeMethod('close');
      }
    } catch (_) {}
  }
}
