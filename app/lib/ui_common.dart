import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'compositor.dart';
import 'dslr.dart';
import 'models.dart';
import 'print_service.dart';
import 'share_service.dart';
import 'storage.dart';

/// Operator PIN check. Returns true when no PIN is set or the right PIN was entered.
Future<bool> askPin(BuildContext context, String pin, {String title = 'Operator PIN', String action = 'OK'}) async {
  if (pin.isEmpty) return true;
  final ctl = TextEditingController();
  final entered = await showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: ctl,
        autofocus: true,
        obscureText: true,
        keyboardType: TextInputType.number,
        maxLength: 6,
        onSubmitted: (v) => Navigator.pop(c, v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, ctl.text), child: Text(action)),
      ],
    ),
  );
  if (entered == null) return false;
  if (entered.trim() != pin) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Wrong PIN')));
    return false;
  }
  return true;
}

/// PIN for this event: its own PIN, else the app Lock PIN.
String pinFor(BoothEvent? e) {
  final own = e?.capture.exitPin ?? '';
  return own.isNotEmpty ? own : EventStore.instance.settings.lockPin;
}

/// Sets a 4–6 digit PIN ('' = off).
Future<String?> setPinDialog(BuildContext context, String current, {String title = 'Lock PIN'}) {
  final ctl = TextEditingController(text: current);
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: ctl,
        autofocus: true,
        keyboardType: TextInputType.number,
        maxLength: 6,
        decoration: const InputDecoration(hintText: '4–6 digits, empty = no PIN'),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim().replaceAll(RegExp(r'[^0-9]'), '')), child: const Text('Save')),
      ],
    ),
  );
}

/// QR code widget (white quiet zone).
class QrBox extends StatelessWidget {
  final String data;
  final double size;
  const QrBox(this.data, {super.key, this.size = 220});
  @override
  Widget build(BuildContext context) =>
      SizedBox(width: size, height: size, child: CustomPaint(painter: _QrPainter(data)));
}

class _QrPainter extends CustomPainter {
  final String data;
  _QrPainter(this.data);
  @override
  void paint(Canvas canvas, Size size) => SheetCompositor.drawQr(canvas, data, Offset.zero & size);
  @override
  bool shouldRepaint(_QrPainter old) => old.data != data;
}

/// "Scan to download" popup for a session.
Future<void> showQrDialog(BuildContext context, BoothSession s) async {
  final share = ShareService.instance;
  String? url = share.linkFor(s);
  if (s.upload == 'pending') {
    url = await showDialog<String?>(
      context: context,
      barrierDismissible: false,
      builder: (c) {
        share.waitLink(s).then((u) {
          if (c.mounted) Navigator.pop(c, u);
        });
        return const AlertDialog(
          content: Row(children: [CircularProgressIndicator(), SizedBox(width: 16), Text('Getting your link…')]),
        );
      },
    );
  }
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (c) => Dialog(
      backgroundColor: Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Scan to download',
              style: TextStyle(color: Colors.black, fontSize: 26, fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          const Text('Save the photo on your phone', style: TextStyle(color: Colors.black54)),
          const SizedBox(height: 16),
          if (url != null) QrBox(url, size: 260) else const SizedBox(height: 120, child: Center(child: Text('No link: turn on Sharing (QR) in settings', style: TextStyle(color: Colors.black)))),
          const SizedBox(height: 10),
          if (url != null && share.isLan(url))
            const Text('Connect your phone to the booth Wi-Fi first', style: TextStyle(color: Colors.black87, fontWeight: FontWeight.w600)),
          if (url != null) Text(url, style: const TextStyle(color: Colors.black38, fontSize: 11)),
          const SizedBox(height: 12),
          FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Close')),
        ]),
      ),
    ),
  );
}

/// "How many copies?" −/1/+ popup. Returns copies or null (cancelled).
Future<int?> askCopies(BuildContext context, BoothEvent e, {required int max}) async {
  var n = 1;
  final ps = e.print;
  return showDialog<int>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, setS) => AlertDialog(
        title: Text(ps.textCopies, textAlign: TextAlign.center),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            IconButton.filledTonal(iconSize: 36, onPressed: n > 1 ? () => setS(() => n--) : null, icon: const Icon(Icons.remove)),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 28),
              child: Text('$n', style: const TextStyle(fontSize: 48, fontWeight: FontWeight.w800)),
            ),
            IconButton.filledTonal(iconSize: 36, onPressed: n < max ? () => setS(() => n++) : null, icon: const Icon(Icons.add)),
          ]),
          if (ps.limitsOn) Text('max $max', style: const TextStyle(color: Colors.white60)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton.icon(onPressed: () => Navigator.pop(c, n), icon: const Icon(Icons.print), label: Text(ps.textPrint)),
        ],
      ),
    ),
  );
}

/// How many more prints this session may make (limits off = 10).
int printsAllowed(BoothEvent e, BoothSession? s) {
  final ps = e.print;
  if (!ps.limitsOn) return 10;
  final sessionLeft = ps.sessionLimit - (s?.printed ?? 0);
  return [sessionLeft, ps.eventLeft].reduce((a, b) => a < b ? a : b).clamp(0, 99);
}

