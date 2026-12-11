import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../models.dart';
import '../storage.dart';
import '../ui_common.dart';

/// Capture mode (Photo / GIF / Roaming), timings, GIF settings, shutter debounce, countdown ring,
/// result timeout, disclaimer and the operator PIN.
class CaptureSettingsScreen extends StatefulWidget {
  final BoothEvent event;
  const CaptureSettingsScreen({super.key, required this.event});
  @override
  State<CaptureSettingsScreen> createState() => _CaptureSettingsScreenState();
}

class _CaptureSettingsScreenState extends State<CaptureSettingsScreen> {
  CaptureSettings get s => widget.event.capture;
  PhotoLayout get layout => widget.event.layout;

  Widget _slider(String label, double value, double min, double max, int div, String unit, ValueChanged<double> f,
          {String? sub}) =>
      ListTile(
        title: Text(label),
        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (sub != null) Text(sub, style: const TextStyle(fontSize: 12)),
          Slider(min: min, max: max, divisions: div, value: value.clamp(min, max), onChanged: (v) => setState(() => f(v))),
        ]),
        trailing: Text('${value % 1 == 0 ? value.toInt() : value.toStringAsFixed(1)} $unit',
            style: const TextStyle(fontWeight: FontWeight.w700, color: brandOrange)),
      );

  Widget _text(String label, String value, ValueChanged<String> set, {int lines = 1}) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: TextFormField(
          initialValue: value,
          maxLines: lines,
          decoration: InputDecoration(labelText: label, isDense: true),
          onChanged: set,
        ),
      );

  Future<void> _setPin() async {
    final pin = await setPinDialog(context, s.exitPin, title: 'Exit PIN');
    if (pin != null) setState(() => s.exitPin = pin);
  }

  Future<void> _gifOverlay() async {
    final r = await FilePicker.pickFiles(type: FileType.image);
    final path = r.isEmpty ? null : r.first.path;
    if (path == null) return;
    final saved = await EventStore.instance.importAsset(path);
    setState(() => s.gifOverlayPath = saved);
  }

  String get _mode => s.roaming ? 'roaming' : (s.gifMode && !s.photoMode ? 'gif' : 'photo');

  void _setMode(String m) => setState(() {
        switch (m) {
          case 'roaming':
            s.roaming = true;
            s.photoMode = true;
          case 'gif':
            s.roaming = false;
            s.gifMode = true;
            s.photoMode = false;
          default:
            s.roaming = false;
            s.photoMode = true;
        }
      });

  @override
  Widget build(BuildContext context) {
    final boxes = layout.photoBoxes.length;
    return Scaffold(
      appBar: AppBar(title: const Text('Capture settings')),
      body: ListView(padding: const EdgeInsets.only(bottom: 32), children: [
        sectionLabel('CAPTURE MODE'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'photo', icon: Icon(Icons.photo_camera), label: Text('Photo')),
              ButtonSegment(value: 'gif', icon: Icon(Icons.gif_box), label: Text('GIF')),
              ButtonSegment(value: 'roaming', icon: Icon(Icons.directions_walk), label: Text('Roaming')),
            ],
            selected: {_mode},
            onSelectionChanged: (v) => _setMode(v.first),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Text(
            switch (_mode) {
              'roaming' => 'Roaming: no countdown. Photographer presses the R10 shutter (or tap / clicker / volume key); '
                  'the photo comes straight into the session.',
              'gif' => 'GIF only: guests get an animated GIF (QR). No print sheet.',
              _ => 'Photo: guests tap Photo on the welcome screen, countdown, ${layout.shotCount} shot(s), print + QR.',
            },
            style: const TextStyle(color: Colors.white60, fontSize: 12),
          ),
        ),
        if (_mode == 'photo')
          SwitchListTile(
            title: const Text('Also offer GIF'),
            subtitle: const Text('Welcome screen shows Photo and GIF buttons'),
            value: s.gifMode,
            onChanged: (v) => setState(() => s.gifMode = v),
          ),
        if (s.roaming) ...[
          SwitchListTile(
            title: const Text('Auto-accept / no review'),
            subtitle: const Text('Skip Retake/Keep and go straight to the sheet + print'),
            value: s.autoAccept,
            onChanged: (v) => setState(() => s.autoAccept = v),
          ),
          _slider('Shutter debounce', s.roamDebounceSec, 0, 10, 20, 's', (v) => s.roamDebounceSec = v,
              sub: 'After a camera photo, ignore extra photos (burst / double press / RAW+JPG) for this long'),
        ],
        ListTile(
          leading: const Icon(Icons.photo_library, color: brandOrange),
          title: Text('Shots per session: ${layout.shotCount}'),
          subtitle: const Text('Comes from the highest Photo # in the template.'),
        ),
        SwitchListTile(
          secondary: const Icon(Icons.view_column, color: brandOrange),
          title: const Text('Pair mode: next 2 shots on one sheet'),
          subtitle: Text(layout.shotCount == 1 && boxes >= 2
              ? 'Template "${layout.name}": first shot waits, second shot completes the sheet and prints.'
              : 'Needs a 1-shot template with 2 or more photo boxes (e.g. Magnets 2x).'),
          value: layout.pairMode,
          onChanged: (v) => setState(() => layout.pairMode = v),
        ),
        if (!s.roaming) ...[
          sectionLabel('COUNTDOWN'),
          _slider('First countdown', s.firstCountdown.toDouble(), 0, 10, 10, 's', (v) => s.firstCountdown = v.round()),
          _slider('Countdown for next shots', s.countdown.toDouble(), 0, 10, 10, 's', (v) => s.countdown = v.round()),
          SwitchListTile(
            title: const Text('3-2-1 countdown ring'),
            subtitle: const Text('Animated ring around the number'),
            value: s.countdownRing,
            onChanged: (v) => setState(() => s.countdownRing = v),
          ),
          _slider('Delay between shots', s.delayBetween, 0, 5, 10, 's', (v) => s.delayBetween = v),
        ],
        sectionLabel('REVIEW & RESULT'),
        _slider('Show each photo for', s.displaySeconds, 0, 6, 12, 's', (v) => s.displaySeconds = v),
        SwitchListTile(
          title: const Text('Allow retake'),
          subtitle: const Text('Guest can Retake or Keep each photo'),
          value: s.allowRetake,
          onChanged: (v) => setState(() => s.allowRetake = v),
        ),
        _slider('Result screen timeout', s.finalDisplaySeconds.toDouble(), 3, 120, 117, 's', (v) => s.finalDisplaySeconds = v.round(),
            sub: 'Result (QR + Print) goes back to the welcome screen after this'),
        SwitchListTile(
          title: const Text('Retake button on result'),
          value: s.resultRetake,
          onChanged: (v) => setState(() => s.resultRetake = v),
        ),
        SwitchListTile(
          title: const Text('Crop guide on live view'),
          subtitle: const Text('Darkens what will be cut off, so guests stand inside the photo box'),
          value: s.showCropGuide,
          onChanged: (v) => setState(() => s.showCropGuide = v),
        ),
        SwitchListTile(
          title: const Text('Sounds'),
          subtitle: const Text('Countdown ticks and shutter click'),
          value: s.sounds,
          onChanged: (v) => setState(() => s.sounds = v),
        ),
        if (s.gifMode || _mode == 'gif') ...[
          sectionLabel('GIF'),
          Stepper2(label: 'Frames', value: s.gifFrames, min: 2, max: 12, onChanged: (v) => setState(() => s.gifFrames = v.toInt())),
          Stepper2(
              label: 'Time between captures',
              value: s.gifCaptureGapMs,
              step: 100,
              min: 100,
              max: 3000,
              unit: 'ms',
              onChanged: (v) => setState(() => s.gifCaptureGapMs = v.toInt())),
          Stepper2(
              label: 'Playback speed',
              sub: 'Delay per frame',
              value: s.gifDelayMs,
              step: 50,
              min: 50,
              max: 2000,
              unit: 'ms',
              onChanged: (v) => setState(() => s.gifDelayMs = v.toInt())),
          SwitchListTile(
            title: const Text('Boomerang (forward + back)'),
            value: s.gifPingPong,
            onChanged: (v) => setState(() => s.gifPingPong = v),
          ),
          ListTile(
            title: const Text('Shape'),
            trailing: DropdownButton<String>(
              value: s.gifShape,
              items: const ['1:1', '3:2', '2:3', '16:9'].map((x) => DropdownMenuItem(value: x, child: Text(x))).toList(),
              onChanged: (v) => setState(() => s.gifShape = v ?? '1:1'),
            ),
          ),
          ListTile(
            title: const Text('Width'),
            trailing: DropdownButton<int>(
              value: const [480, 640, 720, 1080].contains(s.gifWidth) ? s.gifWidth : 720,
              items: const [480, 640, 720, 1080].map((x) => DropdownMenuItem(value: x, child: Text('$x px'))).toList(),
              onChanged: (v) => setState(() => s.gifWidth = v ?? 720),
            ),
          ),
          ListTile(
            title: const Text('GIF overlay (PNG)'),
            subtitle: Text(s.gifOverlayPath == null || !File(s.gifOverlayPath!).existsSync()
                ? 'None: frame drawn on every GIF frame'
                : s.gifOverlayPath!.split(RegExp(r'[\\/]')).last),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              if (s.gifOverlayPath != null)
                IconButton(onPressed: () => setState(() => s.gifOverlayPath = null), icon: const Icon(Icons.close)),
              OutlinedButton(onPressed: _gifOverlay, child: const Text('Choose')),
            ]),
          ),
        ],
        sectionLabel('DISCLAIMER'),
        SwitchListTile(
          title: const Text('Show disclaimer before the session'),
          subtitle: const Text('Guest must agree before photos are taken'),
          value: s.disclaimer,
          onChanged: (v) => setState(() => s.disclaimer = v),
        ),
        if (s.disclaimer) ...[
          _text('Title', s.disclaimerTitle, (v) => s.disclaimerTitle = v),
          _text('Consent text', s.disclaimerText, (v) => s.disclaimerText = v, lines: 4),
          _text('Agree button', s.disclaimerAgree, (v) => s.disclaimerAgree = v),
          _text('Cancel button', s.disclaimerCancel, (v) => s.disclaimerCancel = v),
        ],
        sectionLabel('LOCK'),
        ListTile(
          leading: const Icon(Icons.lock, color: brandOrange),
          title: const Text('Operator exit PIN'),
          subtitle: Text(s.exitPin.isEmpty ? 'Off: app Lock PIN (if set) is used' : 'On: PIN needed to exit the booth'),
          trailing: TextButton(onPressed: _setPin, child: Text(s.exitPin.isEmpty ? 'Set' : 'Change')),
        ),
      ]),
    );
  }
}
