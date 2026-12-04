// Oneova gifts — how gifts play when they land.
//
// GiftShowController queues incoming gifts and merges streaks: the same
// person sending the same gift again bumps one counter instead of stacking
// new animations. GiftShowLayer draws:
//  · streak lanes (left): one capsule per sender + gift, with a live ×count
//  · the stage (centre): one gift moment at a time, bigger gifts first; it
//    speeds up when many gifts are waiting so nobody waits long.
//
// Stage moments grow with the gift's tier:
//  0  a quick pop (personal gifts only; in lives tier 0 stays in the lanes)
//  1  pop + particle burst under the gift
//  2  big moment: light rays, the gift flies in, its particles fill the view
//  3  legend: the screen dims, shock rings, the gift spins in in 3D, heavy
//     particles and a title card

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../backend/coins/gift_catalog.dart';
import '../../shared/theme/app_theme.dart';
import 'gift_look.dart';
import 'gift_orb.dart';
import 'gift_particles.dart';

@immutable
class GiftShowEvent {
  const GiftShowEvent({
    required this.senderId,
    required this.senderName,
    required this.gift,
    this.senderAvatar = '',
    this.qty = 1,
    this.toName,
    this.message = '',
    this.received,
  });

  final String senderId;
  final String senderName;
  final String senderAvatar;
  final GiftType gift;
  final int qty;

  /// Set when the gift went to someone other than the viewer's host.
  final String? toName;

  /// Personal gifts: the sender's note.
  final String message;

  /// Personal gifts: coins the receiver got.
  final int? received;

  String get key => '$senderId|${gift.id}|${toName ?? ''}';
}

/// One streak lane: a sender + gift with a running count.
class GiftLane {
  GiftLane(this.event) : count = event.qty;
  GiftShowEvent event;
  int count;
  int bump = 0;
  DateTime lastAt = DateTime.now();
  bool leaving = false;
}

/// One stage moment.
class GiftStageItem {
  GiftStageItem(this.event, this.serial) : combo = event.qty;
  GiftShowEvent event;
  final int serial;
  int combo;
  int bump = 0;
  int received = 0;
}

class GiftShowController extends ChangeNotifier {
  GiftShowController({this.lanes = true, this.stageMinTier = 1, this.maxLanes = 2});

  /// Show streak lanes (lives). Personal gifts use the stage only.
  final bool lanes;

  /// Smallest tier that gets a stage moment.
  final int stageMinTier;
  final int maxLanes;

  /// Effects off (viewer setting): lanes only.
  bool effects = true;

  final List<GiftLane> activeLanes = [];
  final List<GiftShowEvent> _lanePending = [];
  final List<GiftStageItem> _stageQueue = [];
  GiftStageItem? stage;
  int _serial = 0;
  int skipSerial = 0;
  Timer? _tick;
  bool _disposed = false;

  static const _laneHold = Duration(milliseconds: 3400);

  int get waiting => _stageQueue.length;

  /// 1 = normal speed; lower = faster when a queue builds up.
  double get pace => waiting > 4 ? 0.55 : waiting > 2 ? 0.7 : waiting > 0 ? 0.85 : 1;

  void add(GiftShowEvent e) {
    if (_disposed) return;
    if (lanes) _addLane(e);
    if (effects && e.gift.tier >= stageMinTier) _addStage(e);
    _haptic(e.gift.tier);
    _ensureTick();
    notifyListeners();
  }

  void _haptic(int tier) {
    switch (tier) {
      case 0:
        HapticFeedback.selectionClick();
      case 1:
        HapticFeedback.lightImpact();
      case 2:
        HapticFeedback.mediumImpact();
      default:
        HapticFeedback.heavyImpact();
    }
  }

