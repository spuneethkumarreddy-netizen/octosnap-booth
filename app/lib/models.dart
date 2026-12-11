import 'dart:math' as math;
import 'dart:ui' show Color;

/// Paper sizes in inches (width x height as printed).
class PaperSize {
  final String name;
  final double w;
  final double h;
  const PaperSize(this.name, this.w, this.h);

  static const presets = <PaperSize>[
    PaperSize('4x6', 4, 6),
    PaperSize('6x4', 6, 4),
    PaperSize('2x6', 2, 6),
    PaperSize('4x4', 4, 4),
    PaperSize('4x8', 4, 8),
    PaperSize('5x7', 5, 7),
    PaperSize('7x5', 7, 5),
    PaperSize('6x6', 6, 6),
    PaperSize('6x8', 6, 8),
    PaperSize('6x9', 6, 9),
    PaperSize('A6', 4.13, 5.83),
    PaperSize('A5', 5.83, 8.27),
    PaperSize('A4', 8.27, 11.69),
  ];

  bool get landscape => w > h;

  Map<String, dynamic> toJson() => {'name': name, 'w': w, 'h': h};
  factory PaperSize.fromJson(Map<String, dynamic> j) =>
      PaperSize(j['name'] as String, (j['w'] as num).toDouble(), (j['h'] as num).toDouble());
}

enum ElementType { photo, text, image, qr }

/// A layout element. Position and size are in inches from the top-left of the sheet.
class LayoutElement {
  ElementType type;
  double x, y, w, h, rotation; // rotation in degrees
  int photoNumber; // photo boxes: which shot fills this box (1-based)
  String text; // text: supports {event}, {date}, {venue}. QR: '' = this guest's photo link, else fixed text/URL
  double fontSize; // points
  int color; // ARGB (text colour, QR dark colour)
  String? imagePath; // image/logo elements
  String fontFamily; // 'Poppins' or a font name (system / uploaded)
  bool bold;
  bool shadow; // drop shadow behind text
  int shadowColor;
  String align; // left | center | right (text)

  LayoutElement({
    required this.type,
    this.x = 0.5,
    this.y = 0.5,
    this.w = 2,
    this.h = 2,
    this.rotation = 0,
    this.photoNumber = 1,
    this.text = 'Text',
    this.fontSize = 24,
    this.color = 0xFF1F1F24,
    this.imagePath,
    this.fontFamily = 'Poppins',
    this.bold = true,
    this.shadow = false,
    this.shadowColor = 0x99000000,
    this.align = 'center',
  });

  LayoutElement copy() => LayoutElement.fromJson(toJson());

  /// Centre this element on the sheet (both directions).
  void centreOn(PaperSize p, {bool horizontal = true, bool vertical = true}) {
    if (horizontal) x = _r((p.w - w) / 2);
    if (vertical) y = _r((p.h - h) / 2);
  }

  /// Largest size with the same aspect ratio that fits the sheet inside [marginIn], centred.
  void fitTo(PaperSize p, {double marginIn = 0}) {
    final aw = p.w - 2 * marginIn, ah = p.h - 2 * marginIn;
    if (aw <= 0 || ah <= 0 || w <= 0 || h <= 0) return;
    final s = math.min(aw / w, ah / h);
    w = _r(w * s);
    h = _r(h * s);
    centreOn(p);
  }

  /// Fill the whole sheet (full bleed).
  void fillPage(PaperSize p) {
    x = 0;
    y = 0;
    w = p.w;
    h = p.h;
  }

  static double _r(double v) => (v * 1000).roundToDouble() / 1000;

  Map<String, dynamic> toJson() => {
        'type': type.name,
        'x': x,
        'y': y,
        'w': w,
        'h': h,
        'rotation': rotation,
        'photoNumber': photoNumber,
        'text': text,
        'fontSize': fontSize,
        'color': color,
        'imagePath': imagePath,
        'fontFamily': fontFamily,
        'bold': bold,
        'shadow': shadow,
        'shadowColor': shadowColor,
        'align': align,
      };

  factory LayoutElement.fromJson(Map<String, dynamic> j) => LayoutElement(
        type: ElementType.values.asNameMap()[j['type'] as String? ?? 'photo'] ?? ElementType.photo,
        x: (j['x'] as num? ?? 0).toDouble(),
        y: (j['y'] as num? ?? 0).toDouble(),
        w: (j['w'] as num? ?? 1).toDouble(),
        h: (j['h'] as num? ?? 1).toDouble(),
        rotation: (j['rotation'] as num? ?? 0).toDouble(),
        photoNumber: (j['photoNumber'] as num? ?? 1).toInt(),
        text: j['text'] as String? ?? '',
        fontSize: (j['fontSize'] as num? ?? 24).toDouble(),
        color: (j['color'] as num? ?? 0xFF1F1F24).toInt(),
        imagePath: j['imagePath'] as String?,
        fontFamily: j['fontFamily'] as String? ?? 'Poppins',
        bold: j['bold'] as bool? ?? true,
        shadow: j['shadow'] as bool? ?? false,
        shadowColor: (j['shadowColor'] as num? ?? 0x99000000).toInt(),
        align: j['align'] as String? ?? 'center',
      );
}

