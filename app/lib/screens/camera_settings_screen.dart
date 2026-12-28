import 'dart:io';

import 'package:flutter/services.dart';
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

import '../canon_helper.dart';
import '../dslr.dart';
import '../models.dart';
import '../ui_common.dart';

String cameraLabel(CameraDescription c) {
  final dir = switch (c.lensDirection) {
    CameraLensDirection.front => 'Front',
    CameraLensDirection.back => 'Back',
    CameraLensDirection.external => 'External / USB',
  };
  return '$dir · ${c.name}';
}

class CameraSettingsScreen extends StatefulWidget {
  final BoothEvent event;
  const CameraSettingsScreen({super.key, required this.event});
  @override
  State<CameraSettingsScreen> createState() => _CameraSettingsScreenState();
}

class _CameraSettingsScreenState extends State<CameraSettingsScreen> {
  String? _dslrStatus;
  Uint8List? _testImg;
  String? _testInfo;
  bool _testing = false;

  /// Takes one real photo with the chosen source and shows it with how long it took.
  Future<void> _testShot() async {
    setState(() {
      _testing = true;
      _testInfo = 'Taking test shot…';
      _testImg = null;
    });
    final sw = Stopwatch()..start();
    try {
      Uint8List bytes;
      if (s.source == CameraSource.usbDslr && Dslr.supported) {
        await Dslr.connect();
        sw.reset();
        try {
          bytes = await Dslr.capture();
        } finally {
          sw.stop();
          await Dslr.close();
        }
      } else {
        final c = ctl;
        if (c == null || !c.value.isInitialized) throw 'camera not ready';
        bytes = await (await c.takePicture()).readAsBytes();
      }
      sw.stop();
      if (!mounted) return;
      setState(() {
        _testImg = bytes;
        _testInfo = '✓ Test shot OK · ${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)} s · ${(bytes.length / 1024).round()} KB';
      });
    } catch (e) {
      final msg = e is PlatformException ? e.message : '$e';
      if (mounted) setState(() => _testInfo = '✗ Test shot failed: $msg');
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _testDslr() async {
    if (!Dslr.supported) {
      setState(() => _dslrStatus = 'DSLR not supported on this device');
      return;
    }
    setState(() => _dslrStatus = Platform.isWindows ? 'Starting camera helper…' : 'Searching…');
    try {
      final name = await Dslr.connect();
      if (mounted) setState(() => _dslrStatus = '✓ $name connected. Checking live view…');
      var live = 'live view not ready';
      try {
        await Dslr.startLiveView();
        for (var i = 0; i < 15; i++) {
          final f = await Dslr.liveFrame();
          if (f != null && f.isNotEmpty) {
            live = 'live view OK';
            break;
          }
          await Future.delayed(const Duration(milliseconds: 200));
        }
      } catch (e) {
        live = 'live view error: ${e is PlatformException ? e.message : e}';
      }
      await Dslr.close();
      if (Platform.isWindows && live == 'live view OK') {
        final d = await CanonHelper.instance.describe();
        if (mounted) setState(() => _dslrStatus = '$d · live view OK');
        return;
      }
      if (mounted) setState(() => _dslrStatus = '✓ $name connected, $live');
    } catch (err) {
      final msg = err is PlatformException ? err.message : '$err';
      if (mounted) setState(() => _dslrStatus = 'Not connected: $msg');
    }
  }

  List<CameraDescription> cameras = [];
  CameraController? ctl;
  String? error;
  CameraSettings get s => widget.event.camera;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      cameras = await availableCameras();
      if (cameras.isEmpty) {
        setState(() => error = 'No camera found on this device.');
        return;
      }
      s.cameraName ??= cameras.first.name;
      await _startPreview();
    } catch (e) {
      setState(() => error = 'Camera error: $e');
    }
  }

  Future<void> _startPreview() async {
    final desc = cameras.firstWhere((c) => c.name == s.cameraName, orElse: () => cameras.first);
    final old = ctl;
    ctl = null;
    setState(() {});
    await old?.dispose();
    final c = CameraController(desc, ResolutionPreset.max, enableAudio: false);
    try {
      await c.initialize();
      if (!mounted) {
        await c.dispose();
        return;
      }
      setState(() {
        ctl = c;
        error = null;
      });
    } catch (e) {
      setState(() => error = 'Could not open camera: $e');
    }
  }

