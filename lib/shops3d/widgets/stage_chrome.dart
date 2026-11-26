// The chrome around a live shop stage: frosted glass, the shop and seller
// cards, LIVE and viewer pills, the side buttons, the turntable the product
// floats on, the deal banner and the like counter. Pure presentation: every
// value comes from the caller (shop, live, product, deal), nothing is made up.

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../identity/widgets/oneova_verified_badge.dart';
import '../../shared/theme/app_theme.dart';
import '../models/shop_models.dart';
import 'stage_style.dart';

/// Blur shared by every glass surface on the stage. One value lets Flutter
/// group the backdrop reads ([BackdropGroup]) so many panels cost about one.
const double kStageBlur = 18;

/// Short counts: 980, 1.3K, 24.8K, 125K, 2.1M (no trailing ".0").
String compactCount(int n) {
  String short(double v, String unit) {
    final t = v.toStringAsFixed(v >= 100 ? 0 : 1);
    return '${t.endsWith('.0') ? t.substring(0, t.length - 2) : t}$unit';
  }

  if (n >= 999950) return short(n / 1000000, 'M');
  if (n >= 1000) return short(n / 1000, 'K');
  return '$n';
}

// ───────────────────────────── Glass ─────────────────────────────

/// Frosted glass: blurred backdrop, a soft light-to-dark sheen and a 1 px
/// hairline. Over video it is always dark glass; on a Daylight stage it is
/// light glass.
class StageGlass extends StatelessWidget {
  const StageGlass({
    super.key,
    required this.style,
    required this.child,
    this.padding = const EdgeInsets.all(12),
    this.radius = AppRadius.lg,
    this.tint,
    this.shape = BoxShape.rectangle,
  });

  final StageStyle style;
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;

  /// Optional colour washed into the top edge (e.g. the accent on the buy card).
  final Color? tint;
  final BoxShape shape;

  @override
  Widget build(BuildContext context) {
    final dark = style.dark;
    final top = dark ? AppColors.brandWhite.withValues(alpha: 0.13) : AppColors.lightBackground.withValues(alpha: 0.84);
    final bottom = dark ? AppColors.brandBlack.withValues(alpha: 0.34) : AppColors.lightSurface.withValues(alpha: 0.66);
    final border = dark ? AppColors.brandWhite.withValues(alpha: 0.16) : AppColors.lightTextPrimary.withValues(alpha: 0.08);
    final circle = shape == BoxShape.circle;
    final decoration = BoxDecoration(
      shape: shape,
      borderRadius: circle ? null : BorderRadius.circular(radius),
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [if (tint != null) Color.lerp(top, tint, 0.22)! else top, bottom],
      ),
      border: Border.all(color: border, width: 1),
    );
    final filter = ui.ImageFilter.blur(sigmaX: kStageBlur, sigmaY: kStageBlur);
    final body = DecoratedBox(decoration: decoration, child: Padding(padding: padding, child: child));
    final blurred = BackdropGroup.of(context) != null
        ? BackdropFilter.grouped(filter: filter, child: body)
        : BackdropFilter(filter: filter, child: body);
    return circle ? ClipOval(child: blurred) : ClipRRect(borderRadius: BorderRadius.circular(radius), child: blurred);
  }
}

/// Top and bottom shade over the video so the header, chat and buttons read
/// on any picture. The middle stays clear: the seller and product are the focus.
class StageScrims extends StatelessWidget {
  const StageScrims({super.key, this.strong = true});

  /// Over live video (true) or over the quiet stage backdrop (false).
  final bool strong;

