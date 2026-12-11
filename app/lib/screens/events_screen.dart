import 'package:flutter/material.dart';

import '../models.dart';
import '../storage.dart';
import '../ui_common.dart';
import 'event_home_screen.dart';
import 'guided_setup_screen.dart';
import 'launch_check_screen.dart';
import 'sharing_status_screen.dart';

/// Events home: saved events (and templates), Lock, New event popup, copy / rename / delete.
class EventsScreen extends StatefulWidget {
  const EventsScreen({super.key});
  @override
  State<EventsScreen> createState() => _EventsScreenState();
}

/// Result of the New event popup.
class NewEventChoice {
  final String name;
  final DateTime date;
  final String venue;
  final String from; // blank | preset | template | copy
  final String? presetId;
  final BoothEvent? source;
  final bool launch;
  NewEventChoice(this.name, this.date, this.venue, this.from, this.presetId, this.source, this.launch);
}

String fmtDate(DateTime d) => '${d.day.toString().padLeft(2, '0')}-${d.month.toString().padLeft(2, '0')}-${d.year}';

/// New event popup: name, date, venue, Start from (Blank / Preset / Template / Copy event); Customize or Launch now.
Future<NewEventChoice?> showNewEventDialog(BuildContext context, {BoothEvent? copyOf}) {
  final store = EventStore.instance;
  final nameCtl = TextEditingController(text: copyOf != null ? '${copyOf.name} (copy)' : 'New Event');
  final venueCtl = TextEditingController(text: copyOf?.venue ?? '');
  var date = DateTime.now();
  var from = copyOf != null ? 'copy' : 'preset';
  var presetId = PhotoLayout.presets.first.id;
  BoothEvent? template = store.templates.firstOrNull;
  BoothEvent? source = copyOf ?? store.realEvents.firstOrNull;
  return showDialog<NewEventChoice>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
      NewEventChoice result(bool launch) => NewEventChoice(
            nameCtl.text.trim().isEmpty ? 'New Event' : nameCtl.text.trim(),
            date,
            venueCtl.text.trim(),
            from,
            presetId,
            from == 'template' ? template : (from == 'copy' ? source : null),
            launch,
          );
      final canGo = !(from == 'template' && template == null) && !(from == 'copy' && source == null);
      return AlertDialog(
        title: const Text('New event'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(controller: nameCtl, decoration: const InputDecoration(labelText: 'Event name'), autofocus: true),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                  child: TextField(controller: venueCtl, decoration: const InputDecoration(labelText: 'Venue (optional)')),
                ),
                const SizedBox(width: 12),
                OutlinedButton.icon(
                  onPressed: () async {
                    final d = await showDatePicker(
                        context: ctx, initialDate: date, firstDate: DateTime(2024), lastDate: DateTime(2035));
                    if (d != null) setS(() => date = d);
                  },
                  icon: const Icon(Icons.event, size: 18),
                  label: Text(fmtDate(date)),
                ),
              ]),
              const SizedBox(height: 16),
              const Text('Start from', style: TextStyle(color: Colors.white60)),
              const SizedBox(height: 6),
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (final (v, l) in const [('blank', 'Blank'), ('preset', 'Preset'), ('template', 'Template'), ('copy', 'Copy event')])
                  ChoiceChip(label: Text(l), selected: from == v, onSelected: (_) => setS(() => from = v)),
              ]),
              const SizedBox(height: 8),
              if (from == 'blank') const Text('Empty 4x6 sheet, default settings.', style: TextStyle(color: Colors.white60)),
              if (from == 'preset')
                DropdownButtonFormField<String>(
                  initialValue: presetId,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Layout preset'),
                  items: [for (final p in PhotoLayout.presets) DropdownMenuItem(value: p.id, child: Text(p.label))],
                  onChanged: (v) => setS(() => presetId = v ?? presetId),
                ),
              if (from == 'template')
                store.templates.isEmpty
                    ? const Text('No templates yet. Use "Save as template" on an event first.', style: TextStyle(color: Colors.white60))
                    : DropdownButtonFormField<BoothEvent>(
                        initialValue: template,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'Template'),
                        items: [for (final t in store.templates) DropdownMenuItem(value: t, child: Text(t.name))],
                        onChanged: (v) => setS(() => template = v),
                      ),
              if (from == 'copy')
                store.realEvents.isEmpty
                    ? const Text('No events to copy yet.', style: TextStyle(color: Colors.white60))
                    : DropdownButtonFormField<BoothEvent>(
                        initialValue: source,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'Copy all settings of'),
                        items: [
                          for (final t in store.realEvents) DropdownMenuItem(value: t, child: Text('${t.name} · ${fmtDate(t.date)}'))
                        ],
                        onChanged: (v) => setS(() => source = v),
                      ),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          OutlinedButton(onPressed: canGo ? () => Navigator.pop(ctx, result(false)) : null, child: const Text('Customize')),
          FilledButton(onPressed: canGo ? () => Navigator.pop(ctx, result(true)) : null, child: const Text('Launch now')),
        ],
      );
    }),
  );
}

