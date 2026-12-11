import 'dart:ui' as ui;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:octosnap_booth/compositor.dart';
import 'package:octosnap_booth/models.dart';
import 'package:octosnap_booth/template_archive.dart';

Future<List<int>> _shot() async {
  final rec = ui.PictureRecorder();
  Canvas(rec).drawRect(const Rect.fromLTWH(0, 0, 400, 300), Paint()..color = Colors.orange);
  final img = await rec.endRecording().toImage(400, 300);
  return (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
}

void main() {
  test('six magnets on 4x6 renders 1200x1800 at 300 DPI with one shot', () async {
    final ev = BoothEvent(id: 't', name: 'Test', date: DateTime(2026, 11, 1));
    expect(ev.layout.shotCount, 1);
    expect(ev.layout.elements.length, 6);
    final shot = await _shot();
    final png = await SheetCompositor.compose(event: ev, shots: [Uint8List.fromList(shot)]);
    final codec = await ui.instantiateImageCodec(png);
    final img = (await codec.getNextFrame()).image;
    expect(img.width, 1200);
    expect(img.height, 1800);
  });

  test('event json round trip', () {
    final ev = BoothEvent(id: 'x', name: 'Wedding', date: DateTime(2026, 11, 1), layout: PhotoLayout.strip3());
    final back = BoothEvent.fromJson(ev.toJson());
    expect(back.layout.paper.name, '2x6');
    expect(back.layout.shotCount, 3);
  });

  test('Magnets 2x preset: 6x4 landscape, two 2.5x3.5 boxes centred, 1 shot', () async {
    final l = PhotoLayout.twoMagnets();
    expect(l.paper.w, 6);
    expect(l.paper.h, 4);
    final boxes = l.elements.where((x) => x.type == ElementType.photo).toList();
    expect(boxes.length, 2);
    for (final b in boxes) {
      expect(b.w, 2.5);
      expect(b.h, 3.5);
    }
    expect(boxes.first.x, closeTo(6 - (boxes.last.x + 2.5), 1e-9)); // centred
    expect(boxes.first.y, closeTo(0.25, 1e-9));
    expect(l.shotCount, 1);
    expect(l.bleedMm, 1.5);
    final ev = BoothEvent(id: 'm', name: 'Magnets', date: DateTime(2026, 11, 14), layout: l);
    final png = await SheetCompositor.compose(event: ev, shots: [Uint8List.fromList(await _shot())]);
    final img = (await (await ui.instantiateImageCodec(png)).getNextFrame()).image;
    expect(img.width, 1800);
    expect(img.height, 1200);
  });

  test('pair mode: box 1 = shot 1, box 2 = shot 2; json keeps settings', () {
    final l = PhotoLayout.twoMagnets()..pairMode = true;
    expect(l.pairActive, true);
    final p = l.pairLayout();
    expect(p.elements.map((e) => e.photoNumber).toList(), [1, 2]);
    expect(p.shotCount, 2);
    final back = PhotoLayout.fromJson(l.toJson());
    expect(back.pairMode, true);
    expect(back.cropMarks, true);
    final cs = CaptureSettings.fromJson(CaptureSettings(roaming: true, autoAccept: false).toJson());
    expect(cs.roaming, true);
    expect(cs.autoAccept, false);
    expect(CaptureSettings.fromJson({}).autoAccept, true);
  });

  test('print settings: Windows usePrinterSettings round trip, default on (Build 11)', () {
    final ps = PrintSettings(usePrinterSettings: true, printerName: 'EPSON L8050 Series', printerUrl: 'EPSON L8050 Series');
    final back = PrintSettings.fromJson(ps.toJson());
    expect(back.usePrinterSettings, true);
    expect(back.printerName, 'EPSON L8050 Series');
    expect(PrintSettings.fromJson({}).usePrinterSettings, true);
    expect(PrintSettings.fromJson({}).winMethod, 'image');
    final lim = PrintSettings.fromJson(PrintSettings(limitsOn: true, eventLimit: 310, eventPrinted: 4, sessionLimit: 5).toJson());
    expect(lim.eventLeft, 306);
    expect(lim.sessionLimit, 5);
  });

  test('Centre / Fit / Fill on 6x4 (owner example 2026-11-15)', () {
    const p = PaperSize('6x4', 6, 4);
    final e = LayoutElement(type: ElementType.photo, x: 0.25, y: 0.25, w: 5.35, h: 3.40);
    e.centreOn(p);
    expect(e.x, closeTo(0.325, 1e-9));
    expect(e.y, closeTo(0.30, 1e-9));
    e.fitTo(p);
    expect(e.w <= 6 + 1e-9 && e.h <= 4 + 1e-9, true);
    expect(e.w / e.h, closeTo(5.35 / 3.40, 0.01));
    e.fillPage(p);
    expect([e.x, e.y, e.w, e.h], [0, 0, 6, 4]);
  });

  test('Even space: 2 boxes in a row get equal gaps', () {
    final l = PhotoLayout(paper: const PaperSize('6x4', 6, 4), elements: [
      LayoutElement(type: ElementType.photo, x: 0.1, y: 0.2, w: 2.5, h: 3.5),
      LayoutElement(type: ElementType.photo, x: 3.0, y: 0.3, w: 2.5, h: 3.5),
    ]);
    l.evenSpace(l.photoBoxes);
    final a = l.photoBoxes[0], b = l.photoBoxes[1];
    final gap1 = a.x, gap2 = b.x - (a.x + a.w), gap3 = 6 - (b.x + b.w);
    expect(gap1, closeTo(gap2, 0.002));
    expect(gap2, closeTo(gap3, 0.002));
    expect(a.y, closeTo(0.25, 1e-9));
  });

  test('all presets build and have photo boxes', () {
    for (final p in PhotoLayout.presets) {
      final l = PhotoLayout.preset(p.id)!;
      expect(l.photoBoxes, isNotEmpty, reason: p.id);
      expect(l.name, p.label);
    }
  });

  test('QR element: json round trip and renders on the sheet', () async {
    final l = PhotoLayout.single6x4()
      ..elements.add(LayoutElement(type: ElementType.qr, x: 4.6, y: 2.6, w: 1.2, h: 1.2, text: '', color: 0xFF000000));
    final back = PhotoLayout.fromJson(l.toJson());
    expect(back.elements.last.type, ElementType.qr);
    final ev = BoothEvent(id: 'q', name: 'QR', date: DateTime(2026, 12, 11), layout: back);
    final png = await SheetCompositor.compose(
        event: ev, shots: [Uint8List.fromList(await _shot())], qrData: 'https://octosnap.net/p/abc123');
    final img = (await (await ui.instantiateImageCodec(png)).getNextFrame()).image;
    expect(img.width, 1800);
    expect(img.height, 1200);
  });

  test('test page and 2x6 cut sizes', () async {
    final tp = await SheetCompositor.testPage(PhotoLayout.twoMagnets(), dpi: 100);
    final t = (await (await ui.instantiateImageCodec(tp)).getNextFrame()).image;
    expect(t.width, 600);
    expect(t.height, 400);
    final ev = BoothEvent(id: 's', name: 'Strip', date: DateTime(2026, 12, 11), layout: PhotoLayout.strip3());
    final strip = await SheetCompositor.compose(event: ev, shots: List.filled(3, Uint8List.fromList(await _shot())), dpi: 100);
    final two = await SheetCompositor.twoUp2x6(strip, dpi: 100);
    final i2 = (await (await ui.instantiateImageCodec(two)).getNextFrame()).image;
    expect(i2.width, 400);
    expect(i2.height, 600);
  });

  test('.octotemplate export / import round trip (no assets)', () async {
    final l = PhotoLayout.twoMagnets()..name = 'Magnets test';
    final zip = await TemplateArchive.export(l);
    expect(zip.length, greaterThan(100));
    final back = await TemplateArchive.import(zip);
    expect(back.name, 'Magnets test');
    expect(back.paper.w, 6);
    expect(back.photoBoxes.length, 2);
    expect(back.bleedMm, 1.5);
    expect(TemplateArchive.fileName(l), 'Magnets_test.octotemplate');
    expect(() => TemplateArchive.import(Uint8List.fromList([1, 2, 3])), throwsFormatException);
  });

  test('capture settings Build 11 fields round trip', () {
    final c = CaptureSettings.fromJson(CaptureSettings(
      gifMode: true,
      photoMode: false,
      roamDebounceSec: 3.5,
      thumbStrip: 'left',
      disclaimer: true,
      disclaimerTitle: 'Hi',
    ).toJson());
    expect(c.gifMode, true);
    expect(c.photoMode, false);
    expect(c.roamDebounceSec, 3.5);
    expect(c.thumbStrip, 'left');
    expect(c.disclaimer, true);
    expect(c.disclaimerTitle, 'Hi');
  });
}