/// A ready-made layout the operator can start from.
class LayoutPreset {
  final String id;
  final String label;
  final String sub;
  final PhotoLayout Function() build;
  const LayoutPreset(this.id, this.label, this.sub, this.build);
}

class PhotoLayout {
  String name;
  PaperSize paper;
  int background; // ARGB
  String? backgroundImage; // drawn under everything (cover)
  String? templatePath; // full-sheet PNG drawn ON TOP of photos (transparent windows)
  List<LayoutElement> elements;
  /// Photos are drawn this many mm larger than each photo box on every side (bleed for a magnet cutter).
  double bleedMm;
  /// Crop marks at every photo box's trim corners (always printed for this template).
  bool cropMarks;
  /// Pair mode: two guests share one sheet. The first shot waits; the next shot fills the
  /// second photo box and the sheet prints. Only for 1-shot templates with 2+ photo boxes.
  bool pairMode;

  PhotoLayout({
    this.name = 'Template',
    required this.paper,
    this.background = 0xFFFFFFFF,
    this.backgroundImage,
    this.templatePath,
    List<LayoutElement>? elements,
    this.bleedMm = 0,
    this.cropMarks = false,
    this.pairMode = false,
  }) : elements = elements ?? [];

  List<LayoutElement> get photoBoxes => elements.where((e) => e.type == ElementType.photo).toList();

  /// True when pair mode applies to this template.
  bool get pairActive => pairMode && shotCount == 1 && photoBoxes.length >= 2;

  /// Copy for a pair-mode sheet: photo boxes in reading order alternate shot 1 / shot 2.
  PhotoLayout pairLayout() {
    final c = copy()..pairMode = false;
    final boxes = c.photoBoxes
      ..sort((a, b) => (a.y - b.y).abs() > 0.05 ? a.y.compareTo(b.y) : a.x.compareTo(b.x));
    for (var i = 0; i < boxes.length; i++) {
      boxes[i].photoNumber = i < boxes.length / 2 ? 1 : 2;
    }
    return c;
  }

  /// Width/height of the first photo box filled by shot [n] (1-based), or null.
  double? boxAspectForShot(int n) {
    for (final e in elements) {
      if (e.type == ElementType.photo && e.photoNumber == n && e.h > 0) {
        final turned = (e.rotation.abs() % 180 - 90).abs() < 1;
        return turned ? e.h / e.w : e.w / e.h;
      }
    }
    return null;
  }

  /// Number of shots the booth must take = highest photo number used.
  int get shotCount {
    var n = 0;
    for (final e in elements) {
      if (e.type == ElementType.photo && e.photoNumber > n) n = e.photoNumber;
    }
    return n == 0 ? 1 : n;
  }

  /// Centre all photo boxes together as one group (keeps the gaps between them).
  void centrePhotoGroup() {
    final b = photoBoxes;
    if (b.isEmpty) return;
    final l = b.map((e) => e.x).reduce(math.min), t = b.map((e) => e.y).reduce(math.min);
    final r = b.map((e) => e.x + e.w).reduce(math.max), bt = b.map((e) => e.y + e.h).reduce(math.max);
    final dx = (paper.w - (r - l)) / 2 - l, dy = (paper.h - (bt - t)) / 2 - t;
    for (final e in b) {
      e.x = LayoutElement._r(e.x + dx);
      e.y = LayoutElement._r(e.y + dy);
    }
  }

  /// Even space: boxes in one row (or one column) get equal gaps, including the sheet edges.
  void evenSpace(List<LayoutElement> boxes) {
    if (boxes.length < 2) {
      for (final e in boxes) {
        e.centreOn(paper);
      }
      return;
    }
    final xs = boxes.map((e) => e.x + e.w / 2).toList(), ys = boxes.map((e) => e.y + e.h / 2).toList();
    final spreadX = xs.reduce(math.max) - xs.reduce(math.min);
    final spreadY = ys.reduce(math.max) - ys.reduce(math.min);
    final row = spreadX >= spreadY;
    final sorted = [...boxes]..sort((a, b) => row ? a.x.compareTo(b.x) : a.y.compareTo(b.y));
    final total = sorted.fold<double>(0, (s, e) => s + (row ? e.w : e.h));
    final gap = ((row ? paper.w : paper.h) - total) / (sorted.length + 1);
    var pos = gap;
    for (final e in sorted) {
      if (row) {
        e.x = LayoutElement._r(pos);
        e.y = LayoutElement._r((paper.h - e.h) / 2);
        pos += e.w + gap;
      } else {
        e.y = LayoutElement._r(pos);
        e.x = LayoutElement._r((paper.w - e.w) / 2);
        pos += e.h + gap;
      }
    }
  }

  PhotoLayout copy() => PhotoLayout.fromJson(toJson());

  Map<String, dynamic> toJson() => {
        'name': name,
        'paper': paper.toJson(),
        'background': background,
        'backgroundImage': backgroundImage,
        'templatePath': templatePath,
        'elements': elements.map((e) => e.toJson()).toList(),
        'bleedMm': bleedMm,
        'cropMarks': cropMarks,
        'pairMode': pairMode,
      };