  void _addLane(GiftShowEvent e) {
    for (final l in activeLanes) {
      if (l.event.key == e.key && !l.leaving) {
        l
          ..count += e.qty
          ..bump += 1
          ..event = e
          ..lastAt = DateTime.now();
        return;
      }
    }
    final live = activeLanes.where((l) => !l.leaving).length;
    if (live < maxLanes) {
      activeLanes.add(GiftLane(e));
      return;
    }
    for (var i = 0; i < _lanePending.length; i++) {
      final p = _lanePending[i];
      if (p.key == e.key) {
        _lanePending[i] = GiftShowEvent(
          senderId: p.senderId,
          senderName: p.senderName,
          senderAvatar: p.senderAvatar,
          gift: p.gift,
          qty: p.qty + e.qty,
          toName: p.toName,
        );
        return;
      }
    }
    _lanePending.add(e);
    if (_lanePending.length > 12) {
      // Drop the smallest, oldest waiting gift from the lanes (it still
      // counted on the server and in the gift list).
      var drop = 0;
      for (var i = 1; i < _lanePending.length; i++) {
        if (_lanePending[i].gift.coins * _lanePending[i].qty < _lanePending[drop].gift.coins * _lanePending[drop].qty) drop = i;
      }
      _lanePending.removeAt(drop);
    }
  }

  void _addStage(GiftShowEvent e) {
    final cur = stage;
    if (cur != null && cur.event.key == e.key) {
      cur
        ..combo += e.qty
        ..bump += 1
        ..event = e
        ..received += e.received ?? 0;
      return;
    }
    for (final q in _stageQueue) {
      if (q.event.key == e.key) {
        q
          ..combo += e.qty
          ..received += e.received ?? 0;
        return;
      }
    }
    final item = GiftStageItem(e, ++_serial)..received = e.received ?? 0;
    // Bigger gifts go first; same tier keeps arrival order.
    final at = _stageQueue.indexWhere((q) => q.event.gift.tier < e.gift.tier);
    if (at < 0) {
      _stageQueue.add(item);
    } else {
      _stageQueue.insert(at, item);
    }
    if (_stageQueue.length > 16) _stageQueue.removeLast();
    if (stage == null) _nextStage();
  }

  void _nextStage() {
    stage = _stageQueue.isEmpty ? null : _stageQueue.removeAt(0);
  }

  /// Called by the layer when a stage moment has finished.
  void stageDone(int serial) {
    if (_disposed || stage?.serial != serial) return;
    _nextStage();
    notifyListeners();
  }

  /// Tap to skip the current moment.
  void skip() {
    skipSerial++;
    notifyListeners();
  }

  void _ensureTick() {
    _tick ??= Timer.periodic(const Duration(milliseconds: 250), (_) => _onTick());
  }

  void _onTick() {
    if (_disposed) return;
    var changed = false;
    final now = DateTime.now();
    for (final l in [...activeLanes]) {
      if (!l.leaving && now.difference(l.lastAt) > _laneHold) {
        l.leaving = true;
        changed = true;
      } else if (l.leaving && now.difference(l.lastAt) > _laneHold + const Duration(milliseconds: 380)) {
        activeLanes.remove(l);
        changed = true;
      }
    }
    while (_lanePending.isNotEmpty && activeLanes.where((l) => !l.leaving).length < maxLanes) {
      activeLanes.add(GiftLane(_lanePending.removeAt(0)));
      changed = true;
    }
    if (activeLanes.isEmpty && _lanePending.isEmpty && stage == null) {
      _tick?.cancel();
      _tick = null;
    }
    if (changed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _tick?.cancel();
    super.dispose();
  }
}

/// Draws a [GiftShowController]. Put it in a Stack over the screen; it does
/// not take touches unless [onTapStage] is set.
class GiftShowLayer extends StatelessWidget {
  const GiftShowLayer({
    super.key,
    required this.controller,
    this.laneBottom = 260,
    this.laneLeft = 10,
    this.tapToSkip = false,
  });

