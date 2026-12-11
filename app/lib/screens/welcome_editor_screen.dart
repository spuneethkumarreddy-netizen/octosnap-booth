import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../media_bg.dart';
import '../models.dart';
import '../storage.dart';
import '../ui_common.dart';

/// The guest-facing welcome screen; used by the editor preview and the live booth.
/// Items: 0 = title, 1 = subtitle, 2 = mode buttons, 3 = logo. Each sits at its own (x, y) centre.
class WelcomeView extends StatelessWidget {
  final WelcomeSettings s;
  final void Function(String mode)? onStart;
  final Widget? camera; // live camera shown behind the text when bgMode == camera
  final List<String> modes; // photo / gif buttons
  final List<File> lastPhotos; // last-photos stack (top-left)
  final VoidCallback? onStack;
  final String? hint; // replaces the buttons (roaming)
  final int? selected;
  final ValueChanged<int>? onSelect;
  final void Function(int item, Offset fractionDelta)? onMove;
  final ValueChanged<int>? onMoveStart;
  const WelcomeView({
    super.key,
    required this.s,
    this.onStart,
    this.camera,
    this.modes = const ['photo'],
    this.lastPhotos = const [],
    this.onStack,
    this.hint,
    this.selected,
    this.onSelect,
    this.onMove,
    this.onMoveStart,
  });

  static const _shadow = [Shadow(blurRadius: 12, color: Colors.black87)];

  Widget _background() {
    final plain = Container(
      decoration: BoxDecoration(
        color: Color(s.background),
        gradient: s.gradientTo != 0
            ? LinearGradient(
                begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(s.background), Color(s.gradientTo)])
            : null,
      ),
    );
    switch (s.bgMode) {
      case 'camera':
        return camera ?? plain;
      case 'image':
        final p = s.backgroundImage;
        if (p == null || !File(p).existsSync()) return plain;
        return Image.file(File(p), fit: BoxFit.cover, width: double.infinity, height: double.infinity, gaplessPlayback: true);
      case 'video':
        return MediaBg(path: s.backgroundVideo, fallback: MediaBg(path: s.backgroundImage, fallback: plain));
      default:
        return plain;
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onStart == null || modes.isEmpty ? null : () => onStart!(modes.first),
      child: LayoutBuilder(builder: (context, c) {
        final w = c.maxWidth, h = c.maxHeight;
        final u = math.min(w, h);
        final font = s.fontFamily;
        Widget place(int i, WelcomeItem it, Widget child) {
          if (!it.visible) return const SizedBox.shrink();
          final editable = onMove != null;
          Widget body = ConstrainedBox(constraints: BoxConstraints(maxWidth: w * 0.95), child: child);
          if (editable) {
            body = GestureDetector(
              onTap: () => onSelect?.call(i),
              onPanStart: (_) {
                onSelect?.call(i);
                onMoveStart?.call(i);
              },
              onPanUpdate: (d) => onMove!(i, Offset(d.delta.dx / w, d.delta.dy / h)),
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  border: Border.all(
                      color: selected == i ? const Color(0xFFF47B20) : Colors.white24, width: selected == i ? 2 : 1),
                ),
                child: body,
              ),
            );
          }
          return Positioned(
            left: it.x * w,
            top: it.y * h,
            child: FractionalTranslation(translation: const Offset(-0.5, -0.5), child: body),
          );
        }

        Widget modeButton(String mode) {
          final label = mode == 'gif' ? s.gifButtonText : s.buttonText;
          final btn = Container(
            margin: EdgeInsets.symmetric(horizontal: u * 0.015),
            padding: EdgeInsets.symmetric(horizontal: u * 0.08 * s.buttonItem.scale, vertical: u * 0.032 * s.buttonItem.scale),
            decoration: BoxDecoration(
                color: Color(s.accent),
                borderRadius: BorderRadius.circular(999),
                boxShadow: const [BoxShadow(blurRadius: 12, color: Colors.black45)]),
            child: Text(label,
                style: TextStyle(
                    fontFamily: font,
                    fontSize: u * 0.05 * s.buttonItem.scale,
                    fontWeight: FontWeight.w700,
                    color: Color(s.buttonItem.color))),
          );
          if (onStart == null) return btn;
          return GestureDetector(onTap: () => onStart!(mode), child: btn);
        }

        final logo = s.logoPath != null && File(s.logoPath!).existsSync()
            ? Image.file(File(s.logoPath!), height: u * 0.16 * s.logoItem.scale, fit: BoxFit.contain)
            : (onMove != null
                ? Container(
                    padding: const EdgeInsets.all(10),
                    color: Colors.white12,
                    child: const Text('LOGO', style: TextStyle(color: Colors.white54)))
                : const SizedBox.shrink());

        return Stack(clipBehavior: Clip.hardEdge, children: [
          Positioned.fill(child: _background()),
          place(3, s.logoItem, logo),
          place(
              0,
              s.titleItem,
              Text(s.title,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontFamily: font,
                      fontSize: u * 0.11 * s.titleItem.scale,
                      fontWeight: FontWeight.w800,
                      color: Color(s.titleItem.color),
                      shadows: _shadow))),
          place(
              1,
              s.subtitleItem,
              Text(s.subtitle,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontFamily: font,
                      fontSize: u * 0.045 * s.subtitleItem.scale,
                      fontWeight: FontWeight.w500,
                      color: Color(s.subtitleItem.color),
                      shadows: _shadow))),
          place(
              2,
              s.buttonItem,
              hint != null
                  ? Text(hint!,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: u * 0.035, color: Colors.white70, shadows: _shadow))
                  : Row(mainAxisSize: MainAxisSize.min, children: [for (final m in modes) modeButton(m)])),
          if (s.showLastPhotos && lastPhotos.isNotEmpty)
            Positioned(
              left: 18,
              top: 18,
              child: GestureDetector(onTap: onStack, child: PhotoStack(files: lastPhotos, size: u * 0.16)),
            ),
        ]);
      }),
    );
  }
}