  @override
  Widget build(BuildContext context) {
    final k = strong ? 1.0 : 0.55;
    Color black(double a) => AppColors.brandBlack.withValues(alpha: a * k);
    return IgnorePointer(
      child: Column(
        children: [
          Expanded(
            flex: 26,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [black(0.62), black(0.28), black(0)],
                  stops: const [0, 0.45, 1],
                ),
              ),
            ),
          ),
          const Spacer(flex: 30),
          Expanded(
            flex: 44,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [black(0), black(0.42), black(0.78)],
                  stops: const [0, 0.45, 1],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Glass control that scales down a touch while pressed.
class _Pressable extends StatefulWidget {
  const _Pressable({required this.child, required this.onTap, required this.label});
  final Widget child;
  final VoidCallback? onTap;
  final String label;

  @override
  State<_Pressable> createState() => _PressableState();
}

class _PressableState extends State<_Pressable> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => setState(() => _down = true) : null,
        onTapCancel: enabled ? () => setState(() => _down = false) : null,
        onTapUp: enabled ? (_) => setState(() => _down = false) : null,
        onTap: enabled
            ? () {
                HapticFeedback.lightImpact();
                widget.onTap!();
              }
            : null,
        child: AnimatedScale(
          scale: _down ? 0.95 : 1,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          child: widget.child,
        ),
      ),
    );
  }
}

// ───────────────────────────── Header ─────────────────────────────

/// Picture in a soft rounded square, or the first letter on brand blue.
class StageAvatar extends StatelessWidget {
  const StageAvatar({super.key, required this.url, required this.name, this.size = 36, this.circle = true, this.ring});
  final String url;
  final String name;
  final double size;
  final bool circle;
  final Color? ring;

  @override
  Widget build(BuildContext context) {
    final initial = Center(
      child: Text(
        name.trim().isEmpty ? '?' : name.trim().characters.first.toUpperCase(),
        style: AppTypography.callout(AppColors.brandWhite).copyWith(fontWeight: FontWeight.w800, fontSize: size * 0.4),
      ),
    );
    final pic = url.startsWith('http')
        ? Image.network(
            url,
            fit: BoxFit.cover,
            cacheWidth: (size * 3).round(),
            errorBuilder: (_, _, _) => ColoredBox(color: AppColors.brandBlue, child: initial),
          )
        : ColoredBox(color: AppColors.brandBlue, child: initial);
    final radius = BorderRadius.circular(size * 0.3);
    final clipped = SizedBox(
      width: size,
      height: size,
      child: circle ? ClipOval(child: pic) : ClipRRect(borderRadius: radius, child: pic),
    );
    if (ring == null) return clipped;
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        shape: circle ? BoxShape.circle : BoxShape.rectangle,
        borderRadius: circle ? null : BorderRadius.circular(size * 0.3 + 2),
        border: Border.all(color: ring!, width: 1.6),
      ),
      child: clipped,
    );
  }
}

/// The store line under the shop name: its verification tier, else its
/// first category, else what it is.
String shopTierLine(Shop3D shop) {
  if (shop.verified && shop.verifiedLevel >= 2) return 'Verified Business';
  if (shop.categories.isNotEmpty) return shop.categories.first;
  if (shop.verified) return 'Registered business';
  return '3D shop';
}