  final GiftShowController controller;
  final double laneBottom;
  final double laneLeft;
  final bool tapToSkip;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final s = controller.stage;
          // Two lanes of ~58 px sit above laneBottom; keep the gift above them.
          final reserve = controller.lanes ? laneBottom + controller.maxLanes * 48.0 + 8 : 0.0;
          return Stack(children: [
            if (s != null)
              Positioned.fill(
                child: tapToSkip
                    ? GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: controller.skip,
                        child: _StageRunner(key: ValueKey(s.serial), controller: controller, item: s, reserveBottom: reserve),
                      )
                    : IgnorePointer(child: _StageRunner(key: ValueKey(s.serial), controller: controller, item: s, reserveBottom: reserve)),
              ),
            if (controller.lanes)
              Positioned(
                left: laneLeft,
                bottom: laneBottom,
                child: IgnorePointer(
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    for (final l in controller.activeLanes) _LaneCard(key: ValueKey(l.event.key), lane: l),
                  ]),
                ),
              ),
          ]);
        },
      );
}

// ─── Stage ───────────────────────────────────────────────────────────────────

Duration _stageLength(int tier) => Duration(milliseconds: const [1700, 2000, 2800, 4000][tier.clamp(0, 3)]);

class _StageRunner extends StatefulWidget {
  const _StageRunner({super.key, required this.controller, required this.item, this.reserveBottom = 0});
  final GiftShowController controller;
  final GiftStageItem item;
  final double reserveBottom;

  @override
  State<_StageRunner> createState() => _StageRunnerState();
}

class _StageRunnerState extends State<_StageRunner> with SingleTickerProviderStateMixin {
  late final AnimationController _c;
  late int _bump = widget.item.bump;
  late int _skip = widget.controller.skipSerial;

  @override
  void initState() {
    super.initState();
    // Calm mode keeps every moment short, whatever the gift.
    final calm = WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.disableAnimations;
    final base = calm ? const Duration(milliseconds: 1600) : _stageLength(widget.item.event.gift.tier);
    _c = AnimationController(vsync: this, duration: base * widget.controller.pace);
    if (widget.item.event.gift.tier >= 3) {
      Future.delayed(const Duration(milliseconds: 280), HapticFeedback.heavyImpact);
    }
    _c.forward().whenComplete(() {
      if (mounted) widget.controller.stageDone(widget.item.serial);
    });
    widget.controller.addListener(_onChange);
  }

  void _onChange() {
    if (widget.controller.skipSerial != _skip) {
      _skip = widget.controller.skipSerial;
      _c.animateTo(1, duration: const Duration(milliseconds: 260));
      return;
    }
    if (widget.item.bump != _bump) {
      _bump = widget.item.bump;
      // A streak is still coming in: keep the moment on screen.
      if (_c.value > 0.62) _c.value = 0.5;
      setState(() {});
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChange);
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GiftCinematic(item: widget.item, animation: _c, reserveBottom: widget.reserveBottom);
}

/// One gift moment, driven by [animation] (0 → 1).
class GiftCinematic extends StatelessWidget {
  const GiftCinematic({super.key, required this.item, required this.animation, this.reserveBottom = 0});
  final GiftStageItem item;
  final Animation<double> animation;

