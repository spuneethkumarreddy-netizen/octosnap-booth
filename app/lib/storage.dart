import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'models.dart';

/// One guest session: the final sheet (and GIF), its single shots and its meta (prints, share link, upload state).
class BoothSession {
  final String eventId;
  final int ts; // milliseconds since epoch, also the file name stamp
  final File sheet; // final image shown / printed (PNG)
  Map<String, dynamic> meta;
  BoothSession(this.eventId, this.ts, this.sheet, this.meta);

  String get id => '${eventId}_$ts';
  String get share => meta['share'] as String? ?? id;
  int get printed => (meta['printed'] as num? ?? 0).toInt();
  set printed(int v) => meta['printed'] = v;
  bool get isGif => meta['kind'] == 'gif';
  String get upload => meta['upload'] as String? ?? 'none'; // none | pending | done | failed | skipped
  String? get cloudUrl => meta['cloudUrl'] as String?;
  String? get uploadError => meta['uploadError'] as String?;
  int get number => (meta['n'] as num? ?? 0).toInt();
  DateTime get time => DateTime.fromMillisecondsSinceEpoch(ts);

  String get _base => sheet.path.substring(0, sheet.path.length - '_sheet.png'.length);
  File get gifFile => File('${_base}_anim.gif');
  File get metaFile => File('${_base}_meta.json');
  File? get mediaForShare => isGif && gifFile.existsSync() ? gifFile : sheet;

  Future<void> saveMeta() async => metaFile.writeAsString(jsonEncode(meta));
}

/// Persists events (with their layouts), sessions, device settings and imported assets on the device.
class EventStore extends ChangeNotifier {
  EventStore._();
  static final EventStore instance = EventStore._();

  final List<BoothEvent> events = [];
  AppSettings settings = AppSettings();
  late Directory _root;
  bool loaded = false;
  final _rnd = math.Random.secure();

  Directory get root => _root;
  Directory get assetsDir => Directory('${_root.path}${Platform.pathSeparator}assets');
  Directory get fontsDir => Directory('${assetsDir.path}${Platform.pathSeparator}fonts');
  Directory get photosDir => Directory('${_root.path}${Platform.pathSeparator}photos');

  File get _file => File('${_root.path}${Platform.pathSeparator}events.json');
  File get _settingsFile => File('${_root.path}${Platform.pathSeparator}settings.json');

  List<BoothEvent> get realEvents => events.where((e) => !e.isTemplate).toList();
  List<BoothEvent> get templates => events.where((e) => e.isTemplate).toList();

  Future<void> load() async {
    final docs = await getApplicationDocumentsDirectory();
    _root = Directory('${docs.path}${Platform.pathSeparator}OctoSnapBooth');
    await _root.create(recursive: true);
    await assetsDir.create(recursive: true);
    await fontsDir.create(recursive: true);
    await photosDir.create(recursive: true);
    events.clear();
    if (await _file.exists()) {
      try {
        final list = jsonDecode(await _file.readAsString()) as List;
        events.addAll(list.map((e) => BoothEvent.fromJson(e as Map<String, dynamic>)));
      } catch (e) {
        debugPrint('Could not read events: $e');
      }
    }
    if (await _settingsFile.exists()) {
      try {
        settings = AppSettings.fromJson(jsonDecode(await _settingsFile.readAsString()) as Map<String, dynamic>);
      } catch (e) {
        debugPrint('Could not read settings: $e');
      }
    }
    await loadFonts();
    loaded = true;
    notifyListeners();
  }

  Future<void> save() async {
    final tmp = File('${_file.path}.tmp');
    await tmp.writeAsString(jsonEncode(events.map((e) => e.toJson()).toList()));
    await tmp.rename(_file.path);
    notifyListeners();
  }

  Future<void> saveSettings() async {
    final tmp = File('${_settingsFile.path}.tmp');
    await tmp.writeAsString(jsonEncode(settings.toJson()));
    await tmp.rename(_settingsFile.path);
    notifyListeners();
  }

  String newId() => DateTime.now().microsecondsSinceEpoch.toString();