/// Top-left: shop logo, name, verified tick and its tier line; opens the store.
class StageShopChip extends StatelessWidget {
  const StageShopChip({super.key, required this.shop, required this.style, this.onTap});
  final Shop3D shop;
  final StageStyle style;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return _Pressable(
      label: 'Open ${shop.name}',
      onTap: onTap,
      child: StageGlass(
        style: style,
        radius: AppRadius.lg,
        padding: const EdgeInsets.fromLTRB(6, 6, 12, 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            shop.avatarUrl.startsWith('http')
                ? StageAvatar(url: shop.avatarUrl, name: shop.name, size: 36, circle: false)
                : Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(11),
                      gradient: const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [AppColors.brandBlue, AppColors.brandPink],
                      ),
                    ),
                    child: const Icon(Icons.storefront_rounded, size: 20, color: AppColors.brandWhite),
                  ),
            const SizedBox(width: 8),
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          shop.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.title3(style.fg).copyWith(fontSize: 15, height: 1.2),
                        ),
                      ),
                      if (shop.verified) ...[
                        const SizedBox(width: 4),
                        OneovaVerifiedBadge(kind: VerifiedKind.business, level: shop.verifiedLevel, size: 14, plainCheck: true),
                      ],
                    ],
                  ),
                  const SizedBox(height: 1),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          shopTierLine(shop),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.caption(style.fgSecondary).copyWith(fontWeight: FontWeight.w500),
                        ),
                      ),
                      if (onTap != null) ...[
                        const SizedBox(width: 2),
                        Icon(Icons.keyboard_arrow_down_rounded, size: 15, color: style.fgSecondary),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Under the shop chip: who is presenting (or who runs the shop when no one
/// is live), their verified tick and what they sell; opens their profile.
class StageSellerCard extends StatelessWidget {
  const StageSellerCard({
    super.key,
    required this.shop,
    required this.style,
    required this.person,
    required this.live,
    this.onTap,
    this.follow,
  });

  final Shop3D shop;
  final StageStyle style;

  /// The seller's public profile; null while loading or when it has none.
  final StagePerson? person;
  final ShopLive? live;
  final VoidCallback? onTap;

  /// Small follow control on the avatar (hidden for the seller themself).
  final Widget? follow;

  @override
  Widget build(BuildContext context) {
    final name = (person?.name.isNotEmpty ?? false) ? person!.name : shop.name;
    final title = live?.title.trim() ?? '';
    final line = title.isNotEmpty
        ? title
        : shop.categories.isNotEmpty
            ? shop.categories.take(2).join(' · ')
            : shop.tagline.trim();
    return _Pressable(
      label: 'Seller $name',
      onTap: onTap,
      child: StageGlass(
        style: style,
        radius: AppRadius.lg,
        padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                StageAvatar(
                  url: person?.photoUrl ?? '',
                  name: name,
                  size: 38,
                  ring: live != null ? AppColors.brandPink : null,
                ),
                if (follow != null) Positioned(right: -3, bottom: -3, child: follow!),
              ],
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    live != null ? 'Live seller' : 'Seller',
                    style: AppTypography.micro(style.fgSecondary).copyWith(fontWeight: FontWeight.w600, letterSpacing: 0.2),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.sectionTitle(style.fg).copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (person?.verified ?? false) ...[
                        const SizedBox(width: 4),
                        OneovaVerifiedBadge(level: person!.level, size: 13),
                      ],
                    ],
                  ),
                  if (line.isNotEmpty)
                    Text(
                      line,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.caption(style.fgSecondary),
                    ),
                ],
              ),
            ),
            if (onTap != null) ...[
              const SizedBox(width: 2),
              Icon(Icons.chevron_right_rounded, size: 18, color: style.fgSecondary),
            ],
          ],
        ),
      ),
    );
  }
}

/// Red LIVE status pill with a softly pulsing dot.
class StageLivePill extends StatefulWidget {
  const StageLivePill({super.key});

  @override
  State<StageLivePill> createState() => _StageLivePillState();
}

class _StageLivePillState extends State<StageLivePill> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.of(context).disableAnimations) {
      _c.value = 1;
    } else if (!_c.isAnimating) {
      _c.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Live now',
      excludeSemantics: true,
      child: Container(
        height: 24,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: AppColors.liveRed,
          borderRadius: BorderRadius.circular(AppRadius.full),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            FadeTransition(
              opacity: Tween(begin: 0.45, end: 1.0).animate(_c),
              child: Container(
                width: 6,
                height: 6,
                decoration: const BoxDecoration(color: AppColors.brandWhite, shape: BoxShape.circle),
              ),
            ),
            const SizedBox(width: 5),
            Text(
              'LIVE',
              style: AppTypography.micro(AppColors.brandWhite).copyWith(fontSize: 10, fontWeight: FontWeight.w900, letterSpacing: 0.8),
            ),
          ],
        ),
      ),
    );
  }
}