  factory PhotoLayout.fromJson(Map<String, dynamic> j) => PhotoLayout(
        name: j['name'] as String? ?? 'Template',
        paper: PaperSize.fromJson(j['paper'] as Map<String, dynamic>),
        background: (j['background'] as num? ?? 0xFFFFFFFF).toInt(),
        backgroundImage: j['backgroundImage'] as String?,
        templatePath: j['templatePath'] as String?,
        elements: (j['elements'] as List? ?? [])
            .map((e) => LayoutElement.fromJson(e as Map<String, dynamic>))
            .toList(),
        bleedMm: (j['bleedMm'] as num? ?? 0).toDouble(),
        cropMarks: j['cropMarks'] as bool? ?? false,
        pairMode: j['pairMode'] as bool? ?? false,
      );

  static const presets = <LayoutPreset>[
    LayoutPreset('magnets2', 'Magnets 2x (2.5x3.5 in) on 6x4', '1 shot = 2 magnets, crop marks', PhotoLayout.twoMagnets),
    LayoutPreset('single46', '4x6 single photo', 'portrait, caption', PhotoLayout.singlePhoto),
    LayoutPreset('single64', '6x4 single photo', 'landscape, caption', PhotoLayout.single6x4),
    LayoutPreset('strip', '2x6 strip (3 photos)', 'prints 2 per 4x6 with "2x6 cut"', PhotoLayout.strip3),
    LayoutPreset('grid4', '4x6 grid (4 photos)', '2 x 2 photos', PhotoLayout.grid4),
    LayoutPreset('five7', '5x7 single photo', 'portrait', PhotoLayout.fiveBySeven),
    LayoutPreset('six6', '6x6 square (4 photos)', '2 x 2 photos', PhotoLayout.sixBySix),
    LayoutPreset('magnets6', '6 magnets (2x2) on 4x6', '1 shot repeated', PhotoLayout.sixMagnets),
  ];

  static PhotoLayout? preset(String id) {
    for (final p in presets) {
      if (p.id == id) return p.build()..name = p.label;
    }
    return null;
  }

  /// Two 2.5 x 3.5 in portrait magnets side by side on 6x4 landscape, centred,
  /// 1.5 mm bleed + crop marks at the trim (for a 2.5x3.5 magnet cutter).
  /// Default: one shot fills both boxes (1 shot = 2 magnets).
  static PhotoLayout twoMagnets() {
    const w = 2.5, h = 3.5, gap = 0.4;
    const x0 = (6 - (2 * w + gap)) / 2; // 0.3 in
    const y0 = (4 - h) / 2; // 0.25 in
    return PhotoLayout(
      name: 'Magnets 2x (2.5x3.5) on 6x4',
      paper: PaperSize.presets[1],
      bleedMm: 1.5,
      cropMarks: true,
      elements: [
        LayoutElement(type: ElementType.photo, x: x0, y: y0, w: w, h: h, photoNumber: 1),
        LayoutElement(type: ElementType.photo, x: x0 + w + gap, y: y0, w: w, h: h, photoNumber: 1),
      ],
    );
  }

  /// Six 2x2 magnets of ONE shot on a 4x6 sheet.
  static PhotoLayout sixMagnets() => PhotoLayout(
        paper: PaperSize.presets.first,
        elements: [
          for (var r = 0; r < 3; r++)
            for (var c = 0; c < 2; c++)
              LayoutElement(type: ElementType.photo, x: c * 2.0, y: r * 2.0, w: 2, h: 2, photoNumber: 1),
        ],
      );

  /// Classic 4x6 single photo with a caption strip.
  static PhotoLayout singlePhoto() => PhotoLayout(
        paper: PaperSize.presets.first,
        elements: [
          LayoutElement(type: ElementType.photo, x: 0.2, y: 0.2, w: 3.6, h: 4.8, photoNumber: 1),
          LayoutElement(type: ElementType.text, x: 0.2, y: 5.15, w: 3.6, h: 0.6, text: '{event}', fontSize: 22),
        ],
      );

  /// 6x4 landscape single photo with a caption.
  static PhotoLayout single6x4() => PhotoLayout(
        paper: PaperSize.presets[1],
        elements: [
          LayoutElement(type: ElementType.photo, x: 0.2, y: 0.2, w: 5.6, h: 3.0, photoNumber: 1),
          LayoutElement(type: ElementType.text, x: 0.2, y: 3.3, w: 5.6, h: 0.55, text: '{event} · {date}', fontSize: 20),
        ],
      );

  /// Classic 2x6 strip with 3 shots.
  static PhotoLayout strip3() => PhotoLayout(
        paper: PaperSize.presets[2],
        elements: [
          for (var i = 0; i < 3; i++)
            LayoutElement(type: ElementType.photo, x: 0.1, y: 0.1 + i * 1.75, w: 1.8, h: 1.65, photoNumber: i + 1),
          LayoutElement(type: ElementType.text, x: 0.1, y: 5.4, w: 1.8, h: 0.5, text: '{event}', fontSize: 14),
        ],
      );

  /// 4x6 portrait, 4 photos in a 2 x 2 grid + caption.
  static PhotoLayout grid4() => PhotoLayout(
        paper: PaperSize.presets.first,
        elements: [
          for (var r = 0; r < 2; r++)
            for (var c = 0; c < 2; c++)
              LayoutElement(
                  type: ElementType.photo, x: 0.15 + c * 1.9, y: 0.15 + r * 2.6, w: 1.8, h: 2.5, photoNumber: r * 2 + c + 1),
          LayoutElement(type: ElementType.text, x: 0.15, y: 5.4, w: 3.7, h: 0.5, text: '{event}', fontSize: 18),
        ],
      );

