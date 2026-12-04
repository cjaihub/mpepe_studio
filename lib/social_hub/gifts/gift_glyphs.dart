// Oneova gifts — hand-drawn marks for the Heritage shelf (cowrie, djembe,
// kente weave, bead collar, baobab, savanna shield, Kilimanjaro).
//
// Abstract, respectful shapes drawn from everyday African craft and
// landscape (no sacred symbols), in white so they sit inside the gift orb
// like the icon marks do. Unit space: -1 … 1.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../shared/theme/app_theme.dart';

class GiftGlyph extends StatelessWidget {
  const GiftGlyph({super.key, required this.art, required this.size, this.shadow});
  final String art;
  final double size;
  final Color? shadow;

  @override
  Widget build(BuildContext context) => CustomPaint(size: Size.square(size), painter: _GlyphPainter(art, shadow));
}

class _GlyphPainter extends CustomPainter {
  _GlyphPainter(this.art, this.shadow);
  final String art;
  final Color? shadow;

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / 2;
    canvas.save();
    canvas.translate(k, k);
    canvas.scale(k, k);
    final fill = Paint()
      ..isAntiAlias = true
      ..color = AppColors.brandWhite;
    final soft = Paint()
      ..isAntiAlias = true
      ..color = AppColors.brandWhite.withValues(alpha: 0.55);
    final line = Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 0.09
      ..color = AppColors.brandWhite;
    final cut = Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 0.07
      ..color = (shadow ?? AppColors.brandBlue).withValues(alpha: 0.85);

