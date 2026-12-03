import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../shared/theme/app_theme.dart';

/// The four Oneova card colours, all made from the brand blue and pink.
class CardPalette {
  CardPalette._();

  static const ids = ['ocean', 'midnight', 'bloom', 'aurora'];

  static String label(String id) => switch (id) {
        'midnight' => 'Midnight',
        'bloom' => 'Bloom',
        'aurora' => 'Aurora',
        _ => 'Ocean',
      };

  static List<Color> colours(String id) {
    final blue = AppColors.brandBlue;
    final pink = AppColors.brandPink;
    final light = Color.lerp(blue, Colors.white, 0.28)!;
    final deep = Color.lerp(blue, Colors.black, 0.55)!;
    return switch (id) {
      'midnight' => [Color.lerp(blue, Colors.black, 0.82)!, Color.lerp(blue, Colors.black, 0.62)!, Color.lerp(pink, Colors.black, 0.7)!],
      'bloom' => [pink, Color.lerp(pink, blue, 0.55)!, deep],
      'aurora' => [light, blue, Color.lerp(pink, blue, 0.35)!],
      _ => [light, blue, deep],
    };
  }
}

/// The front of an Oneova card: brand mark, chip, tap-to-pay sign, the last
/// four digits, the name and expiry. Never a full card number.
class OneovaCardFace extends StatelessWidget {
  const OneovaCardFace({
    super.key,
    required this.colour,
    required this.nameOnCard,
    this.last4,
    this.expiry,
    this.test = false,
    this.frozen = false,
    this.brand = 'visa',
    this.child,
  });

  final String colour;
  final String nameOnCard;
  final String? last4;
  final String? expiry;
  final bool test;
  final bool frozen;
  final String brand;

  /// Replaces the bottom rows (used by the details view on the card's back).
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final colours = CardPalette.colours(colour);
    return AspectRatio(
      aspectRatio: 1.586,
      child: LayoutBuilder(builder: (context, box) {
        final s = box.maxWidth / 340; // scale everything with the card width
        return Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22 * s),
            gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: colours),
            boxShadow: [BoxShadow(color: colours[1].withValues(alpha: 0.38), blurRadius: 26 * s, offset: Offset(0, 12 * s))],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(22 * s),
            child: Stack(children: [
              Positioned.fill(child: CustomPaint(painter: _LoopPainter())),
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.white.withValues(alpha: 0.10), Colors.transparent],
                    ),
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(20 * s, 18 * s, 20 * s, 16 * s),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Icon(Icons.all_inclusive_rounded, color: Colors.white, size: 22 * s),
                    SizedBox(width: 6 * s),
                    Text('Oneova', style: GoogleFonts.inter(color: Colors.white, fontSize: 17 * s, fontWeight: FontWeight.w800, letterSpacing: -0.3)),
                    const Spacer(),
                    if (test) _Pill(text: 'TEST CARD', scale: s),
                    SizedBox(width: 8 * s),
                    Icon(Icons.contactless_rounded, color: Colors.white.withValues(alpha: 0.9), size: 24 * s),
                  ]),
                  SizedBox(height: 18 * s),
                  _Chip(scale: s),
                  const Spacer(),
                  child ??
                      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(
                          '••••  ••••  ••••  ${last4 ?? '••••'}',
                          style: GoogleFonts.robotoMono(color: Colors.white, fontSize: 17 * s, fontWeight: FontWeight.w600, letterSpacing: 1.2),
                        ),
                        SizedBox(height: 10 * s),
                        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                          Expanded(
                            child: Text(
                              nameOnCard.isEmpty ? 'YOUR NAME' : nameOnCard,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.inter(color: Colors.white.withValues(alpha: 0.92), fontSize: 12.5 * s, fontWeight: FontWeight.w700, letterSpacing: 1.1),
                            ),
                          ),
                          if (expiry != null) ...[
                            Text(expiry!, style: GoogleFonts.robotoMono(color: Colors.white.withValues(alpha: 0.92), fontSize: 12.5 * s, fontWeight: FontWeight.w600)),
                            SizedBox(width: 14 * s),
                          ],
                          Text(
                            brand == 'mastercard' ? 'Mastercard' : 'VISA',
                            style: GoogleFonts.inter(color: Colors.white, fontSize: 21 * s, fontWeight: FontWeight.w900, fontStyle: FontStyle.italic, letterSpacing: -0.5),
                          ),
                        ]),
                      ]),
                ]),
              ),
              if (frozen)
                Positioned.fill(
                  child: Container(
                    color: Colors.white.withValues(alpha: 0.22),
                    alignment: Alignment.center,
                    child: Container(
                      padding: EdgeInsets.symmetric(horizontal: 14 * s, vertical: 8 * s),
                      decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.45), borderRadius: BorderRadius.circular(999)),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.ac_unit_rounded, color: Colors.white, size: 18 * s),
                        SizedBox(width: 6 * s),
                        Text('Frozen', style: GoogleFonts.inter(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 14 * s)),
                      ]),
                    ),
                  ),
                ),
            ]),
          ),
        );
      }),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.text, required this.scale});
  final String text;
  final double scale;

  @override
  Widget build(BuildContext context) => Container(
        padding: EdgeInsets.symmetric(horizontal: 8 * scale, vertical: 3 * scale),
        decoration: BoxDecoration(color: AppColors.brandPink, borderRadius: BorderRadius.circular(999)),
        child: Text(text, style: GoogleFonts.inter(color: Colors.white, fontSize: 9.5 * scale, fontWeight: FontWeight.w900, letterSpacing: 0.8)),
      );
}