  static PhotoLayout fiveBySeven() => PhotoLayout(
        paper: PaperSize.presets[5],
        elements: [
          LayoutElement(type: ElementType.photo, x: 0.25, y: 0.25, w: 4.5, h: 5.8, photoNumber: 1),
          LayoutElement(type: ElementType.text, x: 0.25, y: 6.25, w: 4.5, h: 0.55, text: '{event}', fontSize: 24),
        ],
      );

  static PhotoLayout sixBySix() => PhotoLayout(
        paper: PaperSize.presets[7],
        elements: [
          for (var r = 0; r < 2; r++)
            for (var c = 0; c < 2; c++)
              LayoutElement(
                  type: ElementType.photo, x: 0.2 + c * 2.9, y: 0.2 + r * 2.9, w: 2.7, h: 2.7, photoNumber: r * 2 + c + 1),
        ],
      );
}

/// Position (centre, 0..1 of screen), size and colour of one welcome-screen item.
class WelcomeItem {
  double x, y, scale;
  int color;
  bool visible;
  WelcomeItem({this.x = 0.5, this.y = 0.5, this.scale = 1, this.color = 0xFFFFFFFF, this.visible = true});
  Map<String, dynamic> toJson() => {'x': x, 'y': y, 'scale': scale, 'color': color, 'visible': visible};
  factory WelcomeItem.fromJson(Map<String, dynamic>? j, WelcomeItem d) => j == null
      ? d
      : WelcomeItem(
          x: (j['x'] as num?)?.toDouble() ?? d.x,
          y: (j['y'] as num?)?.toDouble() ?? d.y,
          scale: (j['scale'] as num?)?.toDouble() ?? d.scale,
          color: (j['color'] as num?)?.toInt() ?? d.color,
          visible: j['visible'] as bool? ?? d.visible,
        );
}

/// Ready welcome-screen themes (one tap).
class WelcomeTheme {
  final String name;
  final int background;
  final int accent;
  final int title;
  final int subtitle;
  final int gradientTo; // 0 = plain colour
  const WelcomeTheme(this.name, this.background, this.accent, this.title, this.subtitle, [this.gradientTo = 0]);

  static const all = <WelcomeTheme>[
    WelcomeTheme('OctoSnap', 0xFF1F1F24, 0xFFF47B20, 0xFFFFFFFF, 0xDDFFFFFF),
    WelcomeTheme('Wedding gold', 0xFF3B0A1A, 0xFFD4A017, 0xFFFFF3D6, 0xDDF7E7C1, 0xFF7A1E3A),
    WelcomeTheme('Blush', 0xFFF8D7DA, 0xFFB5179E, 0xFF5A1032, 0xDD5A1032, 0xFFFDF0F2),
    WelcomeTheme('Royal blue', 0xFF0F1C4D, 0xFF4FC3F7, 0xFFFFFFFF, 0xDDE3F2FD, 0xFF283593),
    WelcomeTheme('Emerald', 0xFF0B3D2E, 0xFFFFC857, 0xFFFFFFFF, 0xDDE8F5E9, 0xFF1B7A5A),
    WelcomeTheme('Party', 0xFF2B0B3F, 0xFFFF4FA3, 0xFFFFFFFF, 0xDDFFE0F0, 0xFF5B2C83),
    WelcomeTheme('Clean white', 0xFFFFFFFF, 0xFF1F1F24, 0xFF1F1F24, 0xDD444444),
    WelcomeTheme('Black', 0xFF000000, 0xFFFFFFFF, 0xFFFFFFFF, 0xDDDDDDDD),
  ];
}

class WelcomeSettings {
  WelcomeItem titleItem;
  WelcomeItem subtitleItem;
  WelcomeItem buttonItem;
  WelcomeItem logoItem;
  /// Live camera behind the welcome text (bgMode 'camera').
  bool cameraPreview;
  String title;
  String subtitle;
  String buttonText; // Photo button
  String gifButtonText; // GIF / Boomerang button
  int background;
  int gradientTo; // 0 = plain background colour
  int accent;
  String? backgroundImage;
  String? backgroundVideo; // loop video (Android); animated GIF works everywhere as image
  String bgMode; // color | image | video | camera
  String? logoPath;
  String fontFamily;
  bool showLastPhotos; // last-photos stack, top-left
  // Start screen (attract loop) shown before the welcome screen
  bool startScreen;
  String? startMedia; // image / animated GIF / MP4
  String startText;

  WelcomeSettings({
    this.title = 'Welcome!',
    this.subtitle = 'Tap to make your fridge magnet',
    this.buttonText = '📷  Photo',
    this.gifButtonText = 'GIF',
    this.background = 0xFF1F1F24,
    this.gradientTo = 0,
    this.accent = 0xFFF47B20,
    this.backgroundImage,
    this.backgroundVideo,
    String? bgMode,
    this.logoPath,
    this.fontFamily = 'Poppins',
    this.showLastPhotos = true,
    this.startScreen = false,
    this.startMedia,
    this.startText = 'Tap to start',
    WelcomeItem? titleItem,
    WelcomeItem? subtitleItem,
    WelcomeItem? buttonItem,
    WelcomeItem? logoItem,
    this.cameraPreview = true,
  })  : bgMode = bgMode ?? (cameraPreview ? 'camera' : (backgroundImage != null ? 'image' : 'color')),
        titleItem = titleItem ?? WelcomeItem(y: 0.40),
        subtitleItem = subtitleItem ?? WelcomeItem(y: 0.50, color: 0xDDFFFFFF),
        buttonItem = buttonItem ?? WelcomeItem(y: 0.68),
        logoItem = logoItem ?? WelcomeItem(y: 0.18, scale: 1, visible: true);

