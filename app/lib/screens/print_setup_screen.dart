import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../compositor.dart';
import '../models.dart';
import '../print_service.dart';
import '../ui_common.dart';

/// LumaBooth-style Print setup: auto print, print button + texts, limits, main / secondary printer,
/// Windows method, alignment (scale % + H/V offsets with live preview), test page, 2x6 cut, last print info.
class PrintSetupScreen extends StatefulWidget {
  final BoothEvent event;
  const PrintSetupScreen({super.key, required this.event});
  @override
  State<PrintSetupScreen> createState() => _PrintSetupScreenState();
}

class _PrintSetupScreenState extends State<PrintSetupScreen> {
  PrintSettings get s => widget.event.print;
  PaperSize get paper => widget.event.layout.paper;
  bool busy = false;
  late Future<Uint8List> _preview = SheetCompositor.testPage(widget.event.layout, dpi: 60);

  bool get _is2x6 => (paper.w - 2).abs() < 0.01 && (paper.h - 6).abs() < 0.01;

  Future<void> _pick({bool second = false}) async {
    final p = await PrintService.pickPrinter(context);
    if (p == null) return;
    setState(() {
      if (second) {
        s.printer2Url = p.url;
        s.printer2Name = p.name;
        if (s.printer2Use == 'off') s.printer2Use = 'fallback';
      } else {
        s.printerUrl = p.url;
        s.printerName = p.name;
      }
    });
  }

