import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

/// Pictures behind the sign-in panel. With more than one, they cross-fade every
/// [seconds] seconds.
class WallpaperSlideshow extends StatefulWidget {
  const WallpaperSlideshow({super.key, required this.images, this.seconds = 8});
  final List<Uint8List> images;
  final int seconds;

  @override
  State<WallpaperSlideshow> createState() => _WallpaperSlideshowState();
}

class _WallpaperSlideshowState extends State<WallpaperSlideshow> {
  int _i = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void didUpdateWidget(WallpaperSlideshow old) {
    super.didUpdateWidget(old);
    if (old.seconds != widget.seconds || old.images.length != widget.images.length) _start();
    if (_i >= widget.images.length) _i = 0;
  }

  void _start() {
    _timer?.cancel();
    if (widget.images.length < 2) return;
    _timer = Timer.periodic(Duration(seconds: widget.seconds.clamp(3, 600)), (_) {
      if (mounted) setState(() => _i = (_i + 1) % widget.images.length);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.images.isEmpty) return const SizedBox.shrink();
    final i = _i < widget.images.length ? _i : 0;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 900),
      child: SizedBox.expand(
        key: ValueKey(i),
        child: Image.memory(widget.images[i], fit: BoxFit.cover, gaplessPlayback: true),
      ),
    );
  }
}