  /// Space at the bottom kept clear of the gift and its sender card (the
  /// streak lanes and live comments live there). Light and particles still
  /// fill the whole screen.
  final double reserveBottom;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final size = box.biggest.isFinite ? box.biggest : MediaQuery.sizeOf(context);
        return _build(context, size);
      });

  Widget _build(BuildContext context, Size size) {
    final g = item.event.gift;
    final look = giftLook(g);
    final tier = g.tier;
    final calm = giftCalm(context);
    final room = math.max(260.0, size.height - reserveBottom);
    final orbSize = math.min(
      math.min(size.width * 0.56, room * 0.5),
      const [84.0, 96.0, 128.0, 164.0][tier.clamp(0, 3)],
    );
    // Gift in the middle of the free room (or a little above centre when the
    // whole screen is free), sender card under it, legend title above it.
    final orbCy = reserveBottom > 0 ? room * 0.5 - 12 : size.height * 0.38;
    final half = math.max(1.0, size.height / 2);
    Alignment at(double py) => Alignment(0, (py / half - 1).clamp(-1.0, 1.0));
    final orbAlign = at(orbCy);
    final plateY = at(orbCy + orbSize * 0.5 + 34).y;
    final titleY = at(orbCy - orbSize * 0.5 - 22).y;

    Animation<double> part(double a, double b, [Curve curve = Curves.linear]) =>
        CurvedAnimation(parent: animation, curve: Interval(a, b, curve: curve));

    return Material(
      type: MaterialType.transparency,
      child: Stack(fit: StackFit.expand, children: [
        // 1 · backdrop
        if (tier >= 2 && !calm)
          AnimatedBuilder(
            animation: animation,
            builder: (_, _) {
              final t = animation.value;
              final fade = t < 0.1 ? t / 0.1 : (t > 0.86 ? (1 - t) / 0.14 : 1.0);
              return Opacity(
                opacity: fade.clamp(0.0, 1.0),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: orbAlign,
                      radius: 1.1,
                      colors: [
                        look.mid.withValues(alpha: tier >= 3 ? 0.34 : 0.22),
                        AppColors.brandBlack.withValues(alpha: tier >= 3 ? 0.62 : 0.28),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        // 2 · light rays
        if (tier >= 2 && !calm)
          Align(
            alignment: orbAlign,
            child: AnimatedBuilder(
              animation: animation,
              builder: (_, _) {
                final t = animation.value;
                final o = t < 0.18 ? t / 0.18 : (t > 0.8 ? (1 - t) / 0.2 : 1.0);
                return Opacity(
                  opacity: o.clamp(0.0, 1.0) * 0.9,
                  child: Transform.rotate(
                    angle: t * math.pi * 0.7,
                    child: CustomPaint(size: Size.square(orbSize * 2.6), painter: _RaysPainter(look: look, beams: tier >= 3 ? 16 : 10)),
                  ),
                );
              },
            ),
          ),
        // 3 · shock rings (legend)
        if (tier >= 3 && !calm)
          Align(
            alignment: orbAlign,
            child: AnimatedBuilder(
              animation: animation,
              builder: (_, _) => CustomPaint(
                size: Size.square(orbSize * 3.2),
                painter: _ShockPainter(t: animation.value, look: look),
              ),
            ),
          ),
        // 4 · particles (none in calm mode)
        if (!calm)
          Positioned.fill(
            child: GiftParticleField(
              gift: g,
              progress: part(tier >= 2 ? 0.12 : 0.05, 1),
              origin: orbAlign,
              density: tier == 0 ? 0.8 : 1,
              seed: item.serial,
            ),
          ),
        if (g.id == 'castle' && !calm) ...[
          // Extra fireworks over the castle.
          Positioned.fill(child: GiftParticleField(gift: g, progress: part(0.3, 0.85), origin: const Alignment(-0.55, -0.6), density: 0.5, seed: item.serial + 1)),
          Positioned.fill(child: GiftParticleField(gift: g, progress: part(0.45, 1), origin: const Alignment(0.6, -0.5), density: 0.5, seed: item.serial + 2)),
        ],
        // 5 · the gift
        Align(
          alignment: orbAlign,
          child: AnimatedBuilder(
            animation: animation,
            builder: (_, child) => calm ? _calmFade(child!, animation.value) : _orbMotion(child!, animation.value, tier, g, size),
            child: GiftOrb(gift: g, size: orbSize, animate: true),
          ),
        ),
        // 6 · legend title
        if (tier >= 3)
          Align(
            alignment: Alignment(0, titleY),
            child: FadeTransition(
              opacity: _inOut(part(0.12, 1)),
              child: _LegendTitle(look: look, animation: part(0.12, 0.4, Curves.easeOutCubic)),
            ),
          ),
        // 7 · who sent it
        Align(
          alignment: Alignment(0, plateY),
          child: AnimatedBuilder(
            animation: animation,
            builder: (_, child) {
              final t = animation.value;
              if (calm) return _calmFade(child!, t);
              final inT = Curves.easeOutBack.transform(((t - 0.12) / 0.22).clamp(0.0, 1.0));
              final out = t > 0.86 ? (1 - t) / 0.14 : 1.0;
              return Opacity(
                opacity: (inT.clamp(0.0, 1.0) * out).clamp(0.0, 1.0),
                child: Transform.translate(offset: Offset(0, 36 * (1 - inT)), child: child),
              );
            },
            child: _SenderPlate(item: item, look: look),
          ),
        ),
      ]),
    );
  }

  static Animation<double> _inOut(Animation<double> a) => a.drive(TweenSequence([
        TweenSequenceItem(tween: Tween(begin: 0.0, end: 1.0), weight: 15),
        TweenSequenceItem(tween: ConstantTween(1.0), weight: 70),
        TweenSequenceItem(tween: Tween(begin: 1.0, end: 0.0), weight: 15),
      ]));

  /// Calm mode: fade in, hold, fade out. Nothing moves.
  static Widget _calmFade(Widget child, double t) {
    final o = t < 0.12 ? t / 0.12 : (t > 0.86 ? (1 - t) / 0.14 : 1.0);
    return Opacity(opacity: o.clamp(0.0, 1.0), child: child);
  }

  Widget _orbMotion(Widget orb, double t, int tier, GiftType g, Size screen) {
    final out = t > 0.84 ? Curves.easeInCubic.transform((t - 0.84) / 0.16) : 0.0;
    switch (tier) {
      case >= 3:
        // Spin in on Y, settle, then lift away.
        final inT = Curves.easeOutCubic.transform((t / 0.28).clamp(0.0, 1.0));
        final spin = (1 - inT) * math.pi * 1.5;
        final breathe = 1 + math.sin(t * math.pi * 6) * 0.025;
        final fromSide = g.flowIsSweep ? -screen.width * (1 - inT) : 0.0;
        final m = Matrix4.identity()
          ..setEntry(3, 2, 0.0016)
          ..translateByDouble(fromSide, -out * screen.height * 0.35, 0, 1)
          ..rotateY(spin)
          ..scaleByDouble((0.25 + 0.75 * inT) * breathe * (1 - out * 0.4), (0.25 + 0.75 * inT) * breathe * (1 - out * 0.4), 1, 1);
        return Opacity(opacity: (1 - out).clamp(0.0, 1.0), child: Transform(alignment: Alignment.center, transform: m, child: orb));
      case 2:
        // Fly up from below with a tilt, then lift away.
        final inT = Curves.easeOutBack.transform((t / 0.3).clamp(0.0, 1.0));
        final tilt = math.sin(t * math.pi * 3) * 0.12 * (1 - out);
        final fromSide = g.flowIsSweep ? -screen.width * 0.8 * (1 - inT) : 0.0;
        final m = Matrix4.identity()
          ..setEntry(3, 2, 0.0012)
          ..translateByDouble(fromSide, screen.height * 0.45 * (1 - inT) - out * screen.height * 0.3, 0, 1)
          ..rotateX(tilt)
          ..rotateZ(tilt * 0.5)
          ..scaleByDouble(0.5 + 0.5 * inT, 0.5 + 0.5 * inT, 1, 1);
        return Opacity(opacity: (1 - out).clamp(0.0, 1.0), child: Transform(alignment: Alignment.center, transform: m, child: orb));
      default:
        // Pop with a squash, float, fade up.
        final pop = Curves.elasticOut.transform((t / 0.4).clamp(0.0, 1.0));
        final sq = 1 + math.sin((t / 0.4).clamp(0.0, 1.0) * math.pi) * 0.12;
        return Opacity(
          opacity: (1 - out).clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, -out * 80 - t * 18),
            child: Transform.scale(scaleX: (0.2 + 0.8 * pop) / sq, scaleY: (0.2 + 0.8 * pop) * sq, child: orb),
          ),
        );
    }
  }
}

extension on GiftType {
  bool get flowIsSweep => giftLook(this).flow == GiftFlow.sweep;
}

class _RaysPainter extends CustomPainter {
  _RaysPainter({required this.look, required this.beams});
  final GiftLook look;
  final int beams;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2;
    final p = Paint()
      ..shader = RadialGradient(colors: [
        look.light.withValues(alpha: 0.55),
        look.mid.withValues(alpha: 0.18),
        look.mid.withValues(alpha: 0),
      ], stops: const [0, 0.45, 1]).createShader(Rect.fromCircle(center: c, radius: r));
    final step = math.pi * 2 / beams;
    for (var i = 0; i < beams; i++) {
      final a = i * step;
      final wdt = i.isEven ? 0.07 : 0.035;
      final path = Path()
        ..moveTo(c.dx, c.dy)
        ..lineTo(c.dx + r * math.cos(a - wdt), c.dy + r * math.sin(a - wdt))
        ..lineTo(c.dx + r * math.cos(a + wdt), c.dy + r * math.sin(a + wdt))
        ..close();
      canvas.drawPath(path, p);
    }
  }

  @override
  bool shouldRepaint(_RaysPainter old) => old.look != look || old.beams != beams;
}

