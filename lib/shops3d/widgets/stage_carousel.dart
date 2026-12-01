import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/shop_models.dart';
import 'stage_chrome.dart';
import 'stage_side_models.dart';
import 'stage_style.dart';

/// The shop's products on the stage as a carousel: the current one big on
/// the glowing turntable in the centre, the previous and next ones small on
/// either side. Swipe sideways to move along; items grow as they reach the
/// centre and shrink as they leave. Only the centre item is interactive.
///
/// Gestures: a sideways swipe anywhere moves the carousel; a sideways drag on
/// the centre platform turns the centre model instead ([onTurnStart] etc.).
/// Vertical swipes are left alone so the shops feed keeps scrolling.
class StageCarousel extends StatefulWidget {
  const StageCarousel({
    super.key,
    required this.products,
    required this.index,
    required this.onIndex,
    required this.style,
    required this.tableWidth,
    required this.centre,
    required this.side,
    this.onTapCentre,
    this.onTurnStart,
    this.onTurnUpdate,
    this.onTurnEnd,
    this.topInset = 0,
    this.sideLift = 0,
    this.sideModels = false,
  });

  final List<ShopProduct> products;

  /// The product in the centre (set by the parent, e.g. when the seller puts
  /// another product on air).
  final int index;

  /// The buyer settled on another product.
  final ValueChanged<int> onIndex;
  final StageStyle style;

  /// Width of the centre turntable; the model area scales with it.
  final double tableWidth;

  /// The interactive centre view (the live 3D), shown once the carousel settles.
  final Widget Function(ShopProduct p) centre;

  /// A passive view for side items (and the centre while moving).
  final Widget Function(ShopProduct p) side;
  final VoidCallback? onTapCentre;
  final VoidCallback? onTurnStart;
  final ValueChanged<double>? onTurnUpdate;
  final VoidCallback? onTurnEnd;

  /// Space kept free above the centre model (for a hint chip).
  final double topInset;

  /// How far side items stand higher than the centre one (they read as
  /// further back, and clear what sits under the stage's edges).
  final double sideLift;

  /// Draw the side products as small spinning 3D (one shared web view) once
  /// the carousel settles; off = their photos.
  final bool sideModels;

  /// Height the carousel needs for a given turntable width.
  static double heightFor(double tableWidth) => tableWidth * 0.92 + StageTurntable.heightFor(tableWidth) * 0.78;

  /// Side items, relative to the centre one.
  static const double sideScale = 0.52;

  @override
  State<StageCarousel> createState() => _StageCarouselState();
}

class _StageCarouselState extends State<StageCarousel> with SingleTickerProviderStateMixin {
  late double _page = widget.index.toDouble();
  late final AnimationController _snap = AnimationController.unbounded(vsync: this)..addListener(_onSnap);
  bool _dragging = false;

  // Side model files on screen / that failed (those keep their photo).
  final Set<String> _sideReady = {};
  final Set<String> _sideFailed = {};

  int get _count => widget.products.length;
  bool get _settled => !_dragging && !_snap.isAnimating && (_page - _page.roundToDouble()).abs() < 0.001;

  void _onSnap() => setState(() => _page = _snap.value);

  @override
  void didUpdateWidget(StageCarousel old) {
    super.didUpdateWidget(old);
    if (widget.index != old.index && widget.index != _page.round() && !_dragging) _animateTo(widget.index);
    if (_page > _count - 1) _page = math.max(0, _count - 1).toDouble();
  }

  @override
  void dispose() {
    _snap.dispose();
    super.dispose();
  }

  void _animateTo(int i) {
    final target = i.clamp(0, math.max(0, _count - 1)).toDouble();
    _snap
      ..value = _page
      ..animateTo(target, duration: const Duration(milliseconds: 360), curve: Curves.easeOutCubic).whenComplete(() {
        if (!mounted) return;
        final settled = target.round();
        if (settled != widget.index) {
          HapticFeedback.selectionClick();
          widget.onIndex(settled);
        }
        setState(() {});
      });
  }

  double _spacing(double width) => width * 0.37;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth;
        final spacing = _spacing(width);
        final tableW = widget.tableWidth;
        final tableH = StageTurntable.heightFor(tableW);
        final modelH = math.max(60.0, box.maxHeight - tableH * 0.78 - widget.topInset);
        // Sides are scaled down, so lifting them never pushes them off the top.
        final centreX = width / 2;
        final bodyH = modelH + tableH * 0.78;
        final settledOn = _page.round();

        // The small 3D side products, drawn together in one shared view.
        SideModelSlot? sideSlot(int i) {
          if (!widget.sideModels || i < 0 || i >= _count) return null;
          final p = widget.products[i];
          final src = sideModelUrl(p);
          if (src == null || _sideFailed.contains(src)) return null;
          const s = StageCarousel.sideScale;
          final cx = centreX + (i - settledOn) * spacing;
          final bottom = widget.sideLift + tableH * 0.5 * s;
          final h = modelH * s;
          return SideModelSlot(
            product: p,
            rect: Rect.fromLTWH(cx - tableW * s / 2, box.maxHeight - bottom - h, tableW * s, h),
          );
        }