/// Glass pill with an eye and the number of people watching.
class StageViewersPill extends StatelessWidget {
  const StageViewersPill({super.key, required this.count, required this.style});
  final int count;
  final StageStyle style;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: '$count watching',
      excludeSemantics: true,
      child: StageGlass(
        style: style,
        radius: AppRadius.full,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: SizedBox(
          height: 22,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.visibility_outlined, size: 12, color: style.fg),
              const SizedBox(width: 4),
              Text(
                compactCount(count),
                style: AppTypography.caption(style.fg).copyWith(
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Round glass button (close, share, more…).
class StageRoundButton extends StatelessWidget {
  const StageRoundButton({
    super.key,
    required this.icon,
    required this.label,
    required this.style,
    this.onTap,
    this.size = 40,
    this.iconColor,
    this.fill,
    this.iconSize,
  });

  final IconData icon;
  final String label;
  final StageStyle style;
  final VoidCallback? onTap;
  final double size;
  final Color? iconColor;

  /// Solid fill instead of glass (the brand-pink gift button).
  final Color? fill;
  final double? iconSize;

  @override
  Widget build(BuildContext context) {
    final glyph = Icon(icon, size: iconSize ?? size * 0.5, color: iconColor ?? style.fg);
    return Tooltip(
      message: label,
      child: _Pressable(
        label: label,
        onTap: onTap,
        child: fill != null
            ? Container(
                width: size,
                height: size,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color.lerp(fill, AppColors.brandWhite, 0.18)!, fill!],
                  ),
                  border: Border.all(color: AppColors.brandWhite.withValues(alpha: 0.22)),
                  boxShadow: [BoxShadow(color: fill!.withValues(alpha: 0.45), blurRadius: 14, offset: const Offset(0, 4))],
                ),
                child: glyph,
              )
            : StageGlass(
                style: style,
                shape: BoxShape.circle,
                padding: EdgeInsets.zero,
                child: SizedBox(width: size - 2, height: size - 2, child: Center(child: glyph)),
              ),
      ),
    );
  }
}

// ───────────────────────────── Side rail ─────────────────────────────

/// Slim rail control: a small round glass button with a tiny label under it.
class StageRailButton extends StatelessWidget {
  const StageRailButton({
    super.key,
    required this.label,
    required this.style,
    required this.visual,
    this.onTap,
    this.badge = 0,
    this.semanticLabel,
    this.size = 38,
  });

