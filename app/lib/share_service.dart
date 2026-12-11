import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'models.dart';
import 'storage.dart';

/// Something that puts a guest's final image online and returns its public link.
abstract class PhotoUploader {
  String get label;
  bool get configured;
  Future<String> upload(BoothSession s, BoothEvent? e);
  Future<String> test();
}

/// OctoSnap Cloud (Cloudflare Worker, same API as OctoSnap Live v1.9):
///   PUT {base}/api/dev/pic/{share}   Authorization: Device osk_…   X-Meta: {kind, ext, ev, date, n}
///   → {ok, url: {base}/p/{share}}. The guest page is {base}/p/{share}.
/// Photo storage (KV / R2) must be bound to the Worker, otherwise it answers 501 and the booth falls back to LAN.
class OctoSnapCloudUploader implements PhotoUploader {
  final AppSettings cfg;
  OctoSnapCloudUploader(this.cfg);

  HttpClient _client() => HttpClient()..connectionTimeout = const Duration(seconds: 8);
  String get base => cfg.cloudUrl.trim().replaceAll(RegExp(r'/+$'), '');

  @override
  String get label => 'OctoSnap Cloud';
  @override
  bool get configured => cfg.cloudOn && base.startsWith('http') && cfg.deviceKey.trim().startsWith('osk_');

  String pageUrl(String share) => '$base/p/$share';

  Future<(int, String)> _send(String method, String path, {List<int>? body, Map<String, String>? headers}) async {
    final c = _client();
    try {
      final rq = await c.openUrl(method, Uri.parse('$base$path')).timeout(const Duration(seconds: 10));
      rq.headers.set('authorization', 'Device ${cfg.deviceKey.trim()}');
      headers?.forEach(rq.headers.set);
      if (body != null) {
        rq.contentLength = body.length;
        rq.add(body);
      }
      final r = await rq.close().timeout(const Duration(seconds: 60));
      final txt = await r.transform(utf8.decoder).join().timeout(const Duration(seconds: 30));
      return (r.statusCode, txt);
    } finally {
      c.close(force: true);
    }
  }

  @override
  Future<String> test() async {
    final (code, txt) = await _send('GET', '/api/ping');
    if (code != 200) throw 'Cloud answered $code';
    final (c2, t2) = await _send('POST', '/api/speed', body: [1, 2, 3]);
    if (c2 == 401) throw 'Device key not accepted';
    if (c2 != 200) throw 'Cloud: $c2 $t2';
    return 'Cloud OK (${jsonDecode(txt)['v'] ?? 'online'})';
  }

  /// Tells the cloud a picture is coming (its page shows "coming…" until the upload lands).
  Future<void> announce(BoothSession s, BoothEvent? e) async {
    try {
      await _send('POST', '/api/dev/pending',
          body: utf8.encode(jsonEncode({
            'pending': [
              {'share': s.share, 'ev': e?.name ?? '', 'date': _day(e?.date), 'n': s.number}
            ]
          })),
          headers: {'content-type': 'application/json'});
    } catch (_) {}
  }

  @override
  Future<String> upload(BoothSession s, BoothEvent? e) async {
    // Cloud accepts jpg/png pictures (GIF sessions upload their still sheet; the GIF stays on the LAN link).
    final bytes = await s.sheet.readAsBytes();
    final meta = {
      'kind': 'picture',
      'ext': 'png',
      'ev': e?.name ?? '',
      'date': _day(e?.date),
      'n': s.number,
      'evkey': e?.id ?? s.eventId,
    };
    final (code, txt) = await _send('PUT', '/api/dev/pic/${s.share}', body: bytes, headers: {
      'content-type': 'image/png',
      'x-meta': Uri.encodeComponent(jsonEncode(meta)),
    });
    Map<String, dynamic> j = {};
    try {
      j = jsonDecode(txt) as Map<String, dynamic>;
    } catch (_) {}
    if (code != 200 || j['ok'] != true) throw '${j['error'] ?? 'HTTP $code'}';
    return j['url'] as String? ?? pageUrl(s.share);
  }