        final leftSlot = sideSlot(settledOn - 1);
        final rightSlot = sideSlot(settledOn + 1);
        final sideView = leftSlot == null && rightSlot == null
            ? null
            : Positioned.fill(
                child: Visibility(
                  visible: _settled,
                  maintainState: true,
                  child: DelayedGate(
                    delay: const Duration(milliseconds: 900),
                    child: StageSideModels(
                      left: leftSlot,
                      right: rightSlot,
                      style: widget.style,
                      onReady: (src) {
                        if (mounted && _sideReady.add(src)) setState(() {});
                      },
                      onFailed: (src) {
                        if (mounted && _sideFailed.add(src)) setState(() {});
                      },
                    ),
                  ),
                ),
              );
        bool drawnBySide(ShopProduct p) {
          final src = sideModelUrl(p);
          return _settled &&
              src != null &&
              _sideReady.contains(src) &&
              (leftSlot?.product.id == p.id || rightSlot?.product.id == p.id);
        }

        // Draw far items first so the centre one sits in front.
        final visible = <int>[
          for (var i = _page.floor() - 1; i <= _page.ceil() + 1; i++)
            if (i >= 0 && i < _count) i,
        ]..sort((a, b) => (b - _page).abs().compareTo((a - _page).abs()));

        Widget slot(int i) {
          final p = widget.products[i];
          final offset = i - _page;
          final d = offset.abs().clamp(0.0, 1.0);
          final scale = lerpDouble(1, StageCarousel.sideScale, d)!;
          final fade = offset.abs() > 1 ? (2 - offset.abs()).clamp(0.0, 1.0) : 1.0;
          final isCentre = i == _page.round() && d < 0.5;
          final live = isCentre && _settled;
          final x = centreX + offset * spacing;

          final body = SizedBox(
            width: tableW,
            height: bodyH,
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.bottomCenter,
              children: [
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Opacity(
                    opacity: lerpDouble(1, 0.7, d)!,
                    child: StageTurntable(style: widget.style, width: tableW, showTurnHint: isCentre && p.has3d),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: tableH * 0.5,
                  height: modelH,
                  child: live
                      ? widget.centre(p)
                      // The shared side view draws this one in 3D; keep its photo out of the way.
                      : (!isCentre && drawnBySide(p) ? const SizedBox.shrink() : IgnorePointer(child: widget.side(p))),
                ),
                // The centre platform turns the centre model.
                if (isCentre && p.has3d && widget.onTurnUpdate != null)
                  Positioned(
                    left: tableW * 0.1,
                    right: tableW * 0.1,
                    bottom: 0,
                    height: tableH,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onHorizontalDragStart: (_) => widget.onTurnStart?.call(),
                      onHorizontalDragUpdate: (u) => widget.onTurnUpdate?.call(u.delta.dx),
                      onHorizontalDragEnd: (_) => widget.onTurnEnd?.call(),
                    ),
                  ),
              ],
            ),
          );

          return Positioned(
            left: x - tableW / 2,
            bottom: d * widget.sideLift,
            child: Opacity(
              opacity: fade * lerpDouble(1, 0.85, d)!,
              child: Transform.scale(
                scale: scale,
                alignment: Alignment.bottomCenter,
                child: Semantics(
                  button: true,
                  selected: isCentre,
                  label: isCentre ? p.name : 'Show ${p.name}',
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      if (isCentre) {
                        widget.onTapCentre?.call();
                      } else {
                        _animateTo(i);
                      }
                    },
                    child: body,
                  ),
                ),
              ),
            ),
          );
        }

        // Opaque: the models inside ignore touches, so the carousel itself
        // must own the whole area for swipes to land.
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: _count < 2
              ? null
              : (_) {
                  _snap.stop();
                  setState(() => _dragging = true);
                },
          onHorizontalDragUpdate: _count < 2
              ? null
              : (u) => setState(() => _page = (_page - u.delta.dx / spacing).clamp(-0.25, _count - 0.75)),
          onHorizontalDragEnd: _count < 2
              ? null
              : (e) {
                  _dragging = false;
                  final v = e.primaryVelocity ?? 0;
                  // A flick moves one item even when the finger travelled less than half.
                  final target = v.abs() > 350 ? (v < 0 ? _page.floor() + 1 : _page.ceil() - 1) : _page.round();
                  _animateTo(target);
                },
          // Side platforms, then the side models standing on them, then the centre in front.
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              for (final i in visible)
                if (i != settledOn) slot(i),
              ?sideView,
              for (final i in visible)
                if (i == settledOn) slot(i),
            ],
          ),
        );
      },
    );
  }
}
