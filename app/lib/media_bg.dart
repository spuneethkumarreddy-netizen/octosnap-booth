import 'dart:io';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

bool isVideoPath(String? p) => p != null && RegExp(r'\.(mp4|mov|m4v|webm|mkv|3gp)$', caseSensitive: false).hasMatch(p);

/// Full-screen background from an image, animated GIF or loop video (muted).
/// Video plays on Android; where the platform has no video player (Windows) [fallback] is shown.
class MediaBg extends StatelessWidget {
  final String? path;
  final Widget fallback;
  const MediaBg({super.key, required this.path, this.fallback = const SizedBox.expand()});

  @override
  Widget build(BuildContext context) {
    final p = path;
    if (p == null || !File(p).existsSync()) return fallback;
    if (isVideoPath(p)) return LoopVideo(path: p, fallback: fallback);
    return Image.file(File(p), fit: BoxFit.cover, width: double.infinity, height: double.infinity, gaplessPlayback: true);
  }
}

class LoopVideo extends StatefulWidget {
  final String path;
  final Widget fallback;
  const LoopVideo({super.key, required this.path, required this.fallback});
  @override
  State<LoopVideo> createState() => _LoopVideoState();
}

class _LoopVideoState extends State<LoopVideo> {
  VideoPlayerController? _c;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    if (!(Platform.isAndroid || Platform.isIOS || Platform.isMacOS)) {
      setState(() => _failed = true); // no video_player implementation on Windows / Linux
      return;
    }
    try {
      final c = VideoPlayerController.file(File(widget.path));
      await c.initialize();
      await c.setLooping(true);
      await c.setVolume(0);
      await c.play();
      if (!mounted) {
        await c.dispose();
        return;
      }
      setState(() => _c = c);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void didUpdateWidget(LoopVideo old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path) {
      _c?.dispose();
      _c = null;
      _failed = false;
      _init();
    }
  }

  @override
  void dispose() {
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    if (_failed) return widget.fallback;
    if (c == null || !c.value.isInitialized) return const ColoredBox(color: Colors.black);
    return ClipRect(
      child: SizedBox.expand(
        child: FittedBox(
          fit: BoxFit.cover,
          child: SizedBox(width: c.value.size.width, height: c.value.size.height, child: VideoPlayer(c)),
        ),
      ),
    );
  }
}
