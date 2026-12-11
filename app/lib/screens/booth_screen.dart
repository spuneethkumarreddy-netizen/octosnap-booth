import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../compositor.dart';
import '../dslr.dart';
import '../gif_maker.dart';
import '../kiosk.dart';
import '../models.dart';
import '../share_service.dart';
import '../storage.dart';
import '../ui_common.dart';
import 'camera_settings_screen.dart';
import 'capture_settings_screen.dart';
import 'gallery_screen.dart';
import 'layouts_screen.dart';
import 'print_setup_screen.dart';
import 'sharing_status_screen.dart';
import 'welcome_editor_screen.dart';

enum _Stage { start, welcome, choose, disclaimer, countdown, review, processing, result }

/// Live guest flow:
/// start (attract) → welcome (Photo / GIF) → [choose design] → [disclaimer] → 3-2-1 ring → review →
/// sheet → result (Scan QR + Print column, 30 s timeout, Retake / Done).
/// Roaming: welcome stays up; R10 shutter / tap / clicker = photo → "Getting photo…" → full-screen result with ✕.
/// Operator: lock button top-right, Esc, Back, or hold the top-left corner 2 s.
class BoothScreen extends StatefulWidget {
  final BoothEvent event;
  const BoothScreen({super.key, required this.event});
  @override
  State<BoothScreen> createState() => _BoothScreenState();
}

class _BoothScreenState extends State<BoothScreen> {
  CameraController? ctl;
  String? cameraError;
  // USB DSLR state
  bool _dslr = false;
  bool _dslrBusy = false; // pause live view while the shutter fires
  Uint8List? _liveFrame;
  String? _dslrName;
  _Stage stage = _Stage.welcome;
  String _mode = 'photo'; // photo | gif
  int countdown = 0;
  int shotIndex = 0;
  int shotTotal = 1;
  bool flash = false;
  Uint8List? reviewShot;
  final List<Uint8List> _taken = []; // slot strip
  Completer<bool>? _reviewChoice; // true = keep
  Completer<bool>? _consent; // disclaimer: true = agree
  bool _alive = true;
  Timer? _exitTimer;
  Timer? _idleTimer;
  Timer? _tick;
  int _resultLeft = 0; // seconds until the result screen closes
  DateTime? _cornerDown;
  bool _suppressTap = false;
  int _session = 0; // bumped to cancel a running session
  final Map<PhotoLayout, Future<Uint8List>> _thumbs = {};
  int _homeLayout = 0; // operator's active template, restored after each guest session
  // result
  BoothSession? _result;
  Uint8List? _resultImage; // sheet PNG or GIF bytes
  bool _printing = false;
  String? _problem; // red banner (camera / print problem)
  List<File> _lastPhotos = [];
  // roaming, camera-shutter trigger, pair mode
  bool _roamBusy = false;
  bool _transfer = false; // "Getting photo…"
  DateTime _lastExternal = DateTime.fromMillisecondsSinceEpoch(0);
  Uint8List? _pendingPair; // pair mode: first shot waiting for its partner
  Uint8List? _externalShot; // photo from the camera's own shutter, consumed by a running session

  static final _triggerKeys = <LogicalKeyboardKey>{
    LogicalKeyboardKey.audioVolumeUp,
    LogicalKeyboardKey.audioVolumeDown,
    LogicalKeyboardKey.space,
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.pageDown,
    LogicalKeyboardKey.pageUp,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.mediaPlayPause,
    LogicalKeyboardKey.mediaPlay,
    LogicalKeyboardKey.mediaTrackNext,
    LogicalKeyboardKey.mediaTrackPrevious,
    LogicalKeyboardKey.camera,
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.gameButtonA,
  };

  bool get _live => _alive && mounted;

  BoothEvent get e => widget.event;

  List<String> get _modes => [
        if (e.capture.photoMode || !e.capture.gifMode) 'photo',
        if (e.capture.gifMode && !e.capture.roaming) 'gif',
      ];

  _Stage get _idleStage => e.welcome.startScreen && !e.capture.roaming ? _Stage.start : _Stage.welcome;

  @override
  void initState() {
    super.initState();
    stage = _idleStage;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    WakelockPlus.enable().catchError((_) {});
    _initCamera();
    _loadLast();
    HardwareKeyboard.instance.addHandler(_onKey);
    if (Kiosk.supported) Kiosk.setFullScreen(true); // Windows kiosk: F11 toggles, Esc = operator menu
    WidgetsBinding.instance.addPostFrameCallback((_) => _toast(Kiosk.supported
        ? 'Operator menu: 🔒 top-right, Esc, or hold the top-left corner 2 s. F11 = full screen on/off'
        : 'Operator menu: 🔒 top-right, Back, or hold the top-left corner 2 s'));
  }

  Future<void> _loadLast() async {
    final list = await EventStore.instance.sessionsFor(e);
    if (!_live) return;
    setState(() => _lastPhotos = list.take(3).map((s) => s.sheet).toList());
  }

  /// Bluetooth/USB clicker, keyboard or volume key = shutter.
  bool _onKey(KeyEvent ev) {
    if (ev is! KeyDownEvent || !_live) return false;
    if (!(ModalRoute.of(context)?.isCurrent ?? false)) return false; // a dialog / editor is open
    if (ev.logicalKey == LogicalKeyboardKey.f11 && Kiosk.supported) {
      Kiosk.toggle();
      return true;
    }
    if (ev.logicalKey == LogicalKeyboardKey.escape && Kiosk.supported) {
      _confirmExit();
      return true;
    }
    if (!_triggerKeys.contains(ev.logicalKey)) return false;
    _trigger();
    return true;
  }