  final String label;
  final StageStyle style;
  final Widget visual;
  final VoidCallback? onTap;
  final int badge;
  final String? semanticLabel;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: semanticLabel ?? label,
      child: _Pressable(
        label: semanticLabel ?? label,
        onTap: onTap,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                StageGlass(
                  style: style,
                  shape: BoxShape.circle,
                  padding: EdgeInsets.zero,
                  child: SizedBox(width: size - 2, height: size - 2, child: Center(child: visual)),
                ),
                if (badge > 0)
                  Positioned(
                    right: -3,
                    top: -3,
                    child: Container(
                      constraints: const BoxConstraints(minWidth: 15),
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                      decoration: BoxDecoration(
                        color: AppColors.brandPink,
                        borderRadius: BorderRadius.circular(AppRadius.full),
                        border: Border.all(color: AppColors.brandWhite.withValues(alpha: 0.9), width: 1),
                      ),
                      child: Text(
                        '$badge',
                        textAlign: TextAlign.center,
                        style: AppTypography.micro(AppColors.brandWhite).copyWith(fontWeight: FontWeight.w800, fontSize: 8.5),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 3),
            Text(
              label,
              maxLines: 1,
              softWrap: false,
              style: AppTypography.micro(style.fg).copyWith(
                fontSize: 9,
                fontWeight: FontWeight.w700,
                shadows: [Shadow(color: AppColors.brandBlack.withValues(alpha: 0.7), blurRadius: 4)],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The colour options of a product as a small cluster of real swatches.
class SwatchCluster extends StatelessWidget {
  const SwatchCluster({super.key, required this.colors, this.size = 10});
  final List<Color> colors;
  final double size;

  @override
  Widget build(BuildContext context) {
    final shown = colors.take(4).toList();
    Widget dot(Color c) => Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: c,
            shape: BoxShape.circle,
            border: Border.all(color: AppColors.brandWhite.withValues(alpha: 0.7), width: 1),
          ),
        );
    if (shown.length <= 2) {
      return Row(mainAxisSize: MainAxisSize.min, children: [for (final c in shown) Padding(padding: const EdgeInsets.all(1), child: dot(c))]);
    }
    return SizedBox(
      width: size * 2 + 4,
      child: Wrap(spacing: 2, runSpacing: 2, children: [for (final c in shown) dot(c)]),
    );
  }
}

// ───────────────────────────── Turntable ─────────────────────────────

/// The glowing round platform the product floats on. Rings drift slowly and
/// a light runs around the rim; with [showTurnHint] a "360°" mark with a
/// curved arrow says the product can be turned. Still when the phone asks
/// for reduced motion.
class StageTurntable extends StatefulWidget {
  const StageTurntable({super.key, required this.style, required this.width, this.showTurnHint = true});
  final StageStyle style;
  final double width;
  final bool showTurnHint;

  static double heightFor(double width) => width * 0.46;

  @override
  State<StageTurntable> createState() => _StageTurntableState();
}

class _StageTurntableState extends State<StageTurntable> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 12));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.of(context).disableAnimations) {
      _c.stop();
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.width;
    return IgnorePointer(
      child: RepaintBoundary(
        child: SizedBox(
          width: w,
          height: StageTurntable.heightFor(w),
          child: Stack(
            alignment: Alignment.center,
            children: [
              Positioned.fill(
                child: AnimatedBuilder(
                  animation: _c,
                  builder: (_, _) => CustomPaint(painter: _TurntablePainter(widget.style, _c.value)),
                ),
              ),
              if (widget.showTurnHint)
                Align(
                  alignment: const Alignment(0, 0.18),
                  child: _TurnHint(color: widget.style.dark ? AppColors.brandWhite : AppColors.lightTextPrimary, width: w * 0.36),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TurntablePainter extends CustomPainter {
  _TurntablePainter(this.style, this.t);
  final StageStyle style;

  /// 0 to 1 over one cycle of the controller.
  final double t;

  // Fixed spread for the rising specks (no randomness per frame).
  static const _specks = [0.08, 0.27, 0.41, 0.55, 0.69, 0.83, 0.18, 0.62, 0.92, 0.36];

  @override
  void paint(Canvas canvas, Size size) {
    final accent = style.accent;
    final glowHi = Color.lerp(accent, AppColors.brandWhite, 0.5)!;
    final c = Offset(size.width / 2, size.height * 0.46);
    final top = Rect.fromCenter(center: c, width: size.width * 0.70, height: size.height * 0.36);
    final depth = size.height * 0.10;

    // Light pooled on the floor.
    canvas.drawOval(
      top.inflate(size.width * 0.10).shift(Offset(0, depth)),
      Paint()
        ..color = accent.withValues(alpha: 0.30)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 24),
    );

    // Disc body.
    final sidePaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [AppColors.darkSurfaceHighlight, AppColors.darkBackground],
      ).createShader(Rect.fromLTRB(top.left, top.top, top.right, top.bottom + depth));
    canvas.drawOval(top.shift(Offset(0, depth)), sidePaint);
    canvas.drawRect(Rect.fromLTRB(top.left, top.center.dy, top.right, top.center.dy + depth), sidePaint);
    canvas.drawOval(
      top,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(0, -0.2),
          radius: 0.9,
          colors: [Color.lerp(AppColors.darkSurfaceHighlight, accent, 0.14)!, AppColors.darkBackground],
        ).createShader(top),
    );

    // Contact shadow / reflection right under the model.
    canvas.drawOval(
      Rect.fromCenter(center: c.translate(0, -top.height * 0.06), width: top.width * 0.5, height: top.height * 0.34),
      Paint()
        ..color = AppColors.brandBlack.withValues(alpha: 0.6)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
    );

    // Layered rings turning in opposite directions: dashed arcs on ellipses.
    void dashedRing(Rect r, double phase, int dashes, double fill, double alpha, double width) {
      final step = 2 * math.pi / dashes;
      final p = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = width
        ..color = glowHi.withValues(alpha: alpha);
      for (var i = 0; i < dashes; i++) {
        canvas.drawArc(r, phase + i * step, step * fill, false, p);
      }
    }

    final a = t * 2 * math.pi;
    dashedRing(top.deflate(top.width * 0.08), a, 24, 0.55, 0.45, 1.1);
    dashedRing(top.deflate(top.width * 0.19), -a * 0.6, 10, 0.35, 0.35, 1.0);
    dashedRing(top.inflate(size.width * 0.07).shift(Offset(0, depth * 1.4)), -a * 0.35, 40, 0.5, 0.38, 1.0);

    // Glowing rim: soft glow under a crisp line, and the lit lower edge.
    canvas.drawOval(
      top,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6
        ..color = accent.withValues(alpha: 0.55)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
    );
    canvas.drawOval(
      top,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = glowHi,
    );
    canvas.drawArc(
      top.shift(Offset(0, depth)),
      0.15,
      math.pi - 0.3,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = accent.withValues(alpha: 0.75),
    );

    // Light sweep running round the rim.
    canvas.drawArc(
      top,
      a * 2,
      0.9,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 2.6
        ..shader = SweepGradient(
          startAngle: a * 2,
          endAngle: a * 2 + 0.9,
          colors: [glowHi.withValues(alpha: 0), AppColors.brandWhite],
          tileMode: TileMode.clamp,
        ).createShader(top),
    );

    // A few specks of light drifting up off the disc.
    final speck = Paint();
    for (var i = 0; i < _specks.length; i++) {
      final phase = (t * 3 + i / _specks.length) % 1.0;
      final x = top.left + top.width * (0.12 + 0.76 * _specks[i]);
      final y = c.dy - phase * size.height * 0.6;
      speck.color = glowHi.withValues(alpha: math.sin(phase * math.pi) * 0.55);
      canvas.drawCircle(Offset(x, y), 1.0 + (i % 3) * 0.4, speck);
    }
  }

  @override
  bool shouldRepaint(_TurntablePainter old) => old.t != t || old.style.accent != style.accent;
}

/// "360°" with a curved two-way arrow under it.
class _TurnHint extends StatelessWidget {
  const _TurnHint({required this.color, required this.width});
  final Color color;
  final double width;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '360°',
            style: AppTypography.title3(color).copyWith(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.2,
              shadows: [Shadow(color: AppColors.brandBlack.withValues(alpha: 0.6), blurRadius: 6)],
            ),
          ),
          SizedBox(width: width, height: 10, child: CustomPaint(painter: _ArrowArcPainter(color))),
        ],
      ),
    );
  }
}

class _ArrowArcPainter extends CustomPainter {
  _ArrowArcPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round
      ..color = color.withValues(alpha: 0.9);
    final rect = Rect.fromLTWH(0, -size.height, size.width, size.height * 2);
    canvas.drawArc(rect, 0.25, math.pi - 0.5, false, p);
    // Arrow heads at both ends.
    void head(Offset at, double dir) {
      canvas.drawLine(at, at + Offset(5 * dir, -3), p);
      canvas.drawLine(at, at + Offset(5 * dir, 2.5), p);
    }

