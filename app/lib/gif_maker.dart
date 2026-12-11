
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import 'compositor.dart';
import 'models.dart';

/// Animated GIF / boomerang from a burst of shots (pure Dart encoder from package:image, runs in an isolate).
class GifMaker {
  /// Returns (gif bytes, still PNG of the first frame).
  static Future<(Uint8List, Uint8List)> make(List<Uint8List> shots, CaptureSettings c, CameraSettings cam) async {
    final overlay = await SheetCompositor.decodeFile(c.gifOverlayPath);
    final frames = <({Uint8List rgba, int w, int h})>[];
    for (final s in shots) {
      frames.add(await SheetCompositor.gifFrame(s,
          width: c.gifWidth.clamp(240, 1080), aspect: c.gifAspect, overlay: overlay, mirror: cam.mirrorPhoto, quarterTurns: cam.quarterTurns));
    }
    if (frames.isEmpty) throw 'No frames';
    final still = await SheetCompositor.rgbaToPng(frames.first.rgba, frames.first.w, frames.first.h);
    final gif = await compute(_encode, _GifJob(
      frames.map((f) => f.rgba).toList(),
      frames.first.w,
      frames.first.h,
      (c.gifDelayMs / 10).round().clamp(2, 500),
      c.gifPingPong,
    ));
    return (gif, still);
  }

  static Uint8List _encode(_GifJob j) {
    final enc = img.GifEncoder(repeat: 0, samplingFactor: 20, quantizerType: img.QuantizerType.octree);
    final order = <int>[for (var i = 0; i < j.frames.length; i++) i];
    if (j.pingPong && j.frames.length > 2) {
      for (var i = j.frames.length - 2; i > 0; i--) {
        order.add(i);
      }
    }
    for (final i in order) {
      final im = img.Image.fromBytes(width: j.w, height: j.h, bytes: j.frames[i].buffer, numChannels: 4);
      enc.addFrame(im, duration: j.delayCs);
    }
    return enc.finish() ?? Uint8List(0);
  }
}

class _GifJob {
  final List<Uint8List> frames;
  final int w, h, delayCs;
  final bool pingPong;
  _GifJob(this.frames, this.w, this.h, this.delayCs, this.pingPong);
}
