import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:barcode/barcode.dart';
import 'package:flutter/material.dart';

import 'models.dart';

/// Builds the final print sheet at [dpi] (default 300) from the layout and the captured shots.
class SheetCompositor {
  static Future<ui.Image> _decode(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    return frame.image;
  }

  static Future<ui.Image?> _decodeFile(String? path) async {
    if (path == null) return null;
    final f = File(path);
    if (!await f.exists()) return null;
    return _decode(await f.readAsBytes());
  }

  static String fillText(String t, BoothEvent event) {
    final d = event.date;
    return t
        .replaceAll('{event}', event.name)
        .replaceAll('{venue}', event.venue)
        .replaceAll('{date}', '${d.day.toString().padLeft(2, '0')}-${d.month.toString().padLeft(2, '0')}-${d.year}');
  }

  /// Draws a QR code for [data] into [dst] (white quiet zone, [dark] modules).
  static void drawQr(Canvas canvas, String data, Rect dst, {Color dark = Colors.black}) {
    final side = math.min(dst.width, dst.height);
    final box = Rect.fromCenter(center: dst.center, width: side, height: side);
    canvas.drawRect(box, Paint()..color = Colors.white);
    final inner = box.deflate(side * 0.06);
    final paint = Paint()..color = dark;
    try {
      for (final el in Barcode.qrCode().make(data.isEmpty ? ' ' : data, width: inner.width, height: inner.height)) {
        if (el is BarcodeBar && el.black) {
          canvas.drawRect(Rect.fromLTWH(inner.left + el.left, inner.top + el.top, el.width + 0.5, el.height + 0.5), paint);
        }
      }
    } catch (_) {}
  }

  /// [shots] index 0 = photo number 1. [qrData] = this guest's photo link (for QR elements). Returns PNG bytes.
  static Future<Uint8List> compose({
    required BoothEvent event,
    required List<Uint8List> shots,
    double dpi = 300,
    PhotoLayout? layout,
    String qrData = '',
  }) async {
    layout ??= event.layout;
    final wPx = (layout.paper.w * dpi).round();
    final hPx = (layout.paper.h * dpi).round();
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Rect.fromLTWH(0, 0, wPx.toDouble(), hPx.toDouble()));

    canvas.drawRect(Rect.fromLTWH(0, 0, wPx.toDouble(), hPx.toDouble()), Paint()..color = Color(layout.background));
    final bgImg = await _decodeFile(layout.backgroundImage);
    if (bgImg != null) drawCover(canvas, bgImg, Rect.fromLTWH(0, 0, wPx.toDouble(), hPx.toDouble()), 0);

    final decoded = <ui.Image>[];
    for (final s in shots) {
      decoded.add(await _decode(s));
    }

    for (final e in layout.elements) {
      final rect = Rect.fromLTWH(e.x * dpi, e.y * dpi, e.w * dpi, e.h * dpi);
      switch (e.type) {
        case ElementType.photo:
          if (decoded.isEmpty) break;
          final img = decoded[(e.photoNumber - 1).clamp(0, decoded.length - 1)];
          final bleed = layout.bleedMm / 25.4 * dpi;
          drawCover(canvas, img, rect.inflate(bleed), e.rotation,
              mirror: event.camera.mirrorPhoto, quarterTurns: event.camera.quarterTurns);
          break;
        case ElementType.image:
          final img = await _decodeFile(e.imagePath);
          if (img != null) _drawContain(canvas, img, rect, e.rotation);
          break;
        case ElementType.text:
          _drawText(canvas, fillText(e.text, event), rect, e, dpi);
          break;
        case ElementType.qr:
          final data = e.text.trim().isEmpty || e.text.trim() == '{link}' ? qrData : fillText(e.text, event);
          canvas.save();
          canvas.translate(rect.center.dx, rect.center.dy);
          canvas.rotate(e.rotation * math.pi / 180);
          drawQr(canvas, data.isEmpty ? 'https://octosnap.net' : data,
              Rect.fromCenter(center: Offset.zero, width: rect.width, height: rect.height),
              dark: Color(e.color));
          canvas.restore();
          break;
      }
    }

