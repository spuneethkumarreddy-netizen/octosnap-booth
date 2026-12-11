import 'package:flutter/material.dart';

import '../models.dart';
import '../storage.dart';
import '../ui_common.dart';
import 'camera_settings_screen.dart';
import 'capture_settings_screen.dart';
import 'events_screen.dart' show fmtDate;
import 'gallery_screen.dart';
import 'guided_setup_screen.dart';
import 'launch_check_screen.dart';
import 'layouts_screen.dart';
import 'print_setup_screen.dart';
import 'sharing_status_screen.dart';
import 'welcome_editor_screen.dart';

/// Event hub (LumaBooth-style settings menu): Launch, Gallery, SET UP, SHARING, MORE.
class EventHomeScreen extends StatefulWidget {
  final BoothEvent event;
  const EventHomeScreen({super.key, required this.event});
  @override
  State<EventHomeScreen> createState() => _EventHomeScreenState();
}

class _EventHomeScreenState extends State<EventHomeScreen> {
  BoothEvent get e => widget.event;

  Future<void> _open(Widget screen) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => screen));
    await EventStore.instance.save();
    if (mounted) setState(() {});
  }

  /// Name, date, venue.
  Future<void> _details() async {
    final name = TextEditingController(text: e.name);
    final venue = TextEditingController(text: e.venue);
    var date = e.date;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setS) => AlertDialog(
          title: const Text('Event details'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: name, autofocus: true, decoration: const InputDecoration(labelText: 'Name')),
            TextField(controller: venue, decoration: const InputDecoration(labelText: 'Venue')),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () async {
                final d = await showDatePicker(context: c, initialDate: date, firstDate: DateTime(2024), lastDate: DateTime(2035));
                if (d != null) setS(() => date = d);
              },
              icon: const Icon(Icons.event),
              label: Text(fmtDate(date)),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    if (name.text.trim().isNotEmpty) e.name = name.text.trim();
    e.venue = venue.text.trim();
    e.date = date;
    await EventStore.instance.save();
    if (mounted) setState(() {});
  }

  Future<void> _pin() async {
    final pin = await setPinDialog(context, e.capture.exitPin, title: 'Event lock PIN (empty = app Lock PIN)');
    if (pin == null) return;
    e.capture.exitPin = pin;
    await EventStore.instance.save();
    if (mounted) setState(() {});
  }

  Future<void> _saveTemplate() async {
    await EventStore.instance.copyFrom(e, name: '${e.name} template', asTemplate: true);
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Saved as template')));
  }

  Widget _tile(IconData icon, String title, String sub, VoidCallback onTap) => Card(
        color: const Color(0xFF2A2A31),
        margin: const EdgeInsets.symmetric(vertical: 4),
        child: ListTile(
          leading: Icon(icon, color: brandOrange),
          title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: Text(sub),
          trailing: const Icon(Icons.chevron_right),
          onTap: onTap,
        ),
      );

  @override
  Widget build(BuildContext context) {
    final c = e.capture;
    final mode = c.roaming ? 'Roaming' : (c.gifMode && !c.photoMode ? 'GIF' : (c.gifMode ? 'Photo + GIF' : 'Photo'));
    final ps = e.print;
    return Scaffold(
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(e.name),
          Text('${fmtDate(e.date)}${e.venue.isEmpty ? '' : ' · ${e.venue}'}', style: const TextStyle(fontSize: 12, color: Colors.white60)),
        ]),
        actions: [
          IconButton(tooltip: 'Event details', onPressed: _details, icon: const Icon(Icons.edit)),
          IconButton(
            tooltip: 'Guided setup',
            onPressed: () => _open(GuidedSetupScreen(event: e)),
            icon: const Icon(Icons.assistant_navigation),
          ),
        ],
      ),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        SizedBox(
          height: 64,
          child: FilledButton.icon(
            onPressed: () => _open(LaunchCheckScreen(event: e)),
            icon: const Icon(Icons.play_arrow, size: 32),
            label: const Text('CHECK & LAUNCH', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
          ),
        ),
        const SizedBox(height: 8),
        _tile(Icons.photo_library, 'Gallery', 'View, reprint and share this event\'s photos', () => _open(GalleryScreen(event: e))),
        sectionLabel('SET UP'),
        _tile(Icons.waving_hand, 'Welcome screen', e.welcome.title, () => _open(WelcomeEditorScreen(event: e))),
        _tile(
            Icons.dashboard_customize,
            'Templates / photo layouts',
            e.layouts.length > 1 ? '${e.layouts.length} templates · guests choose' : '${e.layout.paper.name} · ${e.layout.shotCount} shot(s)',
            () => _open(LayoutsScreen(event: e))),
        _tile(Icons.timer, 'Capture mode & settings',
            '$mode${c.roaming ? '' : ' · countdown ${c.firstCountdown}s / ${c.countdown}s'}${c.disclaimer ? ' · disclaimer' : ''}',
            () => _open(CaptureSettingsScreen(event: e))),
        _tile(
            Icons.photo_camera,
            'Camera settings',
            e.camera.source == CameraSource.usbDslr ? 'Canon R10 (USB)' : (e.camera.cameraName ?? 'Built-in camera'),
            () => _open(CameraSettingsScreen(event: e))),
        _tile(
            Icons.print,
            'Print setup',
            '${ps.autoPrint ? 'Auto print' : 'Manual print'}${ps.limitsOn ? ' · ${ps.eventLeft} left' : ''}'
                '${ps.printerName != null ? ' · ${ps.printerName}' : ''}',
            () => _open(PrintSetupScreen(event: e))),
        sectionLabel('SHARING'),
        _tile(Icons.qr_code_2, 'Sharing status & QR', 'Cloud / booth Wi-Fi links, upload queue', () => _open(SharingStatusScreen(event: e))),
        Card(
          color: const Color(0xFF2A2A31),
          margin: const EdgeInsets.symmetric(vertical: 4),
          child: SwitchListTile(
            secondary: const Icon(Icons.collections, color: brandOrange),
            title: const Text('Event gallery link', style: TextStyle(fontWeight: FontWeight.w600)),
            subtitle: const Text('Guest QR page links to all photos of this event (booth Wi-Fi)'),
            value: e.guestGallery,
            onChanged: (v) async {
              setState(() => e.guestGallery = v);
              await EventStore.instance.save();
            },
          ),
        ),
        sectionLabel('MORE'),
        _tile(Icons.lock, 'Lock PIN', e.capture.exitPin.isEmpty ? 'Uses the app Lock PIN' : 'Event PIN set', _pin),
        _tile(Icons.bookmark_add, 'Save as template', 'Reuse these settings for new events', _saveTemplate),
        _tile(Icons.info_outline, 'About', 'OctoSnap Booth $appVersion',
            () => showAboutDialog(context: context, applicationName: 'OctoSnap Booth', applicationVersion: appVersion)),
      ]),
    );
  }
}