  Future<BoothEvent> create(String name, PhotoLayout layout, {DateTime? date, String venue = ''}) async {
    final e = BoothEvent(id: newId(), name: name, date: date ?? DateTime.now(), venue: venue, layout: layout);
    events.insert(0, e);
    await save();
    return e;
  }

  /// New event with all settings of [src] (event or template). Prints-used counter starts at 0.
  Future<BoothEvent> copyFrom(BoothEvent src, {String? name, DateTime? date, String? venue, bool asTemplate = false}) async {
    final j = src.toJson();
    j['id'] = newId();
    j['name'] = name ?? '${src.name} (copy)';
    if (date != null) j['date'] = date.toIso8601String();
    if (venue != null) j['venue'] = venue;
    j['isTemplate'] = asTemplate;
    final e = BoothEvent.fromJson(j);
    e.print.eventPrinted = 0;
    final at = events.indexOf(src);
    events.insert(asTemplate || at < 0 ? 0 : at + 1, e);
    await save();
    return e;
  }

  Future<BoothEvent> duplicate(BoothEvent src) => copyFrom(src);

  Future<void> delete(BoothEvent e) async {
    events.remove(e);
    await save();
  }

  // ---------------------------------------------------------------- sessions
  String _sep() => Platform.pathSeparator;

  String randomShare([int n = 10]) {
    const a = 'abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    return List.generate(n, (_) => a[_rnd.nextInt(a.length)]).join();
  }

  /// Saves one guest session. [sheet] = final PNG; [gif] optional animation; [shots] single photos.
  Future<BoothSession> saveSession(BoothEvent e, Uint8List sheet,
      {List<Uint8List> shots = const [], Uint8List? gif, String? share}) async {
    final ts = DateTime.now().millisecondsSinceEpoch;
    final dir = photosDir.path;
    final f = File('$dir${_sep()}${e.id}_${ts}_sheet.png');
    await f.writeAsBytes(sheet);
    for (var i = 0; i < shots.length; i++) {
      await File('$dir${_sep()}${e.id}_${ts}_shot${i + 1}.jpg').writeAsBytes(shots[i]);
    }
    final existing = await sessionsFor(e);
    final s = BoothSession(e.id, ts, f, {
      'share': share ?? randomShare(),
      'printed': 0,
      'kind': gif != null ? 'gif' : 'photo',
      'n': existing.length + 1,
      'upload': 'none',
    });
    if (gif != null) await s.gifFile.writeAsBytes(gif);
    await s.saveMeta();
    _shareIndex[s.share] = s;
    return s;
  }

  /// Pair mode: the first single shot is kept on disk (no sheet yet).
  Future<void> saveLoneShots(BoothEvent e, List<Uint8List> shots) async {
    final ts = DateTime.now().millisecondsSinceEpoch;
    for (var i = 0; i < shots.length; i++) {
      await File('${photosDir.path}${_sep()}${e.id}_${ts}_shot${i + 1}.jpg').writeAsBytes(shots[i]);
    }
  }

  Future<BoothSession?> _sessionFromSheet(File f) async {
    final name = f.path.split(RegExp(r'[\\/]')).last;
    final m = RegExp(r'^(.+)_(\d+)_sheet\.png$').firstMatch(name);
    if (m == null) return null;
    final s = BoothSession(m.group(1)!, int.parse(m.group(2)!), f, {});
    try {
      if (await s.metaFile.exists()) s.meta = jsonDecode(await s.metaFile.readAsString()) as Map<String, dynamic>;
    } catch (_) {}
    if (s.meta['share'] == null) {
      s.meta['share'] = s.id; // Build ≤10 sessions
    }
    return s;
  }

  /// Sessions of an event, newest first.
  Future<List<BoothSession>> sessionsFor(BoothEvent e) async {
    if (!await photosDir.exists()) return [];
    final out = <BoothSession>[];
    await for (final f in photosDir.list()) {
      final name = f.path.split(RegExp(r'[\\/]')).last;
      if (f is File && name.startsWith('${e.id}_') && name.endsWith('_sheet.png')) {
        final s = await _sessionFromSheet(f);
        if (s != null) out.add(s);
      }
    }
    out.sort((a, b) => b.ts.compareTo(a.ts));
    for (final s in out) {
      _shareIndex[s.share] = s;
    }
    return out;
  }

