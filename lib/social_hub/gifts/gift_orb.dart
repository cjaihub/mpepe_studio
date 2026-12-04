// Oneova gifts — the gift artwork: a glass orb with the gift's mark inside,
// rings that grow with the gift's tier and, when [animate] is on, a slow
// float, a turning halo and twinkling satellites.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../backend/coins/gift_catalog.dart';
import '../../shared/theme/app_theme.dart';
import 'gift_glyphs.dart';
import 'gift_look.dart';

class GiftOrb extends StatefulWidget {
  const GiftOrb({super.key, required this.gift, this.size = 56, this.animate = false, this.glow = 1});
  final GiftType gift;
  final double size;
  final bool animate;

  /// 0 = flat (dense grids), 1 = full glow.
  final double glow;

  @override
  State<GiftOrb> createState() => _GiftOrbState();
}

class _GiftOrbState extends State<GiftOrb> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 4200));

  bool _calm = false;
  bool get _animate => widget.animate && !_calm;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _calm = giftCalm(context);
    _sync();
  }

  @override
  void didUpdateWidget(GiftOrb old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    if (_animate && !_c.isAnimating) {
      _c.repeat();
    } else if (!_animate && _c.isAnimating) {
      _c.stop();
      _c.value = 0;
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final look = giftLook(widget.gift);
    final s = widget.size;
    return RepaintBoundary(
      child: SizedBox.square(
        dimension: s,
        child: AnimatedBuilder(
          animation: _c,
          builder: (_, child) {
            final t = _c.value;
            final bob = _animate ? math.sin(t * math.pi * 2) * s * 0.035 : 0.0;
            return Stack(alignment: Alignment.center, clipBehavior: Clip.none, children: [
              CustomPaint(
                size: Size.square(s),
                painter: _OrbPainter(look: look, tier: widget.gift.tier, t: t, glow: widget.glow, animate: _animate),
              ),
              Transform.translate(offset: Offset(0, bob), child: child),
            ]);
          },
          child: _Mark(gift: widget.gift, look: look, size: s),
        ),
      ),
    );
  }
}

class _Mark extends StatelessWidget {
  const _Mark({required this.gift, required this.look, required this.size});
  final GiftType gift;
  final GiftLook look;
  final double size;

  @override
  Widget build(BuildContext context) {
    if (gift.art != null) {
      return Padding(
        padding: EdgeInsets.only(top: size * 0.02),
        child: GiftGlyph(art: gift.art!, size: size * 0.44, shadow: look.deep),
      );
    }
    return _icon();
  }

  Widget _icon() => ShaderMask(
        blendMode: BlendMode.srcIn,
        shaderCallback: (r) => LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [AppColors.brandWhite, Color.lerp(look.light, AppColors.brandWhite, 0.4)!],
        ).createShader(r),
        child: Icon(
          gift.icon,
          size: size * 0.46,
          color: AppColors.brandWhite,
          shadows: [Shadow(color: look.deep.withValues(alpha: 0.7), blurRadius: size * 0.08, offset: Offset(0, size * 0.02))],
        ),
      );
}

class _OrbPainter extends CustomPainter {
  _OrbPainter({required this.look, required this.tier, required this.t, required this.glow, required this.animate});
  final GiftLook look;
  final int tier;
  final double t;
  final double glow;
  final bool animate;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2;
    final core = r * 0.66;
    final p = Paint()..isAntiAlias = true;

    // Outer glow.
    if (glow > 0) {
      p.shader = RadialGradient(colors: [
        look.mid.withValues(alpha: 0.42 * glow),
        look.mid.withValues(alpha: 0.0),
      ]).createShader(Rect.fromCircle(center: c, radius: r));
      canvas.drawCircle(c, r, p);
    }

    // Legend: a turning sweep halo.
    if (tier >= 3) {
      canvas.save();
      canvas.translate(c.dx, c.dy);
      canvas.rotate(t * math.pi * 2);
      p.shader = SweepGradient(colors: [
        look.light.withValues(alpha: 0),
        look.light.withValues(alpha: 0.85),
        AppColors.brandPink.withValues(alpha: 0.0),
        GiftTones.blueLight.withValues(alpha: 0.8),
        look.light.withValues(alpha: 0),
      ]).createShader(Rect.fromCircle(center: Offset.zero, radius: core * 1.32));
      p
        ..style = PaintingStyle.stroke
        ..strokeWidth = r * 0.07;
      canvas.drawCircle(Offset.zero, core * 1.26, p);
      canvas.restore();
      p.style = PaintingStyle.fill;
    }