    final y = size.height * 0.62;
    head(Offset(size.width * 0.06, y), 1);
    head(Offset(size.width * 0.94, y), -1);
  }

  @override
  bool shouldRepaint(_ArrowArcPainter old) => old.color != color;
}

// ───────────────────────────── Deal banner ─────────────────────────────

/// The shop's running deal: gift tile, the deal's own title, what it gives
/// and a live countdown. Hides itself the moment it ends.
class StageDealBanner extends StatefulWidget {
  const StageDealBanner({super.key, required this.deal, required this.style, this.onTap});
  final LiveDeal deal;
  final StageStyle style;
  final VoidCallback? onTap;

  @override
  State<StageDealBanner> createState() => _StageDealBannerState();
}

class _StageDealBannerState extends State<StageDealBanner> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {});
      if (!widget.deal.endsAt.isAfter(DateTime.now())) _tick?.cancel();
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.style;
    final d = widget.deal;
    final left = d.endsAt.difference(DateTime.now());
    if (left.isNegative || left == Duration.zero) return const SizedBox.shrink();
    String two(int n) => n.toString().padLeft(2, '0');
    final hours = left.inHours.clamp(0, 99);
    final offer = d.productIds.isEmpty ? 'Get ${d.percentOff}% off today' : '${d.percentOff}% off selected items';

    Widget box(String v) => Container(
          width: 30,
          height: 30,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppColors.brandBlack.withValues(alpha: s.dark ? 0.42 : 0.06),
            borderRadius: BorderRadius.circular(AppRadius.sm),
            border: Border.all(color: (s.dark ? AppColors.brandWhite : AppColors.lightTextPrimary).withValues(alpha: 0.14)),
          ),
          child: Text(
            v,
            style: AppTypography.callout(s.fg).copyWith(fontWeight: FontWeight.w800, fontFeatures: const [FontFeature.tabularFigures()]),
          ),
        );
    Widget colon() => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3),
          child: Text(':', style: AppTypography.callout(s.fgSecondary).copyWith(fontWeight: FontWeight.w800)),
        );

    return Semantics(
      label: '${d.title}. $offer. Ends in ${left.inHours} hours ${left.inMinutes % 60} minutes',
      excludeSemantics: true,
      child: _Pressable(
        label: d.title,
        onTap: widget.onTap,
        child: StageGlass(
          style: s,
          radius: AppRadius.lg,
          tint: AppColors.brandPink,
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [AppColors.brandPink, AppColors.brandBlue],
                  ),
                  boxShadow: [BoxShadow(color: AppColors.brandPink.withValues(alpha: 0.4), blurRadius: 12)],
                ),
                child: const Icon(Icons.redeem_rounded, color: AppColors.brandWhite, size: 22),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      d.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.callout(s.fg).copyWith(fontWeight: FontWeight.w700),
                    ),
                    Text(
                      offer,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.small(AppColors.brandPink).copyWith(fontWeight: FontWeight.w800),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              box(two(hours)),
              colon(),
              box(two(left.inMinutes % 60)),
              colon(),
              box(two(left.inSeconds % 60)),
              if (widget.onTap != null) ...[
                const SizedBox(width: 4),
                Icon(Icons.chevron_right_rounded, size: 20, color: s.fgSecondary),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Total likes under the rising hearts.
class StageLikeCount extends StatelessWidget {
  const StageLikeCount({super.key, required this.count, required this.style});
  final int count;
  final StageStyle style;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: '$count likes',
      excludeSemantics: true,
      child: StageGlass(
        style: style,
        radius: AppRadius.full,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.favorite_rounded, size: 12, color: AppColors.brandPink),
            const SizedBox(width: 4),
            Text(
              compactCount(count),
              style: AppTypography.small(style.fg).copyWith(fontWeight: FontWeight.w800, fontFeatures: const [FontFeature.tabularFigures()]),
            ),
          ],
        ),
      ),
    );
  }
}

