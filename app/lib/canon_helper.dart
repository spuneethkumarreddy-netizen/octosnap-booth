import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Windows: talks to the OctoSnap Camera helper (OctoSnapCamera.exe, Canon EDSDK)
/// on http://127.0.0.1:5514. The helper ships next to octosnap_booth.exe (or in a
/// `camera\` subfolder) and is started hidden by the app when it isn't already running.
///
/// Endpoints used: GET /status, POST /liveview/start|stop, GET /liveview.jpg,
/// POST /capture {"autofocus":true,"name":"app-…"}, GET /files/NAME.
/// Photos taken with the CAMERA'S OWN shutter button are downloaded by the helper as
/// `cap-*.jpg` and show up in /status → lastCapture; app captures are named `app-*`.
class CanonHelper {
  CanonHelper._();
  static final instance = CanonHelper._();

  static const port = 5514;
  static const base = 'http://127.0.0.1:$port';

  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 2)
    ..idleTimeout = const Duration(seconds: 2)
    ..findProxy = ((_) => 'DIRECT'); // never send localhost traffic through a proxy

  String? _lastSeenCapture; // lastCapture.name already handled
  bool _baselineSet = false;
  int _lastFrameId = -1;
  DateTime _lastFrameAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastPoll = DateTime.fromMillisecondsSinceEpoch(0);
  Process? _proc;
  bool _launchTried = false;
  // Build 11: watch-folder fallback (helper saveDir) + clear errors
  String? _saveDir; // from /status saveDir
  DateTime _watchSince = DateTime.now();
  final Set<String> _seenFiles = {};
  /// Last problem getting a photo from the camera, shown on screen by the booth (null = fine).
  String? lastProblem;
  /// Milliseconds the last photo took from shutter to app.
  int? lastPhotoMs;
  /// True while the helper reports a camera transfer / app capture in progress.
  bool busy = false;

  /// Full path of OctoSnapCamera.exe next to the app (or in camera\), or null.
  String? helperExe() {
    try {
      final dir = File(Platform.resolvedExecutable).parent.path;
      for (final p in ['$dir\\OctoSnapCamera.exe', '$dir\\camera\\OctoSnapCamera.exe']) {
        if (File(p).existsSync()) return p;
      }
    } catch (_) {}
    return null;
  }

  Future<HttpClientResponse> _req(String method, String path,
      {Object? json, Duration timeout = const Duration(seconds: 3)}) async {
    final rq = await _http.openUrl(method, Uri.parse('$base$path')).timeout(timeout);
    if (json != null) {
      final body = utf8.encode(jsonEncode(json));
      rq.headers.contentType = ContentType.json;
      rq.contentLength = body.length;
      rq.add(body);
    }
    return rq.close().timeout(timeout);
  }

  Future<Uint8List> _bytes(HttpClientResponse r, Duration timeout) async {
    final b = BytesBuilder(copy: false);
    await r.forEach(b.add).timeout(timeout);
    return b.takeBytes();
  }

  Future<Map<String, dynamic>> _json(String method, String path,
      {Object? body, Duration timeout = const Duration(seconds: 3)}) async {
    final r = await _req(method, path, json: body, timeout: timeout);
    final b = await _bytes(r, timeout);
    final j = jsonDecode(utf8.decode(b));
    return j is Map<String, dynamic> ? j : <String, dynamic>{};
  }

  /// /status, or null when the helper isn't answering.
  Future<Map<String, dynamic>?> status({Duration timeout = const Duration(milliseconds: 1500)}) async {
    try {
      final j = await _json('GET', '/status', timeout: timeout);
      return j['app'] == 'octosnap-camera' ? j : null;
    } catch (_) {
      return null;
    }
  }

  /// Starts OctoSnapCamera.exe hidden if it isn't answering yet. Returns true when it answers.
  Future<bool> ensureRunning({Duration wait = const Duration(seconds: 10)}) async {
    if (!Platform.isWindows) return false;
    if (await status() != null) return true;
    final exe = helperExe();
    if (exe == null) return false;
    if (_proc == null || !_launchTried) {
      _launchTried = true;
      try {
        final log = '${Directory.systemTemp.path}\\octosnap-camera.log';
        _proc = await Process.start(exe, ['--log', log],
            workingDirectory: File(exe).parent.path, mode: ProcessStartMode.detached);
      } catch (_) {
        return false;
      }
    }
    final until = DateTime.now().add(wait);
    while (DateTime.now().isBefore(until)) {
      await Future.delayed(const Duration(milliseconds: 400));
      if (await status() != null) return true;
    }
    _launchTried = false; // allow another launch attempt next time
    return false;
  }

  /// Human readable status line for the settings screen.
  Future<String> describe() async {
    final s = await status();
    if (s == null) {
      return helperExe() == null
          ? 'OctoSnapCamera.exe not found next to the app'
          : 'Camera helper not running (port $port)';
    }
    final sdk = s['sdk'];
    if (sdk == 'missing' || sdk == 'error') return 'EDSDK problem: ${s['sdkError'] ?? s['error']}';
    if (s['connected'] != true) return 'No camera: ${s['error'] ?? 'not connected'}';
    final bat = s['battery'];
    return '✓ ${s['model'] ?? 'Canon camera'} connected${bat != null ? ' · battery $bat%' : ''}'
        '${s['liveview'] == true ? ' · live view ${s['fps']} fps' : ''}';
  }

  /// Makes sure the helper runs and a camera is connected. Returns the model name.
  Future<String> connect() async {
    if (!await ensureRunning()) {
      throw helperExe() == null
          ? 'OctoSnapCamera.exe not found next to octosnap_booth.exe'
          : 'Camera helper did not start (port $port). Check Windows firewall / antivirus.';
    }
    Map<String, dynamic>? s;
    final until = DateTime.now().add(const Duration(seconds: 8));
    while (true) {
      s = await status();
      if (s != null) {
        final sdk = s['sdk'];
        if (sdk == 'missing' || sdk == 'error') throw 'EDSDK: ${s['sdkError'] ?? s['error']}';
        if (s['connected'] == true) break;
      }
      if (DateTime.now().isAfter(until)) throw '${s?['error'] ?? 'No Canon camera found'}';
      await Future.delayed(const Duration(milliseconds: 400));
    }
    // photos taken before the booth opened are not guest shots
    _lastSeenCapture = (s['lastCapture'] as Map?)?['name'] as String?;
    _baselineSet = true;
    _saveDir = s['saveDir'] as String?;
    _watchSince = DateTime.now();
    await _baselineFolder();
    if (s['saveTo'] == 'camera') {
      lastProblem = 'Camera helper is set to save photos on the SD card only (saveTo = camera). '
          'Set "saveTo": "host" in octosnap-camera.json and restart the helper.';
    } else {
      lastProblem = null;
    }
    return (s['model'] as String?) ?? 'Canon camera';
  }

  Future<bool> isConnected() async => (await status())?['connected'] == true;

  Future<void> startLiveView() async {
    try {
      await _json('POST', '/liveview/start', timeout: const Duration(seconds: 6));
    } catch (_) {}
  }

  /// Latest live-view JPEG (~25 fps max). Null when no NEW frame is available yet.
  Future<Uint8List?> liveFrame() async {
    final since = DateTime.now().difference(_lastFrameAt).inMilliseconds;
    if (since < 40) await Future.delayed(Duration(milliseconds: 40 - since));
    for (var attempt = 0; attempt < 3; attempt++) {
      _lastFrameAt = DateTime.now();
      final r = await _req('GET', '/liveview.jpg', timeout: const Duration(seconds: 3));
      final b = await _bytes(r, const Duration(seconds: 3));
      if (r.statusCode != 200) {
        if (r.statusCode == 503) return null; // starting / camera busy
        throw 'live view HTTP ${r.statusCode}';
      }
      final id = int.tryParse(r.headers.value('x-frame-id') ?? '') ?? -1;
      if (id >= 0 && id == _lastFrameId) {
        await Future.delayed(const Duration(milliseconds: 15));
        continue; // same frame as last time
      }
      _lastFrameId = id;
      return b.length > 800 ? b : null;
    }
    return null;
  }

  /// Reads a finished JPEG: from disk when the path is visible (same PC), else over HTTP; retries for ~6 s
  /// because the helper writes the file atomically but the camera transfer can lag behind /status.
  Future<Uint8List> _readCapture(Map<String, dynamic> j) async {
    final path = j['path'] as String?;
    final url = j['url'] as String?;
    Object? lastErr;
    final until = DateTime.now().add(const Duration(seconds: 6));
    while (true) {
      if (path != null) {
        try {
          final b = await _stableFile(File(path));
          if (b != null) {
            _seenFiles.add(_fname(path));
            return b;
          }
        } catch (e) {
          lastErr = e;
        }
      }
      if (url != null) {
        try {
          final r = await _req('GET', url, timeout: const Duration(seconds: 10));
          final b = await _bytes(r, const Duration(seconds: 10));
          if (r.statusCode == 200 && _isJpeg(b)) {
            if (path != null) _seenFiles.add(_fname(path));
            return b;
          }
          lastErr = 'HTTP ${r.statusCode}';
        } catch (e) {
          lastErr = e;
        }
      }
      if (DateTime.now().isAfter(until)) break;
      await Future.delayed(const Duration(milliseconds: 250));
    }
    throw 'Camera photo could not be read ($lastErr)';
  }

  static bool _isJpeg(Uint8List b) => b.length > 1000 && b[0] == 0xFF && b[1] == 0xD8;
  static String _fname(String p) => p.split(RegExp(r'[\\/]')).last.toLowerCase();

  /// File bytes once its size stopped changing (and it is a whole JPEG), else null.
  Future<Uint8List?> _stableFile(File f) async {
    if (!await f.exists()) return null;
    final a = await f.length();
    await Future.delayed(const Duration(milliseconds: 120));
    if (!await f.exists() || await f.length() != a || a < 1000) return null;
    final b = await f.readAsBytes();
    if (!_isJpeg(b)) return null;
    // a complete JPEG ends with FF D9 (some cameras pad, so only warn-free check of the last 64 bytes)
    final tail = b.sublist(b.length - 64);
    for (var i = tail.length - 2; i >= 0; i--) {
      if (tail[i] == 0xFF && tail[i + 1] == 0xD9) return b;
    }
    return null;
  }

  /// Names of JPEGs already in the helper's save folder (not guest shots).
  Future<void> _baselineFolder() async {
    final d = _saveDir;
    if (d == null) return;
    try {
      await for (final f in Directory(d).list()) {
        if (f is File) _seenFiles.add(_fname(f.path));
      }
    } catch (_) {}
  }

  /// Watch-folder fallback: a NEW finished JPEG in the helper's save folder (camera button or a capture
  /// whose /status update was missed). Newest first.
  Future<File?> _newFolderJpeg({DateTime? since}) async {
    final d = _saveDir;
    if (d == null) return null;
    File? best;
    DateTime? bestAt;
    try {
      await for (final f in Directory(d).list()) {
        if (f is! File) continue;
        final n = _fname(f.path);
        if (!(n.endsWith('.jpg') || n.endsWith('.jpeg')) || _seenFiles.contains(n)) continue;
        final at = await f.lastModified();
        if (at.isBefore(since ?? _watchSince)) {
          _seenFiles.add(n);
          continue;
        }
        if (bestAt == null || at.isAfter(bestAt)) {
          best = f;
          bestAt = at;
        }
      }
    } catch (_) {}
    return best;
  }

  /// AF + shutter, waits for the JPEG. If the helper does not answer with the photo, looks for it in
  /// /status lastCapture and in the save folder before giving up with a clear message.
  Future<Uint8List> capture() async {
    final name = 'app-${DateTime.now().millisecondsSinceEpoch}';
    final started = DateTime.now().subtract(const Duration(seconds: 1));
    final t0 = DateTime.now();
    busy = true;
    Object? err;
    try {
      final j = await _json('POST', '/capture',
          body: {'autofocus': true, 'name': name}, timeout: const Duration(seconds: 30));
      if (j['ok'] == true) {
        _lastSeenCapture = j['name'] as String? ?? '$name.jpg';
        final b = await _readCapture(j);
        lastProblem = null;
        lastPhotoMs = DateTime.now().difference(t0).inMilliseconds;
        return b;
      }
      err = j['error'] ?? 'Capture failed';
    } catch (e) {
      err = e;
    } finally {
      busy = false;
    }
    // Fallback: the camera may have shot and sent the file even though /capture failed or timed out.
    final until = DateTime.now().add(const Duration(seconds: 8));
    while (DateTime.now().isBefore(until)) {
      final s = await status(timeout: const Duration(seconds: 1));
      final lc = s?['lastCapture'] as Map<String, dynamic>?;
      final at = DateTime.tryParse(lc?['at'] as String? ?? '');
      final ln = lc?['name'] as String?;
      if (lc != null && ln != null && ln != _lastSeenCapture && at != null && at.isAfter(started)) {
        _lastSeenCapture = ln;
        try {
          final b = await _readCapture(lc);
          lastProblem = null;
          lastPhotoMs = DateTime.now().difference(t0).inMilliseconds;
          return b;
        } catch (_) {}
      }
      final f = await _newFolderJpeg(since: started);
      if (f != null) {
        final b = await _stableFile(f);
        if (b != null) {
          _seenFiles.add(_fname(f.path));
          lastProblem = null;
          lastPhotoMs = DateTime.now().difference(t0).inMilliseconds;
          return b;
        }
      }
      await Future.delayed(const Duration(milliseconds: 400));
    }
    lastProblem = explain('$err');
    throw lastProblem!;
  }

  /// Operator-friendly text for "camera shot but the photo did not arrive".
  static String explain(String err) {
    final e = err.toLowerCase();
    if (e.contains('saveto') || e.contains('sd card')) return err;
    if (e.contains('another program') || e.contains('busy')) return err;
    return 'Photo did not reach the booth ($err).\n'
        'Check on the R10: firmware 1.8.0 or newer, Image quality = JPEG (not RAW only), '
        'Wi-Fi/Bluetooth OFF, Auto power off = Disable; close EOS Utility. '
        'Helper log: %TEMP%\\octosnap-camera.log · status page http://127.0.0.1:$port';
  }

  /// Photo from the camera's own shutter button (helper names them cap-*.jpg), or null.
  Future<Uint8List?> pollExternal() async {
    if (busy) return null; // our own capture is running
    if (DateTime.now().difference(_lastPoll).inMilliseconds < 350) return null;
    _lastPoll = DateTime.now();
    final s = await status(timeout: const Duration(seconds: 1));
    _saveDir ??= s?['saveDir'] as String?;
    final lc = s?['lastCapture'] as Map<String, dynamic>?;
    final name = lc?['name'] as String?;
    if (lc != null && name != null) {
      if (!_baselineSet) {
        _lastSeenCapture = name;
        _baselineSet = true;
        _watchSince = DateTime.now();
        await _baselineFolder();
        return null;
      }
      if (name != _lastSeenCapture) {
        _lastSeenCapture = name;
        if (name.startsWith('app-')) {
          if (lc['path'] is String) _seenFiles.add(_fname(lc['path'] as String));
          return null; // our own capture
        }
        try {
          final b = await _readCapture(lc);
          lastProblem = null;
          return b;
        } catch (e) {
          lastProblem = explain('$e');
          return null;
        }
      }
    }
    // Watch-folder fallback (status missed it, or an older helper)
    final f = await _newFolderJpeg();
    if (f == null) return null;
    final n = _fname(f.path);
    if (n.startsWith('app-')) {
      _seenFiles.add(n);
      return null;
    }
    final b = await _stableFile(f);
    if (b == null) return null; // still being written, next poll
    _seenFiles.add(n);
    lastProblem = null;
    return b;
  }

  /// Leaving the booth: stop live view (helper keeps running so the next start is instant).
  Future<void> close() async {
    try {
      await _json('POST', '/liveview/stop', timeout: const Duration(seconds: 2));
    } catch (_) {}
  }
}