    // Glass core.
    final coreRect = Rect.fromCircle(center: c, radius: core);
    p.shader = RadialGradient(
      center: const Alignment(-0.35, -0.45),
      radius: 1.05,
      colors: [look.light, look.mid, look.deep],
      stops: const [0.0, 0.5, 1.0],
    ).createShader(coreRect);
    canvas.drawCircle(c, core, p);

    // Rim light.
    p
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [AppColors.brandWhite.withValues(alpha: 0.75), AppColors.brandWhite.withValues(alpha: 0.05)],
      ).createShader(coreRect)
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(1, r * 0.035);
    canvas.drawCircle(c, core - p.strokeWidth / 2, p);
    p
      ..shader = null
      ..style = PaintingStyle.fill;

    // Gloss.
    canvas.save();
    canvas.clipPath(Path()..addOval(coreRect));
    p.color = AppColors.brandWhite.withValues(alpha: 0.22);
    canvas.drawOval(Rect.fromCenter(center: c.translate(-core * 0.18, -core * 0.55), width: core * 1.3, height: core * 0.7), p);
    // A light sweep that crosses the glass while animating.
    if (animate) {
      final sx = -core * 1.6 + ((t * 1.6) % 1.0) * core * 3.2;
      p.shader = LinearGradient(colors: [
        AppColors.brandWhite.withValues(alpha: 0),
        AppColors.brandWhite.withValues(alpha: 0.28),
        AppColors.brandWhite.withValues(alpha: 0),
      ]).createShader(Rect.fromCenter(center: c.translate(sx, 0), width: core * 0.6, height: core * 2));
      canvas.save();
      canvas.translate(c.dx + sx, c.dy);
      canvas.rotate(0.45);
      canvas.drawRect(Rect.fromCenter(center: Offset.zero, width: core * 0.45, height: core * 2.6), p);
      canvas.restore();
      p.shader = null;
    }
    canvas.restore();

    // Tier rings.
    if (tier >= 1) {
      p
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1, r * 0.025)
        ..color = look.light.withValues(alpha: 0.55);
      canvas.drawCircle(c, core * 1.14, p);
    }
    if (tier >= 2) {
      // Tilted orbit ring with satellites.
      final ring = Rect.fromCenter(center: c, width: r * 1.9, height: r * 0.62);
      canvas.save();
      canvas.translate(c.dx, c.dy);
      canvas.rotate(-0.38);
      canvas.translate(-c.dx, -c.dy);
      p
        ..strokeWidth = math.max(1, r * 0.03)
        ..color = AppColors.brandWhite.withValues(alpha: 0.35);
      canvas.drawOval(ring, p);
      p.style = PaintingStyle.fill;
      final n = tier >= 3 ? 3 : 2;
      for (var i = 0; i < n; i++) {
        final a = t * math.pi * 2 + i * math.pi * 2 / n;
        final pt = Offset(c.dx + math.cos(a) * ring.width / 2, c.dy + math.sin(a) * ring.height / 2);
        final front = math.sin(a) > 0;
        if (!front) continue; // behind the glass
        p.color = (i.isEven ? AppColors.brandPink : GiftTones.blueLight).withValues(alpha: 0.95);
        canvas.drawCircle(pt, r * 0.07, p);
        p.color = AppColors.brandWhite.withValues(alpha: 0.8);
        canvas.drawCircle(pt, r * 0.03, p);
      }
      canvas.restore();
    }

    // Twinkles.
    if (animate && tier >= 1) {
      p.style = PaintingStyle.fill;
      for (var i = 0; i < 3 + tier; i++) {
        final ph = (t * (1.3 + i * 0.21) + i * 0.37) % 1.0;
        final tw = math.sin(ph * math.pi);
        final a = i * 2.1 + 0.6;
        final d = r * (0.78 + (i % 2) * 0.16);
        final at = Offset(c.dx + math.cos(a) * d, c.dy + math.sin(a) * d);
        p.color = AppColors.brandWhite.withValues(alpha: 0.9 * tw);
        _star(canvas, at, r * 0.09 * tw, p);
      }
    }
  }

  void _star(Canvas canvas, Offset at, double s, Paint p) {
    if (s <= 0.2) return;
    final path = Path()
      ..moveTo(at.dx, at.dy - s)
      ..quadraticBezierTo(at.dx, at.dy, at.dx + s, at.dy)
      ..quadraticBezierTo(at.dx, at.dy, at.dx, at.dy + s)
      ..quadraticBezierTo(at.dx, at.dy, at.dx - s, at.dy)
      ..quadraticBezierTo(at.dx, at.dy, at.dx, at.dy - s);
    canvas.drawPath(path, p);
  }

  @override
  bool shouldRepaint(_OrbPainter old) => old.t != t || old.look != look || old.tier != tier || old.glow != glow || old.animate != animate;
}