/// Last photos as a small stack of rotated prints (tap → gallery).
class PhotoStack extends StatelessWidget {
  final List<File> files;
  final double size;
  const PhotoStack({super.key, required this.files, this.size = 110});
  @override
  Widget build(BuildContext context) {
    final f = files.take(3).toList().reversed.toList();
    return SizedBox(
      width: size * 1.25,
      height: size * 1.25,
      child: Stack(children: [
        for (var i = 0; i < f.length; i++)
          Positioned(
            left: size * 0.08 + i * 4,
            top: size * 0.08 + i * 4,
            child: Transform.rotate(
              angle: (i - f.length + 1) * 0.12,
              child: Container(
                width: size,
                height: size,
                decoration: BoxDecoration(
                  color: Colors.white,
                  border: Border.all(color: Colors.white, width: 3),
                  boxShadow: const [BoxShadow(blurRadius: 8, color: Colors.black54)],
                ),
                child: Image.file(f[i], fit: BoxFit.cover, cacheWidth: 300, gaplessPlayback: true),
              ),
            ),
          ),
      ]),
    );
  }
}

/// Start screen (attract loop) before the welcome screen.
class StartView extends StatelessWidget {
  final WelcomeSettings s;
  final VoidCallback? onTap;
  const StartView({super.key, required this.s, this.onTap});
  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Stack(fit: StackFit.expand, children: [
          MediaBg(path: s.startMedia, fallback: Container(color: Color(s.background))),
          Positioned(
            left: 0,
            right: 0,
            bottom: 48,
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 12),
                decoration: BoxDecoration(color: Colors.black45, borderRadius: BorderRadius.circular(40)),
                child: Text(s.startText,
                    style: TextStyle(fontFamily: s.fontFamily, fontSize: 28, color: Colors.white, fontWeight: FontWeight.w700)),
              ),
            ),
          ),
        ]),
      );
}

class WelcomeEditorScreen extends StatefulWidget {
  final BoothEvent event;
  const WelcomeEditorScreen({super.key, required this.event});
  @override
  State<WelcomeEditorScreen> createState() => _WelcomeEditorScreenState();
}

