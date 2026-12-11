import 'package:flutter/material.dart';

import '../models.dart';
import '../share_service.dart';
import '../storage.dart';
import '../ui_common.dart';

/// QR sharing settings (OctoSnap Cloud + booth Wi-Fi link) and the offline upload queue.
class SharingStatusScreen extends StatefulWidget {
  final BoothEvent? event;
  const SharingStatusScreen({super.key, this.event});
  @override
  State<SharingStatusScreen> createState() => _SharingStatusScreenState();
}

class _SharingStatusScreenState extends State<SharingStatusScreen> {
  AppSettings get cfg => EventStore.instance.settings;
  ShareService get svc => ShareService.instance;
  String? _test;
  List<(BoothEvent, BoothSession)> _rows = [];
  late final _url = TextEditingController(text: cfg.cloudUrl);
  late final _key = TextEditingController(text: cfg.deviceKey);
  late final _port = TextEditingController(text: '${cfg.lanPort}');

  @override
  void initState() {
    super.initState();
    svc.addListener(_changed);
    _load();
  }

  @override
  void dispose() {
    svc.removeListener(_changed);
    super.dispose();
  }

  void _changed() => _load();

  Future<void> _load() async {
    final rows = <(BoothEvent, BoothSession)>[];
    final events = widget.event != null ? [widget.event!] : EventStore.instance.realEvents;
    for (final e in events) {
      for (final s in await EventStore.instance.sessionsFor(e)) {
        rows.add((e, s));
      }
    }
    rows.sort((a, b) => b.$2.ts.compareTo(a.$2.ts));
    if (mounted) setState(() => _rows = rows.take(200).toList());
  }

  Future<void> _save({bool restart = false}) async {
    cfg.cloudUrl = _url.text.trim();
    cfg.deviceKey = _key.text.trim();
    cfg.lanPort = int.tryParse(_port.text.trim()) ?? 8765;
    await EventStore.instance.saveSettings();
    if (restart) await svc.restartServer();
    if (mounted) setState(() {});
  }

  Future<void> _testCloud() async {
    await _save();
    setState(() => _test = 'Testing…');
    try {
      final r = await svc.cloud.test();
      setState(() => _test = '✓ $r');
    } catch (e) {
      setState(() => _test = '✗ $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final sent = _rows.where((r) => r.$2.upload == 'done').length;
    final pending = _rows.where((r) => r.$2.upload == 'pending').length;
    final failed = _rows.where((r) => r.$2.upload == 'failed').length;
    final lan = svc.lanBase;
    return Scaffold(
      appBar: AppBar(title: const Text('Sharing (QR) & status')),
      body: ListView(padding: const EdgeInsets.all(8), children: [
        sectionLabel('STATUS'),
        ListTile(
          leading: Icon(svc.online ? Icons.wifi : Icons.wifi_off, color: svc.online ? Colors.greenAccent : Colors.orangeAccent),
          title: Text('Sent $sent · Pending $pending · Failed $failed'),
          subtitle: Text(svc.online
              ? 'Internet OK'
              : 'Waiting for internet connection — photos are kept and sent later. QR uses the booth Wi-Fi link meanwhile.'),
          trailing: FilledButton.tonal(onPressed: () => svc.retryAll(), child: const Text('Retry')),
        ),
        sectionLabel('BOOTH WI-FI LINK (works offline)'),
        SwitchListTile(
          title: const Text('Share over the booth Wi-Fi'),
          subtitle: Text(lan != null
              ? 'QR → $lan/s/… · guests join the same Wi-Fi / hotspot as this ${Theme.of(context).platform == TargetPlatform.windows ? 'PC' : 'tablet'}'
              : (svc.serverError ?? 'Off')),
          value: cfg.lanShare,
          onChanged: (v) async {
            cfg.lanShare = v;
            await _save(restart: true);
          },
        ),
        ListTile(
          title: const Text('Port'),
          trailing: SizedBox(
            width: 100,
            child: TextField(controller: _port, keyboardType: TextInputType.number, onSubmitted: (_) => _save(restart: true)),
          ),
        ),
        if (widget.event != null)
          SwitchListTile(
            title: const Text('Event gallery link (guest access)'),
            subtitle: Text(widget.event!.guestGallery && lan != null
                ? 'All photos of this event: $lan/e/${widget.event!.id}'
                : 'OFF: each guest sees only their own photo'),
            value: widget.event!.guestGallery,
            onChanged: (v) async {
              setState(() => widget.event!.guestGallery = v);
              await EventStore.instance.save();
            },
          ),
        if (widget.event != null && widget.event!.guestGallery && lan != null)
          Center(child: Padding(padding: const EdgeInsets.all(8), child: QrBox('$lan/e/${widget.event!.id}', size: 160))),
        sectionLabel('OCTOSNAP CLOUD (QR works on mobile data)'),
        SwitchListTile(
          title: const Text('Upload photos to OctoSnap Cloud'),
          subtitle: const Text('Needs photo storage enabled on the cloud (Cloudflare R2 / KV). Until then the Wi-Fi link is used.'),
          value: cfg.cloudOn,
          onChanged: (v) async {
            cfg.cloudOn = v;
            await _save();
          },
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(children: [
            TextField(controller: _url, decoration: const InputDecoration(labelText: 'Cloud URL'), onSubmitted: (_) => _save()),
            TextField(
                controller: _key,
                decoration: const InputDecoration(labelText: 'Device key (osk_…)', hintText: 'from the OctoSnap Cloud owner page'),
                obscureText: true,
                onSubmitted: (_) => _save()),
            const SizedBox(height: 8),
            Row(children: [
              OutlinedButton(onPressed: _testCloud, child: const Text('Test cloud')),
              const SizedBox(width: 12),
              Expanded(child: Text(_test ?? '', style: const TextStyle(color: Colors.white70))),
            ]),
          ]),
        ),
        sectionLabel('PHOTOS'),
        for (final (e, s) in _rows)
          ListTile(
            dense: true,
            leading: SizedBox(width: 48, child: Image.file(s.sheet, fit: BoxFit.cover, cacheWidth: 120)),
            title: Text('${e.name} · #${s.number}${s.isGif ? ' · GIF' : ''}'),
            subtitle: Text(switch (s.upload) {
              'done' => 'Sent · ${s.cloudUrl ?? ''}',
              'pending' => 'Pending${s.uploadError != null ? ' · ${s.uploadError}' : ' · waiting for internet'}',
              'failed' => 'Not sent · ${s.uploadError ?? ''} (Wi-Fi link works)',
              _ => 'Wi-Fi link only',
            }),
            trailing: Icon(
              switch (s.upload) { 'done' => Icons.cloud_done, 'pending' => Icons.cloud_queue, 'failed' => Icons.cloud_off, _ => Icons.wifi },
              color: switch (s.upload) { 'done' => Colors.greenAccent, 'failed' => Colors.redAccent, 'pending' => Colors.orangeAccent, _ => Colors.white54 },
            ),
            onTap: () => showQrDialog(context, s),
          ),
      ]),
    );
  }
}