class _ShockPainter extends CustomPainter {
  _ShockPainter({required this.t, required this.look});
  final double t;
  final GiftLook look;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2;
    final p = Paint()..style = PaintingStyle.stroke;
    for (var i = 0; i < 3; i++) {
      final u = ((t - 0.06 - i * 0.07) / 0.32).clamp(0.0, 1.0);
      if (u <= 0 || u >= 1) continue;
      final e = Curves.easeOutCubic.transform(u);
      p
        ..strokeWidth = 10 * (1 - e) + 1
        ..color = (i == 1 ? AppColors.brandPink : look.light).withValues(alpha: (1 - u) * 0.8);
      canvas.drawCircle(c, r * (0.2 + 0.8 * e), p);
    }
  }

  @override
  bool shouldRepaint(_ShockPainter old) => old.t != t;
}

class _LegendTitle extends StatelessWidget {
  const _LegendTitle({required this.look, required this.animation});
  final GiftLook look;
  final Animation<double> animation;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: animation,
        builder: (_, _) {
          final t = animation.value;
          return Transform.scale(
            scale: 1.6 - 0.6 * t,
            child: ShaderMask(
              blendMode: BlendMode.srcIn,
              shaderCallback: (r) => LinearGradient(colors: [look.light, AppColors.brandWhite, GiftTones.pinkLight]).createShader(r),
              child: Text(
                'LEGEND GIFT',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 2 + 6 * t,
                  color: AppColors.brandWhite,
                ),
              ),
            ),
          );
        },
      );
}