/// Creates the event chosen in the popup.
Future<BoothEvent> createFromChoice(NewEventChoice c) async {
  final store = EventStore.instance;
  if ((c.from == 'template' || c.from == 'copy') && c.source != null) {
    return store.copyFrom(c.source!, name: c.name, date: c.date, venue: c.venue);
  }
  final layout = c.from == 'preset'
      ? (PhotoLayout.preset(c.presetId ?? '') ?? PhotoLayout.twoMagnets())
      : (PhotoLayout(paper: PaperSize.presets.first)..name = 'Blank 4x6');
  return store.create(c.name, layout, date: c.date, venue: c.venue);
}

class _EventsScreenState extends State<EventsScreen> {
  final store = EventStore.instance;
  bool locked = EventStore.instance.settings.lockPin.isNotEmpty;
  bool showTemplates = false;

  /// When locked, settings need the Lock PIN. Returns true when allowed.
  Future<bool> _unlock() async {
    if (!locked) return true;
    final ok = await askPin(context, store.settings.lockPin, title: 'Unlock settings', action: 'Unlock');
    if (ok && mounted) setState(() => locked = false);
    return ok;
  }

  Future<void> _lockButton() async {
    if (locked) {
      await _unlock();
      return;
    }
    if (store.settings.lockPin.isEmpty) {
      final pin = await setPinDialog(context, '', title: 'Set Lock PIN');
      if (pin == null || pin.isEmpty) return;
      store.settings.lockPin = pin;
      await store.saveSettings();
    }
    setState(() => locked = true);
  }

  Future<void> _lockMenu() async {
    if (!await _unlock() || !mounted) return;
    final pin = await setPinDialog(context, store.settings.lockPin, title: 'Lock PIN (empty = off)');
    if (pin == null) return;
    store.settings.lockPin = pin;
    await store.saveSettings();
    setState(() => locked = false);
  }

  Future<void> _new({BoothEvent? copyOf}) async {
    if (!await _unlock() || !mounted) return;
    final c = await showNewEventDialog(context, copyOf: copyOf);
    if (c == null || !mounted) return;
    final e = await createFromChoice(c);
    if (!mounted) return;
    setState(() => showTemplates = false);
    if (c.launch) {
      await Navigator.push(context, MaterialPageRoute(builder: (_) => LaunchCheckScreen(event: e)));
    } else {
      await Navigator.push(context, MaterialPageRoute(builder: (_) => GuidedSetupScreen(event: e)));
    }
    if (mounted) setState(() {});
  }

  Future<void> _open(BoothEvent e) async {
    if (locked) {
      await Navigator.push(context, MaterialPageRoute(builder: (_) => LaunchCheckScreen(event: e)));
      return;
    }
    await Navigator.push(context, MaterialPageRoute(builder: (_) => EventHomeScreen(event: e)));
    if (mounted) setState(() {});
  }

