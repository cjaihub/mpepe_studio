// Oneova gifts — how each gift looks and moves (visual only; prices live in
// lib/backend/coins/gift_catalog.dart and on the server).
//
// Every colour is derived from the two brand colours in AppColors, so gifts
// always read as Oneova: deep blue, hot pink, and light made from them.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../backend/coins/gift_catalog.dart';
import '../../shared/theme/app_theme.dart';

/// Shapes the particle field can draw.
enum GiftParticle { dot, sparkle, heart, petal, confetti, shard, bubble, ember, note }

/// How particles travel.
enum GiftFlow {
  /// Up from below, drifting.
  rise,

  /// Out from the gift in every direction.
  burst,

  /// Down from the top, swaying.
  rain,

  /// Circling the gift.
  orbit,

  /// Fast streaks across the screen.
  sweep,
}

/// Gift categories in the picker (derived from the gift's tier).
enum GiftShelf {
  heritage('Heritage', Icons.diversity_3_rounded),
  sweet('Sweet', Icons.favorite_rounded),
  party('Party', Icons.celebration_rounded),
  shine('Shine', Icons.auto_awesome_rounded),
  legend('Legend', Icons.workspace_premium_rounded);

  const GiftShelf(this.label, this.icon);
  final String label;
  final IconData icon;
}

/// Light, mid and deep colour of one gift, plus its particles.
@immutable
class GiftLook {
  const GiftLook({
    required this.light,
    required this.mid,
    required this.deep,
    required this.particle,
    required this.flow,
    this.second,
    this.tagline = '',
  });

  final Color light;
  final Color mid;
  final Color deep;
  final GiftParticle particle;
  final GiftFlow flow;

  /// Optional second particle mixed in for richer gifts.
  final GiftParticle? second;
  final String tagline;

  List<Color> get spark => [light, mid, AppColors.brandWhite];
}

/// Brand-derived tones.
class GiftTones {
  GiftTones._();
  static final Color blueLight = Color.lerp(AppColors.brandBlue, AppColors.brandWhite, 0.45)!;
  static final Color blueGlow = Color.lerp(AppColors.brandBlue, AppColors.brandWhite, 0.22)!;
  static final Color blueDeep = Color.lerp(AppColors.brandBlue, AppColors.brandBlack, 0.55)!;
  static final Color pinkLight = Color.lerp(AppColors.brandPink, AppColors.brandWhite, 0.4)!;
  static final Color pinkDeep = Color.lerp(AppColors.brandPink, AppColors.brandBlack, 0.5)!;
  static final Color violet = Color.lerp(AppColors.brandBlue, AppColors.brandPink, 0.5)!;
  static final Color violetLight = Color.lerp(violet, AppColors.brandWhite, 0.4)!;
  static final Color violetDeep = Color.lerp(violet, AppColors.brandBlack, 0.55)!;

  /// Sheet and stage surfaces (always dark, like the live studio).
  static final Color sheetTop = Color.lerp(AppColors.darkSurface, AppColors.brandBlue, 0.10)!;
  static const Color sheetBottom = AppColors.darkBackground;
  static final Color tile = Color.lerp(AppColors.darkSurfaceHighlight, AppColors.brandBlue, 0.06)!;
  static final Color tileBorder = AppColors.brandWhite.withValues(alpha: 0.08);
  static const Color text = AppColors.brandWhite;
  static const Color textDim = AppColors.textSecondary;
  static const Color textFaint = AppColors.textMuted;
}

GiftLook _pink(GiftParticle p, GiftFlow f, {GiftParticle? second, String tagline = ''}) => GiftLook(
    light: GiftTones.pinkLight, mid: AppColors.brandPink, deep: GiftTones.pinkDeep, particle: p, flow: f, second: second, tagline: tagline);
GiftLook _blue(GiftParticle p, GiftFlow f, {GiftParticle? second, String tagline = ''}) => GiftLook(
    light: GiftTones.blueLight, mid: GiftTones.blueGlow, deep: GiftTones.blueDeep, particle: p, flow: f, second: second, tagline: tagline);
GiftLook _duo(GiftParticle p, GiftFlow f, {GiftParticle? second, String tagline = ''}) => GiftLook(
    light: GiftTones.violetLight, mid: GiftTones.violet, deep: GiftTones.violetDeep, particle: p, flow: f, second: second, tagline: tagline);