// ───────────────────────────── Compact top bar ─────────────────────────────

/// One slim glass bar across the top, with nothing said twice:
/// the shop logo (the seller's picture tucked on it), the shop name with its
/// single verified tick, the seller's name with a Follow link under it, then
/// one status pill (LIVE · viewers) and close. Tapping the shop opens the
/// store; tapping the seller line opens their profile.
class StageTopBar extends StatelessWidget {
  const StageTopBar({
    super.key,
    required this.shop,
    required this.style,
    required this.person,
    required this.live,
    this.onShop,
    this.onSeller,
    this.onClose,
    this.follow,
  });

  final Shop3D shop;
  final StageStyle style;
  final StagePerson? person;
  final ShopLive? live;
  final VoidCallback? onShop;
  final VoidCallback? onSeller;
  final VoidCallback? onClose;

  /// Small Follow link after the seller's name (hidden for the seller).
  final Widget? follow;

  @override
  Widget build(BuildContext context) {
    final live = this.live;
    final seller = (person?.name.isNotEmpty ?? false) ? person!.name : shop.name;
    final logo = shop.avatarUrl.startsWith('http')
        ? StageAvatar(url: shop.avatarUrl, name: shop.name, size: 30, circle: false)
        : Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(9),
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [AppColors.brandBlue, AppColors.brandPink],
              ),
            ),
            child: const Icon(Icons.storefront_rounded, size: 16, color: AppColors.brandWhite),
          );

    return StageGlass(
      style: style,
      radius: AppRadius.md,
      padding: const EdgeInsets.fromLTRB(6, 5, 5, 5),
      child: Row(
        children: [
          _Pressable(
            label: 'Open ${shop.name}',
            onTap: onShop,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                logo,
                Positioned(
                  right: -4,
                  bottom: -4,
                  child: Container(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: live != null ? AppColors.brandPink : AppColors.darkSurface, width: 1.5),
                    ),
                    child: StageAvatar(url: person?.photoUrl ?? '', name: seller, size: 15),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _Pressable(
                  label: 'Open ${shop.name}',
                  onTap: onShop,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          shop.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.sectionTitle(style.fg).copyWith(fontWeight: FontWeight.w800, fontSize: 13.5, height: 1.2),
                        ),
                      ),
                      if (shop.verified) ...[
                        const SizedBox(width: 3),
                        OneovaVerifiedBadge(kind: VerifiedKind.business, level: shop.verifiedLevel, size: 11, plainCheck: true),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 1),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: _Pressable(
                        label: 'Seller $seller',
                        onTap: onSeller,
                        child: Text(
                          seller,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.caption(style.fgSecondary).copyWith(fontSize: 10.5, fontWeight: FontWeight.w500),
                        ),
                      ),
                    ),
                    ?follow,
                  ],
                ),
              ],
            ),
          ),
          if (live != null) ...[
            const SizedBox(width: 6),
            StageLiveStatus(count: live.viewerCount, style: style),
          ],
          if (onClose != null) ...[
            const SizedBox(width: 6),
            StageRoundButton(icon: Icons.close_rounded, label: 'Close', style: style, size: 28, iconSize: 16, onTap: onClose),
          ],
        ],
      ),
    );
  }
}

