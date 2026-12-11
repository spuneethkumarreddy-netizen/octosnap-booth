import 'dart:async';

import 'package:flutter/material.dart';

import '../models.dart';
import '../print_service.dart';
import '../storage.dart';
import '../ui_common.dart';

/// Every session of this event, newest first: 4-column grid → swipe viewer with Scan QR, Reprint, Delete (PIN).
/// [guest] = opened from the last-photos stack in the booth: no share sheet, closes by itself after 30 s.
class GalleryScreen extends StatefulWidget {
  final BoothEvent event;
  final bool guest;
  const GalleryScreen({super.key, required this.event, this.guest = false});
  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  List<BoothSession> sessions = [];
  bool loading = true;
  Timer? _idle;

  @override
  void initState() {
    super.initState();
    _load();
    _poke();
  }

  @override
  void dispose() {
    _idle?.cancel();
    super.dispose();
  }

  /// Guest mode: close after 30 s without a touch.
  void _poke() {
    if (!widget.guest) return;
    _idle?.cancel();
    _idle = Timer(const Duration(seconds: 30), () {
      if (!mounted) return;
      final me = ModalRoute.of(context);
      if (me == null) return;
      Navigator.of(context).popUntil((r) => r == me || r.isFirst);
      if (mounted && me.isCurrent) Navigator.of(context).pop();
    });
  }

  Future<void> _load() async {
    final list = await EventStore.instance.sessionsFor(widget.event);
    if (mounted) {
      setState(() {
        sessions = list;
        loading = false;
      });
    }
  }

  Future<void> _open(int i) async {
    final changed = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
            settings: const RouteSettings(name: '_viewer'),
            builder: (_) => SessionViewer(event: widget.event, sessions: sessions, index: i, guest: widget.guest, onActivity: _poke)));
    _poke();
    if (changed == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    final paper = widget.event.layout.paper;
    return Listener(
      onPointerDown: (_) => _poke(),
      child: Scaffold(
        appBar: AppBar(
          title: Text('${widget.event.name} · ${sessions.length} sessions'),
          bottom: widget.guest
              ? const PreferredSize(
                  preferredSize: Size.fromHeight(18),
                  child: Text('newest first · closes after 30 s', style: TextStyle(color: Colors.white54, fontSize: 12)))
              : null,
        ),
        body: loading
            ? const Center(child: CircularProgressIndicator())
            : sessions.isEmpty
                ? const Center(child: Text('No photos yet. Launch the booth to start.'))
                : GridView.builder(
                    padding: const EdgeInsets.all(10),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: MediaQuery.of(context).size.width > 700 ? 4 : 3,
                      mainAxisSpacing: 10,
                      crossAxisSpacing: 10,
                      childAspectRatio: paper.w / paper.h,
                    ),
                    itemCount: sessions.length,
                    itemBuilder: (_, i) {
                      final s = sessions[i];
                      return InkWell(
                        onTap: () => _open(i),
                        child: Stack(fit: StackFit.expand, children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Image.file(s.sheet, fit: BoxFit.cover, cacheWidth: 400),
                          ),
                          if (s.isGif)
                            const Positioned(right: 6, bottom: 6, child: Chip(label: Text('GIF'), visualDensity: VisualDensity.compact)),
                          if (s.printed > 0)
                            Positioned(left: 6, bottom: 6, child: Icon(Icons.print, size: 18, color: Colors.white.withValues(alpha: 0.85))),
                        ]),
                      );
                    },
                  ),
      ),
    );
  }
}

/// Full-screen session viewer with swipe and the share column (Scan QR, Reprint, Delete with PIN).
class SessionViewer extends StatefulWidget {
  final BoothEvent event;
  final List<BoothSession> sessions;
  final int index;
  final bool guest;
  final VoidCallback? onActivity;
  const SessionViewer(
      {super.key, required this.event, required this.sessions, required this.index, this.guest = false, this.onActivity});
  @override
  State<SessionViewer> createState() => _SessionViewerState();
}

class _SessionViewerState extends State<SessionViewer> {
  late final PageController _pc = PageController(initialPage: widget.index);
  late int _i = widget.index;
  late final List<BoothSession> _list = [...widget.sessions];
  bool busy = false;
  bool changed = false;

  BoothEvent get e => widget.event;
  BoothSession get s => _list[_i];

  Future<void> _reprint() async {
    widget.onActivity?.call();
    final allowed = printsAllowed(e, s);
    if (allowed <= 0) {
      _snack('Print limit reached');
      return;
    }
    var n = 1;
    if (e.print.askCopies) {
      final c = await askCopies(context, e, max: allowed);
      if (c == null) return;
      n = c;
    }
    setState(() => busy = true);
    try {
      final ok = await printSession(e, s, n);
      _snack(ok ? 'Sent to printer' : 'Print did not go through');
    } catch (err) {
      _snack('Print failed: $err');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _delete() async {
    widget.onActivity?.call();
    if (!await askPin(context, pinFor(e), title: 'Operator PIN to delete', action: 'Delete')) return;
    if (!mounted) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete this photo?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
        ],
      ),
    );
    if (yes != true) return;
    await EventStore.instance.deleteSession(s);
    changed = true;
    if (!mounted) return;
    if (_list.length == 1) {
      Navigator.pop(context, true);
      return;
    }
    setState(() {
      _list.removeAt(_i);
      if (_i >= _list.length) _i = _list.length - 1;
    });
  }

  void _snack(String m) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  @override
  Widget build(BuildContext context) {
    Widget side(IconData icon, String label, VoidCallback? onTap) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: SizedBox(
            width: 112,
            height: 84,
            child: FilledButton(
              style: FilledButton.styleFrom(
                  backgroundColor: Colors.white, foregroundColor: brandCharcoal, padding: EdgeInsets.zero,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
              onPressed: onTap,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(icon, size: 30),
                const SizedBox(height: 4),
                Text(label, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
              ]),
            ),
          ),
        );
    final cur = s;
    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, _) {},
      child: Listener(
        onPointerDown: (_) => widget.onActivity?.call(),
        child: Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(
            backgroundColor: Colors.black,
            leading: IconButton(onPressed: () => Navigator.pop(context, changed), icon: const Icon(Icons.close)),
            title: Text('Session #${cur.number > 0 ? cur.number : _list.length - _i} · '
                '${TimeOfDay.fromDateTime(cur.time).format(context)} · printed ${cur.printed}×'),
          ),
          body: Row(children: [
            Expanded(
              child: PageView.builder(
                controller: _pc,
                itemCount: _list.length,
                onPageChanged: (i) => setState(() => _i = i),
                itemBuilder: (_, i) {
                  final x = _list[i];
                  final f = x.isGif && x.gifFile.existsSync() ? x.gifFile : x.sheet;
                  return Padding(padding: const EdgeInsets.all(16), child: Center(child: Image.file(f, fit: BoxFit.contain)));
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                side(Icons.qr_code_2, 'SCAN QR', busy ? null : () => showQrDialog(context, cur)),
                side(Icons.print, busy ? e.print.textPrinting.toUpperCase() : 'REPRINT', busy ? null : _reprint),
                if (!widget.guest && PrintService.supportsDirectPrint == false)
                  side(Icons.share, 'SHARE', busy
                      ? null
                      : () async => PrintService.share(await cur.sheet.readAsBytes(), e, 'octosnap-${cur.number}.pdf')),
                side(Icons.delete_outline, 'DELETE', busy ? null : _delete),
                if (e.print.limitsOn)
                  Text('${printsAllowed(e, cur)} prints left', style: const TextStyle(color: Colors.white54, fontSize: 12)),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}