  void applyTheme(WelcomeTheme t) {
    background = t.background;
    gradientTo = t.gradientTo;
    accent = t.accent;
    titleItem.color = t.title;
    subtitleItem.color = t.subtitle;
    buttonItem.color = (Color(t.accent).computeLuminance() > 0.6) ? 0xFF1F1F24 : 0xFFFFFFFF;
    if (bgMode == 'image' && backgroundImage == null) bgMode = 'color';
  }

  Map<String, dynamic> toJson() => {
        'titleItem': titleItem.toJson(),
        'subtitleItem': subtitleItem.toJson(),
        'buttonItem': buttonItem.toJson(),
        'logoItem': logoItem.toJson(),
        'cameraPreview': cameraPreview,
        'title': title,
        'subtitle': subtitle,
        'buttonText': buttonText,
        'gifButtonText': gifButtonText,
        'background': background,
        'gradientTo': gradientTo,
        'accent': accent,
        'backgroundImage': backgroundImage,
        'backgroundVideo': backgroundVideo,
        'bgMode': bgMode,
        'logoPath': logoPath,
        'fontFamily': fontFamily,
        'showLastPhotos': showLastPhotos,
        'startScreen': startScreen,
        'startMedia': startMedia,
        'startText': startText,
      };

  factory WelcomeSettings.fromJson(Map<String, dynamic> j) => WelcomeSettings(
        title: j['title'] as String? ?? 'Welcome!',
        subtitle: j['subtitle'] as String? ?? '',
        buttonText: j['buttonText'] as String? ?? '📷  Photo',
        gifButtonText: j['gifButtonText'] as String? ?? 'GIF',
        background: (j['background'] as num? ?? 0xFF1F1F24).toInt(),
        gradientTo: (j['gradientTo'] as num? ?? 0).toInt(),
        accent: (j['accent'] as num? ?? 0xFFF47B20).toInt(),
        backgroundImage: j['backgroundImage'] as String?,
        backgroundVideo: j['backgroundVideo'] as String?,
        bgMode: j['bgMode'] as String?,
        logoPath: j['logoPath'] as String?,
        fontFamily: j['fontFamily'] as String? ?? 'Poppins',
        showLastPhotos: j['showLastPhotos'] as bool? ?? true,
        startScreen: j['startScreen'] as bool? ?? false,
        startMedia: j['startMedia'] as String?,
        startText: j['startText'] as String? ?? 'Tap to start',
        titleItem: WelcomeItem.fromJson(j['titleItem'] as Map<String, dynamic>?, WelcomeItem(y: 0.40)),
        subtitleItem: WelcomeItem.fromJson(j['subtitleItem'] as Map<String, dynamic>?, WelcomeItem(y: 0.50, color: 0xDDFFFFFF)),
        buttonItem: WelcomeItem.fromJson(j['buttonItem'] as Map<String, dynamic>?, WelcomeItem(y: 0.68)),
        logoItem: WelcomeItem.fromJson(j['logoItem'] as Map<String, dynamic>?, WelcomeItem(y: 0.18)),
        cameraPreview: j['cameraPreview'] as bool? ?? true,
      );
}

class CaptureSettings {
  int firstCountdown; // seconds before the first shot
  int countdown; // seconds before each next shot
  double displaySeconds; // review: how long each shot is shown after capture
  double delayBetween; // pause between shots
  bool allowRetake; // Retake / OK on each shot
  int finalDisplaySeconds; // result (sharing) screen timeout
  bool showCropGuide; // crop live view to the photo box (darken the rest)
  bool sounds; // countdown ticks + shutter click
  String exitPin; // operator / lock PIN ('' = no PIN)
  bool roaming; // Roaming photographer: no countdown, R10 shutter / tap / clicker = photo
  bool autoAccept; // roaming: skip review, go straight to compose + print
  double roamDebounceSec; // roaming: after a camera photo, ignore extra camera photos (burst / RAW+JPG) for N s
  bool countdownRing; // 3-2-1 ring animation
  bool flashWhite; // white flash on capture
  String thumbStrip; // bottom | top | left | right | hidden
  bool resultRetake; // Retake button on the result screen
  // Modes on the welcome screen
  bool photoMode;
  bool gifMode;
  int gifFrames;
  int gifDelayMs; // playback delay between frames
  int gifCaptureGapMs; // time between captured frames
  bool gifPingPong; // forward + backward (boomerang)
  String? gifOverlayPath; // PNG drawn over every frame (separate from the print template)
  String gifShape; // 3:2 | 1:1 | 16:9 | 2:3
  int gifWidth; // output width px
  // Disclaimer / consent
  bool disclaimer;
  String disclaimerTitle;
  String disclaimerText;
  String disclaimerAgree;
  String disclaimerCancel;

