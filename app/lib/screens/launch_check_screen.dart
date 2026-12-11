import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

import '../dslr.dart';
import '../models.dart';
import '../print_service.dart';
import '../share_service.dart';
import '../storage.dart';
import 'booth_screen.dart';

enum CheckLevel { checking, ok, warn, bad }

class CheckItem {
  final IconData icon;
  final String title;
  CheckLevel level = CheckLevel.checking;
  String detail = 'Checking…';
  CheckItem(this.icon, this.title);
}

/// Free bytes on the drive holding [path], or null when unknown.
Future<int?> freeDiskBytes(String path) async {
  try {
    if (Platform.isWindows) {
      final drive = path.length >= 2 && path[1] == ':' ? path.substring(0, 1) : 'C';
      final r = await Process.run('powershell', ['-NoProfile', '-Command', '(Get-PSDrive $drive).Free']);
      return int.tryParse('${r.stdout}'.trim());
    }
    final r = await Process.run('df', ['-k', path]);
    final lines = '${r.stdout}'.trim().split('\n');
    if (lines.length < 2) return null;
    final cols = lines.last.trim().split(RegExp(r'\s+'));
    // Filesystem 1K-blocks Used Available Use% Mounted
    if (cols.length >= 4) {
      final kb = int.tryParse(cols[3]);
      if (kb != null) return kb * 1024;
    }
  } catch (_) {}
  return null;
}

/// Check before launch: camera, printer + paper, disk space, internet / QR. Green / yellow / red.
/// [launchOnOk]: the Launch button opens the booth (replacing this screen).
class LaunchCheckScreen extends StatefulWidget {
  final BoothEvent event;
  final bool embedded; // inside the guided setup (no own AppBar back)
  const LaunchCheckScreen({super.key, required this.event, this.embedded = false});
  @override
  State<LaunchCheckScreen> createState() => _LaunchCheckScreenState();
}

class _LaunchCheckScreenState extends State<LaunchCheckScreen> {
  BoothEvent get e => widget.event;
  final cam = CheckItem(Icons.photo_camera, 'Camera');
  final printer = CheckItem(Icons.print, 'Printer & paper');
  final disk = CheckItem(Icons.sd_storage, 'Disk space');
  final net = CheckItem(Icons.wifi, 'Internet / QR sharing');
  final tpl = CheckItem(Icons.dashboard_customize, 'Template');
  late final List<CheckItem> items = [cam, printer, disk, net, tpl];
  bool running = true;

  @override
  void initState() {
    super.initState();
    _checkAll();
  }

  void _run() {
    setState(() {
      running = true;
      for (final i in items) {
        i.level = CheckLevel.checking;
        i.detail = 'Checking…';
      }
    });
    _checkAll();
  }

  Future<void> _checkAll() async {
    await Future.wait([_camera(cam), _printer(printer), _disk(disk), _net(net), _template(tpl)]);
    if (mounted) setState(() => running = false);
  }

  void _set(CheckItem i, CheckLevel l, String d) {
    if (!mounted) return;
    setState(() {
      i.level = l;
      i.detail = d;
    });
  }

  Future<void> _camera(CheckItem i) async {
    try {
      if (e.camera.source == CameraSource.usbDslr && Dslr.supported) {
        final chip = await Dslr.chip();
        if (chip != null) return _set(i, CheckLevel.ok, chip);
        try {
          final name = await Dslr.connect().timeout(const Duration(seconds: 15));
          await Dslr.close();
          return _set(i, CheckLevel.ok, '$name connected');
        } catch (err) {
          return _set(i, CheckLevel.bad, 'Canon not connected: $err. Check cable, camera ON, Auto power off = Disable.');
        }
      }
      final cams = await availableCameras();
      if (cams.isEmpty) return _set(i, CheckLevel.bad, 'No camera found');
      _set(i, CheckLevel.ok, '${cams.length} camera(s) · ${e.camera.cameraName ?? cams.first.name}');
    } catch (err) {
      _set(i, CheckLevel.bad, 'Camera error: $err');
    }
  }

  Future<void> _printer(CheckItem i) async {
    final ps = e.print;
    final paper = e.layout.paper;
    final paperTxt = 'Paper ${paper.name}${ps.twoPerPage ? ' (2x6 cut on 4x6)' : ''}';
    final limits = ps.limitsOn ? ' · ${ps.eventLeft} prints left' : '';
    if (ps.limitsOn && ps.eventLeft <= 0) return _set(i, CheckLevel.bad, 'Print limit reached (${ps.eventLimit}). $paperTxt');
    if (!PrintService.supportsDirectPrint) {
      return _set(i, CheckLevel.warn,
          'Android: print screen opens (Epson Print Enabler / Mopria). Load $paperTxt paper.$limits');
    }
    final list = await PrintService.listPrinters();
    if (list.isEmpty) return _set(i, CheckLevel.bad, 'No printer installed. $paperTxt');
    final want = ps.printerName;
    if (want == null) {
      final def = list.where((p) => p.isDefault).firstOrNull;
      return _set(i, def == null ? CheckLevel.bad : CheckLevel.warn,
          def == null ? 'No printer chosen and no default printer' : 'Not chosen: default "${def.name}" is used. $paperTxt$limits');
    }
    final hit = list.where((p) => p.name == want || p.url == ps.printerUrl).firstOrNull;
    if (hit == null) return _set(i, CheckLevel.bad, '"$want" not found. Is it ON and connected?');
    _set(i, hit.isAvailable ? CheckLevel.ok : CheckLevel.warn, '${hit.name}${hit.isAvailable ? '' : ' (offline?)'} · $paperTxt$limits');
  }

