import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../shared/theme/app_theme.dart';
import '../scan_coverage.dart';

/// Three thin rings (low / middle / high views) of 24 segments each that fill in as angles
/// are filmed, a pink arc for time used, and a dot for where the phone points now.
/// The shutter button sits in the middle.
class CoverageRing extends StatelessWidget {
  const CoverageRing({
    super.key,
    required this.coverage,
    required this.revision,
    required this.timeProgress,
    required this.azimuthDeg,
    required this.showHeading,
    this.size = 132,
    this.child,
  });

  final ScanCoverage coverage;

  /// Changes whenever [coverage] does, so the ring repaints.
  final int revision;

  /// 0–1 of the time limit used.
  final double timeProgress;
  final double azimuthDeg;
  final bool showHeading;
  final double size;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final filled = coverage.filled;
    return Semantics(
      label: '$filled of ${ScanCoverage.azimuthBins} sides filmed',
      child: SizedBox.square(
        dimension: size,
        child: CustomPaint(
          painter: _RingPainter(coverage, revision, timeProgress, azimuthDeg, showHeading),
          child: Center(child: child),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.coverage, this.revision, this.time, this.azimuth, this.showHeading);

  final ScanCoverage coverage;
  final int revision;
  final double time;
  final double azimuth;
  final bool showHeading;

  static const _ringWidth = 5.0;
  static const _ringGap = 2.5;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final outer = size.shortestSide / 2;
    const seg = 2 * math.pi / ScanCoverage.azimuthBins;
    const gap = 0.05;

    // Time arc (outermost).
    final timeR = outer - 2;
    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..color = AppColors.brandWhite.withValues(alpha: 0.18);
    canvas.drawCircle(c, timeR, track);
    if (time > 0) {
      canvas.drawArc(
        Rect.fromCircle(center: c, radius: timeR),
        -math.pi / 2,
        2 * math.pi * time.clamp(0.0, 1.0),
        false,
        track..color = AppColors.brandPink,
      );
    }

    // Coverage rings: band 2 (high) outside → band 0 (low) inside.
    for (var band = ScanCoverage.bands - 1; band >= 0; band--) {
      final ring = ScanCoverage.bands - 1 - band;
      final r = timeR - 7 - ring * (_ringWidth + _ringGap);
      final rect = Rect.fromCircle(center: c, radius: r);
      for (var bin = 0; bin < ScanCoverage.azimuthBins; bin++) {
        final n = coverage.count(band, bin);
        final p = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = _ringWidth
          ..color = n == 0
              ? AppColors.brandWhite.withValues(alpha: 0.16)
              : AppColors.brandBlue.withValues(alpha: n >= 3 ? 1 : 0.65);
        // Bin 0 at the top; angles grow counter-clockwise like the heading.
        final start = -math.pi / 2 - (bin + 1) * seg + gap / 2;
        canvas.drawArc(rect, start, seg - gap, false, p);
      }
    }

    if (showHeading) {
      final a = -math.pi / 2 - azimuth * math.pi / 180;
      final dot = c + Offset(math.cos(a), math.sin(a)) * timeR;
      canvas.drawCircle(dot, 5, Paint()..color = AppColors.brandWhite);
      canvas.drawCircle(dot, 3, Paint()..color = AppColors.brandBlue);
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.revision != revision || old.time != time || old.azimuth != azimuth || old.showHeading != showHeading;
}
