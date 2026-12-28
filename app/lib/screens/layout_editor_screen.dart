import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../compositor.dart';
import '../models.dart';
import '../storage.dart';
import '../template_archive.dart';
import '../ui_common.dart';

/// LumaBooth-style photo layout editor: paper size, full-sheet template,
/// photo boxes (drag / resize / W,H,X,Y / rotate / photo number), text, logos.
class LayoutEditorScreen extends StatefulWidget {
  final BoothEvent event;
  const LayoutEditorScreen({super.key, required this.event});
  @override
  State<LayoutEditorScreen> createState() => _LayoutEditorScreenState();
}

class _LayoutEditorScreenState extends State<LayoutEditorScreen> {
  LayoutElement? selected;
  bool showTemplate = true;
  bool panMode = false; // hand tool: pinch/drag the sheet instead of the boxes
  bool showDetails = false;
  bool inches = true; // false = pixels at 300 DPI
  final _view = TransformationController();
  final List<String> _undo = [];
  final List<String> _redo = [];
  LayoutElement? _textEdited;
  PhotoLayout get layout => widget.event.layout;

  double get _zoom => _view.value.getMaxScaleOnAxis();

  /// Save the current state before a change, so it can be undone.
  void _push() {
    _undo.add(jsonEncode(layout.toJson()));
    if (_undo.length > 60) _undo.removeAt(0);
    _redo.clear();
  }

  void _restore(String json) {
    final l = PhotoLayout.fromJson(jsonDecode(json) as Map<String, dynamic>);
    final idx = selected == null ? -1 : layout.elements.indexOf(selected!);
    setState(() {
      layout.paper = l.paper;
      layout.background = l.background;
      layout.templatePath = l.templatePath;
      layout.backgroundImage = l.backgroundImage;
      layout.bleedMm = l.bleedMm;
      layout.cropMarks = l.cropMarks;
      layout.elements
        ..clear()
        ..addAll(l.elements);
      selected = idx >= 0 && idx < layout.elements.length ? layout.elements[idx] : null;
      _textEdited = null;
    });
  }

  void _doUndo() {
    if (_undo.isEmpty) return;
    _redo.add(jsonEncode(layout.toJson()));
    _restore(_undo.removeLast());
  }

  void _doRedo() {
    if (_redo.isEmpty) return;
    _undo.add(jsonEncode(layout.toJson()));
    _restore(_redo.removeLast());
  }

  void _nudge(double dx, double dy) {
    final e = selected;
    if (e == null) return;
    _push();
    setState(() {
      e.x = _snap(e.x + dx);
      e.y = _snap(e.y + dy);
    });
  }

  double _snap(double v) => (v * 20).roundToDouble() / 20; // 0.05 inch grid

  // ---------- actions ----------
  void _add(ElementType t) {
    final nextNum = layout.shotCount + (layout.elements.any((e) => e.type == ElementType.photo) ? 1 : 0);
    final qr = t == ElementType.qr;
    final e = LayoutElement(
      type: t,
      x: 0.25,
      y: 0.25,
      w: t == ElementType.text ? math.min(3, layout.paper.w - 0.5) : (qr ? 1.2 : 2),
      h: t == ElementType.text ? 0.6 : (qr ? 1.2 : 2),
      photoNumber: t == ElementType.photo ? nextNum : 1,
      text: qr ? '' : 'Text',
      color: qr ? 0xFF000000 : 0xFF1F1F24,
    );
    _push();
    setState(() {
      layout.elements.add(e);
      selected = e;
    });
  }

  Future<void> _addLogo() async {
    final r = await FilePicker.pickFiles(type: FileType.image);
    final path = r.isEmpty ? null : r.first.path;
    if (path == null) return;
    final saved = await EventStore.instance.importAsset(path);
    final e = LayoutElement(type: ElementType.image, x: 0.25, y: 0.25, w: 1.5, h: 1, imagePath: saved);
    _push();
    setState(() {
      layout.elements.add(e);
      selected = e;
    });
  }