  Future<void> _run(Future<Uint8List> Function() build, String what) async {
    setState(() => busy = true);
    try {
      final ok = await PrintService.printSheet(await build(), widget.event, copies: 1);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(ok ? '$what sent to printer' : '$what: print failed')));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Print failed: $e')));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _text(String label, String value, ValueChanged<String> set) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: TextFormField(
          initialValue: value,
          decoration: InputDecoration(labelText: label, isDense: true),
          onChanged: (v) => set(v.trim().isEmpty ? value : v),
        ),
      );

  Widget _slider(String label, double value, double min, double max, int div, String unit, ValueChanged<double> set) =>
      ListTile(
        title: Text(label),
        subtitle: Slider(min: min, max: max, divisions: div, value: value.clamp(min, max), onChanged: (v) => setState(() => set(v))),
        trailing: SizedBox(
          width: 72,
          child: Text('${value.toStringAsFixed(1)} $unit',
              textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w700, color: brandOrange)),
        ),
      );

  /// Paper outline with the test page moved / scaled like the printer will.
  Widget _alignPreview() => LayoutBuilder(builder: (context, c) {
        final maxW = c.maxWidth.clamp(120.0, 360.0);
        final w = paper.w >= paper.h ? maxW : maxW * paper.w / paper.h;
        final h = w * paper.h / paper.w;
        final pxPerMm = w / (paper.w * 25.4);
        return Center(
          child: Container(
            width: w,
            height: h,
            decoration: BoxDecoration(color: Colors.white, border: Border.all(color: Colors.white24, width: 2)),
            clipBehavior: Clip.hardEdge,
            child: Transform.translate(
              offset: Offset(s.offsetXmm * pxPerMm, s.offsetYmm * pxPerMm),
              child: Transform.scale(
                scale: s.scalePct / 100,
                child: FutureBuilder<Uint8List>(
                  future: _preview,
                  builder: (_, snap) =>
                      snap.hasData ? Image.memory(snap.data!, fit: BoxFit.fill) : const Center(child: CircularProgressIndicator()),
                ),
              ),
            ),
          ),
        );
      });

  Widget _printerTile({required bool second}) {
    final name = second ? s.printer2Name : s.printerName;
    return ListTile(
      leading: Icon(second ? Icons.print_outlined : Icons.print, color: brandOrange),
      title: Text(second ? 'Secondary printer' : 'Main printer'),
      subtitle: Text(name ??
          (second
              ? 'Not set'
              : (Platform.isWindows ? 'Not chosen: Windows default printer is used (no dialog)' : 'Not chosen: print dialog opens'))),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (name != null)
          IconButton(
            tooltip: 'Clear',
            onPressed: () => setState(() {
              if (second) {
                s.printer2Url = null;
                s.printer2Name = null;
                s.printer2Use = 'off';
              } else {
                s.printerUrl = null;
                s.printerName = null;
              }
            }),
            icon: const Icon(Icons.close),
          ),
        OutlinedButton(onPressed: () => _pick(second: second), child: const Text('Choose')),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Print setup')),
      body: ListView(padding: const EdgeInsets.only(bottom: 32), children: [
        ListTile(
          leading: const Icon(Icons.description, color: brandOrange),
          title: Text('Paper: ${paper.name} (${paper.w}" x ${paper.h}")'),
          subtitle: const Text('Comes from the template. Epson L8050: 4x6 photo paper, borderless on. '
              'DNP / Mitsubishi / Citizen / HiTi dye-sub (Windows): install the printer driver, pick it below, '
              'set the same paper (4x6 / 6x8, 2-inch cut for 2x6) in its Printing preferences.'),
        ),
        sectionLabel('PRINTING'),
        SwitchListTile(
          title: const Text('Print automatically'),
          subtitle: Text(PrintService.supportsDirectPrint
              ? 'Prints straight to the printer after each session'
              : 'Opens the Android print screen after each session'),
          value: s.autoPrint,
          onChanged: (v) => setState(() => s.autoPrint = v),
        ),
        if (s.autoPrint)
          Stepper2(label: 'Copies (auto print)', value: s.copies, min: 1, max: 10, onChanged: (v) => setState(() => s.copies = v.toInt())),
        SwitchListTile(
          title: const Text('Display print button'),
          subtitle: const Text('Print button on the result screen and in the guest gallery'),
          value: s.showPrintButton,
          onChanged: (v) => setState(() => s.showPrintButton = v),
        ),
        if (s.showPrintButton) ...[
          SwitchListTile(
            title: const Text('Ask "How many copies?"'),
            value: s.askCopies,
            onChanged: (v) => setState(() => s.askCopies = v),
          ),
          _text('Button text', s.textPrint, (v) => s.textPrint = v),
          _text('While printing', s.textPrinting, (v) => s.textPrinting = v),
          _text('Copies question', s.textCopies, (v) => s.textCopies = v),
        ],
        sectionLabel('PRINT LIMITS'),
        SwitchListTile(
          title: const Text('Print limits'),
          subtitle: Text(s.limitsOn ? '${s.eventLeft} of ${s.eventLimit} prints left for this event' : 'Off: no limit'),
          value: s.limitsOn,
          onChanged: (v) => setState(() => s.limitsOn = v),
        ),
        if (s.limitsOn) ...[
          Stepper2(
              label: 'Per event',
              sub: 'Counts down as prints are made (reprints count too)',
              value: s.eventLimit,
              step: 10,
              min: 10,
              max: 5000,
              onChanged: (v) => setState(() => s.eventLimit = v.toInt())),
          Stepper2(
              label: 'Per session',
              sub: 'Prints one guest can make, incl. reprints',
              value: s.sessionLimit,
              min: 1,
              max: 20,
              onChanged: (v) => setState(() => s.sessionLimit = v.toInt())),
          ListTile(
            title: Text('Printed so far: ${s.eventPrinted}'),
            trailing: TextButton(onPressed: () => setState(() => s.eventPrinted = 0), child: const Text('Reset')),
          ),
        ],
        sectionLabel('PRINTERS'),
        if (PrintService.supportsDirectPrint) ...[
          _printerTile(second: false),
          _printerTile(second: true),
          if (s.printer2Name != null || s.printer2Url != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'off', label: Text('Off')),
                  ButtonSegment(value: 'fallback', label: Text('If main fails')),
                  ButtonSegment(value: 'alternate', label: Text('Alternate')),
                ],
                selected: {s.printer2Use},
                onSelectionChanged: (v) => setState(() => s.printer2Use = v.first),
              ),
            ),
        ] else
          const ListTile(
            leading: Icon(Icons.print, color: brandOrange),
            title: Text('Printer'),
            subtitle: Text('Android: install "Epson Print Enabler" / Mopria from Play Store, then pick Epson L8050 in the print screen.'),
          ),
        if (Platform.isWindows) ...[
          sectionLabel('WINDOWS METHOD'),
          RadioGroup<String>(
            groupValue: s.winMethod,
            onChanged: (v) => setState(() => s.winMethod = v ?? 'image'),
            child: const Column(children: [
              RadioListTile(
                value: 'image',
                title: Text('Image print (recommended)'),
                subtitle: Text("Uses the printer driver's paper and fills it (fixes the small print). Falls back to PDF if it fails."),
              ),
              RadioListTile(
                value: 'pdf',
                title: Text('PDF print (Build 10)'),
                subtitle: Text('App sends the paper size itself.'),
              ),
            ]),
          ),
          if (s.winMethod == 'pdf')
            SwitchListTile(
              title: const Text("Use the printer's own settings (borderless)"),
              subtitle: const Text('Set once: Windows Settings → Printers → Epson L8050 → Printing preferences → '
                  '4x6 / 10x15 cm, Borderless ON, Photo paper.'),
              value: s.usePrinterSettings,
              onChanged: (v) => setState(() => s.usePrinterSettings = v),
            ),
        ],
        sectionLabel('PAPER'),
        if (_is2x6)
          SwitchListTile(
            title: const Text('2x6 cut'),
            subtitle: const Text('Two 2x6 strips side by side on one 4x6 (printer cuts / you cut in the middle)'),
            value: s.twoPerPage,
            onChanged: (v) => setState(() => s.twoPerPage = v),
          ),
        SwitchListTile(
          title: const Text('Cut marks'),
          subtitle: const Text('Small lines on the paper edge at every photo box edge, for cutting magnets'),
          value: s.cutMarks,
          onChanged: (v) => setState(() => s.cutMarks = v),
        ),
        sectionLabel('ALIGNMENT'),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8), child: _alignPreview()),
        _slider('Scale', s.scalePct, 80, 120, 80, '%', (v) => s.scalePct = double.parse(v.toStringAsFixed(1))),
        _slider('Horizontal offset', s.offsetXmm, -10, 10, 40, 'mm', (v) => s.offsetXmm = double.parse(v.toStringAsFixed(1))),
        _slider('Vertical offset', s.offsetYmm, -10, 10, 40, 'mm', (v) => s.offsetYmm = double.parse(v.toStringAsFixed(1))),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Wrap(spacing: 8, runSpacing: 8, children: [
            OutlinedButton.icon(
              onPressed: () => setState(() {
                s.scalePct = 100;
                s.offsetXmm = 0;
                s.offsetYmm = 0;
              }),
              icon: const Icon(Icons.restart_alt),
              label: const Text('Reset'),
            ),
            FilledButton.icon(
              onPressed: busy ? null : () => _run(() => SheetCompositor.testPage(widget.event.layout), 'Test page'),
              icon: const Icon(Icons.straighten),
              label: Text(busy ? 'Printing…' : 'Print test page'),
            ),
            OutlinedButton.icon(
              onPressed: busy ? null : () => _run(() => SheetCompositor.compose(event: widget.event, shots: const []), 'Layout'),
              icon: const Icon(Icons.print),
              label: const Text('Test print layout'),
            ),
          ]),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Text('Test page: 3 mm border, centre cross, mm rulers and every photo box (dashed). '
              'If the border is not even, move it with the offsets; if the print is too small, raise Scale.',
              style: TextStyle(color: Colors.white60, fontSize: 12)),
        ),
        if (PrintService.lastInfo.isNotEmpty)
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: const Text('Last print'),
            subtitle: Text(PrintService.lastInfo),
          ),
        // refresh preview if the layout changed while open
        TextButton(
            onPressed: () => setState(() => _preview = SheetCompositor.testPage(widget.event.layout, dpi: 60)),
            child: const Text('Refresh preview')),
      ]),
    );
  }
}