  void _trigger() {
    if (stage == _Stage.review) {
      if (_reviewChoice?.isCompleted == false) _reviewChoice!.complete(true);
      return;
    }
    if (stage == _Stage.disclaimer) {
      if (_consent?.isCompleted == false) _consent!.complete(true);
      return;
    }
    if (e.capture.roaming) {
      if (stage == _Stage.welcome || stage == _Stage.result) _roamCapture();
      return;
    }
    if (stage == _Stage.start) {
      setState(() => stage = _Stage.welcome);
    } else if (stage == _Stage.welcome) {
      _onStart(_modes.first);
    } else if (stage == _Stage.result) {
      _finish();
    }
  }

  /// A photo arrived from the camera's own shutter button.
  Future<void> _onExternalShot(Uint8List bytes) async {
    if (!_live) return;
    if (e.capture.roaming) {
      // one press = one photo: ignore burst / RAW+JPEG doubles within N s
      final now = DateTime.now();
      if (now.difference(_lastExternal).inMilliseconds < (e.capture.roamDebounceSec * 1000).round()) return;
      if (_roamBusy) return;
      _lastExternal = now;
      if (stage == _Stage.welcome || stage == _Stage.result || stage == _Stage.start) {
        await _roamCapture(external: bytes);
      }
      return;
    }
    switch (stage) {
      case _Stage.start:
      case _Stage.welcome:
      case _Stage.choose:
        setState(() => stage = _Stage.welcome);
        _homeLayout = e.activeLayout;
        _mode = 'photo';
        unawaited(_runSession(firstShot: bytes));
      case _Stage.countdown:
        _externalShot = bytes;
      default:
        _toast('Camera photo ignored (finish this session first)');
    }
  }

  bool get _camReady => _dslr ? _liveFrame != null : (ctl?.value.isInitialized ?? false);

  Future<void> _initCamera() async {
    if (e.camera.source == CameraSource.usbDslr && Dslr.supported) {
      try {
        _dslrName = await Dslr.connect();
        await Dslr.startLiveView();
        if (!mounted) return;
        setState(() {
          _dslr = true;
          _problem = Dslr.lastProblem;
        });
        _toast('$_dslrName connected');
        _liveLoop();
        return;
      } catch (err) {
        _showProblem('Canon camera not found, using the ${Platform.isWindows ? 'webcam' : 'tablet camera'}.\n$err');
      }
    }
    await _initBuiltIn();
  }

  /// Pulls live-view frames from the DSLR; falls back to built-in camera if it disconnects.
  Future<void> _liveLoop() async {
    var errors = 0;
    var n = 0;
    while (_live && _dslr) {
      if (_dslrBusy) {
        await Future.delayed(const Duration(milliseconds: 50));
        continue;
      }
      // Every few frames: did the operator press the camera's own shutter?
      if (++n % 3 == 0) {
        try {
          final x = await Dslr.pollExternal();
          if (x != null && _live) {
            if (e.capture.sounds) SystemSound.play(SystemSoundType.click);
            unawaited(_onExternalShot(x));
          }
          final p = Dslr.lastProblem;
          if (p != null && p != _problem && _live) setState(() => _problem = p);
        } catch (_) {}
      }
      try {
        final f = await Dslr.liveFrame();
        errors = 0;
        if (f != null && _live && !_dslrBusy) setState(() => _liveFrame = f);
        if (f == null) await Future.delayed(const Duration(milliseconds: 60));
      } catch (err) {
        if (++errors >= 6) {
          await _dslrLost();
          return;
        }
        await Future.delayed(const Duration(milliseconds: 200));
      }
    }
  }

  Future<void> _dslrLost() async {
    if (!_live) return;
    _session++;
    await Dslr.close();
    setState(() {
      _dslr = false;
      _liveFrame = null;
      stage = _idleStage;
    });
    _showProblem('Canon camera disconnected — switched to the built-in camera. Operator menu → Reconnect Canon camera.');
    await _initBuiltIn();
  }

  Future<Uint8List> _takePhoto() async {
    if (_dslr) {
      _dslrBusy = true;
      try {
        return await Dslr.capture();
      } finally {
        _dslrBusy = false;
      }
    }
    final file = await ctl!.takePicture();
    return file.readAsBytes();
  }

  /// Quick frame for GIFs: live-view frame from the DSLR (fast), photo from the built-in camera.
  Future<Uint8List> _takeGifFrame() async {
    if (_dslr) {
      for (var i = 0; i < 20; i++) {
        final f = _liveFrame;
        if (f != null) return Uint8List.fromList(f);
        await Future.delayed(const Duration(milliseconds: 50));
      }
      return _takePhoto();
    }
    return _takePhoto();
  }

  Future<void> _initBuiltIn() async {
    try {
      final cams = await availableCameras();
      if (cams.isEmpty) throw 'No camera found';
      final desc = cams.firstWhere((c) => c.name == e.camera.cameraName,
          orElse: () => cams.firstWhere((c) => c.lensDirection == CameraLensDirection.front, orElse: () => cams.first));
      final c = CameraController(desc, ResolutionPreset.max, enableAudio: false);
      await c.initialize();
      try {
        await c.setFlashMode(FlashMode.off);
      } catch (_) {}
      if (!mounted) {
        await c.dispose();
        return;
      }
      setState(() => ctl = c);
    } catch (err) {
      if (mounted) setState(() => cameraError = '$err');
    }
  }