  Future<void> _rename(BoothEvent e) async {
    final ctl = TextEditingController(text: e.name);
    final name = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Rename'),
        content: TextField(controller: ctl, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    if (name != null && name.isNotEmpty) {
      e.name = name;
      await store.save();
    }
  }

  Future<void> _menu(BoothEvent e, String v) async {
    if (!await _unlock() || !mounted) return;
    switch (v) {
      case 'customize':
        await Navigator.push(context, MaterialPageRoute(builder: (_) => EventHomeScreen(event: e)));
      case 'copy':
        await _new(copyOf: e);
      case 'rename':
        await _rename(e);
      case 'template':
        await store.copyFrom(e, name: '${e.name} template', asTemplate: true);
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Saved as template')));
      case 'event':
        await store.copyFrom(e, name: e.name.replaceAll(RegExp(r' template$'), ''), date: DateTime.now());
        if (mounted) setState(() => showTemplates = false);
      case 'del':
        final yes = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: Text('Delete "${e.name}"?'),
            content: Text(e.isTemplate ? 'The template is removed.' : 'Settings are removed. Photos stay in the app folder.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
              FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
                  onPressed: () => Navigator.pop(c, true),
                  child: const Text('Delete')),
            ],
          ),
        );
        if (yes == true) await store.delete(e);
    }
    if (mounted) setState(() {});
  }

  Widget _card(BoothEvent e) {
    final l = e.layout;
    final sub = [
      if (!e.isTemplate) fmtDate(e.date),
      if (e.venue.isNotEmpty) e.venue,
      '${l.paper.name} · ${l.shotCount} shot(s)${e.layouts.length > 1 ? ' · ${e.layouts.length} templates' : ''}',
      if (e.capture.roaming) 'roaming',
    ].join(' · ');
    return Card(
      color: const Color(0xFF2A2A31),
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
        leading: Icon(e.isTemplate ? Icons.bookmark : Icons.photo_camera_back, color: brandOrange, size: 36),
        title: Text(e.name, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(sub),
        onTap: () => e.isTemplate ? _menu(e, 'customize') : _open(e),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (!e.isTemplate)
            IconButton(
              tooltip: 'Launch',
              icon: const Icon(Icons.play_circle_fill, color: brandOrange, size: 32),
              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => LaunchCheckScreen(event: e))),
            ),
          PopupMenuButton<String>(
            onSelected: (v) => _menu(e, v),
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'customize', child: Text('Customize')),
              if (!e.isTemplate) const PopupMenuItem(value: 'copy', child: Text('Copy event settings')),
              const PopupMenuItem(value: 'rename', child: Text('Rename')),
              if (!e.isTemplate) const PopupMenuItem(value: 'template', child: Text('Save as template')),
              if (e.isTemplate) const PopupMenuItem(value: 'event', child: Text('New event from this template')),
              const PopupMenuItem(value: 'del', child: Text('Delete')),
            ],
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Row(children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(color: brandOrange, borderRadius: BorderRadius.circular(8)),
            alignment: Alignment.center,
            child: const Text('O', style: TextStyle(fontWeight: FontWeight.w800, color: Colors.white)),
          ),
          const SizedBox(width: 12),
          const Flexible(child: Text('Events', overflow: TextOverflow.ellipsis)),
        ]),
        actions: [
          IconButton(
            tooltip: 'Sharing status',
            icon: const Icon(Icons.qr_code_2),
            onPressed: () async {
              if (await _unlock() && context.mounted) {
                await Navigator.push(context, MaterialPageRoute(builder: (_) => const SharingStatusScreen()));
              }
            },
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert),
            onSelected: (v) {
              if (v == 'pin') _lockMenu();
              if (v == 'about') {
                showAboutDialog(context: context, applicationName: 'OctoSnap Booth', applicationVersion: appVersion);
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'pin', child: Text('Lock PIN')),
              PopupMenuItem(value: 'about', child: Text('About')),
            ],
          ),
          if (MediaQuery.sizeOf(context).width < 600)
            IconButton(
              tooltip: locked ? 'Locked (tap to unlock)' : 'Lock',
              onPressed: _lockButton,
              icon: Icon(locked ? Icons.lock : Icons.lock_open, color: locked ? brandOrange : null),
            )
          else
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilledButton.tonalIcon(
                onPressed: _lockButton,
                icon: Icon(locked ? Icons.lock : Icons.lock_open),
                label: Text(locked ? 'Locked' : 'Lock'),
              ),
            ),
        ],
      ),
      floatingActionButton: locked
          ? null
          : FloatingActionButton.extended(
              backgroundColor: brandOrange,
              foregroundColor: Colors.white,
              onPressed: () => _new(),
              icon: const Icon(Icons.add),
              label: const Text('New event'),
            ),
      body: ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final list = showTemplates ? store.templates : store.realEvents;
          return Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Wrap(spacing: 12, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                SegmentedButton<bool>(
                  segments: [
                    ButtonSegment(value: false, label: Text('Events (${store.realEvents.length})')),
                    ButtonSegment(value: true, label: Text('Templates (${store.templates.length})')),
                  ],
                  selected: {showTemplates},
                  onSelectionChanged: (v) => setState(() => showTemplates = v.first),
                ),
                if (locked) const Text('Locked: tap an event to launch', style: TextStyle(color: Colors.white54, fontSize: 12)),
              ]),
            ),
            Expanded(
              child: list.isEmpty
                  ? Center(
                      child: Text(
                          showTemplates
                              ? 'No templates yet.\nOpen an event → Save as template.'
                              : 'No events yet.\nTap "New event" to start.',
                          textAlign: TextAlign.center))
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                      itemCount: list.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (context, i) => _card(list[i]),
                    ),
            ),
          ]);
        },
      ),
    );
  }
}