/// The card chip, drawn in soft white so it sits on every colour.
class _Chip extends StatelessWidget {
  const _Chip({required this.scale});
  final double scale;

  @override
  Widget build(BuildContext context) => Container(
        width: 42 * scale,
        height: 31 * scale,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(7 * scale),
          gradient: LinearGradient(colors: [Colors.white.withValues(alpha: 0.85), Colors.white.withValues(alpha: 0.55)]),
        ),
        child: CustomPaint(painter: _ChipLines()),
      );
}

class _ChipLines extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = Colors.black.withValues(alpha: 0.18)
      ..strokeWidth = 1
      ..style = PaintingStyle.stroke;
    final w = size.width, h = size.height;
    canvas.drawLine(Offset(0, h / 3), Offset(w, h / 3), p);
    canvas.drawLine(Offset(0, 2 * h / 3), Offset(w, 2 * h / 3), p);
    canvas.drawLine(Offset(w / 2, 0), Offset(w / 2, h / 3), p);
    canvas.drawLine(Offset(w / 2, 2 * h / 3), Offset(w / 2, h), p);
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(w / 2, h / 2), width: w * 0.34, height: h / 3), const Radius.circular(3)), p);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Oneova's loop: wide, thin rings that echo the brand mark across the card.
class _LoopPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width * 0.004;
    final c1 = Offset(size.width * 0.78, size.height * 0.62);
    final c2 = Offset(size.width * 1.02, size.height * 0.62);
    for (var i = 0; i < 7; i++) {
      final r = size.width * (0.10 + i * 0.055);
      p.color = Colors.white.withValues(alpha: 0.10 - i * 0.011);
      canvas.drawCircle(c1, r, p);
      canvas.drawCircle(c2, r, p);
    }
    final glow = Paint()
      ..shader = RadialGradient(colors: [Colors.white.withValues(alpha: 0.16), Colors.transparent])
          .createShader(Rect.fromCircle(center: Offset(size.width * 0.12, size.height * 0.05), radius: size.width * 0.6));
    canvas.drawCircle(Offset(size.width * 0.12, size.height * 0.05), size.width * 0.6, glow);
    // A faint diagonal sheen.
    canvas.save();
    canvas.rotate(-math.pi / 9);
    canvas.drawRect(
      Rect.fromLTWH(size.width * 0.1, size.height * 0.55, size.width * 1.2, size.height * 0.10),
      Paint()..color = Colors.white.withValues(alpha: 0.04),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