    // Full-sheet template on top (PNG with transparent photo windows).
    final tpl = await _decodeFile(layout.templatePath);
    if (tpl != null) {
      canvas.drawImageRect(
        tpl,
        Rect.fromLTWH(0, 0, tpl.width.toDouble(), tpl.height.toDouble()),
        Rect.fromLTWH(0, 0, wPx.toDouble(), hPx.toDouble()),
        Paint()..filterQuality = FilterQuality.high,
      );
    }

    if (event.print.cutMarks) _drawCutMarks(canvas, layout, dpi, wPx.toDouble(), hPx.toDouble());
    if (layout.cropMarks) _drawCropMarks(canvas, layout, dpi);

    final picture = recorder.endRecording();
    final image = await picture.toImage(wPx, hPx);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  /// Short ticks on the sheet edges at every photo-box edge, so magnets can be cut straight.
  static void _drawCutMarks(Canvas canvas, PhotoLayout layout, double dpi, double w, double h) {
    final xs = <double>{}, ys = <double>{};
    for (final e in layout.elements) {
      if (e.type != ElementType.photo) continue;
      xs..add(e.x * dpi)..add((e.x + e.w) * dpi);
      ys..add(e.y * dpi)..add((e.y + e.h) * dpi);
    }
    final len = 0.12 * dpi;
    final paint = Paint()
      ..color = const Color(0xFF555555)
      ..strokeWidth = math.max(1, dpi / 150);
    for (final x in xs) {
      if (x <= 1 || x >= w - 1) continue;
      canvas.drawLine(Offset(x, 0), Offset(x, len), paint);
      canvas.drawLine(Offset(x, h - len), Offset(x, h), paint);
    }
    for (final y in ys) {
      if (y <= 1 || y >= h - 1) continue;
      canvas.drawLine(Offset(0, y), Offset(len, y), paint);
      canvas.drawLine(Offset(w - len, y), Offset(w, y), paint);
    }
  }

  /// Crop marks at the four trim corners of every photo box, starting just outside the bleed.
  static void _drawCropMarks(Canvas canvas, PhotoLayout layout, double dpi) {
    final mm = dpi / 25.4;
    final start = layout.bleedMm * mm + 0.5 * mm; // gap after the bleed edge
    final len = 3 * mm;
    final paint = Paint()
      ..color = const Color(0xFF333333)
      ..strokeWidth = math.max(1, dpi / 300);
    for (final e in layout.elements) {
      if (e.type != ElementType.photo) continue;
      final l = e.x * dpi, t = e.y * dpi, r = (e.x + e.w) * dpi, b = (e.y + e.h) * dpi;
      for (final x in [l, r]) {
        final dir = x == l ? -1 : 1;
        for (final y in [t, b]) {
          final dy = y == t ? -1 : 1;
          // horizontal mark on the trim line y, outside the box
          canvas.drawLine(Offset(x + dir * start, y), Offset(x + dir * (start + len), y), paint);
          // vertical mark on the trim line x, outside the box
          canvas.drawLine(Offset(x, y + dy * start), Offset(x, y + dy * (start + len)), paint);
        }
      }
    }
  }