  CaptureSettings({
    this.roaming = false,
    this.autoAccept = true,
    this.showCropGuide = true,
    this.sounds = true,
    this.exitPin = '',
    this.firstCountdown = 5,
    this.countdown = 3,
    this.displaySeconds = 2,
    this.delayBetween = 1,
    this.allowRetake = true,
    this.finalDisplaySeconds = 30,
    this.roamDebounceSec = 2,
    this.countdownRing = true,
    this.flashWhite = true,
    this.thumbStrip = 'bottom',
    this.resultRetake = true,
    this.photoMode = true,
    this.gifMode = false,
    this.gifFrames = 4,
    this.gifDelayMs = 300,
    this.gifCaptureGapMs = 500,
    this.gifPingPong = true,
    this.gifOverlayPath,
    this.gifShape = '1:1',
    this.gifWidth = 720,
    this.disclaimer = false,
    this.disclaimerTitle = 'Before we click…',
    this.disclaimerText = 'Your photo will be printed and shown on a QR link for this event.',
    this.disclaimerAgree = "OK, let's go!",
    this.disclaimerCancel = 'No thanks',
  });

  Map<String, dynamic> toJson() => {
        'firstCountdown': firstCountdown,
        'countdown': countdown,
        'displaySeconds': displaySeconds,
        'delayBetween': delayBetween,
        'allowRetake': allowRetake,
        'finalDisplaySeconds': finalDisplaySeconds,
        'showCropGuide': showCropGuide,
        'sounds': sounds,
        'exitPin': exitPin,
        'roaming': roaming,
        'autoAccept': autoAccept,
        'roamDebounceSec': roamDebounceSec,
        'countdownRing': countdownRing,
        'flashWhite': flashWhite,
        'thumbStrip': thumbStrip,
        'resultRetake': resultRetake,
        'photoMode': photoMode,
        'gifMode': gifMode,
        'gifFrames': gifFrames,
        'gifDelayMs': gifDelayMs,
        'gifCaptureGapMs': gifCaptureGapMs,
        'gifPingPong': gifPingPong,
        'gifOverlayPath': gifOverlayPath,
        'gifShape': gifShape,
        'gifWidth': gifWidth,
        'disclaimer': disclaimer,
        'disclaimerTitle': disclaimerTitle,
        'disclaimerText': disclaimerText,
        'disclaimerAgree': disclaimerAgree,
        'disclaimerCancel': disclaimerCancel,
      };

  factory CaptureSettings.fromJson(Map<String, dynamic> j) => CaptureSettings(
        firstCountdown: (j['firstCountdown'] as num? ?? 5).toInt(),
        countdown: (j['countdown'] as num? ?? 3).toInt(),
        displaySeconds: (j['displaySeconds'] as num? ?? 2).toDouble(),
        delayBetween: (j['delayBetween'] as num? ?? 1).toDouble(),
        allowRetake: j['allowRetake'] as bool? ?? true,
        finalDisplaySeconds: (j['finalDisplaySeconds'] as num? ?? 30).toInt(),
        showCropGuide: j['showCropGuide'] as bool? ?? true,
        sounds: j['sounds'] as bool? ?? true,
        exitPin: j['exitPin'] as String? ?? '',
        roaming: j['roaming'] as bool? ?? false,
        autoAccept: j['autoAccept'] as bool? ?? true,
        roamDebounceSec: (j['roamDebounceSec'] as num? ?? 2).toDouble(),
        countdownRing: j['countdownRing'] as bool? ?? true,
        flashWhite: j['flashWhite'] as bool? ?? true,
        thumbStrip: j['thumbStrip'] as String? ?? 'bottom',
        resultRetake: j['resultRetake'] as bool? ?? true,
        photoMode: j['photoMode'] as bool? ?? true,
        gifMode: j['gifMode'] as bool? ?? false,
        gifFrames: (j['gifFrames'] as num? ?? 4).toInt(),
        gifDelayMs: (j['gifDelayMs'] as num? ?? 300).toInt(),
        gifCaptureGapMs: (j['gifCaptureGapMs'] as num? ?? 500).toInt(),
        gifPingPong: j['gifPingPong'] as bool? ?? true,
        gifOverlayPath: j['gifOverlayPath'] as String?,
        gifShape: j['gifShape'] as String? ?? '1:1',
        gifWidth: (j['gifWidth'] as num? ?? 720).toInt(),
        disclaimer: j['disclaimer'] as bool? ?? false,
        disclaimerTitle: j['disclaimerTitle'] as String? ?? 'Before we click…',
        disclaimerText: j['disclaimerText'] as String? ?? '',
        disclaimerAgree: j['disclaimerAgree'] as String? ?? "OK, let's go!",
        disclaimerCancel: j['disclaimerCancel'] as String? ?? 'No thanks',
      );

  /// GIF frame aspect (width / height).
  double get gifAspect => switch (gifShape) { '3:2' => 3 / 2, '16:9' => 16 / 9, '2:3' => 2 / 3, _ => 1.0 };
}

enum CameraSource { builtIn, usbDslr }