/// Prints [s] [copies] times and counts it against the limits. Returns false when not allowed / failed.
Future<bool> printSession(BoothEvent e, BoothSession s, int copies) async {
  final allowed = printsAllowed(e, s);
  if (allowed <= 0) return false;
  final n = copies.clamp(1, allowed);
  final ok = await PrintService.printSheet(await s.sheet.readAsBytes(), e, copies: n);
  if (ok) {
    s.printed = s.printed + n;
    await s.saveMeta();
    e.print.eventPrinted += n;
    await EventStore.instance.save();
  }
  return ok;
}

/// One header chip.
class StatusChip extends StatelessWidget {
  final IconData icon;
  final String text;
  final Color color;
  final VoidCallback? onTap;
  const StatusChip(this.icon, this.text, {super.key, this.color = Colors.white70, this.onTap});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(left: 6),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(color: Colors.white10, borderRadius: BorderRadius.circular(20)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 15, color: color),
              const SizedBox(width: 5),
              Text(text, style: TextStyle(fontSize: 12, color: color)),
            ]),
          ),
        ),
      );
}

/// Header status chips: camera, printer, internet / QR, gallery count. Refreshes every 10 s.
class StatusChips extends StatefulWidget {
  final BoothEvent? event;
  const StatusChips({super.key, this.event});
  @override
  State<StatusChips> createState() => _StatusChipsState();
}

class _StatusChipsState extends State<StatusChips> {
  String? cam;
  bool online = false;
  int count = 0;
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _refresh();
    _t = Timer.periodic(const Duration(seconds: 10), (_) => _refresh());
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    final e = widget.event;
    final c = (e == null || e.camera.source == CameraSource.usbDslr) && Dslr.supported ? await Dslr.chip() : null;
    final o = await ShareService.instance.checkOnline();
    final n = e == null ? 0 : (await EventStore.instance.sessionsFor(e)).length;
    if (!mounted) return;
    setState(() {
      cam = c;
      online = o;
      count = n;
    });
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.event;
    final ps = e?.print;
    final printer = ps?.printerName ?? (Platform.isAndroid ? 'Print dialog' : 'Default printer');
    final lan = ShareService.instance.lanBase != null;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      reverse: true,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        StatusChip(Icons.photo_camera, cam ?? (e?.camera.source == CameraSource.usbDslr ? 'Canon: not connected' : 'Tablet camera'),
            color: cam != null || e?.camera.source != CameraSource.usbDslr ? Colors.greenAccent : Colors.orangeAccent),
        if (e != null)
          StatusChip(Icons.print, ps!.limitsOn ? '$printer · ${ps.eventLeft} left' : printer, color: Colors.white70),
        StatusChip(online ? Icons.wifi : Icons.wifi_off, online ? 'Internet' : (lan ? 'Offline · QR on Wi-Fi' : 'Offline'),
            color: online ? Colors.greenAccent : Colors.orangeAccent),
        if (e != null) StatusChip(Icons.photo_library, '$count'),
      ]),
    );
  }
}

/// Step bar for the guided setup.
class StepBar extends StatelessWidget {
  final List<String> steps;
  final int current;
  final ValueChanged<int>? onTap;
  const StepBar({super.key, required this.steps, required this.current, this.onTap});
  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(children: [
          for (var i = 0; i < steps.length; i++) ...[
            InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: onTap == null ? null : () => onTap!(i),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: i == current ? brandOrange : (i < current ? Colors.white12 : Colors.transparent),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: i <= current ? brandOrange : Colors.white24),
                ),
                child: Text(i < current ? '✓ ${steps[i]}' : '${i + 1} ${steps[i]}',
                    style: TextStyle(fontWeight: i == current ? FontWeight.w700 : FontWeight.w500, fontSize: 13)),
              ),
            ),
            if (i < steps.length - 1) const Padding(padding: EdgeInsets.symmetric(horizontal: 4), child: Icon(Icons.chevron_right, size: 16, color: Colors.white38)),
          ],
        ]),
      );
}

/// Small label for setting groups.
Widget sectionLabel(String t) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 6),
      child: Text(t, style: const TextStyle(color: Colors.white54, letterSpacing: 2, fontSize: 12)),
    );

/// Parses "#RRGGBB" / "#AARRGGBB" / "RRGGBB" into ARGB, or null.
int? parseHex(String s) {
  var h = s.trim().replaceAll('#', '');
  if (h.length == 6) h = 'FF$h';
  if (h.length != 8) return null;
  return int.tryParse(h, radix: 16);
}

String toHex(int argb) => '#${(argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

/// Number stepper row (– value +).
class Stepper2 extends StatelessWidget {
  final String label;
  final String? sub;
  final num value;
  final num step;
  final num min;
  final num max;
  final String unit;
  final ValueChanged<num> onChanged;
  const Stepper2(
      {super.key,
      required this.label,
      this.sub,
      required this.value,
      this.step = 1,
      this.min = 0,
      this.max = 999,
      this.unit = '',
      required this.onChanged});
  @override
  Widget build(BuildContext context) {
    String fmt(num v) => v is int || v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(1);
    return ListTile(
      title: Text(label),
      subtitle: sub == null ? null : Text(sub!),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton(onPressed: value - step >= min - 1e-9 ? () => onChanged(value - step) : null, icon: const Icon(Icons.remove)),
        SizedBox(
          width: 70,
          child: Text('${fmt(value)}${unit.isEmpty ? '' : ' $unit'}',
              textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w700, color: brandOrange)),
        ),
        IconButton(onPressed: value + step <= max + 1e-9 ? () => onChanged(value + step) : null, icon: const Icon(Icons.add)),
      ]),
    );
  }
}