final Map<String, GiftLook> _looks = {
  'rose': _pink(GiftParticle.petal, GiftFlow.rain, tagline: 'A falling-petal hello'),
  'thumbs': _blue(GiftParticle.bubble, GiftFlow.burst, tagline: 'Pops a ring of cheers'),
  'spark': _duo(GiftParticle.sparkle, GiftFlow.burst, tagline: 'A quick flash of light'),
  'coffee': _blue(GiftParticle.bubble, GiftFlow.rise, tagline: 'Warm bubbles rising'),
  'heart': _pink(GiftParticle.heart, GiftFlow.rise, tagline: 'Hearts float up the screen'),
  'icecream': _pink(GiftParticle.confetti, GiftFlow.rain, second: GiftParticle.dot, tagline: 'Sprinkles everywhere'),
  'star': _duo(GiftParticle.sparkle, GiftFlow.orbit, second: GiftParticle.dot, tagline: 'Stars circle the gift'),
  'fire': _pink(GiftParticle.ember, GiftFlow.rise, second: GiftParticle.sparkle, tagline: 'Neon embers climb'),
  'balloon': _duo(GiftParticle.confetti, GiftFlow.rise, second: GiftParticle.bubble, tagline: 'A party lifts off'),
  'music': _blue(GiftParticle.note, GiftFlow.burst, second: GiftParticle.bubble, tagline: 'A beat drops on stage'),
  'crown': _duo(GiftParticle.sparkle, GiftFlow.rain, second: GiftParticle.shard, tagline: 'Crowned in light'),
  'rocket': _blue(GiftParticle.ember, GiftFlow.sweep, second: GiftParticle.sparkle, tagline: 'Launches across the screen'),
  'trophy': _duo(GiftParticle.confetti, GiftFlow.burst, second: GiftParticle.sparkle, tagline: 'A champion’s confetti'),
  'diamond': _blue(GiftParticle.shard, GiftFlow.burst, second: GiftParticle.sparkle, tagline: 'Prism shards burst out'),
  'car': _pink(GiftParticle.ember, GiftFlow.sweep, second: GiftParticle.shard, tagline: 'A neon speed run'),
  'castle': _duo(GiftParticle.sparkle, GiftFlow.burst, second: GiftParticle.confetti, tagline: 'Fireworks over the castle'),
  'galaxy': _duo(GiftParticle.dot, GiftFlow.orbit, second: GiftParticle.sparkle, tagline: 'A whole galaxy turns'),
  // Heritage
  'cowrie': _pink(GiftParticle.petal, GiftFlow.burst, second: GiftParticle.dot, tagline: 'A lucky shell for wealth'),
  'chai': _pink(GiftParticle.bubble, GiftFlow.rise, tagline: 'Spiced warmth, steaming'),
  'sunrise': _duo(GiftParticle.ember, GiftFlow.rise, second: GiftParticle.sparkle, tagline: 'Dawn breaks over the plains'),
  'djembe': _blue(GiftParticle.bubble, GiftFlow.burst, second: GiftParticle.note, tagline: 'Every beat sends a ripple'),
  'kente': _duo(GiftParticle.confetti, GiftFlow.rain, second: GiftParticle.shard, tagline: 'Woven ribbons fall in brand colours'),
  'beads': _pink(GiftParticle.dot, GiftFlow.orbit, second: GiftParticle.sparkle, tagline: 'A ring of beads circles them'),
  'baobab': _blue(GiftParticle.petal, GiftFlow.rain, second: GiftParticle.sparkle, tagline: 'Ancient tree, falling blossoms'),
  'shield': _pink(GiftParticle.shard, GiftFlow.burst, second: GiftParticle.ember, tagline: 'Stands guard with pride'),
  'kilimanjaro': _duo(GiftParticle.sparkle, GiftFlow.rain, second: GiftParticle.dot, tagline: 'Snow and stars over the summit'),
};

GiftLook giftLook(GiftType g) => _looks[g.id] ?? _duo(GiftParticle.sparkle, GiftFlow.burst);

GiftShelf giftShelf(GiftType g) => g.heritage
    ? GiftShelf.heritage
    : const [GiftShelf.sweet, GiftShelf.party, GiftShelf.shine, GiftShelf.legend][g.tier.clamp(0, 3)];

/// Rarity by price, shown on heritage gifts too (they keep their own shelf).
GiftShelf giftRarity(GiftType g) => const [GiftShelf.sweet, GiftShelf.party, GiftShelf.shine, GiftShelf.legend][g.tier.clamp(0, 3)];

/// What the receiver will see, in plain words.
String giftShowLabel(GiftType g) => switch (g.tier) {
      3 => 'Full-screen show',
      2 => 'Big stage moment',
      1 => 'Pop + streak',
      _ => 'Streak banner',
    };

/// True when the phone asks for fewer animations (Android "Remove
/// animations", iOS "Reduce motion"). Gifts then show as calm cards: no
/// particles, rays or flying, just a short fade.
bool giftCalm(BuildContext context) => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

String formatCoins(int n) {
  final s = n.abs().toString();
  final b = StringBuffer(n < 0 ? '-' : '');
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return b.toString();
}

/// Oneova's coin: a blue-to-pink disc with a bright ring and an "O" mark.
class OneovaCoin extends StatelessWidget {
  const OneovaCoin({super.key, this.size = 16});
  final double size;

  @override
  Widget build(BuildContext context) => CustomPaint(size: Size.square(size), painter: const _CoinPainter());
}

class _CoinPainter extends CustomPainter {
  const _CoinPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2;
    final rect = Rect.fromCircle(center: c, radius: r);
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppColors.brandPink, AppColors.brandBlue],
        ).createShader(rect),
    );
    canvas.drawCircle(
      c,
      r * 0.78,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1, r * 0.14)
        ..color = AppColors.brandWhite.withValues(alpha: 0.85),
    );
    canvas.drawCircle(
      c,
      r * 0.34,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1, r * 0.16)
        ..color = AppColors.brandWhite,
    );
    canvas.drawCircle(
      c.translate(-r * 0.38, -r * 0.42),
      r * 0.16,
      Paint()..color = AppColors.brandWhite.withValues(alpha: 0.55),
    );
  }

  @override
  bool shouldRepaint(_CoinPainter oldDelegate) => false;
}