  @override
  void dispose() {
    _alive = false;
    HardwareKeyboard.instance.removeHandler(_onKey);
    _exitTimer?.cancel();
    _idleTimer?.cancel();
    _tick?.cancel();
    ctl?.dispose();
    if (_dslr) Dslr.close();
    if (Kiosk.supported) Kiosk.setFullScreen(false);
    WakelockPlus.disable().catchError((_) {});
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  Future<void> _wait(double seconds) => Future.delayed(Duration(milliseconds: (seconds * 1000).round()));

  void _showProblem(String m) {
    if (_live) setState(() => _problem = m);
  }

  // ---------------------------------------------------------------- session
  /// Welcome tapped: choose design (several templates) → disclaimer → session.
  Future<void> _onStart(String mode) async {
    if (_suppressTap || stage != _Stage.welcome) return;
    if (e.capture.roaming) {
      unawaited(_roamCapture());
      return;
    }
    if (!_camReady) {
      _toast('Camera is starting…');
      return;
    }
    _mode = mode;
    _homeLayout = e.activeLayout;
    if (mode == 'photo' && e.layouts.length > 1) {
      setState(() => stage = _Stage.choose);
      return;
    }
    await _afterChoose();
  }

  Future<void> _afterChoose() async {
    if (e.capture.disclaimer) {
      _consent = Completer<bool>();
      setState(() => stage = _Stage.disclaimer);
      final ok = await _consent!.future.timeout(const Duration(seconds: 60), onTimeout: () => false);
      if (!_live) return;
      if (!ok) {
        _reset();
        return;
      }
      setState(() => stage = _Stage.welcome);
    }
    if (_mode == 'gif') {
      unawaited(_runGif());
    } else {
      unawaited(_runSession());
    }
  }

  void _chooseLayout(int i) {
    if (stage != _Stage.choose) return;
    e.activeLayout = i;
    setState(() => stage = _Stage.welcome);
    _afterChoose();
  }

  Future<void> _countdown(int secs, bool Function() ok) async {
    setState(() => stage = _Stage.countdown);
    for (countdown = secs; countdown > 0 && ok() && _externalShot == null; countdown--) {
      setState(() {});
      if (e.capture.sounds) SystemSound.play(SystemSoundType.click);
      await _wait(1);
    }
    if (ok()) setState(() => countdown = 0);
  }

  Future<void> _flashOn() async {
    setState(() => flash = e.capture.flashWhite);
    if (e.capture.sounds) {
      SystemSound.play(SystemSoundType.click);
      HapticFeedback.mediumImpact();
    }
  }

  Future<void> _runSession({Uint8List? firstShot}) async {
    if ((!_camReady && firstShot == null) || stage != _Stage.welcome) return;
    final my = ++_session;
    bool ok() => _live && my == _session;
    final total = e.layout.pairActive ? 1 : e.layout.shotCount;
    final shots = <Uint8List>[];
    _externalShot = null;
    _taken.clear();
    shotTotal = total;
    var pre = firstShot;
    for (shotIndex = 0; shotIndex < total && ok();) {
      // countdown (skipped when the camera's shutter already delivered this shot)
      final secs = pre != null ? 0 : (shotIndex == 0 ? e.capture.firstCountdown : e.capture.countdown);
      await _countdown(secs, ok);
      if (!ok()) return;
      Uint8List bytes;
      try {
        await _flashOn();
        final ext = pre ?? _externalShot;
        pre = null;
        _externalShot = null;
        bytes = ext ?? await _takePhoto();
      } catch (err) {
        setState(() => flash = false);
        _showProblem(Dslr.lastProblem ?? 'Capture failed: $err');
        _reset();
        return;
      }
      await _wait(0.15);
      if (!ok()) return;
      setState(() {
        flash = false;
        reviewShot = bytes;
        stage = _Stage.review;
      });
      var keep = true;
      if (e.capture.allowRetake) {
        _reviewChoice = Completer<bool>();
        keep = await _reviewChoice!.future.timeout(const Duration(seconds: 15), onTimeout: () => true);
      } else {
        await _wait(e.capture.displaySeconds);
      }
      if (!ok()) return;
      if (keep) {
        shots.add(bytes);
        setState(() => _taken.add(bytes));
        shotIndex++;
        if (shotIndex < total) await _wait(e.capture.delayBetween);
      }
    }
    if (!ok()) return;
    setState(() => stage = _Stage.processing);
    try {
      final r = await _processShots(shots);
      if (!ok()) return;
      if (r == null) {
        _reset(); // pair mode: first half saved, waits for the next guest
        return;
      }
      await _showResult(r, autoPrint: true);
    } catch (err) {
      _showProblem('Could not build the photo: $err');
      _reset();
    }
  }

  /// GIF / boomerang: countdown, then a quick burst of frames.
  Future<void> _runGif() async {
    if (!_camReady || stage != _Stage.welcome) return;
    final my = ++_session;
    bool ok() => _live && my == _session;
    final c = e.capture;
    final frames = <Uint8List>[];
    _taken.clear();
    shotTotal = c.gifFrames.clamp(2, 12);
    await _countdown(c.firstCountdown, ok);
    if (!ok()) return;
    for (shotIndex = 0; shotIndex < shotTotal && ok(); shotIndex++) {
      try {
        await _flashOn();
        final f = await _takeGifFrame();
        frames.add(f);
        setState(() {
          flash = false;
          _taken.add(f);
        });
      } catch (err) {
        setState(() => flash = false);
        _showProblem(Dslr.lastProblem ?? 'Capture failed: $err');
        _reset();
        return;
      }
      if (shotIndex < shotTotal - 1) await Future.delayed(Duration(milliseconds: c.gifCaptureGapMs.clamp(50, 3000)));
    }
    if (!ok()) return;
    setState(() => stage = _Stage.processing);
    try {
      final (gif, still) = await GifMaker.make(frames, c, e.camera);
      final s = await EventStore.instance.saveSession(e, still, gif: gif);
      unawaited(ShareService.instance.enqueue(s, e));
      if (!ok()) return;
      await _showResult(s, autoPrint: false, image: gif);
    } catch (err) {
      _showProblem('Could not make the GIF: $err');
      _reset();
    }
  }

  /// Builds and saves the sheet. Pair mode: returns null while the first shot waits for its partner.
  Future<BoothSession?> _processShots(List<Uint8List> shots) async {
    final layout = e.layout;
    var use = shots;
    PhotoLayout? lay;
    if (layout.pairActive) {
      if (_pendingPair == null) {
        setState(() => _pendingPair = shots.first);
        await EventStore.instance.saveLoneShots(e, shots);
        _toast('Photo saved. It prints together with the NEXT photo (pair mode).');
        return null;
      }
      use = [_pendingPair!, shots.first];
      lay = layout.pairLayout();
      setState(() => _pendingPair = null);
    }
    return _saveSheet(use, lay, shots);
  }

  Future<BoothSession> _saveSheet(List<Uint8List> use, PhotoLayout? lay, List<Uint8List> shots) async {
    final share = EventStore.instance.randomShare();
    final sheet = await SheetCompositor.compose(
        event: e, shots: use, layout: lay, qrData: ShareService.instance.plannedLink(share) ?? '');
    final s = await EventStore.instance.saveSession(e, sheet, shots: shots, share: share);
    unawaited(ShareService.instance.enqueue(s, e));
    return s;
  }

  Future<void> _showResult(BoothSession s, {required bool autoPrint, Uint8List? image}) async {
    final img = image ?? await s.sheet.readAsBytes();
    if (!_live) return;
    setState(() {
      _result = s;
      _resultImage = img;
      _transfer = false;
      stage = _Stage.result;
      _lastPhotos = [s.sheet, ..._lastPhotos.where((f) => f.path != s.sheet.path)].take(3).toList();
    });
    _restartResultTimer();
    if (autoPrint && e.print.autoPrint && !s.isGif) unawaited(_print(copies: e.print.copies, ask: false));
  }

  void _restartResultTimer() {
    _idleTimer?.cancel();
    _tick?.cancel();
    _resultLeft = e.capture.finalDisplaySeconds.clamp(5, 600);
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!_live || stage != _Stage.result) {
        _tick?.cancel();
        return;
      }
      if (_printing) return; // keep the screen while printing
      setState(() => _resultLeft--);
      if (_resultLeft <= 0) _finish();
    });
  }

  /// Pair mode: operator prints the waiting single shot alone (it fills both boxes).
  Future<void> _forcePrintPending() async {
    final p = _pendingPair;
    if (p == null) return;
    setState(() => _pendingPair = null);
    try {
      final s = await _saveSheet([p], null, const []);
      await printSession(e, s, e.print.copies);
      await _loadLast();
    } catch (err) {
      _showProblem('Could not print single: $err');
    }
  }

  /// Roaming: R10 shutter / tap / clicker = photo now, no countdown.
  Future<void> _roamCapture({Uint8List? external}) async {
    if (_roamBusy || _suppressTap) return;
    if (stage != _Stage.welcome && stage != _Stage.result && stage != _Stage.start) return;
    if (external == null && !_camReady) return;
    final my = ++_session;
    _tick?.cancel();
    setState(() {
      _roamBusy = true;
      _transfer = true;
      stage = _Stage.welcome;
    });
    try {
      if (external == null) await _flashOn();
      final bytes = external ?? await _takePhoto();
      await _wait(0.12);
      if (!_live) return;
      setState(() => flash = false);
      if (!e.capture.autoAccept) {
        setState(() {
          reviewShot = bytes;
          _transfer = false;
          _taken.clear();
          shotIndex = 0;
          shotTotal = 1;
          stage = _Stage.review;
        });
        _reviewChoice = Completer<bool>();
        final keep = await _reviewChoice!.future.timeout(const Duration(seconds: 15), onTimeout: () => true);
        if (!_live) return;
        setState(() {
          stage = _Stage.welcome;
          reviewShot = null;
        });
        if (!keep || my != _session) return;
        setState(() => _transfer = true);
      }
      final s = await _processShots([bytes]);
      if (!_live) return;
      if (s == null) {
        setState(() => _transfer = false);
        return;
      }
      await _showResult(s, autoPrint: true);
    } catch (err) {
      _showProblem(Dslr.lastProblem ?? 'Capture failed: $err');
    } finally {
      if (_live) {
        setState(() {
          _roamBusy = false;
          _transfer = false;
          flash = false;
        });
      }
    }
  }

  Future<void> _print({int? copies, bool ask = true}) async {
    final s = _result;
    if (s == null || _printing) return;
    final allowed = printsAllowed(e, s);
    if (allowed <= 0) {
      _toast('Print limit reached');
      return;
    }
    var n = copies ?? 1;
    if (ask && e.print.askCopies) {
      final c = await askCopies(context, e, max: allowed);
      if (c == null) return;
      n = c;
    }
    setState(() => _printing = true);
    try {
      final ok = await printSession(e, s, n);
      if (!ok) _toast('Print did not go through (printer / limit)');
    } catch (err) {
      _showProblem('Print failed: $err');
    } finally {
      if (_live) setState(() => _printing = false);
      _restartResultTimer();
    }
  }

  /// Result closed: back to the start / welcome screen.
  void _finish() {
    _tick?.cancel();
    _idleTimer?.cancel();
    if (!_alive) return;
    if (_homeLayout < e.layouts.length) e.activeLayout = _homeLayout;
    setState(() {
      stage = _idleStage;
      _result = null;
      _resultImage = null;
      reviewShot = null;
      _taken.clear();
    });
  }

  Future<void> _retake() async {
    final s = _result;
    _finish();
    if (s != null && s.printed == 0) {
      await EventStore.instance.deleteSession(s);
      await _loadLast();
    }
    if (!_live) return;
    setState(() => stage = _Stage.welcome);
    await _onStart(_mode);
  }

  void _reset() {
    _idleTimer?.cancel();
    _tick?.cancel();
    if (!_alive) return;
    if (_homeLayout < e.layouts.length) e.activeLayout = _homeLayout;
    setState(() {
      stage = _idleStage;
      reviewShot = null;
      flash = false;
      countdown = 0;
      _taken.clear();
    });
  }

  /// Guest/operator cancels the running session and returns to the welcome screen.
  Future<void> _cancelSession() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Cancel this session?'),
        content: const Text('Photos taken so far will be discarded.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Continue')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Cancel session')),
        ],
      ),
    );
    if (yes != true || !_live) return;
    _session++; // stops the running loop
    if (_reviewChoice != null && !_reviewChoice!.isCompleted) _reviewChoice!.complete(false);
    _reset();
  }

  void _toast(String m) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> _openGallery() async {
    _tick?.cancel();
    await Navigator.push(context, MaterialPageRoute(builder: (_) => GalleryScreen(event: e, guest: true)));
    if (!_live) return;
    await _loadLast();
    if (stage == _Stage.result) _restartResultTimer();
  }

  Future<void> _confirmExit() async {
    if (!await askPin(context, pinFor(e), action: 'Unlock')) return;
    await _operatorMenu();
  }

  /// Operator menu: edit the event without leaving the booth.
  Future<void> _operatorMenu() async {
    if (!_live) return;
    if (stage != _Stage.welcome && stage != _Stage.start && stage != _Stage.choose && stage != _Stage.result) {
      _session++; // stop a running session before editing
      _reset();
    }
    final choice = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF26262D),
      builder: (c) {
        Widget item(IconData i, String t, String v) =>
            ListTile(dense: true, leading: Icon(i, color: brandOrange), title: Text(t), onTap: () => Navigator.pop(c, v));
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
                child: Row(children: [
                  const Text('OPERATOR', style: TextStyle(letterSpacing: 2, color: Colors.white54)),
                  const SizedBox(width: 8),
                  Expanded(child: StatusChips(event: e)),
                ]),
              ),
              item(Icons.play_arrow, 'Resume booth', 'resume'),
              item(Icons.photo_library, 'Gallery (reprint / delete)', 'gallery'),
              item(Icons.waving_hand, 'Welcome screen', 'welcome'),
              item(Icons.dashboard_customize, 'Layouts', 'layouts'),
              item(Icons.timer, 'Capture settings', 'capture'),
              item(Icons.photo_camera, 'Camera settings', 'camera'),
              if (_pendingPair != null) item(Icons.print_outlined, 'Print waiting single now (pair mode)', 'single'),
              item(Icons.print, 'Print setup', 'print'),
              item(Icons.cloud_upload, 'Sharing status (QR uploads)', 'sharing'),
              if (e.camera.source == CameraSource.usbDslr && Dslr.supported) item(Icons.usb, 'Reconnect Canon camera', 'reconnect'),
              if (Kiosk.supported) item(Icons.fullscreen, 'Full screen on / off (F11)', 'fullscreen'),
              item(Icons.logout, 'Exit booth', 'exit'),
            ]),
          ),
        );
      },
    );
    if (!mounted || !_alive) return;
    Widget? screen;
    switch (choice) {
      case 'welcome':
        screen = WelcomeEditorScreen(event: e);
      case 'layouts':
        screen = LayoutsScreen(event: e);
      case 'capture':
        screen = CaptureSettingsScreen(event: e);
      case 'camera':
        screen = CameraSettingsScreen(event: e);
      case 'print':
        screen = PrintSetupScreen(event: e);
      case 'sharing':
        screen = const SharingStatusScreen();
      case 'gallery':
        screen = GalleryScreen(event: e);
      case 'single':
        await _forcePrintPending();
        return;
      case 'fullscreen':
        await Kiosk.toggle();
        return;
      case 'reconnect':
        _session++;
        if (_dslr) {
          _dslr = false;
          await Dslr.close();
        }
        final old = ctl;
        setState(() {
          ctl = null;
          cameraError = null;
          _liveFrame = null;
          _problem = null;
        });
        await old?.dispose();
        await _initCamera();
        return;
      case 'exit':
        _session++;
        if (Kiosk.supported) Kiosk.setFullScreen(false);
        Navigator.pop(context);
        return;
    }
    if (screen == null || !mounted) return;
    final cameraScreen = choice == 'camera';
    if (cameraScreen) {
      // free the camera for the settings screen
      if (_dslr) {
        _dslr = false;
        await Dslr.close();
      }
      await ctl?.dispose();
      setState(() {
        ctl = null;
        _liveFrame = null;
      });
    }
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    if (!mounted) return;
    await Navigator.push(context, MaterialPageRoute(builder: (_) => screen!));
    await EventStore.instance.save();
    if (!_live) return;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    if (cameraScreen) await _initCamera();
    _homeLayout = e.activeLayout;
    await _loadLast();
    setState(() {
      _thumbs.clear();
      stage = _idleStage;
    });
  }

  // ---------------------------------------------------------------- views
  Widget _chooser() {
    return Container(
      color: Color(e.welcome.background),
      child: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
            child: Row(children: [
              const Expanded(
                child: Text('Choose your design',
                    style: TextStyle(fontSize: 30, fontWeight: FontWeight.w800, color: Colors.white)),
              ),
              TextButton.icon(
                onPressed: _reset,
                icon: const Icon(Icons.close, color: Colors.white70),
                label: const Text('Back', style: TextStyle(color: Colors.white70)),
              ),
            ]),
          ),
          Expanded(
            child: GridView.builder(
              padding: const EdgeInsets.all(16),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 320, mainAxisSpacing: 16, crossAxisSpacing: 16, childAspectRatio: 0.7),
              itemCount: e.layouts.length,
              itemBuilder: (_, i) {
                final l = e.layouts[i];
                final thumb = _thumbs.putIfAbsent(
                    l, () => SheetCompositor.compose(event: e, shots: const [], dpi: 60, layout: l));
                return GestureDetector(
                  onTap: () => _chooseLayout(i),
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.white10,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: Color(e.welcome.accent), width: 2),
                    ),
                    padding: const EdgeInsets.all(10),
                    child: Column(children: [
                      Expanded(
                        child: FutureBuilder<Uint8List>(
                          future: thumb,
                          builder: (_, s) => s.hasData
                              ? Image.memory(s.data!, fit: BoxFit.contain)
                              : const Center(child: CircularProgressIndicator()),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(l.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: Colors.white)),
                    ]),
                  ),
                );
              },
            ),
          ),
        ]),
      ),
    );
  }

  Widget _disclaimer() {
    final c = e.capture;
    return Container(
      color: Color(e.welcome.background),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: Card(
          color: const Color(0xFF26262D),
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(c.disclaimerTitle, style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800)),
              const SizedBox(height: 16),
              Flexible(child: SingleChildScrollView(child: Text(c.disclaimerText, style: const TextStyle(fontSize: 18), textAlign: TextAlign.center))),
              const SizedBox(height: 24),
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                _btn(c.disclaimerCancel, Colors.white24, () {
                  if (_consent?.isCompleted == false) _consent!.complete(false);
                }),
                _btn(c.disclaimerAgree, Color(e.welcome.accent), () {
                  if (_consent?.isCompleted == false) _consent!.complete(true);
                }),
              ]),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _preview({bool guide = true}) {
    final portrait = MediaQuery.of(context).orientation == Orientation.portrait;
    Widget view;
    double ar; // displayed aspect (width/height) before rotation
    if (_dslr) {
      final f = _liveFrame;
      if (f == null) return const Center(child: CircularProgressIndicator());
      ar = 3 / 2; // Canon live view is 3:2
      view = AspectRatio(aspectRatio: ar, child: Image.memory(f, gaplessPlayback: true, fit: BoxFit.fill));
    } else {
      final c = ctl;
      if (cameraError != null) {
        return Center(child: Text('Camera problem: $cameraError', style: const TextStyle(color: Colors.white)));
      }
      if (c == null || !c.value.isInitialized) return const Center(child: CircularProgressIndicator());
      ar = portrait ? 1 / c.value.aspectRatio : c.value.aspectRatio;
      view = CameraPreview(c);
    }
    final preview = Center(
      child: RotatedBox(
        quarterTurns: e.camera.quarterTurns,
        child: Transform(
          alignment: Alignment.center,
          transform: Matrix4.diagonal3Values(e.camera.mirrorPreview ? -1 : 1, 1, 1),
          child: view,
        ),
      ),
    );
    double? boxAr;
    if (_mode == 'gif' && stage == _Stage.countdown) {
      boxAr = e.capture.gifAspect;
    } else {
      boxAr = e.layout.boxAspectForShot(e.capture.roaming ? 1 : math.min(shotIndex + 1, e.layout.shotCount));
    }
    if (!guide || !e.capture.showCropGuide || boxAr == null) return preview;
    final aspect = boxAr;
    return LayoutBuilder(builder: (context, cons) {
      final shownAr = e.camera.quarterTurns.isOdd ? 1 / ar : ar;
      final pr = _fit(shownAr, cons.maxWidth, cons.maxHeight);
      final g = _fit(aspect, pr.width, pr.height).shift(pr.topLeft);
      return Stack(fit: StackFit.expand, children: [
        preview,
        IgnorePointer(child: CustomPaint(painter: _CropGuidePainter(g))),
      ]);
    });
  }

  /// Largest centred rect of aspect [ar] inside a [w] x [h] area.
  static Rect _fit(double ar, double w, double h) {
    var rw = w, rh = w / ar;
    if (rh > h) {
      rh = h;
      rw = h * ar;
    }
    return Rect.fromLTWH((w - rw) / 2, (h - rh) / 2, rw, rh);
  }

  Widget _big(String t, {double size = 180}) => Text(t,
      style: TextStyle(
          fontSize: size,
          fontWeight: FontWeight.w800,
          color: Colors.white,
          shadows: const [Shadow(blurRadius: 24, color: Colors.black87)]));

  Widget _btn(String label, Color color, VoidCallback? onTap, {IconData? icon}) => Flexible(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 260),
            child: SizedBox(
              height: 64,
              width: double.infinity,
              child: FilledButton(
                style: FilledButton.styleFrom(backgroundColor: color),
                onPressed: onTap,
                child: FittedBox(
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (icon != null) ...[Icon(icon), const SizedBox(width: 8)],
                  Text(label, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
                ])),
              ),
            ),
          ),
        ),
      );

  /// Bottom button bar that always fits the screen width.
  Widget _bar(List<Widget> buttons) => Align(
        alignment: Alignment.bottomCenter,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: buttons),
          ),
        ),
      );

  Widget _cancelBtn() => Positioned(
        top: 0,
        right: 0,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Material(
              color: Colors.black54,
              shape: const StadiumBorder(),
              child: InkWell(
                customBorder: const StadiumBorder(),
                onTap: _cancelSession,
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.close, color: Colors.white),
                    SizedBox(width: 6),
                    Text('CANCEL', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                  ]),
                ),
              ),
            ),
          ),
        ),
      );

  /// Slot strip: taken shots + numbered empty slots (position from Camera settings).
  Widget _slotStrip() {
    final pos = e.capture.thumbStrip;
    if (pos == 'hidden' || shotTotal < 2) return const SizedBox.shrink();
    final vertical = pos == 'left' || pos == 'right';
    final items = <Widget>[
      for (var i = 0; i < shotTotal; i++)
        Container(
          width: 74,
          height: 56,
          margin: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: Colors.black54,
            border: Border.all(color: i == _taken.length ? brandOrange : Colors.white38, width: i == _taken.length ? 3 : 1),
            borderRadius: BorderRadius.circular(6),
          ),
          clipBehavior: Clip.antiAlias,
          child: i < _taken.length
              ? Image.memory(_taken[i], fit: BoxFit.cover, cacheWidth: 200, gaplessPlayback: true)
              : Center(child: Text('${i + 1}', style: const TextStyle(fontSize: 22, color: Colors.white70, fontWeight: FontWeight.w700))),
        ),
    ];
    final strip = Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(color: Colors.black38, borderRadius: BorderRadius.circular(10)),
      child: vertical ? Column(mainAxisSize: MainAxisSize.min, children: items) : Row(mainAxisSize: MainAxisSize.min, children: items),
    );
    return Align(
      alignment: switch (pos) {
        'top' => Alignment.topCenter,
        'left' => Alignment.centerLeft,
        'right' => Alignment.centerRight,
        _ => Alignment.bottomCenter,
      },
      child: SafeArea(child: Padding(padding: const EdgeInsets.all(14), child: strip)),
    );
  }

  /// 3-2-1 with a draining ring.
  Widget _countdownView() {
    if (countdown <= 0) return const SizedBox.shrink();
    final number = _big('$countdown', size: 150);
    if (!e.capture.countdownRing) return Center(child: number);
    return Center(
      child: SizedBox(
        width: 240,
        height: 240,
        child: Stack(alignment: Alignment.center, children: [
          TweenAnimationBuilder<double>(
            key: ValueKey('ring$countdown$shotIndex'),
            tween: Tween(begin: 1, end: 0),
            duration: const Duration(milliseconds: 950),
            builder: (_, v, _) => SizedBox.expand(
              child: CircularProgressIndicator(value: v, strokeWidth: 12, color: Color(e.welcome.accent), backgroundColor: Colors.white24),
            ),
          ),
          number,
        ]),
      ),
    );
  }

  Widget _welcome() {
    final roam = e.capture.roaming;
    return Stack(fit: StackFit.expand, children: [
      WelcomeView(
        s: e.welcome,
        modes: _modes,
        onStart: (m) => _onStart(m),
        camera: _camReady ? _preview(guide: roam) : (e.welcome.bgMode == 'camera' ? const ColoredBox(color: Colors.black) : null),
        lastPhotos: _lastPhotos,
        onStack: _openGallery,
        hint: roam ? (_camReady ? 'Press the camera shutter · or tap anywhere' : 'Connecting camera…') : null,
      ),
      if (_transfer)
        Center(
          child: Container(
            padding: const EdgeInsets.all(26),
            decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(20)),
            child: const Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.download_rounded, size: 64, color: brandOrange),
              SizedBox(height: 10),
              Text('Getting photo…', style: TextStyle(fontSize: 24, color: Colors.white, fontWeight: FontWeight.w700)),
              SizedBox(height: 12),
              SizedBox(width: 160, child: LinearProgressIndicator(color: brandOrange)),
            ]),
          ),
        ),
      if (_pendingPair != null) _pendingChip(),
    ]);
  }

  /// Pair mode: "1 waiting" chip; operator holds it to print the single now.
  Widget _pendingChip() => Positioned(
        left: 12,
        bottom: 12,
        child: SafeArea(
          child: GestureDetector(
            onTap: () => _toast('1 photo waiting for its pair. Hold to print it alone.'),
            onLongPress: _forcePrintPending,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(20)),
              child: const Text('1 waiting · hold to print single',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
            ),
          ),
        ),
      );

  /// Result: final image + vertical Scan QR / Print column on the right; Retake / Done; timeout.
  Widget _resultView() {
    final s = _result;
    final img = _resultImage;
    if (s == null || img == null) return const SizedBox.shrink();
    final roam = e.capture.roaming;
    final canPrint = e.print.showPrintButton && printsAllowed(e, s) > 0;
    Widget side(IconData icon, String label, VoidCallback? onTap) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Material(
            color: onTap == null ? Colors.white10 : Colors.white,
            borderRadius: BorderRadius.circular(18),
            child: InkWell(
              borderRadius: BorderRadius.circular(18),
              onTap: onTap,
              child: SizedBox(
                width: 120,
                height: 104,
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Icon(icon, size: 40, color: onTap == null ? Colors.white38 : brandCharcoal),
                  const SizedBox(height: 6),
                  Text(label,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontWeight: FontWeight.w800, color: onTap == null ? Colors.white38 : brandCharcoal)),
                ]),
              ),
            ),
          ),
        );
    return Container(
      color: Colors.black,
      child: SafeArea(
        child: Stack(children: [
          Row(children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 24, 12, 100),
                child: Center(child: Image.memory(img, fit: BoxFit.contain, gaplessPlayback: true)),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 20),
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                side(Icons.qr_code_2, 'SCAN QR', () async {
                  _tick?.cancel();
                  await showQrDialog(context, s);
                  if (_live && stage == _Stage.result) _restartResultTimer();
                }),
                if (e.print.showPrintButton)
                  side(Icons.print, _printing ? e.print.textPrinting.toUpperCase() : e.print.textPrint.toUpperCase(),
                      canPrint && !_printing ? () => _print() : null),
                if (e.print.limitsOn && e.print.showPrintButton)
                  Text(canPrint ? '${printsAllowed(e, s)} left' : 'Print limit reached',
                      style: const TextStyle(color: Colors.white54, fontSize: 12)),
              ]),
            ),
          ]),
          Positioned(
            left: 16,
            top: 12,
            child: Text('Closes in $_resultLeft s', style: const TextStyle(color: Colors.white38)),
          ),
          if (roam)
            Positioned(
              right: 12,
              top: 8,
              child: IconButton.filledTonal(iconSize: 32, onPressed: _finish, icon: const Icon(Icons.close)),
            )
          else
            _bar([
              if (e.capture.resultRetake && !s.isGif || e.capture.resultRetake && s.isGif) _btn('RETAKE', Colors.white24, _retake, icon: Icons.replay),
              _btn('DONE', Color(e.welcome.accent), _finish, icon: Icons.check),
            ]),
        ]),
      ),
    );
  }

  Widget _stageView() {
    switch (stage) {
      case _Stage.start:
        return Stack(fit: StackFit.expand, children: [
          StartView(s: e.welcome, onTap: () => setState(() => stage = _Stage.welcome)),
          if (e.welcome.showLastPhotos && _lastPhotos.isNotEmpty)
            Positioned(left: 18, top: 18, child: GestureDetector(onTap: _openGallery, child: PhotoStack(files: _lastPhotos))),
        ]);
      case _Stage.welcome:
        return _welcome();
      case _Stage.choose:
        return _chooser();
      case _Stage.disclaimer:
        return _disclaimer();
      case _Stage.countdown:
        return Stack(fit: StackFit.expand, children: [
          if (e.camera.showLiveView) _preview() else Container(color: Color(e.welcome.background)),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Center(
                    child: _big(_mode == 'gif' ? 'GIF ${math.min(shotIndex + 1, shotTotal)} / $shotTotal' : '${shotIndex + 1} / $shotTotal',
                        size: 32)),
              ),
            ),
          ),
          _countdownView(),
          _slotStrip(),
          _cancelBtn(),
        ]);
      case _Stage.review:
        return Stack(fit: StackFit.expand, children: [
          Container(color: Colors.black),
          if (reviewShot != null)
            Center(
              child: RotatedBox(
                quarterTurns: e.camera.quarterTurns,
                child: Transform(
                  alignment: Alignment.center,
                  transform: Matrix4.diagonal3Values(e.camera.mirrorPhoto ? -1 : 1, 1, 1),
                  child: Image.memory(reviewShot!, fit: BoxFit.contain),
                ),
              ),
            ),
          if (shotTotal > 1 && !e.capture.roaming)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                  child: Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: Center(child: _big('Photo ${shotIndex + 1} of $shotTotal ✓', size: 26)))),
            ),
          _slotStrip(),
          if (e.capture.allowRetake || e.capture.roaming)
            _bar([
              _btn('RETAKE', Colors.white24, () {
                if (_reviewChoice?.isCompleted == false) _reviewChoice!.complete(false);
              }),
              _btn('OK', brandOrange, () {
                if (_reviewChoice?.isCompleted == false) _reviewChoice!.complete(true);
              }),
            ]),
          _cancelBtn(),
        ]);
      case _Stage.processing:
        return Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
          const CircularProgressIndicator(color: brandOrange),
          const SizedBox(height: 16),
          Text(_mode == 'gif' ? 'Making your GIF…' : 'Making your photo…', style: const TextStyle(fontSize: 28, color: Colors.white)),
        ]));
      case _Stage.result:
        return _resultView();
    }
  }

  Widget _problemBanner() {
    final p = _problem;
    if (p == null) return const SizedBox.shrink();
    return Positioned(
      left: 0,
      right: 0,
      top: 0,
      child: SafeArea(
        child: Center(
          child: Container(
            margin: const EdgeInsets.fromLTRB(110, 10, 70, 0),
            constraints: const BoxConstraints(maxWidth: 760),
            padding: const EdgeInsets.fromLTRB(16, 10, 6, 10),
            decoration: BoxDecoration(color: const Color(0xEEB3261E), borderRadius: BorderRadius.circular(12)),
            child: Row(children: [
              const Icon(Icons.error_outline, color: Colors.white),
              const SizedBox(width: 10),
              Expanded(child: Text(p, style: const TextStyle(color: Colors.white, fontSize: 14))),
              IconButton(onPressed: () => setState(() => _problem = null), icon: const Icon(Icons.close, color: Colors.white)),
            ]),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final idle = stage == _Stage.welcome || stage == _Stage.start || stage == _Stage.result;
    return PopScope(
      canPop: false,
      // Android back button / gesture → operator exit confirmation.
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmExit();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(fit: StackFit.expand, children: [
          AnimatedSwitcher(
              duration: const Duration(milliseconds: 250), child: KeyedSubtree(key: ValueKey(stage), child: _stageView())),
          IgnorePointer(
            child: AnimatedOpacity(
              opacity: flash ? 1 : 0,
              duration: const Duration(milliseconds: 80),
              child: Container(color: Colors.white),
            ),
          ),
          _problemBanner(),
          // Lock button (operator menu with PIN)
          if (idle && !(stage == _Stage.result && e.capture.roaming))
            Positioned(
              right: 6,
              top: 6,
              child: SafeArea(
                child: IconButton(
                  tooltip: 'Operator',
                  onPressed: _confirmExit,
                  icon: Icon(pinFor(e).isEmpty ? Icons.lock_open : Icons.lock, color: Colors.white54),
                ),
              ),
            ),
          // hidden operator exit: hold top-left corner 2 s
          Positioned(
            left: 0,
            top: 0,
            width: 90,
            height: 90,
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (_) {
                _cornerDown = DateTime.now();
                _exitTimer = Timer(const Duration(seconds: 2), _confirmExit);
              },
              onPointerUp: (_) {
                _exitTimer?.cancel();
                final d = _cornerDown;
                if (d != null && DateTime.now().difference(d) > const Duration(milliseconds: 800)) {
                  _suppressTap = true;
                  Future.delayed(const Duration(milliseconds: 400), () => _suppressTap = false);
                }
              },
              onPointerCancel: (_) => _exitTimer?.cancel(),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Darkens everything outside [guide] and outlines it in brand orange.
class _CropGuidePainter extends CustomPainter {
  final Rect guide;
  _CropGuidePainter(this.guide);
  @override
  void paint(Canvas canvas, Size size) {
    final outside = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRect(guide);
    canvas.drawPath(outside, Paint()..color = const Color(0x99000000));
    canvas.drawRect(
        guide,
        Paint()
          ..color = brandOrange
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3);
  }

  @override
  bool shouldRepaint(_CropGuidePainter old) => old.guide != guide;
}
