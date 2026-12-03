// Oneova gifts — one light-weight particle field.
//
// All particles are worked out from a single progress value (no per-frame
// state, no blur filters), drawn by one CustomPainter. That keeps big gift
// moments smooth on mid-range Android phones.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../backend/coins/gift_catalog.dart';
import 'gift_look.dart';

class _P {
  _P(math.Random r, this.shape, this.color)
      : x = r.nextDouble(),
        y = r.nextDouble(),
        angle = r.nextDouble() * math.pi * 2,
        speed = 0.55 + r.nextDouble() * 0.6,
        size = 0.6 + r.nextDouble() * 0.8,
        spin = (r.nextDouble() - 0.5) * 8,
        delay = r.nextDouble() * 0.45,
        life = 0.45 + r.nextDouble() * 0.5,
        sway = (r.nextDouble() - 0.5) * 0.12,
        swayRate = 1 + r.nextDouble() * 2.5;

  final double x, y, angle, speed, size, spin, delay, life, sway, swayRate;
  final GiftParticle shape;
  final Color color;
}

/// Particles for [gift], played over [progress] (0 → 1).
///
/// With [loop] the field keeps cycling (used by previews); otherwise each
/// particle lives once. [origin] is where bursts and orbits start from.
class GiftParticleField extends StatelessWidget {
  const GiftParticleField({
    super.key,
    required this.gift,
    required this.progress,
    this.origin = const Alignment(0, -0.15),
    this.density = 1,
    this.loop = false,
    this.seed = 0,
    this.scale = 1,
  });

  final GiftType gift;
  final Animation<double> progress;
  final Alignment origin;
  final double density;
  final bool loop;
  final int seed;

  /// Particle size multiplier (smaller inside tiles and bubbles).
  final double scale;

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: CustomPaint(
          size: Size.infinite,
          painter: _FieldPainter(
            look: giftLook(gift),
            tier: gift.tier,
            progress: progress,
            origin: origin,
            density: density,
            loop: loop,
            seed: seed ^ gift.id.hashCode,
            scale: scale,
          ),
        ),
      );
}

class _FieldPainter extends CustomPainter {
  _FieldPainter({
    required this.look,
    required this.tier,
    required this.progress,
    required this.origin,
    required this.density,
    required this.loop,
    required this.seed,
    required this.scale,
  }) : super(repaint: progress) {
    final r = math.Random(seed);
    final n = (const [16, 26, 40, 64][tier.clamp(0, 3)] * density).round().clamp(4, 90);
    final colors = look.spark;
    _ps = [
      for (var i = 0; i < n; i++)
        _P(r, look.second != null && i % 3 == 2 ? look.second! : look.particle, colors[i % colors.length]),
    ];
  }

  final GiftLook look;
  final int tier;
  final Animation<double> progress;
  final Alignment origin;
  final double density;
  final bool loop;
  final int seed;
  final double scale;
  late final List<_P> _ps;
  final Paint _paint = Paint()..isAntiAlias = true;

  static final Path _heart = () {
    // Unit heart centred on (0, 0), about 2 × 2.
    return Path()
      ..moveTo(0, 0.75)
      ..cubicTo(-1.1, 0.0, -1.05, -0.95, -0.5, -0.95)
      ..cubicTo(-0.2, -0.95, 0, -0.75, 0, -0.5)
      ..cubicTo(0, -0.75, 0.2, -0.95, 0.5, -0.95)
      ..cubicTo(1.05, -0.95, 1.1, 0.0, 0, 0.75)
      ..close();
  }();

  static final Path _sparkle = () {
    return Path()
      ..moveTo(0, -1)
      ..quadraticBezierTo(0.12, -0.12, 1, 0)
      ..quadraticBezierTo(0.12, 0.12, 0, 1)
      ..quadraticBezierTo(-0.12, 0.12, -1, 0)
      ..quadraticBezierTo(-0.12, -0.12, 0, -1)
      ..close();
  }();

  static final Path _shard = Path()
    ..moveTo(0, -1)
    ..lineTo(0.55, 0.6)
    ..lineTo(-0.45, 0.8)
    ..close();

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final t = progress.value;
    final w = size.width, h = size.height;
    final o = origin.alongSize(size);
    final unit = math.min(w, h);
    final base = (5.0 + tier * 1.6) * scale;