  /// Printer calibration sheet: a border 3 mm inside the paper edge, centre cross and mm rulers.
  static Future<Uint8List> calibrationSheet(PaperSize paper, {double dpi = 300}) async {
    final wPx = (paper.w * dpi).round(), hPx = (paper.h * dpi).round();
    final w = wPx.toDouble(), h = hPx.toDouble();
    final mm = dpi / 25.4;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Rect.fromLTWH(0, 0, w, h));
    canvas.drawRect(Rect.fromLTWH(0, 0, w, h), Paint()..color = Colors.white);
    final line = Paint()
      ..color = Colors.black
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawRect(Rect.fromLTWH(3 * mm, 3 * mm, w - 6 * mm, h - 6 * mm), line);
    canvas.drawLine(Offset(w / 2, h / 2 - 10 * mm), Offset(w / 2, h / 2 + 10 * mm), line);
    canvas.drawLine(Offset(w / 2 - 10 * mm, h / 2), Offset(w / 2 + 10 * mm, h / 2), line);
    // mm rulers from each edge (10 mm long, tick every 1 mm, long tick every 5)
    final tick = Paint()
      ..color = brandOrange
      ..strokeWidth = 2;
    for (var i = 0; i <= 10; i++) {
      final l = (i % 5 == 0 ? 4 : 2) * mm;
      canvas.drawLine(Offset(w / 2 + 6 * mm, i * mm), Offset(w / 2 + 6 * mm + l, i * mm), tick); // top
      canvas.drawLine(Offset(w / 2 + 6 * mm, h - i * mm), Offset(w / 2 + 6 * mm + l, h - i * mm), tick); // bottom
      canvas.drawLine(Offset(i * mm, h / 2 + 6 * mm), Offset(i * mm, h / 2 + 6 * mm + l), tick); // left
      canvas.drawLine(Offset(w - i * mm, h / 2 + 6 * mm), Offset(w - i * mm, h / 2 + 6 * mm + l), tick); // right
    }
    final tp = TextPainter(
      text: TextSpan(
          text: 'OctoSnap calibration ${paper.name}\nBlack border should be 3 mm from every edge.\n'
              'Orange ticks = 1 mm from the edge.',
          style: TextStyle(fontFamily: 'Poppins', fontSize: 0.11 * dpi, color: Colors.black)),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: w * 0.8);
    tp.paint(canvas, Offset((w - tp.width) / 2, h / 2 + 14 * mm));
    final image = await recorder.endRecording().toImage(wPx, hPx);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  /// Fills [dst] with [img] (center crop), with box rotation, mirror and quarter turns.
  static void drawCover(Canvas canvas, ui.Image img, Rect dst, double rotationDeg,
      {bool mirror = false, int quarterTurns = 0}) {
    canvas.save();
    canvas.translate(dst.center.dx, dst.center.dy);
    canvas.rotate(rotationDeg * math.pi / 180);
    final box = Rect.fromCenter(center: Offset.zero, width: dst.width, height: dst.height);
    canvas.clipRect(box);
    final qt = quarterTurns % 4;
    canvas.rotate(qt * math.pi / 2);
    if (mirror) canvas.scale(-1, 1);
    final sw = img.width.toDouble(), sh = img.height.toDouble();
    final effW = qt.isOdd ? sh : sw;
    final effH = qt.isOdd ? sw : sh;
    final scale = math.max(dst.width / effW, dst.height / effH);
    final out = Rect.fromCenter(center: Offset.zero, width: sw * scale, height: sh * scale);
    canvas.drawImageRect(img, Rect.fromLTWH(0, 0, sw, sh), out, Paint()..filterQuality = FilterQuality.high);
    canvas.restore();
  }

  static void _drawContain(Canvas canvas, ui.Image img, Rect dst, double rotationDeg) {
    canvas.save();
    canvas.translate(dst.center.dx, dst.center.dy);
    canvas.rotate(rotationDeg * math.pi / 180);
    final sw = img.width.toDouble(), sh = img.height.toDouble();
    final scale = math.min(dst.width / sw, dst.height / sh);
    final out = Rect.fromCenter(center: Offset.zero, width: sw * scale, height: sh * scale);
    canvas.drawImageRect(img, Rect.fromLTWH(0, 0, sw, sh), out, Paint()..filterQuality = FilterQuality.high);
    canvas.restore();
  }

  static TextAlign alignOf(String a) => a == 'left' ? TextAlign.left : (a == 'right' ? TextAlign.right : TextAlign.center);

  /// Text style of a text element at [pxPerInch] (300 for print, screen scale in the editor).
  static TextStyle textStyle(LayoutElement e, double pxPerInch) => TextStyle(
        fontFamily: e.fontFamily,
        fontSize: e.fontSize / 72 * pxPerInch,
        color: Color(e.color),
        fontWeight: e.bold ? FontWeight.w700 : FontWeight.w400,
        shadows: e.shadow
            ? [Shadow(color: Color(e.shadowColor), blurRadius: pxPerInch * 0.03, offset: Offset(pxPerInch * 0.012, pxPerInch * 0.012))]
            : null,
      );