  static String _day(DateTime? d) {
    final x = d ?? DateTime.now();
    return '${x.year}-${x.month.toString().padLeft(2, '0')}-${x.day.toString().padLeft(2, '0')}';
  }
}

/// QR links + background uploads. Works offline: when there is no cloud, the booth itself serves each
/// photo on the local network (`http://<booth LAN IP>:<port>/s/<share>`), so guests on the same Wi-Fi can download.
class ShareService extends ChangeNotifier {
  ShareService._();
  static final instance = ShareService._();

  AppSettings get cfg => EventStore.instance.settings;
  OctoSnapCloudUploader get cloud => OctoSnapCloudUploader(cfg);

  HttpServer? _server;
  String? lanIp;
  String? serverError;
  final List<String> _queue = []; // session shares waiting for upload
  bool _uploading = false;
  Timer? _timer;
  bool online = false;
  DateTime? lastOnlineCheck;

  File get _queueFile => File('${EventStore.instance.root.path}${Platform.pathSeparator}upload-queue.json');
  List<String> get queue => List.unmodifiable(_queue);

  Future<void> start() async {
    try {
      if (await _queueFile.exists()) {
        _queue
          ..clear()
          ..addAll((jsonDecode(await _queueFile.readAsString()) as List).cast<String>());
      }
    } catch (_) {}
    await restartServer();
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 20), (_) => pump());
    unawaited(checkOnline());
  }

  Future<void> _saveQueue() async {
    try {
      await _queueFile.writeAsString(jsonEncode(_queue));
    } catch (_) {}
  }

  // ---------------------------------------------------------------- LAN server
  String? get lanBase => (_server != null && lanIp != null) ? 'http://$lanIp:${_server!.port}' : null;

  Future<void> restartServer() async {
    await _server?.close(force: true);
    _server = null;
    serverError = null;
    if (!cfg.lanShare) {
      notifyListeners();
      return;
    }
    lanIp = await findLanIp();
    try {
      _server = await HttpServer.bind(InternetAddress.anyIPv4, cfg.lanPort, shared: true);
      _server!.listen(_handle, onError: (_) {});
    } catch (e) {
      serverError = 'Port ${cfg.lanPort}: $e';
    }
    notifyListeners();
  }

  static Future<String?> findLanIp() async {
    try {
      final ifs = await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false);
      String? any;
      for (final i in ifs) {
        for (final a in i.addresses) {
          final ip = a.address;
          if (ip.startsWith('169.254.')) continue;
          any ??= ip;
          final n = i.name.toLowerCase();
          final private = ip.startsWith('192.168.') || ip.startsWith('10.') || RegExp(r'^172\.(1[6-9]|2\d|3[01])\.').hasMatch(ip);
          if (private && (n.contains('wlan') || n.contains('wi-fi') || n.contains('wifi') || n.contains('ap') || n.contains('eth'))) {
            return ip;
          }
        }
      }
      return any;
    } catch (_) {
      return null;
    }
  }

  Future<void> _handle(HttpRequest rq) async {
    final r = rq.response;
    try {
      final p = rq.uri.path;
      RegExpMatch? m;
      if ((m = RegExp(r'^/s/([A-Za-z0-9_-]{4,60})$').firstMatch(p)) != null) {
        final s = await EventStore.instance.byShare(m!.group(1)!);
        if (s == null) return await _send(r, 404, 'text/html; charset=utf-8', _page('Photo not found', '<p>This photo is not on the booth any more.</p>'));
        final e = EventStore.instance.eventById(s.eventId);
        final ext = s.isGif && await s.gifFile.exists() ? 'gif' : 'png';
        final body = '<img src="/i/${s.share}.$ext" alt="photo">'
            '<a class="b" href="/i/${s.share}.$ext?dl=1" download="octosnap-${s.number}.$ext">⬇ Download</a>'
            '${s.isGif ? '<a class="b g" href="/i/${s.share}.png?dl=1" download="octosnap-${s.number}.png">⬇ Still photo</a>' : ''}'
            '${e != null && e.guestGallery ? '<p><a href="/e/${e.id}">All photos of this event</a></p>' : ''}'
            '<p class="s">Long-press the photo to save it.</p>';
        return await _send(r, 200, 'text/html; charset=utf-8', _page(e?.name ?? 'Your photo', body));
      }
      if ((m = RegExp(r'^/i/([A-Za-z0-9_-]{4,60})\.(png|gif)$').firstMatch(p)) != null) {
        final s = await EventStore.instance.byShare(m!.group(1)!);
        final f = s == null ? null : (m.group(2) == 'gif' ? s.gifFile : s.sheet);
        if (f == null || !await f.exists()) return await _send(r, 404, 'text/plain', 'not found');
        r.headers.set('cache-control', 'public, max-age=3600');
        if (rq.uri.queryParameters['dl'] == '1') {
          r.headers.set('content-disposition', 'attachment; filename="octosnap-${s!.number}.${m.group(2)}"');
        }
        return await _sendBytes(r, m.group(2) == 'gif' ? 'image/gif' : 'image/png', await f.readAsBytes());
      }
      if ((m = RegExp(r'^/e/([0-9]{6,30})$').firstMatch(p)) != null) {
        final e = EventStore.instance.eventById(m!.group(1)!);
        if (e == null || !e.guestGallery) return await _send(r, 404, 'text/html; charset=utf-8', _page('Gallery off', '<p>The event gallery is not shared.</p>'));
        final list = await EventStore.instance.sessionsFor(e);
        final grid = list.map((s) => '<a href="/s/${s.share}"><img loading="lazy" src="/i/${s.share}.png"></a>').join();
        return await _send(r, 200, 'text/html; charset=utf-8',
            _page(e.name, '<p class="s">${list.length} photos · refreshes every 30 s</p><div class="gr">$grid</div>', refresh: 30));
      }
      if (p == '/' || p == '/ping') return await _send(r, 200, 'text/plain', 'OctoSnap Booth $appVersion');
      return await _send(r, 404, 'text/plain', 'not found');
    } catch (e) {
      try {
        await _send(r, 500, 'text/plain', 'error');
      } catch (_) {}
    }
  }

  Future<void> _send(HttpResponse r, int code, String type, String body) => _sendBytes(r, type, utf8.encode(body), code);

  Future<void> _sendBytes(HttpResponse r, String type, List<int> b, [int code = 200]) async {
    r.statusCode = code;
    r.headers.set('content-type', type);
    r.contentLength = b.length;
    r.add(b);
    await r.close();
  }

  static String _esc(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

  String _page(String title, String body, {int refresh = 0}) => '<!doctype html><html><head><meta charset="utf-8">'
      '<meta name="viewport" content="width=device-width,initial-scale=1">'
      '${refresh > 0 ? '<meta http-equiv="refresh" content="$refresh">' : ''}'
      '<title>${_esc(title)}</title><style>body{margin:0;background:#1f1f24;color:#fff;font-family:system-ui,sans-serif;text-align:center;padding:16px}'
      'h1{font-size:20px;margin:8px 0 14px}img{max-width:100%;border-radius:10px;box-shadow:0 4px 18px #0008}'
      '.b{display:inline-block;margin:14px 6px 4px;padding:12px 22px;background:#f47b20;color:#fff;border-radius:30px;text-decoration:none;font-weight:700}'
      '.g{background:#444}.s{color:#aaa;font-size:13px}a{color:#f47b20}.gr{display:grid;grid-template-columns:repeat(auto-fill,minmax(140px,1fr));gap:8px}'
      '.gr img{width:100%;border-radius:6px}</style></head><body><h1>${_esc(title)}</h1>$body'
      '<p class="s">OctoSnap Booth</p></body></html>';

  // ---------------------------------------------------------------- links + uploads
  /// Link for the QR. Cloud link once this session is uploaded; otherwise the booth's LAN link.
  String? linkFor(BoothSession s) {
    final c = s.cloudUrl;
    if (c != null && c.isNotEmpty) return c;
    final lan = lanBase;
    if (lan != null) return '$lan/s/${s.share}';
    return null;
  }

  /// Link to print inside a QR element before the session exists (cloud page when cloud is set up, else LAN).
  String? plannedLink(String share) {
    if (cloud.configured) return cloud.pageUrl(share);
    final lan = lanBase;
    return lan == null ? null : '$lan/s/$share';
  }

  bool isLan(String? url) => url != null && lanBase != null && url.startsWith(lanBase!);

  /// New session: queue its upload (cloud configured) and try at once in the background.
  Future<void> enqueue(BoothSession s, BoothEvent e) async {
    if (!cloud.configured) {
      s.meta['upload'] = 'skipped';
      await s.saveMeta();
      return;
    }
    s.meta['upload'] = 'pending';
    await s.saveMeta();
    if (!_queue.contains(s.share)) _queue.add(s.share);
    await _saveQueue();
    notifyListeners();
    unawaited(cloud.announce(s, e));
    unawaited(pump());
  }

  /// Waits up to [timeout] for this session's cloud upload (used when a guest taps Scan QR).
  Future<String?> waitLink(BoothSession s, {Duration timeout = const Duration(seconds: 6)}) async {
    final until = DateTime.now().add(timeout);
    while (s.upload == 'pending' && DateTime.now().isBefore(until)) {
      await Future.delayed(const Duration(milliseconds: 300));
    }
    return linkFor(s);
  }

  /// Uploads everything waiting, oldest first. Stops at the first network failure (retried later).
  Future<void> pump() async {
    if (_uploading || _queue.isEmpty || !cloud.configured) return;
    _uploading = true;
    try {
      while (_queue.isNotEmpty) {
        final share = _queue.first;
        final s = await EventStore.instance.byShare(share);
        if (s == null) {
          _queue.removeAt(0);
          continue;
        }
        try {
          final url = await cloud.upload(s, EventStore.instance.eventById(s.eventId));
          s.meta['cloudUrl'] = url;
          s.meta['upload'] = 'done';
          s.meta.remove('uploadError');
          await s.saveMeta();
          _queue.removeAt(0);
          online = true;
        } catch (e) {
          final msg = '$e';
          s.meta['uploadError'] = msg;
          final network = e is SocketException || e is TimeoutException || e is HandshakeException || e is HttpException;
          if (!network && (msg.contains('storage') || msg.contains('not bound') || msg.contains('not accepted') || msg.contains('ext'))) {
            // permanent: cloud is not able to take photos yet → LAN link stays
            s.meta['upload'] = 'failed';
            _queue.removeAt(0);
          } else {
            s.meta['upload'] = 'pending';
            online = false;
            await s.saveMeta();
            break;
          }
          await s.saveMeta();
        }
        await _saveQueue();
        notifyListeners();
      }
    } finally {
      _uploading = false;
      await _saveQueue();
      notifyListeners();
    }
  }

  /// Puts failed uploads back in the queue.
  Future<void> retryAll() async {
    for (final e in EventStore.instance.realEvents) {
      for (final s in await EventStore.instance.sessionsFor(e)) {
        if (s.upload == 'failed' || (s.upload == 'pending' && !_queue.contains(s.share))) {
          s.meta['upload'] = 'pending';
          await s.saveMeta();
          _queue.add(s.share);
        }
      }
    }
    await _saveQueue();
    notifyListeners();
    await pump();
  }

  /// Internet reachable? (DNS lookup, cached ~30 s)
  Future<bool> checkOnline({bool force = false}) async {
    if (!force && lastOnlineCheck != null && DateTime.now().difference(lastOnlineCheck!).inSeconds < 30) return online;
    lastOnlineCheck = DateTime.now();
    try {
      final r = await InternetAddress.lookup('cloudflare.com').timeout(const Duration(seconds: 3));
      online = r.isNotEmpty;
    } catch (_) {
      online = false;
    }
    notifyListeners();
    return online;
  }

  Uint8List? debugLast;
}