    for (final p in _ps) {
      double u;
      if (loop) {
        u = ((t + p.delay) % 1.0);
      } else {
        u = ((t - p.delay * 0.6) / p.life).clamp(0.0, 1.0);
        if (u <= 0 || u >= 1) continue;
      }
      final fadeIn = math.min(1.0, u / 0.12);
      final fadeOut = u > 0.7 ? (1 - u) / 0.3 : 1.0;
      var alpha = (fadeIn * fadeOut).clamp(0.0, 1.0);
      if (alpha <= 0.01) continue;

      late double x, y, s, rot;
      rot = p.angle + p.spin * u;
      s = base * p.size;
      switch (look.flow) {
        case GiftFlow.rise:
          x = w * (p.x + math.sin(u * math.pi * 2 * p.swayRate + p.angle) * p.sway);
          y = h * (1.04 - u * (0.55 + p.speed * 0.5));
        case GiftFlow.rain:
          x = w * (p.x + math.sin(u * math.pi * 2 * p.swayRate + p.angle) * p.sway);
          y = h * (-0.06 + u * (0.7 + p.speed * 0.45));
        case GiftFlow.burst:
          final d = Curves.easeOutCubic.transform(u) * unit * 0.55 * p.speed;
          x = o.dx + math.cos(p.angle) * d;
          y = o.dy + math.sin(p.angle) * d + u * u * unit * 0.18;
        case GiftFlow.orbit:
          final a = p.angle + u * math.pi * 2 * (0.4 + p.speed * 0.5);
          final rad = unit * (0.16 + p.y * 0.32) * (0.85 + 0.15 * math.sin(u * math.pi));
          final depth = (math.sin(a) + 1) / 2; // 0 back … 1 front
          x = o.dx + math.cos(a) * rad;
          y = o.dy + math.sin(a) * rad * 0.42;
          s *= 0.55 + depth * 0.8;
          alpha *= 0.45 + depth * 0.55;
        case GiftFlow.sweep:
          x = w * (-0.25 + u * (1.4 + p.speed * 0.3));
          y = h * (0.12 + p.y * 0.76);
          rot = 0;
      }
      _paint
        ..color = p.color.withValues(alpha: alpha)
        ..style = PaintingStyle.fill
        ..strokeWidth = 1;
      _draw(canvas, p.shape, Offset(x, y), s, rot, u, p, alpha);
    }
  }

  void _draw(Canvas canvas, GiftParticle shape, Offset at, double s, double rot, double u, _P p, double alpha) {
    switch (shape) {
      case GiftParticle.dot:
        _paint.color = p.color.withValues(alpha: alpha * 0.22);
        canvas.drawCircle(at, s * 0.9, _paint);
        _paint.color = p.color.withValues(alpha: alpha);
        canvas.drawCircle(at, s * 0.35, _paint);
      case GiftParticle.ember:
        final dir = look.flow == GiftFlow.sweep ? const Offset(-1, 0) : const Offset(0, 1);
        _paint
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = s * 0.45
          ..color = p.color.withValues(alpha: alpha * 0.35);
        canvas.drawLine(at, at + dir * s * (look.flow == GiftFlow.sweep ? 6 : 2.4), _paint);
        _paint
          ..style = PaintingStyle.fill
          ..color = p.color.withValues(alpha: alpha);
        canvas.drawCircle(at, s * 0.32, _paint);
      case GiftParticle.bubble:
        _paint
          ..style = PaintingStyle.stroke
          ..strokeWidth = math.max(1, s * 0.16);
        canvas.drawCircle(at, s * (0.5 + u * 0.4), _paint);
        _paint
          ..style = PaintingStyle.fill
          ..color = p.color.withValues(alpha: alpha * 0.6);
        canvas.drawCircle(at.translate(-s * 0.18, -s * 0.18), s * 0.12, _paint);
      case GiftParticle.note:
        _paint.style = PaintingStyle.fill;
        canvas.drawCircle(at, s * 0.34, _paint);
        _paint
          ..style = PaintingStyle.stroke
          ..strokeWidth = math.max(1, s * 0.14)
          ..strokeCap = StrokeCap.round;
        canvas.drawLine(at.translate(s * 0.3, 0), at.translate(s * 0.3, -s * 1.1), _paint);
        canvas.drawLine(at.translate(s * 0.3, -s * 1.1), at.translate(s * 0.75, -s * 0.85), _paint);
      case GiftParticle.heart || GiftParticle.sparkle || GiftParticle.shard:
        final path = switch (shape) {
          GiftParticle.heart => _heart,
          GiftParticle.sparkle => _sparkle,
          _ => _shard,
        };
        final k = shape == GiftParticle.sparkle ? s * (0.7 + 0.3 * math.sin(u * math.pi * 6 + p.angle)) : s * 0.62;
        canvas.save();
        canvas.translate(at.dx, at.dy);
        canvas.rotate(shape == GiftParticle.heart ? math.sin(rot) * 0.35 : rot);
        canvas.scale(k, k);
        canvas.drawPath(path, _paint);
        canvas.restore();
      case GiftParticle.petal:
        canvas.save();
        canvas.translate(at.dx, at.dy);
        canvas.rotate(rot);
        canvas.drawOval(Rect.fromCenter(center: Offset.zero, width: s * 0.75, height: s * 1.35 * math.cos(u * 6 + p.angle).abs().clamp(0.3, 1)), _paint);
        canvas.restore();
      case GiftParticle.confetti:
        canvas.save();
        canvas.translate(at.dx, at.dy);
        canvas.rotate(rot);
        canvas.drawRect(
            Rect.fromCenter(center: Offset.zero, width: s * 0.55, height: s * 1.1 * math.cos(u * 9 + p.angle).abs().clamp(0.15, 1)),
            _paint);
        canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_FieldPainter old) =>
      old.look != look || old.tier != tier || old.progress != progress || old.origin != origin || old.seed != seed || old.loop != loop;
}