class _SenderPlate extends StatelessWidget {
  const _SenderPlate({required this.item, required this.look});
  final GiftStageItem item;
  final GiftLook look;

  @override
  Widget build(BuildContext context) {
    final e = item.event;
    final big = e.gift.tier >= 2;
    final what = e.received != null ? 'sent you ${e.gift.label}' : 'sent ${e.gift.label}${e.toName != null ? ' to ${e.toName}' : ''}';
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 360),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
          margin: const EdgeInsets.symmetric(horizontal: 20),
          padding: const EdgeInsets.fromLTRB(5, 5, 16, 5),
          decoration: BoxDecoration(
            gradient: LinearGradient(colors: [look.deep.withValues(alpha: 0.92), AppColors.darkBackground.withValues(alpha: 0.82)]),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: look.light.withValues(alpha: 0.35)),
            boxShadow: [BoxShadow(color: look.mid.withValues(alpha: 0.35), blurRadius: 22)],
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            GiftAvatar(url: e.senderAvatar, name: e.senderName, size: big ? 34 : 30, ring: look),
            const SizedBox(width: 10),
            Flexible(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(e.senderName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: big ? 15 : 13.5, fontWeight: FontWeight.w900, color: AppColors.brandWhite)),
                Text(what,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: big ? 12.5 : 11.5, fontWeight: FontWeight.w600, color: look.light)),
              ]),
            ),
            if (item.combo > 1) ...[
              const SizedBox(width: 10),
              ComboCount(count: item.combo, bump: item.bump, size: big ? 24 : 20, look: look),
            ],
          ]),
        ),
        if (e.message.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 28),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: AppColors.darkBackground.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: AppColors.brandWhite.withValues(alpha: 0.12)),
            ),
            child: Text('“${e.message}”',
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 17, height: 1.3, fontWeight: FontWeight.w700, color: AppColors.brandWhite)),
          ),
        ],
        if (item.received > 0) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: AppColors.brandBlue.withValues(alpha: 0.85),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const OneovaCoin(size: 13),
              const SizedBox(width: 5),
              Text('+${formatCoins(item.received)} coins for you',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: AppColors.brandWhite)),
            ]),
          ),
        ],
      ]),
    );
  }
}