  /// Final sheets saved for an event, newest first (Build 10 API).
  Future<List<File>> sheetsFor(BoothEvent e) async => (await sessionsFor(e)).map((s) => s.sheet).toList();

  final Map<String, BoothSession> _shareIndex = {};

  /// Session by its share id (QR link), or null.
  Future<BoothSession?> byShare(String share) async {
    final hit = _shareIndex[share];
    if (hit != null && await hit.sheet.exists()) return hit;
    for (final e in events) {
      for (final s in await sessionsFor(e)) {
        if (s.share == share) return s;
      }
    }
    return null;
  }

  BoothEvent? eventById(String id) {
    for (final e in events) {
      if (e.id == id) return e;
    }
    return null;
  }

  /// Deletes a session: sheet, GIF, meta and its single shots.
  Future<void> deleteSession(BoothSession s) async {
    final prefix = s._base;
    await for (final f in photosDir.list()) {
      if (f is File && f.path.startsWith('${prefix}_')) await f.delete();
    }
    _shareIndex.remove(s.share);
  }

  Future<void> deleteSheet(File sheet) async {
    final s = await _sessionFromSheet(sheet);
    if (s != null) await deleteSession(s);
  }

  // ---------------------------------------------------------------- assets / fonts
  /// Copies an imported file (template PNG, logo, video) into app storage so it survives.
  Future<String> importAsset(String sourcePath) async {
    final name = sourcePath.split(RegExp(r'[\\/]')).last;
    final dest = File('${assetsDir.path}${_sep()}${DateTime.now().millisecondsSinceEpoch}_$name');
    await File(sourcePath).copy(dest.path);
    return dest.path;
  }

  Future<String> importBytes(List<int> bytes, String name) async {
    final dest = File('${assetsDir.path}${_sep()}${DateTime.now().millisecondsSinceEpoch}_$name');
    await dest.writeAsBytes(bytes);
    return dest.path;
  }

  /// Fonts the operator uploaded (family name = file name without extension).
  final List<String> customFonts = [];

  Future<void> loadFonts() async {
    customFonts.clear();
    if (!await fontsDir.exists()) return;
    await for (final f in fontsDir.list()) {
      if (f is! File) continue;
      final n = f.path.split(RegExp(r'[\\/]')).last;
      if (!RegExp(r'\.(ttf|otf)$', caseSensitive: false).hasMatch(n)) continue;
      final family = n.replaceAll(RegExp(r'\.(ttf|otf)$', caseSensitive: false), '');
      try {
        await ui.loadFontFromList(await f.readAsBytes(), fontFamily: family);
        customFonts.add(family);
      } catch (e) {
        debugPrint('font $n: $e');
      }
    }
    customFonts.sort();
  }

  /// Imports a .ttf / .otf and registers it. Returns the family name.
  Future<String> importFont(String path) async {
    final n = path.split(RegExp(r'[\\/]')).last.replaceAll(RegExp(r'[^A-Za-z0-9._ -]'), '');
    final dest = File('${fontsDir.path}${_sep()}$n');
    await File(path).copy(dest.path);
    final family = n.replaceAll(RegExp(r'\.(ttf|otf)$', caseSensitive: false), '');
    await ui.loadFontFromList(await dest.readAsBytes(), fontFamily: family);
    if (!customFonts.contains(family)) customFonts.add(family);
    notifyListeners();
    return family;
  }
}

/// Font choices for text: Poppins (bundled), common system fonts and uploaded fonts.
class FontChoices {
  static List<String> get all {
    final sys = Platform.isWindows
        ? ['Arial', 'Georgia', 'Times New Roman', 'Segoe Script', 'Segoe UI', 'Consolas', 'Impact', 'Comic Sans MS']
        : ['serif', 'sans-serif', 'monospace', 'cursive', 'casual', 'sans-serif-condensed'];
    return ['Poppins', ...sys, ...EventStore.instance.customFonts];
  }
}