class CameraSettings {
  CameraSource source;
  String? cameraName; // built-in camera id/name chosen by the operator
  bool mirrorPreview;
  bool mirrorPhoto; // final output mirror
  int quarterTurns; // rotate preview/photo by 90° steps
  bool showLiveView; // live view during the countdown
  CameraSettings({
    this.source = CameraSource.builtIn,
    this.cameraName,
    this.mirrorPreview = true,
    this.mirrorPhoto = false,
    this.quarterTurns = 0,
    this.showLiveView = true,
  });
  Map<String, dynamic> toJson() => {
        'source': source.name,
        'cameraName': cameraName,
        'mirrorPreview': mirrorPreview,
        'mirrorPhoto': mirrorPhoto,
        'quarterTurns': quarterTurns,
        'showLiveView': showLiveView,
      };
  factory CameraSettings.fromJson(Map<String, dynamic> j) => CameraSettings(
        source: CameraSource.values.asNameMap()[j['source'] as String? ?? 'builtIn'] ?? CameraSource.builtIn,
        cameraName: j['cameraName'] as String?,
        mirrorPreview: j['mirrorPreview'] as bool? ?? true,
        mirrorPhoto: j['mirrorPhoto'] as bool? ?? false,
        quarterTurns: (j['quarterTurns'] as num? ?? 0).toInt(),
        showLiveView: j['showLiveView'] as bool? ?? true,
      );
}

class PrintSettings {
  bool autoPrint;
  int copies; // copies for auto print
  String? printerUrl; // desktop direct printing (main printer)
  String? printerName;
  String? printer2Url; // secondary printer
  String? printer2Name;
  String printer2Use; // off | fallback | alternate
  bool twoPerPage; // 2x6 cut: two 2x6 strips side by side on one 4x6
  bool cutMarks; // edge ticks at every photo-box edge, for cutting magnets
  double offsetXmm; // alignment: + moves the print right
  double offsetYmm; // alignment: + moves the print down
  double scalePct; // alignment: 100 = exact size
  bool usePrinterSettings; // Windows PDF path: use the printer driver's own defaults (paper / borderless)
  String winMethod; // Windows: image (driver paper, filled like OctoSnap Live 1.6.2) | pdf (old Build 10 path)
  bool showPrintButton; // Print button on the result screen
  bool askCopies; // "How many copies?" popup
  String textPrint;
  String textPrinting;
  String textCopies;
  bool limitsOn;
  int eventLimit; // prints allowed for the whole event
  int eventPrinted; // prints made so far (counts against eventLimit)
  int sessionLimit; // prints per guest session (incl. reprints)
  PrintSettings({
    this.autoPrint = false,
    this.copies = 1,
    this.printerUrl,
    this.printerName,
    this.printer2Url,
    this.printer2Name,
    this.printer2Use = 'off',
    this.twoPerPage = false,
    this.cutMarks = false,
    this.offsetXmm = 0,
    this.offsetYmm = 0,
    this.scalePct = 100,
    this.usePrinterSettings = true,
    this.winMethod = 'image',
    this.showPrintButton = true,
    this.askCopies = true,
    this.textPrint = 'Print',
    this.textPrinting = 'Printing…',
    this.textCopies = 'How many copies?',
    this.limitsOn = false,
    this.eventLimit = 300,
    this.eventPrinted = 0,
    this.sessionLimit = 3,
  });

  int get eventLeft => math.max(0, eventLimit - eventPrinted);

  Map<String, dynamic> toJson() => {
        'usePrinterSettings': usePrinterSettings,
        'autoPrint': autoPrint,
        'copies': copies,
        'printerUrl': printerUrl,
        'printerName': printerName,
        'printer2Url': printer2Url,
        'printer2Name': printer2Name,
        'printer2Use': printer2Use,
        'twoPerPage': twoPerPage,
        'cutMarks': cutMarks,
        'offsetXmm': offsetXmm,
        'offsetYmm': offsetYmm,
        'scalePct': scalePct,
        'winMethod': winMethod,
        'showPrintButton': showPrintButton,
        'askCopies': askCopies,
        'textPrint': textPrint,
        'textPrinting': textPrinting,
        'textCopies': textCopies,
        'limitsOn': limitsOn,
        'eventLimit': eventLimit,
        'eventPrinted': eventPrinted,
        'sessionLimit': sessionLimit,
      };
  factory PrintSettings.fromJson(Map<String, dynamic> j) => PrintSettings(
        autoPrint: j['autoPrint'] as bool? ?? false,
        copies: (j['copies'] as num? ?? 1).toInt(),
        printerUrl: j['printerUrl'] as String?,
        printerName: j['printerName'] as String?,
        printer2Url: j['printer2Url'] as String?,
        printer2Name: j['printer2Name'] as String?,
        printer2Use: j['printer2Use'] as String? ?? 'off',
        usePrinterSettings: j['usePrinterSettings'] as bool? ?? true,
        twoPerPage: j['twoPerPage'] as bool? ?? false,
        cutMarks: j['cutMarks'] as bool? ?? false,
        offsetXmm: (j['offsetXmm'] as num? ?? 0).toDouble(),
        offsetYmm: (j['offsetYmm'] as num? ?? 0).toDouble(),
        scalePct: (j['scalePct'] as num? ?? 100).toDouble(),
        winMethod: j['winMethod'] as String? ?? 'image',
        showPrintButton: j['showPrintButton'] as bool? ?? true,
        askCopies: j['askCopies'] as bool? ?? true,
        textPrint: j['textPrint'] as String? ?? 'Print',
        textPrinting: j['textPrinting'] as String? ?? 'Printing…',
        textCopies: j['textCopies'] as String? ?? 'How many copies?',
        limitsOn: j['limitsOn'] as bool? ?? false,
        eventLimit: (j['eventLimit'] as num? ?? 300).toInt(),
        eventPrinted: (j['eventPrinted'] as num? ?? 0).toInt(),
        sessionLimit: (j['sessionLimit'] as num? ?? 3).toInt(),
      );
}