/// "×12" that punches every time the streak grows, with a ring flash on
/// milestones (10, 25, 50, 99, then every 100).
class ComboCount extends StatelessWidget {
  const ComboCount({super.key, required this.count, required this.bump, required this.look, this.size = 24});
  final int count;
  final int bump;
  final GiftLook look;
  final double size;

  static bool milestone(int n) => n == 10 || n == 25 || n == 50 || n == 99 || (n >= 100 && n % 100 == 0);

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        key: ValueKey(bump),
        tween: Tween(begin: 0, end: 1),
        duration: const Duration(milliseconds: 520),
        builder: (_, t, _) {
          final punch = 1 + (1 - Curves.elasticOut.transform(t)) * 0.55;
          return Stack(clipBehavior: Clip.none, alignment: Alignment.center, children: [
            if (milestone(count) && t < 1)
              Container(
                width: size * (1 + t * 2.2),
                height: size * (1 + t * 2.2),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: look.light.withValues(alpha: (1 - t) * 0.9), width: 3 * (1 - t) + 0.5),
                ),
              ),
            Transform.scale(
              scale: punch,
              child: ShaderMask(
                blendMode: BlendMode.srcIn,
                shaderCallback: (r) => LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [AppColors.brandWhite, look.light, AppColors.brandPink],
                ).createShader(r),
                child: Text.rich(
                  TextSpan(children: [
                    TextSpan(text: '×', style: TextStyle(fontSize: size * 0.62)),
                    TextSpan(text: '$count'),
                  ]),
                  style: TextStyle(
                    fontSize: size,
                    height: 1,
                    fontWeight: FontWeight.w900,
                    fontStyle: FontStyle.italic,
                    color: AppColors.brandWhite,
                    shadows: [Shadow(color: look.deep, blurRadius: 6, offset: const Offset(0, 2))],
                  ),
                ),
              ),
            ),
          ]);
        },
      );
}

class GiftAvatar extends StatelessWidget {
  const GiftAvatar({super.key, required this.url, required this.name, required this.size, this.ring});
  final String url;
  final String name;
  final double size;
  final GiftLook? ring;

