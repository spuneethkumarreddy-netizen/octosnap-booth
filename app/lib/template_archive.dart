import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'models.dart';
import 'storage.dart';

/// `.octotemplate` = a zip with `template.json` (one PhotoLayout) and its image files
/// (template PNG, background image, logos) under `assets/`. Paths inside the JSON are
/// the asset file names, so a template moves between booths (Android <-> Windows).
class TemplateArchive {
  static const ext = 'octotemplate';
  static const formatVersion = 1;

  static String _base(String p) => p.split(RegExp(r'[\\/]')).last;

  /// Builds the zip bytes for [layout].
  static Future<Uint8List> export(PhotoLayout layout) async {
    final a = Archive();
    final j = layout.toJson();
    final used = <String, String>{}; // original path -> name in zip

    Future<String?> addAsset(String? path) async {
      if (path == null) return null;
      if (used.containsKey(path)) return used[path];
      final f = File(path);
      if (!await f.exists()) return null;
      var name = _base(path);
      while (used.values.contains(name)) {
        name = '${used.length}_$name';
      }
      used[path] = name;
      a.add(ArchiveFile.bytes('assets/$name', await f.readAsBytes()));
      return name;
    }

    j['templatePath'] = await addAsset(layout.templatePath);
    j['backgroundImage'] = await addAsset(layout.backgroundImage);
    final els = (j['elements'] as List).cast<Map<String, dynamic>>();
    for (var i = 0; i < els.length; i++) {
      els[i]['imagePath'] = await addAsset(layout.elements[i].imagePath);
    }
    final manifest = {
      'format': 'octotemplate',
      'version': formatVersion,
      'app': appVersion,
      'layout': j,
    };
    a.add(ArchiveFile.string('template.json', const JsonEncoder.withIndent('  ').convert(manifest)));
    return ZipEncoder().encodeBytes(a);
  }

  /// Reads an `.octotemplate`; assets are copied into app storage. Throws [FormatException] when invalid.
  static Future<PhotoLayout> import(Uint8List bytes) async {
    final Archive a;
    try {
      a = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const FormatException('Not an .octotemplate file (zip expected)');
    }
    final man = a.findFile('template.json');
    if (man == null) throw const FormatException('template.json missing');
    final root = jsonDecode(utf8.decode(man.content)) as Map<String, dynamic>;
    final j = (root['layout'] ?? root) as Map<String, dynamic>;
    if (j['paper'] == null) throw const FormatException('No paper size in template');

    final store = EventStore.instance;
    final saved = <String, String>{};
    Future<String?> restore(Object? name) async {
      if (name is! String || name.isEmpty) return null;
      if (saved.containsKey(name)) return saved[name];
      final f = a.findFile('assets/$name');
      if (f == null) return null;
      final p = await store.importBytes(f.content, name);
      saved[name] = p;
      return p;
    }

    j['templatePath'] = await restore(j['templatePath']);
    j['backgroundImage'] = await restore(j['backgroundImage']);
    for (final e in (j['elements'] as List? ?? []).cast<Map<String, dynamic>>()) {
      e['imagePath'] = await restore(e['imagePath']);
    }
    return PhotoLayout.fromJson(j);
  }

  /// Safe file name for an export.
  static String fileName(PhotoLayout l) {
    final n = l.name.replaceAll(RegExp(r'[^A-Za-z0-9 _-]'), '').trim().replaceAll(' ', '_');
    return '${n.isEmpty ? 'template' : n}.$ext';
  }
}
