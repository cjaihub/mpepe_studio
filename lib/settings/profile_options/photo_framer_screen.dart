import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;

import '../../shared/theme/app_theme.dart';

/// Cover is shown as a 3:1 banner on profiles; the photo is a circle.
const coverAspect = 3.0;

/// Full-screen framer: drag, pinch and rotate the picked photo inside the exact
/// frame people will see (3:1 cover or round profile photo). Returns JPEG bytes of
/// what is inside the frame (cover 1500×500, photo 720×720), or null if cancelled.
class PhotoFramerScreen extends StatefulWidget {
  const PhotoFramerScreen({super.key, required this.file, required this.isCover});
  final File file;
  final bool isCover;

  static Future<Uint8List?> open(BuildContext context, {required File file, required bool isCover}) {
    return Navigator.of(context).push<Uint8List>(
      MaterialPageRoute(fullscreenDialog: true, builder: (_) => PhotoFramerScreen(file: file, isCover: isCover)),
    );
  }

  @override
  State<PhotoFramerScreen> createState() => _PhotoFramerScreenState();
}

class _PhotoFramerScreenState extends State<PhotoFramerScreen> {
  final _boundary = GlobalKey();
  final _tc = TransformationController();
  int _quarterTurns = 0;
  bool _busy = false;

  @override
  void dispose() {
    _tc.dispose();
    super.dispose();
  }

  Future<void> _done() async {
    setState(() => _busy = true);
    try {
      final box = _boundary.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final outW = widget.isCover ? 1500.0 : 720.0;
      final image = await box.toImage(pixelRatio: outW / box.size.width);
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final w = image.width, h = image.height;
      image.dispose();
      final jpg = await compute(_encodeJpeg, (data!.buffer.asUint8List(), w, h));
      if (mounted) Navigator.of(context).pop(jpg);
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Couldn’t prepare the photo. Try again.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cover = widget.isCover;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(cover ? 'Frame your cover' : 'Frame your photo'),
        actions: [
          TextButton(
            onPressed: _busy ? null : _done,
            child: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : Text('Use', style: AppTypography.callout(AppColors.brandPink).copyWith(fontWeight: FontWeight.w800)),
          ),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(builder: (context, box) {
          final frameW = box.maxWidth - 32;
          final frameH = cover ? frameW / coverAspect : frameW.clamp(0, box.maxHeight - 200).toDouble();
          final side = cover ? frameW : frameH;
          return Column(children: [
            const Spacer(),
            Center(
              child: SizedBox(
                width: side,
                height: cover ? frameH : side,
                child: Stack(fit: StackFit.expand, children: [
                  RepaintBoundary(
                    key: _boundary,
                    child: ClipRect(
                      child: ColoredBox(
                        color: Colors.black,
                        child: InteractiveViewer(
                          transformationController: _tc,
                          minScale: 1,
                          maxScale: 6,
                          constrained: false,
                          boundaryMargin: EdgeInsets.zero,
                          child: SizedBox(
                            width: side,
                            height: cover ? frameH : side,
                            child: RotatedBox(
                              quarterTurns: _quarterTurns,
                              child: Image.file(widget.file, fit: BoxFit.cover),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  // What people will see: a circle for the photo, the full frame for the cover.
                  IgnorePointer(
                    child: CustomPaint(painter: _FramePainter(circle: !cover)),
                  ),
                ]),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              cover ? 'Drag and pinch. This is exactly how your cover shows on your profile.' : 'Drag and pinch to centre your face.',
              textAlign: TextAlign.center,
              style: AppTypography.caption(Colors.white70),
            ),
            const Spacer(),
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                _Tool(icon: Icons.rotate_90_degrees_ccw_rounded, label: 'Rotate', onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() {
                    _quarterTurns = (_quarterTurns + 3) % 4;
                    _tc.value = Matrix4.identity();
                  });
                }),
                const SizedBox(width: 24),
                _Tool(icon: Icons.restart_alt_rounded, label: 'Reset', onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() {
                    _quarterTurns = 0;
                    _tc.value = Matrix4.identity();
                  });
                }),
              ]),
            ),
          ]);
        }),
      ),
    );
  }
}

Uint8List _encodeJpeg((Uint8List, int, int) a) {
  final (rgba, w, h) = a;
  final im = img.Image.fromBytes(width: w, height: h, bytes: rgba.buffer, numChannels: 4, order: img.ChannelOrder.rgba);
  return Uint8List.fromList(img.encodeJpg(im, quality: 88));
}

class _FramePainter extends CustomPainter {
  _FramePainter({required this.circle});
  final bool circle;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = Colors.white;
    if (circle) {
      final shade = Path()
        ..addRect(rect)
        ..addOval(rect)
        ..fillType = PathFillType.evenOdd;
      canvas.drawPath(shade, Paint()..color = Colors.black.withValues(alpha: 0.55));
      canvas.drawOval(rect.deflate(1), line);
    } else {
      canvas.drawRect(rect.deflate(1), line);
      // Thirds grid to help line things up.
      final g = Paint()
        ..color = Colors.white.withValues(alpha: 0.25)
        ..strokeWidth = 1;
      for (var i = 1; i < 3; i++) {
        canvas.drawLine(Offset(size.width * i / 3, 0), Offset(size.width * i / 3, size.height), g);
        canvas.drawLine(Offset(0, size.height * i / 3), Offset(size.width, size.height * i / 3), g);
      }
    }
  }

  @override
  bool shouldRepaint(_FramePainter old) => old.circle != circle;
}

class _Tool extends StatelessWidget {
  const _Tool({required this.icon, required this.label, required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.md),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(children: [
          Icon(icon, color: Colors.white),
          const SizedBox(height: 4),
          Text(label, style: AppTypography.caption(Colors.white)),
        ]),
      ),
    );
  }
}