class BoothEvent {
  final String id;
  String name;
  DateTime date;
  String venue;
  bool isTemplate; // saved as a template for new events
  bool guestGallery; // LAN event gallery page shows every photo of the event
  WelcomeSettings welcome;
  /// All templates of this event. When there are several, guests choose one after tapping Start.
  List<PhotoLayout> layouts;
  int activeLayout; // the template being edited / used
  CaptureSettings capture;
  CameraSettings camera;
  PrintSettings print;

  BoothEvent({
    required this.id,
    required this.name,
    required this.date,
    this.venue = '',
    this.isTemplate = false,
    this.guestGallery = false,
    WelcomeSettings? welcome,
    PhotoLayout? layout,
    List<PhotoLayout>? layouts,
    this.activeLayout = 0,
    CaptureSettings? capture,
    CameraSettings? camera,
    PrintSettings? print,
  })  : welcome = welcome ?? WelcomeSettings(),
        layouts = (layouts != null && layouts.isNotEmpty) ? layouts : [layout ?? PhotoLayout.sixMagnets()],
        capture = capture ?? CaptureSettings(),
        camera = camera ?? CameraSettings(),
        print = print ?? PrintSettings() {
    activeLayout = activeLayout.clamp(0, this.layouts.length - 1);
  }

  PhotoLayout get layout => layouts[activeLayout.clamp(0, layouts.length - 1)];
  set layout(PhotoLayout l) => layouts[activeLayout.clamp(0, layouts.length - 1)] = l;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'date': date.toIso8601String(),
        'venue': venue,
        'isTemplate': isTemplate,
        'guestGallery': guestGallery,
        'welcome': welcome.toJson(),
        'layouts': layouts.map((l) => l.toJson()).toList(),
        'activeLayout': activeLayout,
        'capture': capture.toJson(),
        'camera': camera.toJson(),
        'print': print.toJson(),
      };

  factory BoothEvent.fromJson(Map<String, dynamic> j) => BoothEvent(
        id: j['id'] as String,
        name: j['name'] as String? ?? 'Event',
        date: DateTime.tryParse(j['date'] as String? ?? '') ?? DateTime.now(),
        venue: j['venue'] as String? ?? '',
        isTemplate: j['isTemplate'] as bool? ?? false,
        guestGallery: j['guestGallery'] as bool? ?? false,
        welcome: WelcomeSettings.fromJson(j['welcome'] as Map<String, dynamic>? ?? {}),
        layout: j['layout'] == null ? null : PhotoLayout.fromJson(j['layout'] as Map<String, dynamic>),
        layouts: (j['layouts'] as List?)?.map((l) => PhotoLayout.fromJson(l as Map<String, dynamic>)).toList(),
        activeLayout: (j['activeLayout'] as num? ?? 0).toInt(),
        capture: CaptureSettings.fromJson(j['capture'] as Map<String, dynamic>? ?? {}),
        camera: CameraSettings.fromJson(j['camera'] as Map<String, dynamic>? ?? {}),
        print: PrintSettings.fromJson(j['print'] as Map<String, dynamic>? ?? {}),
      );
}

/// Device-wide settings (not per event): sharing / QR, lock PIN.
class AppSettings {
  bool cloudOn;
  String cloudUrl;
  String deviceKey; // osk_<id>_<secret> from the OctoSnap Cloud owner page
  bool lanShare; // local web server for QR links on the booth Wi-Fi
  int lanPort;
  String lockPin; // app lock PIN (used when an event has no PIN of its own)
  AppSettings({
    this.cloudOn = false,
    this.cloudUrl = 'https://octosnap-cloud.octosnap.workers.dev',
    this.deviceKey = '',
    this.lanShare = true,
    this.lanPort = 8765,
    this.lockPin = '',
  });
  Map<String, dynamic> toJson() => {
        'cloudOn': cloudOn,
        'cloudUrl': cloudUrl,
        'deviceKey': deviceKey,
        'lanShare': lanShare,
        'lanPort': lanPort,
        'lockPin': lockPin,
      };
  factory AppSettings.fromJson(Map<String, dynamic> j) => AppSettings(
        cloudOn: j['cloudOn'] as bool? ?? false,
        cloudUrl: j['cloudUrl'] as String? ?? 'https://octosnap-cloud.octosnap.workers.dev',
        deviceKey: j['deviceKey'] as String? ?? '',
        lanShare: j['lanShare'] as bool? ?? true,
        lanPort: (j['lanPort'] as num? ?? 8765).toInt(),
        lockPin: j['lockPin'] as String? ?? '',
      );
}

const brandOrange = Color(0xFFF47B20);
const brandCharcoal = Color(0xFF1F1F24);
const appVersion = '1.0.0 (build 11)';