  @override
  void dispose() {
    ctl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = ctl;
    Widget preview = const Center(child: CircularProgressIndicator());
    if (error != null) preview = Center(child: Text(error!, textAlign: TextAlign.center));
    if (c != null && c.value.isInitialized) {
      preview = RotatedBox(
        quarterTurns: s.quarterTurns,
        child: Transform(
          alignment: Alignment.center,
          transform: Matrix4.diagonal3Values(s.mirrorPreview ? -1 : 1, 1, 1),
          child: CameraPreview(c),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Camera settings')),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        const Text('CAMERA SOURCE', style: TextStyle(color: Colors.white54, letterSpacing: 2)),
        RadioGroup<CameraSource>(
          groupValue: s.source,
          onChanged: (v) => setState(() => s.source = v!),
          child: Column(children: [
            const RadioListTile(value: CameraSource.builtIn, title: Text('Built-in / webcam')),
            RadioListTile(
              value: CameraSource.usbDslr,
              title: Text(Platform.isWindows ? 'Canon R10 (USB, EDSDK)' : 'USB DSLR (Canon EOS R10 via USB-C)'),
              subtitle: Text(Platform.isWindows
                  ? 'Windows: R10 USB-C cable to the PC, uses OctoSnapCamera.exe (Canon EDSDK). If not found, booth uses the webcam.'
                  : 'Android: USB-C cable / OTG. If not found, booth uses the built-in camera.'),
            ),
          ]),
        ),
        if (s.source == CameraSource.usbDslr)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              FilledButton.icon(
                onPressed: _testDslr,
                icon: const Icon(Icons.usb),
                label: Text(_dslrStatus ?? 'Test DSLR connection'),
              ),
              const SizedBox(height: 6),
              Text(
                Platform.isWindows
                    ? 'Camera lo: Image quality = JPEG (L), Auto power off = Disable, Wi-Fi off. '
                        'EOS Utility / EOS Webcam Utility / digiCamControl close cheyyandi (okka app maatrame camera vaadagaladu). '
                        'Camera shutter button nokkina photo kuda booth ki vastundi.'
                    : 'Camera lo: Image quality = JPEG (L), Auto power off = Disable, Wi-Fi off. '
                        'Camera ON chesi cable connect cheyyandi, permission adigithe Allow nokkandi.',
                style: const TextStyle(color: Colors.white60, fontSize: 12),
              ),
            ]),
          ),
        if (s.source == CameraSource.builtIn)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () {
                setState(() => error = null);
                _load();
              },
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('Refresh cameras (USB webcam connect chesaka)'),
            ),
          ),
        if (cameras.isNotEmpty)
          DropdownButtonFormField<String>(
            initialValue: cameras.any((x) => x.name == s.cameraName) ? s.cameraName : cameras.first.name,
            decoration: const InputDecoration(labelText: 'Camera'),
            items: cameras.map((x) => DropdownMenuItem(value: x.name, child: Text(cameraLabel(x)))).toList(),
            onChanged: (v) {
              s.cameraName = v;
              _startPreview();
            },
          ),
        const SizedBox(height: 12),
        sectionLabel('TEST SHOT'),
        Row(children: [
          FilledButton.icon(
            onPressed: _testing ? null : _testShot,
            icon: const Icon(Icons.camera),
            label: Text(_testing ? 'Taking…' : 'Take test shot'),
          ),
          const SizedBox(width: 12),
          if (_testInfo != null) Expanded(child: Text(_testInfo!, style: const TextStyle(fontSize: 13))),
        ]),
        if (_testImg != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.memory(_testImg!, height: 180, fit: BoxFit.contain),
            ),
          ),
        const SizedBox(height: 12),
        AspectRatio(
          aspectRatio: 4 / 3,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Container(color: Colors.black, child: Center(child: preview)),
          ),
        ),
        SwitchListTile(
          title: const Text('Mirror live preview'),
          subtitle: const Text('Guests see themselves like a mirror'),
          value: s.mirrorPreview,
          onChanged: (v) => setState(() => s.mirrorPreview = v),
        ),
        SwitchListTile(
          title: const Text('Mirror printed photo'),
          value: s.mirrorPhoto,
          onChanged: (v) => setState(() => s.mirrorPhoto = v),
        ),
        SwitchListTile(
          title: const Text('Live view on screen'),
          subtitle: const Text('Show the camera picture during the countdown. Off = plain background (roaming with the camera away from the tablet).'),
          value: s.showLiveView,
          onChanged: (v) => setState(() => s.showLiveView = v),
        ),
        SwitchListTile(
          title: const Text('White flash on capture'),
          value: widget.event.capture.flashWhite,
          onChanged: (v) => setState(() => widget.event.capture.flashWhite = v),
        ),
        ListTile(
          title: const Text('Thumbnail strip'),
          subtitle: const Text('Taken photos + numbered empty slots during a multi-shot session'),
          trailing: DropdownButton<String>(
            value: const ['bottom', 'top', 'left', 'right', 'hidden'].contains(widget.event.capture.thumbStrip)
                ? widget.event.capture.thumbStrip
                : 'bottom',
            items: const [
              DropdownMenuItem(value: 'bottom', child: Text('Bottom')),
              DropdownMenuItem(value: 'top', child: Text('Top')),
              DropdownMenuItem(value: 'left', child: Text('Left')),
              DropdownMenuItem(value: 'right', child: Text('Right')),
              DropdownMenuItem(value: 'hidden', child: Text('Hidden')),
            ],
            onChanged: (v) => setState(() => widget.event.capture.thumbStrip = v ?? 'bottom'),
          ),
        ),
        ListTile(
          title: const Text('Rotate camera'),
          subtitle: Text('${s.quarterTurns * 90}°'),
          trailing: IconButton(
            icon: const Icon(Icons.rotate_90_degrees_cw),
            onPressed: () => setState(() => s.quarterTurns = (s.quarterTurns + 1) % 4),
          ),
        ),
      ]),
    );
  }
}