  Future<void> _disk(CheckItem i) async {
    final free = await freeDiskBytes(EventStore.instance.root.path);
    if (free == null) return _set(i, CheckLevel.warn, 'Could not read free space');
    final gb = free / (1024 * 1024 * 1024);
    final txt = '${gb.toStringAsFixed(1)} GB free (~${(free / (6 * 1024 * 1024)).round()} sessions)';
    _set(i, gb >= 5 ? CheckLevel.ok : (gb >= 1 ? CheckLevel.warn : CheckLevel.bad), txt);
  }

  Future<void> _net(CheckItem i) async {
    final svc = ShareService.instance;
    final online = await svc.checkOnline(force: true);
    final cloud = svc.cloud.configured;
    if (online && cloud) return _set(i, CheckLevel.ok, 'Online · QR links via OctoSnap Cloud');
    if (svc.lanBase != null) {
      return _set(i, CheckLevel.warn,
          '${online ? 'Online, cloud not set up' : 'Offline'} · QR works for guests on the booth Wi-Fi (${svc.lanBase})');
    }
    _set(i, online ? CheckLevel.warn : CheckLevel.bad, online ? 'Online, but QR sharing is off' : 'Offline and booth Wi-Fi sharing is off: no QR');
  }

  Future<void> _template(CheckItem i) async {
    final l = e.layout;
    if (e.capture.gifMode && !e.capture.photoMode) return _set(i, CheckLevel.ok, 'GIF only');
    if (l.photoBoxes.isEmpty) return _set(i, CheckLevel.bad, '"${l.name}" has no photo box');
    _set(i, CheckLevel.ok,
        '${e.layouts.length > 1 ? '${e.layouts.length} templates (guests choose)' : l.name} · ${l.shotCount} shot(s)${l.pairActive ? ' · pair mode' : ''}');
  }

  Future<void> _saveTemplate() async {
    final ctl = TextEditingController(text: '${e.name} template');
    final name = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Save as template'),
        content: TextField(controller: ctl, autofocus: true, decoration: const InputDecoration(labelText: 'Template name')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    await EventStore.instance.copyFrom(e, name: name, asTemplate: true);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Saved "$name": use it in New event → Start from template')));
    }
  }

  void _launch() {
    Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => BoothScreen(event: e)));
  }

  static Color colorOf(CheckLevel l) => switch (l) {
        CheckLevel.ok => Colors.greenAccent,
        CheckLevel.warn => Colors.amberAccent,
        CheckLevel.bad => Colors.redAccent,
        CheckLevel.checking => Colors.white38,
      };

  @override
  Widget build(BuildContext context) {
    final bad = items.where((i) => i.level == CheckLevel.bad).length;
    final warn = items.where((i) => i.level == CheckLevel.warn).length;
    final body = ListView(padding: const EdgeInsets.all(16), children: [
      Text(e.name, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
      Text(
          running
              ? 'Checking…'
              : (bad > 0 ? '$bad problem(s) to fix' : (warn > 0 ? 'Ready, $warn warning(s)' : 'All good: ready to launch')),
          style: TextStyle(color: running ? Colors.white60 : colorOf(bad > 0 ? CheckLevel.bad : (warn > 0 ? CheckLevel.warn : CheckLevel.ok)))),
      const SizedBox(height: 12),
      for (final i in items)
        Card(
          color: const Color(0xFF2A2A31),
          child: ListTile(
            leading: Icon(i.icon, color: colorOf(i.level)),
            title: Text(i.title, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text(i.detail),
            trailing: i.level == CheckLevel.checking
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : Icon(
                    switch (i.level) {
                      CheckLevel.ok => Icons.check_circle,
                      CheckLevel.warn => Icons.error_outline,
                      _ => Icons.cancel,
                    },
                    color: colorOf(i.level)),
          ),
        ),
      const SizedBox(height: 16),
      Wrap(spacing: 8, runSpacing: 8, children: [
        OutlinedButton.icon(onPressed: running ? null : _run, icon: const Icon(Icons.refresh), label: const Text('Check again')),
        OutlinedButton.icon(onPressed: _saveTemplate, icon: const Icon(Icons.bookmark_add), label: const Text('Save as template')),
      ]),
      const SizedBox(height: 16),
      SizedBox(
        height: 60,
        child: FilledButton.icon(
          onPressed: running ? null : _launch,
          icon: const Icon(Icons.play_arrow, size: 30),
          label: Text(bad > 0 ? 'LAUNCH ANYWAY' : 'LAUNCH BOOTH', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        ),
      ),
    ]);
    if (widget.embedded) return body;
    return Scaffold(appBar: AppBar(title: const Text('Check before launch')), body: body);
  }
}