/// One status pill: red LIVE (pulsing dot) joined to the viewer count.
class StageLiveStatus extends StatelessWidget {
  const StageLiveStatus({super.key, required this.count, required this.style});
  final int count;
  final StageStyle style;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Live now, $count watching',
      excludeSemantics: true,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppRadius.full),
          color: AppColors.brandBlack.withValues(alpha: 0.35),
          border: Border.all(color: AppColors.brandWhite.withValues(alpha: 0.14)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const StageLivePill(),
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 0, 8, 0),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.visibility_outlined, size: 11, color: style.fg),
                  const SizedBox(width: 3),
                  Text(
                    compactCount(count),
                    style: AppTypography.caption(style.fg).copyWith(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ───────────────────────────── Deal pill ─────────────────────────────

/// The shop's running deal as a small chip: gift, "25% off" and a live
/// countdown (mm:ss, or h:mm:ss over an hour). Hides itself when it ends.
class StageDealPill extends StatefulWidget {
  const StageDealPill({super.key, required this.deal, this.onTap});
  final LiveDeal deal;
  final VoidCallback? onTap;

  @override
  State<StageDealPill> createState() => _StageDealPillState();
}

class _StageDealPillState extends State<StageDealPill> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {});
      if (!widget.deal.endsAt.isAfter(DateTime.now())) _tick?.cancel();
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.deal;
    final left = d.endsAt.difference(DateTime.now());
    if (left.isNegative || left == Duration.zero) return const SizedBox.shrink();
    String two(int n) => n.toString().padLeft(2, '0');
    final clock = left.inHours > 0
        ? '${left.inHours}:${two(left.inMinutes % 60)}:${two(left.inSeconds % 60)}'
        : '${two(left.inMinutes)}:${two(left.inSeconds % 60)}';
    return Semantics(
      button: widget.onTap != null,
      label: '${d.title}: ${d.percentOff}% off, ends in $clock',
      excludeSemantics: true,
      child: _Pressable(
        label: d.title,
        onTap: widget.onTap,
        child: Container(
          height: 26,
          padding: const EdgeInsets.fromLTRB(7, 0, 4, 0),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.full),
            gradient: const LinearGradient(colors: [AppColors.brandPink, AppColors.brandBlue]),
            border: Border.all(color: AppColors.brandWhite.withValues(alpha: 0.25)),
            boxShadow: [BoxShadow(color: AppColors.brandPink.withValues(alpha: 0.35), blurRadius: 10, offset: const Offset(0, 2))],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.redeem_rounded, size: 14, color: AppColors.brandWhite),
              const SizedBox(width: 4),
              Text(
                '${d.percentOff}% off',
                style: AppTypography.caption(AppColors.brandWhite).copyWith(fontWeight: FontWeight.w800),
              ),
              const SizedBox(width: 5),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: AppColors.brandBlack.withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(AppRadius.full),
                ),
                child: Text(
                  clock,
                  style: AppTypography.micro(AppColors.brandWhite).copyWith(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