  Future<void> _importTemplate() async {
    // FileType.image: Android galleries/WhatsApp folders often don't tag files as .png,
    // so a png-only filter greys them out. Accept any image, then check for real PNG.
    final r = await FilePicker.pickFiles(type: FileType.image);
    final path = r.isEmpty ? null : r.first.path;
    if (path == null) return;
    final head = await File(path).openRead(0, 8).fold<List<int>>([], (a, b) => a..addAll(b));
    final isPng = head.length >= 8 && head[0] == 0x89 && head[1] == 0x50 && head[2] == 0x4E && head[3] == 0x47;
    if (!isPng && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          duration: Duration(seconds: 8),
          content: Text('This image is not a PNG, so it has no transparent photo window. '
              'WhatsApp converts photos to JPG: send the template as a Document instead. '
              'Imported anyway; photos will go behind it only where it is transparent.')));
    }
    final saved = await EventStore.instance.importAsset(path);
    // Match paper orientation to the template's aspect ratio when it clearly differs.
    final bytes = await File(saved).readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes);
    final img = (await codec.getNextFrame()).image;
    _push();
    setState(() {
      layout.templatePath = saved;
      final tplLandscape = img.width > img.height;
      final paperLandscape = layout.paper.w > layout.paper.h;
      if (tplLandscape != paperLandscape) {
        layout.paper = PaperSize(layout.paper.name, layout.paper.h, layout.paper.w);
      }
    });
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Template ${img.width}x${img.height}px imported. '
              'Best quality: ${(layout.paper.w * 300).round()}x${(layout.paper.h * 300).round()}px (300 DPI).')));
    }
  }

  Future<void> _customPaper() async {
    final w = TextEditingController(text: layout.paper.w.toString());
    final h = TextEditingController(text: layout.paper.h.toString());
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Custom paper size (inches)'),
        content: Row(children: [
          Expanded(child: TextField(controller: w, decoration: const InputDecoration(labelText: 'Width'), keyboardType: TextInputType.number)),
          const SizedBox(width: 12),
          Expanded(child: TextField(controller: h, decoration: const InputDecoration(labelText: 'Height'), keyboardType: TextInputType.number)),
        ]),
        actions: [FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('OK'))],
      ),
    );
    final wv = double.tryParse(w.text), hv = double.tryParse(h.text);
    if (ok == true && wv != null && hv != null && wv > 0 && hv > 0) {
      _push();
      setState(() => layout.paper = PaperSize('Custom', wv, hv));
    }
  }

  void _applyPreset(PhotoLayout p) {
    _push();
    setState(() {
      layout.paper = p.paper;
      layout.bleedMm = p.bleedMm;
      layout.cropMarks = p.cropMarks;
      layout.elements
        ..clear()
        ..addAll(p.elements);
      selected = null;
    });
  }

  Future<void> _previewSheet() async {
    // Render the real 300 DPI sheet using sample shots so the operator can check alignment.
    final shots = <Uint8List>[];
    for (var i = 0; i < layout.shotCount; i++) {
      shots.add(await _sampleShot(i + 1));
    }
    final png = await SheetCompositor.compose(event: widget.event, shots: shots);
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (c) => Dialog(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text('Print preview · ${(layout.paper.w * 300).round()} x ${(layout.paper.h * 300).round()} px @ 300 DPI'),
          ),
          Flexible(child: InteractiveViewer(child: Image.memory(png))),
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close')),
        ]),
      ),
    );
  }

  static Future<Uint8List> _sampleShot(int n) async {
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    const w = 1200.0, h = 900.0;
    final paint = Paint()
      ..shader = ui.Gradient.linear(Offset.zero, const Offset(w, h), [const Color(0xFFF47B20), const Color(0xFF5B2C83)]);
    c.drawRect(const Rect.fromLTWH(0, 0, w, h), paint);
    final tp = TextPainter(
      text: TextSpan(text: 'Photo $n', style: const TextStyle(fontSize: 160, color: Colors.white, fontWeight: FontWeight.w800)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, Offset((w - tp.width) / 2, (h - tp.height) / 2));
    final img = await rec.endRecording().toImage(w.toInt(), h.toInt());
    return (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
  }

  // ---------- canvas ----------
  Widget _canvas(BoxConstraints c) {
    final paper = layout.paper;
    final scale = math.min((c.maxWidth - 24) / paper.w, (c.maxHeight - 24) / paper.h);
    final sheetW = paper.w * scale, sheetH = paper.h * scale;
    return InteractiveViewer(
      transformationController: _view,
      minScale: 1,
      maxScale: 8,
      panEnabled: panMode,
      scaleEnabled: true,
      onInteractionEnd: (_) => setState(() {}),
      child: SizedBox(width: c.maxWidth, height: c.maxHeight, child: Center(
      child: IgnorePointer(ignoring: panMode, child: GestureDetector(
        onTap: () => setState(() => selected = null),
        child: Container(
          width: sheetW,
          height: sheetH,
          decoration: BoxDecoration(
            color: Color(layout.background),
            boxShadow: const [BoxShadow(blurRadius: 16, color: Colors.black54)],
          ),
          child: Stack(clipBehavior: Clip.hardEdge, children: [
            if (layout.backgroundImage != null && File(layout.backgroundImage!).existsSync())
              Positioned.fill(child: IgnorePointer(child: Image.file(File(layout.backgroundImage!), fit: BoxFit.cover))),
            for (final e in layout.elements) _elementWidget(e, scale),
            if (showTemplate && layout.templatePath != null && File(layout.templatePath!).existsSync())
              Positioned.fill(
                child: IgnorePointer(child: Image.file(File(layout.templatePath!), fit: BoxFit.fill)),
              ),
            // handles on top of the template so boxes stay editable
            if (selected != null && layout.elements.contains(selected)) _handles(selected!, scale),
          ]),
        ),
      ))),
      ),
    );
  }

  Widget _elementWidget(LayoutElement e, double scale) {
    Widget child;
    switch (e.type) {
      case ElementType.photo:
        child = Container(
          color: brandOrange.withValues(alpha: 0.35),
          alignment: Alignment.center,
          child: FittedBox(
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.photo_camera, color: Colors.white),
                Text('${e.photoNumber}', style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: Colors.white)),
              ]),
            ),
          ),
        );
        break;
      case ElementType.text:
        child = Center(
          child: Text(
            SheetCompositor.fillText(e.text, widget.event),
            textAlign: SheetCompositor.alignOf(e.align),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: SheetCompositor.textStyle(e, scale),
          ),
        );
        break;
      case ElementType.qr:
        child = CustomPaint(
          painter: _QrPreview(e.text.isEmpty ? 'https://octosnap.net/p/preview' : e.text, Color(e.color)),
          child: const SizedBox.expand(),
        );
        break;
      case ElementType.image:
        child = e.imagePath != null && File(e.imagePath!).existsSync()
            ? Image.file(File(e.imagePath!), fit: BoxFit.contain)
            : const Icon(Icons.broken_image);
        break;
    }
    return Positioned(
      left: e.x * scale,
      top: e.y * scale,
      width: e.w * scale,
      height: e.h * scale,
      child: Transform.rotate(
        angle: e.rotation * math.pi / 180,
        child: GestureDetector(
          onTap: () => setState(() => selected = e),
          onPanStart: (_) {
            _push();
            setState(() => selected = e);
          },
          onPanUpdate: (d) => setState(() {
            e.x += d.delta.dx / scale / _zoom;
            e.y += d.delta.dy / scale / _zoom;
          }),
          onPanEnd: (_) => setState(() {
            e.x = _snap(e.x);
            e.y = _snap(e.y);
          }),
          child: child,
        ),
      ),
    );
  }

  Widget _handles(LayoutElement e, double scale) {
    const hs = 30.0;
    return Positioned(
      left: e.x * scale,
      top: e.y * scale,
      width: e.w * scale,
      height: e.h * scale,
      child: Transform.rotate(
        angle: e.rotation * math.pi / 180,
        child: Stack(clipBehavior: Clip.none, children: [
          Positioned.fill(
            child: IgnorePointer(
              child: Container(decoration: BoxDecoration(border: Border.all(color: brandOrange, width: 2))),
            ),
          ),
          // move handle (center) so a selected box can be dragged even under a template
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onPanStart: (_) => _push(),
              onPanUpdate: (d) => setState(() {
                e.x += d.delta.dx / scale / _zoom;
                e.y += d.delta.dy / scale / _zoom;
              }),
              onPanEnd: (_) => setState(() {
                e.x = _snap(e.x);
                e.y = _snap(e.y);
              }),
            ),
          ),
          Positioned(
            right: -hs / 2,
            bottom: -hs / 2,
            child: GestureDetector(
              onPanStart: (_) => _push(),
              onPanUpdate: (d) => setState(() {
                e.w = math.max(0.2, e.w + d.delta.dx / scale / _zoom);
                e.h = math.max(0.2, e.h + d.delta.dy / scale / _zoom);
              }),
              onPanEnd: (_) => setState(() {
                e.w = _snap(e.w);
                e.h = _snap(e.h);
              }),
              child: Container(
                width: hs,
                height: hs,
                decoration: BoxDecoration(
                    color: brandOrange, shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 2)),
                child: const Icon(Icons.open_in_full, size: 16, color: Colors.white),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  // ---------- properties ----------
  static const _dpi = 300.0;

  /// Number field. [length] values are stored in inches and shown in inches or px (300 DPI).
  Widget _num(String label, double value, ValueChanged<double> onChanged, {bool length = true, String suffix = '°'}) {
    final px = length && !inches;
    final shown = px ? value * _dpi : value;
    final text = px ? shown.round().toString() : shown.toStringAsFixed(length ? 2 : 1);
    return SizedBox(
      width: 96,
      child: TextFormField(
        key: ValueKey('$label-${identityHashCode(selected)}-$text-$inches'),
        initialValue: text,
        decoration: InputDecoration(labelText: label, suffixText: length ? (px ? 'px' : 'in') : suffix, isDense: true),
        keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
        onFieldSubmitted: (v) {
          final d = double.tryParse(v);
          if (d != null) {
            _push();
            setState(() => onChanged(px ? (d / _dpi * 1000).roundToDouble() / 1000 : d));
          }
        },
      ),
    );
  }

  /// Boxes to even-space: the selected photo box's row (or column), else all photo boxes.
  List<LayoutElement> _evenGroup() {
    final all = layout.photoBoxes;
    final e = selected;
    if (e == null || e.type != ElementType.photo) return all;
    final cy = e.y + e.h / 2, cx = e.x + e.w / 2;
    final row = all.where((b) => ((b.y + b.h / 2) - cy).abs() < 0.1).toList();
    if (row.length >= 2) return row;
    final col = all.where((b) => ((b.x + b.w / 2) - cx).abs() < 0.1).toList();
    return col.length >= 2 ? col : [e];
  }

  void _layer(LayoutElement e, int delta) => _act(() {
        final i = layout.elements.indexOf(e);
        final j = (i + delta).clamp(0, layout.elements.length - 1);
        if (i == j) return;
        layout.elements
          ..removeAt(i)
          ..insert(j, e);
      });

  Widget _quickBar() {
    final e = selected;
    if (e == null || !layout.elements.contains(e)) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(spacing: 8, children: [
          const Text('Tap a box to select. Pinch = zoom, ✋ = move sheet.', style: TextStyle(color: Colors.white60, fontSize: 12)),
          if (layout.photoBoxes.isNotEmpty) ...[
            ActionChip(
                avatar: const Icon(Icons.filter_center_focus, size: 18),
                label: const Text('Centre photos'),
                onPressed: () => _act(layout.centrePhotoGroup)),
            ActionChip(
                avatar: const Icon(Icons.space_bar, size: 18),
                label: const Text('Even space'),
                onPressed: () => _act(() => layout.evenSpace(_evenGroup()))),
          ],
        ]),
      );
    }
    const step = 0.05;
    Widget b(IconData i, VoidCallback f, [String? tip]) =>
        IconButton(visualDensity: VisualDensity.compact, tooltip: tip, onPressed: f, icon: Icon(i));
    Widget t(String label, IconData i, VoidCallback f) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: ActionChip(visualDensity: VisualDensity.compact, avatar: Icon(i, size: 16), label: Text(label), onPressed: f),
        );
    final p = layout.paper;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(children: [
        t('Centre', Icons.filter_center_focus, () => _act(() => e.centreOn(p))),
        t('Fit page', Icons.fit_screen, () => _act(() => e.fitTo(p))),
        t('Fill', Icons.crop_free, () => _act(() => e.fillPage(p))),
        if (e.type == ElementType.photo && layout.photoBoxes.length > 1)
          t('Even space', Icons.space_bar, () => _act(() => layout.evenSpace(_evenGroup()))),
        b(Icons.arrow_back, () => _nudge(-step, 0), 'Left'),
        b(Icons.arrow_upward, () => _nudge(0, -step), 'Up'),
        b(Icons.arrow_downward, () => _nudge(0, step), 'Down'),
        b(Icons.arrow_forward, () => _nudge(step, 0), 'Right'),
        b(Icons.zoom_out_map, () => _act(() {
              e.w = _snap(e.w * 1.05);
              e.h = _snap(e.h * 1.05);
            }), 'Bigger'),
        b(Icons.zoom_in_map, () => _act(() {
              e.w = math.max(0.2, _snap(e.w / 1.05));
              e.h = math.max(0.2, _snap(e.h / 1.05));
            }), 'Smaller'),
        b(Icons.flip_to_front, () => _layer(e, 1), 'Bring forward'),
        b(Icons.flip_to_back, () => _layer(e, -1), 'Send backward'),
        b(Icons.copy, () => _act(() {
              final c = e.copy()
                ..x = e.x + 0.2
                ..y = e.y + 0.2;
              layout.elements.add(c);
              selected = c;
            }), 'Duplicate'),
        b(Icons.delete_outline, () => _act(() {
              layout.elements.remove(e);
              selected = null;
            }), 'Delete'),
        TextButton.icon(
          onPressed: () => setState(() => showDetails = !showDetails),
          icon: Icon(showDetails ? Icons.expand_more : Icons.tune),
          label: Text(showDetails ? 'Hide' : 'More'),
        ),
      ]),
    );
  }

  /// Hex colour field + swatches.
  Widget _colour(String label, int value, ValueChanged<int> set) {
    const swatches = [0xFF1F1F24, 0xFFFFFFFF, 0xFFF47B20, 0xFF000000, 0xFFE63946, 0xFF0F4C81, 0xFFD4A017, 0xFF1B7A5A];
    return Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
      SizedBox(
        width: 110,
        child: TextFormField(
          key: ValueKey('$label-${identityHashCode(selected)}-$value'),
          initialValue: toHex(value),
          decoration: InputDecoration(labelText: label, isDense: true),
          onFieldSubmitted: (v) {
            final c = parseHex(v);
            if (c != null) _act(() => set(c));
          },
        ),
      ),
      for (final c in swatches)
        GestureDetector(
          onTap: () => _act(() => set(c)),
          child: CircleAvatar(
              radius: 13,
              backgroundColor: (value & 0xFFFFFF) == (c & 0xFFFFFF) ? brandOrange : Colors.white24,
              child: CircleAvatar(radius: 10, backgroundColor: Color(c))),
        ),
    ]);
  }

  Widget _props() {
    final e = selected;
    if (e == null || !layout.elements.contains(e)) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Text('Tap a box to edit it. Same photo number in many boxes = same shot repeated (e.g. six magnets of one photo).',
            style: TextStyle(color: Colors.white60)),
      );
    }
    final maxShot = math.max(layout.shotCount + 1, e.photoNumber);
    final fonts = {...FontChoices.all, e.fontFamily}.toList();
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 8, children: [
        Text(
            switch (e.type) {
              ElementType.photo => 'Photo box',
              ElementType.text => 'Text',
              ElementType.image => 'Logo / image',
              ElementType.qr => 'QR code',
            },
            style: const TextStyle(fontWeight: FontWeight.w700, color: brandOrange)),
        Wrap(spacing: 8, runSpacing: 8, children: [
          _num('W', e.w, (v) => e.w = math.max(0.1, v)),
          _num('H', e.h, (v) => e.h = math.max(0.1, v)),
          _num('X', e.x, (v) => e.x = v),
          _num('Y', e.y, (v) => e.y = v),
          _num('Rotate', e.rotation, (v) => e.rotation = v, length: false),
        ]),
        if (e.type == ElementType.photo)
          Row(children: [
            const Text('Photo # '),
            DropdownButton<int>(
              value: e.photoNumber,
              items: [for (var n = 1; n <= maxShot; n++) DropdownMenuItem(value: n, child: Text('Photo $n'))],
              onChanged: (v) {
                if (v != null) _act(() => e.photoNumber = v);
              },
            ),
            const SizedBox(width: 8),
            Text('${layout.shotCount} shot(s) per session', style: const TextStyle(color: Colors.white60, fontSize: 12)),
          ]),
        if (e.type == ElementType.text) ...[
          TextFormField(
            key: ValueKey('txt-${identityHashCode(e)}'),
            initialValue: e.text,
            decoration: const InputDecoration(labelText: 'Text ({event}, {date}, {venue} allowed)'),
            onChanged: (v) {
              if (_textEdited != e) {
                _push();
                _textEdited = e;
              }
              setState(() => e.text = v);
            },
          ),
          Wrap(spacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
            DropdownButton<String>(
              value: e.fontFamily,
              items: [for (final f in fonts) DropdownMenuItem(value: f, child: Text(f, style: TextStyle(fontFamily: f)))],
              onChanged: (v) {
                if (v != null) _act(() => e.fontFamily = v);
              },
            ),
            TextButton.icon(onPressed: _importFont, icon: const Icon(Icons.font_download, size: 18), label: const Text('Add font')),
            FilterChip(label: const Text('Bold'), selected: e.bold, onSelected: (v) => _act(() => e.bold = v)),
            SegmentedButton<String>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 'left', icon: Icon(Icons.format_align_left)),
                ButtonSegment(value: 'center', icon: Icon(Icons.format_align_center)),
                ButtonSegment(value: 'right', icon: Icon(Icons.format_align_right)),
              ],
              selected: {e.align},
              onSelectionChanged: (v) => _act(() => e.align = v.first),
            ),
          ]),
          Row(children: [
            const Text('Size'),
            Expanded(
              child: Slider(
                  min: 6,
                  max: 120,
                  value: e.fontSize.clamp(6, 120),
                  onChangeStart: (_) => _push(),
                  onChanged: (v) => setState(() => e.fontSize = v.roundToDouble())),
            ),
            Text('${e.fontSize.round()}pt'),
          ]),
          _colour('Colour', e.color, (c) => e.color = c),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Shadow'),
            value: e.shadow,
            onChanged: (v) => _act(() => e.shadow = v),
          ),
          if (e.shadow) _colour('Shadow', e.shadowColor, (c) => e.shadowColor = (c & 0xFFFFFF) | 0x99000000),
        ],
        if (e.type == ElementType.qr) ...[
          TextFormField(
            key: ValueKey('qr-${identityHashCode(e)}'),
            initialValue: e.text,
            decoration: const InputDecoration(
                labelText: 'QR content', helperText: "Empty = each guest's own photo link. Or type a fixed URL / text."),
            onChanged: (v) {
              if (_textEdited != e) {
                _push();
                _textEdited = e;
              }
              setState(() => e.text = v.trim());
            },
          ),
          _colour('QR colour', e.color, (c) => e.color = c),
        ],
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton.icon(onPressed: () => _layer(e, 1), icon: const Icon(Icons.flip_to_front), label: const Text('Forward')),
          OutlinedButton.icon(onPressed: () => _layer(e, -1), icon: const Icon(Icons.flip_to_back), label: const Text('Backward')),
          OutlinedButton.icon(
            onPressed: () => _act(() {
              layout.elements.remove(e);
              layout.elements.add(e);
            }),
            icon: const Icon(Icons.vertical_align_top),
            label: const Text('To front'),
          ),
          OutlinedButton.icon(
            onPressed: () => _act(() {
              layout.elements.remove(e);
              layout.elements.insert(0, e);
            }),
            icon: const Icon(Icons.vertical_align_bottom),
            label: const Text('To back'),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            onPressed: () => _act(() {
              layout.elements.remove(e);
              selected = null;
            }),
            icon: const Icon(Icons.delete),
            label: const Text('Delete'),
          ),
        ]),
      ]),
    );
  }

  void _act(VoidCallback f) {
    _push();
    setState(f);
  }

  Future<void> _importFont() async {
    final r = await FilePicker.pickFiles(type: FileType.any);
    final path = r.isEmpty ? null : r.first.path;
    if (path == null) return;
    if (!RegExp(r'\.(ttf|otf)$', caseSensitive: false).hasMatch(path)) {
      _snack('Choose a .ttf or .otf font file');
      return;
    }
    try {
      final fam = await EventStore.instance.importFont(path);
      final e = selected;
      if (e != null && e.type == ElementType.text) _act(() => e.fontFamily = fam);
    } catch (err) {
      _snack('Font not loaded: $err');
    }
  }

  void _snack(String m) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> _background() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Sheet background', style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            StatefulBuilder(builder: (c2, setS) => _colour('Colour', layout.background, (v) {
                  layout.background = v;
                  setS(() {});
                })),
            const SizedBox(height: 12),
            ListTile(
                leading: const Icon(Icons.image),
                title: const Text('Background image'),
                subtitle: const Text('Drawn under the photos (cover)'),
                onTap: () => Navigator.pop(c, 'pick')),
            if (layout.backgroundImage != null)
              ListTile(leading: const Icon(Icons.hide_image), title: const Text('Remove background image'), onTap: () => Navigator.pop(c, 'remove')),
          ]),
        ),
      ),
    );
    if (choice == 'pick') {
      final r = await FilePicker.pickFiles(type: FileType.image);
      final path = r.isEmpty ? null : r.first.path;
      if (path == null) return;
      final saved = await EventStore.instance.importAsset(path);
      _act(() => layout.backgroundImage = saved);
    } else if (choice == 'remove') {
      _act(() => layout.backgroundImage = null);
    } else {
      setState(() {});
    }
  }

  Future<void> _exportTemplate() async {
    try {
      final bytes = await TemplateArchive.export(layout);
      final name = TemplateArchive.fileName(layout);
      final dir = Directory('${EventStore.instance.root.path}${Platform.pathSeparator}exports');
      await dir.create(recursive: true);
      final local = File('${dir.path}${Platform.pathSeparator}$name');
      await local.writeAsBytes(bytes);
      Uri? saved;
      try {
        saved = await FilePicker.saveFile(fileName: name, bytes: bytes, dialogTitle: 'Export template');
      } catch (_) {}
      _snack(saved != null ? 'Template exported: $name' : 'Template saved in app folder: ${local.path}');
    } catch (err) {
      _snack('Export failed: $err');
    }
  }

  Future<void> _importOctoTemplate() async {
    final r = await FilePicker.pickFiles(type: FileType.any);
    final path = r.isEmpty ? null : r.first.path;
    if (path == null) return;
    try {
      final l = await TemplateArchive.import(await File(path).readAsBytes());
      _push();
      setState(() {
        layout.paper = l.paper;
        layout.background = l.background;
        layout.backgroundImage = l.backgroundImage;
        layout.templatePath = l.templatePath;
        layout.bleedMm = l.bleedMm;
        layout.cropMarks = l.cropMarks;
        layout.elements
          ..clear()
          ..addAll(l.elements);
        selected = null;
      });
      _snack('Template "${l.name}" imported');
    } catch (err) {
      _snack('Import failed: $err');
    }
  }

  Widget _toolbar() {
    final isPreset = PaperSize.presets.any((p) => p.name == layout.paper.name && p.w == layout.paper.w && p.h == layout.paper.h);
    // Build 12: wraps into rows so every button is visible on a laptop (no hidden horizontal scroll).
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
        DropdownButton<String>(
          value: isPreset ? layout.paper.name : 'Custom',
          items: [
            ...PaperSize.presets.map((p) => DropdownMenuItem(value: p.name, child: Text(p.name))),
            const DropdownMenuItem(value: 'Custom', child: Text('Custom…')),
          ],
          onChanged: (v) {
            if (v == 'Custom') {
              _customPaper();
            } else {
              _act(() => layout.paper = PaperSize.presets.firstWhere((p) => p.name == v));
            }
          },
        ),
        PopupMenuButton<String>(
          tooltip: 'Presets',
          onSelected: (id) {
            final p = PhotoLayout.preset(id);
            if (p != null) _applyPreset(p);
          },
          itemBuilder: (_) => [
            for (final p in PhotoLayout.presets)
              PopupMenuItem(value: p.id, child: ListTile(dense: true, title: Text(p.label), subtitle: Text(p.sub))),
          ],
          child: const Chip(avatar: Icon(Icons.auto_awesome, size: 18), label: Text('Presets')),
        ),
        ActionChip(avatar: const Icon(Icons.add_a_photo, size: 18), label: const Text('Photo box'), onPressed: () => _add(ElementType.photo)),
        ActionChip(avatar: const Icon(Icons.text_fields, size: 18), label: const Text('Text'), onPressed: () => _add(ElementType.text)),
        ActionChip(avatar: const Icon(Icons.image, size: 18), label: const Text('Logo'), onPressed: _addLogo),
        ActionChip(avatar: const Icon(Icons.qr_code_2, size: 18), label: const Text('QR'), onPressed: () => _add(ElementType.qr)),
        ActionChip(avatar: const Icon(Icons.layers, size: 18), label: const Text('Template PNG / JPG'), onPressed: _importTemplate),
        if (layout.templatePath != null) ...[
          FilterChip(label: const Text('Show PNG'), selected: showTemplate, onSelected: (v) => setState(() => showTemplate = v)),
          ActionChip(label: const Text('Remove PNG'), onPressed: () => _act(() => layout.templatePath = null)),
        ],
        ActionChip(avatar: const Icon(Icons.format_color_fill, size: 18), label: const Text('Background'), onPressed: _background),
        FilterChip(
          label: Text(inches ? 'inch' : 'px'),
          avatar: const Icon(Icons.straighten, size: 18),
          selected: !inches,
          onSelected: (_) => setState(() => inches = !inches),
        ),
        ActionChip(avatar: const Icon(Icons.file_download, size: 18), label: const Text('Import'), onPressed: _importOctoTemplate),
        ActionChip(avatar: const Icon(Icons.file_upload, size: 18), label: const Text('Export'), onPressed: _exportTemplate),
      ]),
    );
  }

  @override
  void dispose() {
    _view.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(inches
            ? '${layout.paper.name} (${layout.paper.w}" x ${layout.paper.h}")'
            : '${layout.paper.name} (${(layout.paper.w * _dpi).round()} x ${(layout.paper.h * _dpi).round()} px)'),
        actions: [
          IconButton(tooltip: 'Undo', onPressed: _undo.isEmpty ? null : _doUndo, icon: const Icon(Icons.undo)),
          IconButton(tooltip: 'Redo', onPressed: _redo.isEmpty ? null : _doRedo, icon: const Icon(Icons.redo)),
          IconButton(
            tooltip: 'Move / zoom sheet',
            isSelected: panMode,
            onPressed: () => setState(() => panMode = !panMode),
            icon: const Icon(Icons.pan_tool_outlined),
            selectedIcon: const Icon(Icons.pan_tool, color: brandOrange),
          ),
          IconButton(
            tooltip: 'Fit',
            onPressed: () => setState(() => _view.value = Matrix4.identity()),
            icon: const Icon(Icons.fit_screen),
          ),
          IconButton(tooltip: 'Preview 300 DPI', onPressed: _previewSheet, icon: const Icon(Icons.visibility)),
        ],
      ),
      body: LayoutBuilder(builder: (context, c) {
        final wide = c.maxWidth > 900;
        if (wide) {
          return Row(children: [
            Expanded(child: LayoutBuilder(builder: (_, cc) => _canvas(cc))),
            SizedBox(
              width: 400,
              child: ListView(children: [_toolbar(), const Divider(), _quickBar(), _props()]),
            ),
          ]);
        }
        return Column(children: [
          _toolbar(),
          Expanded(child: ClipRect(child: LayoutBuilder(builder: (_, cc) => _canvas(cc)))),
          const Divider(height: 1),
          _quickBar(),
          if (showDetails && selected != null)
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: c.maxHeight * 0.35),
              child: SingleChildScrollView(child: _props()),
            ),
        ]);
      }),
    );
  }
}

class _QrPreview extends CustomPainter {
  final String data;
  final Color dark;
  _QrPreview(this.data, this.dark);
  @override
  void paint(Canvas canvas, Size size) => SheetCompositor.drawQr(canvas, data, Offset.zero & size, dark: dark);
  @override
  bool shouldRepaint(_QrPreview old) => old.data != data || old.dark != dark;
}