  @override
  Widget build(BuildContext context) {
    final initial = name.trim().isEmpty ? '?' : name.trim().characters.first.toUpperCase();
    final net = url.startsWith('http');
    final inner = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: AppColors.darkSurfaceHighlight,
        image: net ? DecorationImage(image: NetworkImage(url), fit: BoxFit.cover) : null,
      ),
      alignment: Alignment.center,
      child: net ? null : Text(initial, style: TextStyle(fontSize: size * 0.42, fontWeight: FontWeight.w800, color: AppColors.brandWhite)),
    );
    if (ring == null) return inner;
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: SweepGradient(colors: [ring!.light, AppColors.brandPink, AppColors.brandBlue, ring!.light]),
      ),
      child: inner,
    );
  }
}

// ─── Streak lanes ────────────────────────────────────────────────────────────

class _LaneCard extends StatelessWidget {
  const _LaneCard({super.key, required this.lane});
  final GiftLane lane;

  @override
  Widget build(BuildContext context) {
    final e = lane.event;
    final look = giftLook(e.gift);
    final next = const [10, 25, 50, 99].firstWhere((m) => m > lane.count, orElse: () => ((lane.count ~/ 100) + 1) * 100);
    final prev = const [0, 10, 25, 50, 99].lastWhere((m) => m <= lane.count, orElse: () => (lane.count ~/ 100) * 100);
    final meter = ((lane.count - prev) / (next - prev)).clamp(0.0, 1.0);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: lane.leaving ? 0 : 1),
      duration: Duration(milliseconds: lane.leaving ? 320 : 520),
      curve: lane.leaving ? Curves.easeIn : Curves.easeOutBack,
      builder: (_, t, child) => Opacity(
        opacity: t.clamp(0.0, 1.0),
        child: Transform.translate(offset: Offset(-120 * (1 - t), 0), child: child),
      ),
      child: Padding(
        padding: const EdgeInsets.only(top: 6),
        child: SizedBox(
          height: 42,
          child: Stack(clipBehavior: Clip.none, children: [
            Container(
              width: 206,
              height: 38,
              margin: const EdgeInsets.only(top: 2),
              padding: const EdgeInsets.fromLTRB(3, 3, 46, 3),
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: [look.deep.withValues(alpha: 0.95), look.deep.withValues(alpha: 0.55), AppColors.darkBackground.withValues(alpha: 0.0)], stops: const [0, 0.65, 1]),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Stack(children: [
                Row(children: [
                  GiftAvatar(url: e.senderAvatar, name: e.senderName, size: 28, ring: look),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(e.senderName,
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w900, color: AppColors.brandWhite)),
                      Text('${e.gift.label}${e.toName != null ? ' → ${e.toName}' : ''}',
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: look.light)),
                    ]),
                  ),
                ]),
                // Streak meter toward the next milestone.
                Positioned(
                  left: 34,
                  right: 0,
                  bottom: 0,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(end: meter),
                      duration: const Duration(milliseconds: 300),
                      builder: (_, m, _) => FractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        widthFactor: m,
                        child: Container(height: 2.5, decoration: BoxDecoration(gradient: LinearGradient(colors: [look.light, AppColors.brandPink]))),
                      ),
                    ),
                  ),
                ),
              ]),
            ),
            // The gift pops out of the capsule.
            Positioned(
              left: 158,
              top: -3,
              child: TweenAnimationBuilder<double>(
                key: ValueKey('orb${lane.bump}'),
                tween: Tween(begin: 0, end: 1),
                duration: const Duration(milliseconds: 420),
                builder: (_, t, child) => Transform.scale(scale: 1 + (1 - Curves.easeOutBack.transform(t)) * 0.35, child: child),
                child: GiftOrb(gift: e.gift, size: 46, glow: 0.8),
              ),
            ),
            if (lane.count > 1)
              Positioned(
                left: 208,
                top: 9,
                child: ComboCount(count: lane.count, bump: lane.bump, look: look, size: 22),
              ),
          ]),
        ),
      ),
    );
  }
}