    switch (art) {
      case 'cowrie':
        // Shell body with the toothed opening down the middle.
        final body = Rect.fromCenter(center: Offset.zero, width: 1.25, height: 1.75);
        canvas.drawOval(body, fill);
        final slit = Path()
          ..moveTo(0, -0.72)
          ..quadraticBezierTo(0.1, 0, 0, 0.72);
        canvas.drawPath(slit, cut..strokeWidth = 0.1);
        for (var i = -3; i <= 3; i++) {
          final y = i * 0.18;
          canvas.drawLine(Offset(-0.16, y), Offset(0.02, y), cut..strokeWidth = 0.05);
          canvas.drawLine(Offset(0.06, y), Offset(0.22, y), cut);
        }
      case 'djembe':
        // Goblet drum: head, bowl, waist, foot, and rope tension zigzags.
        canvas.drawOval(Rect.fromCenter(center: const Offset(0, -0.62), width: 1.3, height: 0.36), fill);
        final shell = Path()
          ..moveTo(-0.65, -0.6)
          ..quadraticBezierTo(-0.62, -0.05, -0.2, 0.18)
          ..lineTo(-0.2, 0.35)
          ..quadraticBezierTo(-0.5, 0.65, -0.48, 0.85)
          ..lineTo(0.48, 0.85)
          ..quadraticBezierTo(0.5, 0.65, 0.2, 0.35)
          ..lineTo(0.2, 0.18)
          ..quadraticBezierTo(0.62, -0.05, 0.65, -0.6)
          ..close();
        canvas.drawPath(shell, fill);
        final rope = Path()..moveTo(-0.56, -0.48);
        for (var i = 0; i < 6; i++) {
          final x = -0.56 + i * 0.2;
          rope
            ..lineTo(x + 0.1, -0.08)
            ..lineTo(x + 0.2, -0.48);
        }
        canvas.drawPath(rope, cut..strokeWidth = 0.06);
        canvas.drawLine(const Offset(-0.26, 0.26), const Offset(0.26, 0.26), cut..strokeWidth = 0.08);
      case 'kente':
        // A woven square: bold warp stripes crossed by small blocks.
        final r = RRect.fromRectAndRadius(const Rect.fromLTRB(-0.82, -0.82, 0.82, 0.82), const Radius.circular(0.14));
        canvas.save();
        canvas.clipRRect(r);
        canvas.drawRRect(r, soft..color = AppColors.brandWhite.withValues(alpha: 0.35));
        for (var i = 0; i < 4; i++) {
          final x = -0.82 + i * 0.41;
          canvas.drawRect(Rect.fromLTWH(x + 0.04, -0.82, 0.16, 1.64), fill);
        }
        for (var j = 0; j < 4; j++) {
          final y = -0.82 + j * 0.41;
          for (var i = 0; i < 4; i++) {
            final x = -0.82 + i * 0.41;
            if ((i + j).isEven) {
              canvas.drawRect(Rect.fromLTWH(x + 0.22, y + 0.06, 0.17, 0.29), fill);
            } else {
              canvas.drawRect(Rect.fromLTWH(x + 0.22, y + 0.16, 0.17, 0.08), fill);
            }
          }
          canvas.drawLine(Offset(-0.82, y + 0.405), Offset(0.82, y + 0.405), cut..strokeWidth = 0.04);
        }
        canvas.restore();
      case 'beads':
        // Round collar of beads with a drop in front.
        const n = 13;
        for (var i = 0; i < n; i++) {
          final a = math.pi * (0.1 + 0.8 * i / (n - 1));
          final p = Offset(math.cos(a) * 0.72, -0.15 + math.sin(a) * 0.62);
          canvas.drawCircle(p, i.isEven ? 0.13 : 0.1, i.isEven ? fill : soft..color = AppColors.brandWhite.withValues(alpha: 0.8));
        }
        final drop = Path()
          ..moveTo(0, 0.28)
          ..quadraticBezierTo(0.26, 0.6, 0, 0.9)
          ..quadraticBezierTo(-0.26, 0.6, 0, 0.28)
          ..close();
        canvas.drawPath(drop, fill);
        canvas.drawCircle(const Offset(0, 0.62), 0.07, Paint()..color = (shadow ?? AppColors.brandPink).withValues(alpha: 0.9));
      case 'baobab':
        // Wide trunk, stubby branches, small crowns.
        final trunk = Path()
          ..moveTo(-0.42, 0.85)
          ..quadraticBezierTo(-0.3, 0.2, -0.22, -0.2)
          ..lineTo(0.22, -0.2)
          ..quadraticBezierTo(0.3, 0.2, 0.42, 0.85)
          ..close();
        canvas.drawPath(trunk, fill);
        final br = line..strokeWidth = 0.13;
        canvas.drawLine(const Offset(-0.12, -0.15), const Offset(-0.55, -0.55), br);
        canvas.drawLine(const Offset(0.12, -0.15), const Offset(0.55, -0.55), br);
        canvas.drawLine(const Offset(0, -0.18), const Offset(0, -0.62), br);
        canvas.drawLine(const Offset(-0.35, -0.35), const Offset(-0.7, -0.35), br..strokeWidth = 0.09);
        canvas.drawLine(const Offset(0.35, -0.35), const Offset(0.7, -0.35), br);
        for (final c in const [Offset(-0.58, -0.62), Offset(0, -0.72), Offset(0.58, -0.62), Offset(-0.76, -0.4), Offset(0.76, -0.4)]) {
          canvas.drawOval(Rect.fromCenter(center: c, width: 0.36, height: 0.22), fill);
        }
        canvas.drawLine(const Offset(-0.85, 0.85), const Offset(0.85, 0.85), line..strokeWidth = 0.07);
      case 'shield':
        // Tall oval shield with a centre ridge and painted bands.
        final rect = Rect.fromCenter(center: Offset.zero, width: 1.05, height: 1.8);
        canvas.drawOval(rect, fill);
        canvas.save();
        canvas.clipPath(Path()..addOval(rect));
        final band = cut..strokeWidth = 0.08;
        canvas.drawLine(const Offset(0, -0.9), const Offset(0, 0.9), band);
        for (final y in const [-0.45, 0.45]) {
          final zig = Path()..moveTo(-0.55, y);
          for (var i = 0; i < 6; i++) {
            zig.lineTo(-0.55 + (i + 0.5) * 0.183, y + (i.isEven ? -0.12 : 0.12));
          }
          zig.lineTo(0.55, y);
          canvas.drawPath(zig, band..strokeWidth = 0.06);
        }
        canvas.drawOval(Rect.fromCenter(center: Offset.zero, width: 0.3, height: 0.42), Paint()..color = (shadow ?? AppColors.brandPink).withValues(alpha: 0.85));
        canvas.restore();
      case 'kilimanjaro':
        // Sun behind a snow-capped peak over the plain.
        canvas.drawCircle(const Offset(0.42, -0.42), 0.26, soft..color = AppColors.brandWhite.withValues(alpha: 0.7));
        final peak = Path()
          ..moveTo(-0.95, 0.7)
          ..lineTo(-0.18, -0.5)
          ..quadraticBezierTo(0, -0.62, 0.18, -0.5)
          ..lineTo(0.95, 0.7)
          ..close();
        canvas.drawPath(peak, fill);
        final snow = Path()
          ..moveTo(-0.38, -0.18)
          ..lineTo(-0.18, -0.5)
          ..quadraticBezierTo(0, -0.62, 0.18, -0.5)
          ..lineTo(0.38, -0.18)
          ..lineTo(0.22, -0.26)
          ..lineTo(0.1, -0.14)
          ..lineTo(-0.04, -0.28)
          ..lineTo(-0.18, -0.14)
          ..close();
        canvas.drawPath(snow, cut..style = PaintingStyle.stroke..strokeWidth = 0.06);
        canvas.drawLine(const Offset(-0.95, 0.82), const Offset(0.95, 0.82), line..strokeWidth = 0.07);
      default:
        canvas.drawCircle(Offset.zero, 0.5, fill);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GlyphPainter old) => old.art != art || old.shadow != shadow;
}