  static void _drawText(Canvas canvas, String text, Rect dst, LayoutElement e, double dpi) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: textStyle(e, dpi)),
      textAlign: alignOf(e.align),
      textDirection: TextDirection.ltr,
      maxLines: 3,
      ellipsis: '…',
    )..layout(minWidth: dst.width, maxWidth: dst.width);
    canvas.save();
    canvas.translate(dst.center.dx, dst.center.dy);
    canvas.rotate(e.rotation * math.pi / 180);
    tp.paint(canvas, Offset(-tp.width / 2, -tp.height / 2));
    canvas.restore();
  }

  /// One GIF frame: the shot cropped to [width] x [width/aspect], overlay PNG on top. Returns raw RGBA.
  static Future<({Uint8List rgba, int w, int h})> gifFrame(Uint8List shot,
      {required int width, required double aspect, ui.Image? overlay, bool mirror = false, int quarterTurns = 0}) async {
    final w = width, h = (width / aspect).round();
    final codec = await ui.instantiateImageCodec(shot, targetWidth: math.max(w, h) * 2);
    final img = (await codec.getNextFrame()).image;
    final rec = ui.PictureRecorder();
    final c = Canvas(rec, Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
    drawCover(c, img, Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), 0, mirror: mirror, quarterTurns: quarterTurns);
    if (overlay != null) {
      c.drawImageRect(overlay, Rect.fromLTWH(0, 0, overlay.width.toDouble(), overlay.height.toDouble()),
          Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), Paint()..filterQuality = FilterQuality.high);
    }
    final out = await rec.endRecording().toImage(w, h);
    final data = await out.toByteData(format: ui.ImageByteFormat.rawRgba);
    return (rgba: data!.buffer.asUint8List(), w: w, h: h);
  }

  static Future<ui.Image?> decodeFile(String? path) => _decodeFile(path);

  /// PNG of raw RGBA pixels.
  static Future<Uint8List> rgbaToPng(Uint8List rgba, int w, int h) async {
    final buf = await ui.ImmutableBuffer.fromUint8List(rgba);
    final desc = ui.ImageDescriptor.raw(buf, width: w, height: h, pixelFormat: ui.PixelFormat.rgba8888);
    final codec = await desc.instantiateCodec();
    final img = (await codec.getNextFrame()).image;
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  /// Two 2x6 strips side by side on one 4x6 (portrait) with a cut line in the middle.
  static Future<Uint8List> twoUp2x6(Uint8List stripPng, {double dpi = 300}) async {
    final strip = await _decode(stripPng);
    final w = (4 * dpi).round(), h = (6 * dpi).round();
    final rec = ui.PictureRecorder();
    final c = Canvas(rec, Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
    c.drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), Paint()..color = Colors.white);
    final src = Rect.fromLTWH(0, 0, strip.width.toDouble(), strip.height.toDouble());
    final p = Paint()..filterQuality = FilterQuality.high;
    c.drawImageRect(strip, src, Rect.fromLTWH(0, 0, w / 2, h.toDouble()), p);
    c.drawImageRect(strip, src, Rect.fromLTWH(w / 2, 0, w / 2, h.toDouble()), p);
    final img = await rec.endRecording().toImage(w, h);
    return (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
  }

  /// Test page for print alignment: edge border 3 mm in, centre cross, mm rulers and every photo box
  /// outline of [layout] (dashed = cutter line), so it can be measured on paper.
  static Future<Uint8List> testPage(PhotoLayout layout, {double dpi = 300}) async {
    final base = await _decode(await calibrationSheet(layout.paper, dpi: dpi));
    final w = base.width.toDouble(), h = base.height.toDouble();
    final rec = ui.PictureRecorder();
    final c = Canvas(rec, Rect.fromLTWH(0, 0, w, h));
    c.drawImage(base, Offset.zero, Paint());
    final dash = Paint()
      ..color = const Color(0xFF0F4C81)
      ..strokeWidth = math.max(1, dpi / 150);
    for (final e in layout.photoBoxes) {
      final r = Rect.fromLTWH(e.x * dpi, e.y * dpi, e.w * dpi, e.h * dpi);
      _dashRect(c, r, dash, dpi * 0.05);
    }
    if (layout.cropMarks) _drawCropMarks(c, layout, dpi);
    final img = await rec.endRecording().toImage(base.width, base.height);
    return (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
  }

  static void _dashRect(Canvas c, Rect r, Paint p, double len) {
    void line(Offset a, Offset b) {
      final d = (b - a).distance;
      final dir = (b - a) / d;
      for (var t = 0.0; t < d; t += len * 2) {
        c.drawLine(a + dir * t, a + dir * math.min(d, t + len), p);
      }
    }

    line(r.topLeft, r.topRight);
    line(r.topRight, r.bottomRight);
    line(r.bottomRight, r.bottomLeft);
    line(r.bottomLeft, r.topLeft);
  }
}