class _WelcomeEditorScreenState extends State<WelcomeEditorScreen> {
  static const swatches = [
    0xFF1F1F24, 0xFFF47B20, 0xFFFFFFFF, 0xFF000000, 0xFF0F4C81, 0xFFB5179E, 0xFF2D6A4F, 0xFFE63946, 0xFFD4A017, 0xFFF8D7DA
  ];
  WelcomeSettings get s => widget.event.welcome;
  int sel = 0;

  List<WelcomeItem> get _items => [s.titleItem, s.subtitleItem, s.buttonItem, s.logoItem];
  WelcomeItem get item => _items[sel];

  List<String> get _modes => [
        if (widget.event.capture.photoMode || !widget.event.capture.gifMode) 'photo',
        if (widget.event.capture.gifMode) 'gif',
      ];

  Widget _itemControls() {
    final it = item;
    const names = ['Title', 'Subtitle', 'Buttons', 'Logo'];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SegmentedButton<int>(
        segments: [for (var i = 0; i < 4; i++) ButtonSegment(value: i, label: Text(names[i]))],
        selected: {sel},
        showSelectedIcon: false,
        onSelectionChanged: (v) => setState(() => sel = v.first),
      ),
      const SizedBox(height: 4),
      const Text('Preview lo text ni drag chesi ekkadaina pettochu.', style: TextStyle(color: Colors.white60, fontSize: 12)),
      Row(children: [
        const SizedBox(width: 60, child: Text('Size')),
        Expanded(
          child: Slider(min: 0.4, max: 2.5, value: it.scale.clamp(0.4, 2.5), onChanged: (v) => setState(() => it.scale = v)),
        ),
      ]),
      Wrap(spacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
        IconButton(tooltip: 'Up', onPressed: () => setState(() => it.y = (it.y - 0.01).clamp(0, 1)), icon: const Icon(Icons.arrow_upward)),
        IconButton(tooltip: 'Down', onPressed: () => setState(() => it.y = (it.y + 0.01).clamp(0, 1)), icon: const Icon(Icons.arrow_downward)),
        IconButton(tooltip: 'Left', onPressed: () => setState(() => it.x = (it.x - 0.01).clamp(0, 1)), icon: const Icon(Icons.arrow_back)),
        IconButton(tooltip: 'Right', onPressed: () => setState(() => it.x = (it.x + 0.01).clamp(0, 1)), icon: const Icon(Icons.arrow_forward)),
        TextButton(onPressed: () => setState(() => it.x = 0.5), child: const Text('Center')),
        FilterChip(label: const Text('Show'), selected: it.visible, onSelected: (v) => setState(() => it.visible = v)),
      ]),
      if (sel != 3) _colors(sel == 2 ? 'Button text' : 'Text colour', it.color, (c) => it.color = c),
    ]);
  }

  Widget _colors(String label, int value, ValueChanged<int> onPick) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label),
          const SizedBox(height: 4),
          Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
            ...swatches.map((c) => GestureDetector(
                  onTap: () => setState(() => onPick(c)),
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: Color(c),
                      shape: BoxShape.circle,
                      border: Border.all(
                          color: (value & 0xFFFFFF) == (c & 0xFFFFFF) ? brandOrange : Colors.white24,
                          width: (value & 0xFFFFFF) == (c & 0xFFFFFF) ? 3 : 1),
                    ),
                  ),
                )),
            SizedBox(
              width: 100,
              child: TextFormField(
                key: ValueKey('$label-$value'),
                initialValue: toHex(value),
                decoration: const InputDecoration(isDense: true, labelText: 'Hex'),
                onFieldSubmitted: (v) {
                  final c = parseHex(v);
                  if (c != null) setState(() => onPick(c));
                },
              ),
            ),
          ]),
        ]),
      );

  Future<String?> _pick(FileType type, {List<String>? ext}) async {
    final r = await FilePicker.pickFiles(type: type, allowedExtensions: ext);
    final path = r.isEmpty ? null : r.first.path;
    if (path == null) return null;
    return EventStore.instance.importAsset(path);
  }

  Future<void> _pickBg() async {
    final saved = await _pick(FileType.image);
    if (saved != null) {
      setState(() {
        s.backgroundImage = saved;
        s.bgMode = 'image';
        s.cameraPreview = false;
      });
    }
  }

  Future<void> _pickVideo() async {
    final saved = await _pick(FileType.video);
    if (saved != null) {
      setState(() {
        s.backgroundVideo = saved;
        s.bgMode = 'video';
        s.cameraPreview = false;
      });
    }
    if (saved != null && Platform.isWindows && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Windows: loop video plays on Android only for now. On Windows use an animated GIF or an image.')));
    }
  }

  Future<void> _pickLogo() async {
    final saved = await _pick(FileType.image);
    if (saved != null) setState(() => s.logoPath = saved);
  }

  Future<void> _pickStart() async {
    final saved = await _pick(FileType.media);
    if (saved != null) setState(() => s.startMedia = saved);
  }

  void _setMode(String m) => setState(() {
        s.bgMode = m;
        s.cameraPreview = m == 'camera';
      });

  Future<void> _fullPreview() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (c) => Scaffold(
          body: Stack(fit: StackFit.expand, children: [
            WelcomeView(s: s, modes: _modes, camera: _cameraStub(), onStart: (_) => Navigator.pop(c)),
            Positioned(
                right: 12,
                top: 12,
                child: SafeArea(
                    child: IconButton.filledTonal(onPressed: () => Navigator.pop(c), icon: const Icon(Icons.close)))),
          ]),
        ),
      ),
    );
  }

  Widget _cameraStub() => Container(
      color: Colors.blueGrey.shade800,
      alignment: Alignment.bottomCenter,
      padding: const EdgeInsets.all(8),
      child: const Text('live camera', style: TextStyle(color: Colors.white38)));

  @override
  Widget build(BuildContext context) {
    final fonts = FontChoices.all;
    final form = ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('Themes (1 tap)', style: TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        SizedBox(
          height: 64,
          child: ListView(scrollDirection: Axis.horizontal, children: [
            for (final t in WelcomeTheme.all)
              GestureDetector(
                onTap: () => setState(() => s.applyTheme(t)),
                child: Container(
                  width: 92,
                  margin: const EdgeInsets.only(right: 8),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: s.background == t.background ? brandOrange : Colors.white24, width: 2),
                    gradient: LinearGradient(colors: [Color(t.background), Color(t.gradientTo == 0 ? t.background : t.gradientTo)]),
                  ),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(t.name, style: TextStyle(color: Color(t.title), fontSize: 11, fontWeight: FontWeight.w700)),
                    Container(margin: const EdgeInsets.only(top: 4), width: 36, height: 10, decoration: BoxDecoration(color: Color(t.accent), borderRadius: BorderRadius.circular(5))),
                  ]),
                ),
              ),
          ]),
        ),
        const SizedBox(height: 12),
        const Text('Background', style: TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        SegmentedButton<String>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: 'color', label: Text('Colour')),
            ButtonSegment(value: 'image', label: Text('Image')),
            ButtonSegment(value: 'video', label: Text('Loop video')),
            ButtonSegment(value: 'camera', label: Text('Live camera')),
          ],
          selected: {s.bgMode},
          onSelectionChanged: (v) {
            final m = v.first;
            if (m == 'image' && s.backgroundImage == null) {
              _pickBg();
            } else if (m == 'video' && s.backgroundVideo == null) {
              _pickVideo();
            } else {
              _setMode(m);
            }
          },
        ),
        Wrap(spacing: 8, children: [
          if (s.bgMode == 'image' || s.bgMode == 'color')
            TextButton.icon(onPressed: _pickBg, icon: const Icon(Icons.image), label: const Text('Choose image / GIF')),
          if (s.bgMode == 'video') TextButton.icon(onPressed: _pickVideo, icon: const Icon(Icons.movie), label: const Text('Choose video')),
        ]),
        if (s.bgMode == 'camera')
          const Text('Live view (R10 or tablet camera) fills the background. Roaming lo kuda idhe chupistundi.',
              style: TextStyle(color: Colors.white60, fontSize: 12)),
        _colors('Background colour', s.background, (c) {
          s.background = c;
          s.gradientTo = 0;
        }),
        const Divider(),
        TextFormField(
          initialValue: s.title,
          decoration: const InputDecoration(labelText: 'Title'),
          onChanged: (v) => setState(() => s.title = v),
        ),
        TextFormField(
          initialValue: s.subtitle,
          decoration: const InputDecoration(labelText: 'Subtitle'),
          onChanged: (v) => setState(() => s.subtitle = v),
        ),
        Row(children: [
          Expanded(
            child: TextFormField(
              initialValue: s.buttonText,
              decoration: const InputDecoration(labelText: 'Photo button text'),
              onChanged: (v) => setState(() => s.buttonText = v),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: TextFormField(
              initialValue: s.gifButtonText,
              decoration: const InputDecoration(labelText: 'GIF button text'),
              onChanged: (v) => setState(() => s.gifButtonText = v),
            ),
          ),
        ]),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          initialValue: fonts.contains(s.fontFamily) ? s.fontFamily : 'Poppins',
          decoration: const InputDecoration(labelText: 'Font'),
          items: fonts.map((f) => DropdownMenuItem(value: f, child: Text(f, style: TextStyle(fontFamily: f)))).toList(),
          onChanged: (v) => setState(() => s.fontFamily = v ?? 'Poppins'),
        ),
        const SizedBox(height: 8),
        Row(children: [
          OutlinedButton.icon(onPressed: _pickLogo, icon: const Icon(Icons.upload), label: Text(s.logoPath == null ? 'Upload logo' : 'Replace logo')),
          if (s.logoPath != null) TextButton(onPressed: () => setState(() => s.logoPath = null), child: const Text('Remove')),
        ]),
        const SizedBox(height: 8),
        _itemControls(),
        _colors('Button colour', s.accent, (c) => s.accent = c),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Last-photos stack (top-left)'),
          subtitle: const Text('Guests tap it to see the event gallery and reprint'),
          value: s.showLastPhotos,
          onChanged: (v) => setState(() => s.showLastPhotos = v),
        ),
        const Divider(),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Start screen (attract loop)'),
          subtitle: const Text('Shown before the welcome screen and after each guest. Image, animated GIF or video (video: Android).'),
          value: s.startScreen,
          onChanged: (v) => setState(() => s.startScreen = v),
        ),
        if (s.startScreen) ...[
          Row(children: [
            OutlinedButton.icon(
                onPressed: _pickStart,
                icon: const Icon(Icons.movie_filter),
                label: Text(s.startMedia == null ? 'Choose start media' : s.startMedia!.split(RegExp(r'[\\/]')).last, overflow: TextOverflow.ellipsis)),
          ]),
          TextFormField(
            initialValue: s.startText,
            decoration: const InputDecoration(labelText: 'Start screen text'),
            onChanged: (v) => setState(() => s.startText = v),
          ),
        ],
        const SizedBox(height: 12),
        OutlinedButton.icon(onPressed: _fullPreview, icon: const Icon(Icons.fullscreen), label: const Text('Preview full screen')),
      ],
    );
    final screen = MediaQuery.of(context).size;
    final preview = AspectRatio(
      aspectRatio: screen.width / screen.height,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: WelcomeView(
          s: s,
          modes: _modes,
          camera: _cameraStub(),
          selected: sel,
          onSelect: (i) => setState(() => sel = i),
          onMove: (i, d) => setState(() {
            final it = _items[i];
            it.x = (it.x + d.dx).clamp(0.0, 1.0);
            it.y = (it.y + d.dy).clamp(0.0, 1.0);
          }),
        ),
      ),
    );
    return Scaffold(
      appBar: AppBar(title: const Text('Welcome screen')),
      body: LayoutBuilder(builder: (context, c) {
        if (c.maxWidth > 900) {
          return Row(children: [
            Expanded(child: Padding(padding: const EdgeInsets.all(16), child: Center(child: preview))),
            SizedBox(width: 440, child: form),
          ]);
        }
        return Column(children: [
          SizedBox(height: c.maxHeight * 0.42, child: Padding(padding: const EdgeInsets.all(8), child: Center(child: preview))),
          Expanded(child: form),
        ]);
      }),
    );
  }
}
