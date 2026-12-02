// LIVE STUDIO v2 — gifting: the gift tray (viewers / guests), the on-stage
// gift moments everyone sees, the host's thank-yous, the gift goal bar and
// the top gifters list.
//
// Gift moments grow with the gift (GiftType.tier):
//  0 small      → a banner slides in
//  1 medium     → banner + a burst of coins
//  2 big        → the gift floats up the middle with the sender's name
//  3 legendary  → a full-screen moment (Sports car, Castle, Galaxy)

import 'dart:async';
import 'dart:math' as math;

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../../backend/coins/gift_catalog.dart';
import '../../../../backend/live_studio/contracts/studio_contracts.dart';
import '../../../../backend/live_studio/fun/studio_fun.dart';
import '../../../../backend/live_studio/session/studio_session_controller.dart';
import '../../../../shared/theme/app_theme.dart';
import '../../../coins/coin_screens.dart';
import '../shell/shell_widgets.dart';
import '../theme/live_studio_tokens.dart';

IconData giftIcon(GiftType g) => g.icon;

Color giftColor(GiftType g) => switch (g.tier) {
      3 => LiveStudioAccent.cyan,
      2 => LiveStudioAccent.pink,
      _ => g.colors.every((c) => c == AppColors.brandBlue) ? LiveStudioAccent.blue : LiveStudioAccent.pinkLight,
    };

/// Opens the gift tray. [toUid] preselects someone on stage.
Future<void> showGiftSheet(BuildContext context, String streamId, {String? toUid}) {
  HapticFeedback.lightImpact();
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: LiveStudioAccent.clear,
    barrierColor: LiveStudioTokens.dimTint(0.3),
    sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 420)),
    builder: (_) => _GiftSheet(streamId: streamId, toUid: toUid),
  );
}

class _GiftSheet extends ConsumerStatefulWidget {
  const _GiftSheet({required this.streamId, this.toUid});
  final String streamId;
  final String? toUid;

  @override
  ConsumerState<_GiftSheet> createState() => _GiftSheetState();
}

class _GiftSheetState extends ConsumerState<_GiftSheet> {
  GiftType _gift = giftCatalog.first;
  int _qty = 1;
  String? _to; // null = host
  bool _busy = false;
  String? _msg;

  // Combo (hold a gift): taps are counted locally and sent in small batches.
  Timer? _repeat;
  Timer? _flush;
  int _pending = 0;
  int _combo = 0;
  int _comboKey = 0;
  int? _localBalance;
  late final StudioGiftApi _api = ref.read(studioGiftApiProvider);

  @override
  void initState() {
    super.initState();
    _to = widget.toUid;
  }

  @override
  void dispose() {
    _repeat?.cancel();
    _flush?.cancel();
    if (_pending > 0) _sendBatch(); // don't lose taps when the tray closes
    super.dispose();
  }

  int get _balance => _localBalance ?? ref.read(studioMyCoinsProvider).value ?? 0;

  void _onSent(StudioGiftSent r) {
    setState(() => _localBalance = r.balance - _pending * _gift.coins);
    if (r.dealCode != null && mounted) {
      setState(() => _msg = 'You earned ${r.dealPercent ?? ''}% off in the shop! Code ${r.dealCode} (also in your notifications).');
    }
  }

  void _onError(Object e) {
    _repeat?.cancel();
    _pending = 0;
    if (!mounted) return;
    setState(() => _msg = e is FirebaseFunctionsException && (e.message ?? '').isNotEmpty ? e.message : 'Could not send the gift. Try again.');
  }

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _msg = null;
    });
    HapticFeedback.mediumImpact();
    try {
      final r = await _api.send(widget.streamId, _gift, qty: _qty, toUid: _to);
      _onSent(r);
      if (mounted && r.dealCode == null) setState(() => _msg = 'Sent ${_gift.label}${_qty > 1 ? ' ×$_qty' : ''}!');
    } catch (e) {
      _onError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _comboStart(GiftType g) {
    HapticFeedback.mediumImpact();
    _localBalance ??= ref.read(studioMyCoinsProvider).value ?? 0;
    setState(() {
      _gift = g;
      _combo = 0;
      _msg = null;
    });
    void tick() {
      if (_balance < g.coins) {
        _repeat?.cancel();
        setState(() => _msg = 'Out of coins. Top up to keep going.');
        return;
      }
      _localBalance = _balance - g.coins;
      _pending++;
      HapticFeedback.selectionClick();
      setState(() {
        _combo++;
        _comboKey++;
      });
    }

    tick();
    _repeat = Timer.periodic(const Duration(milliseconds: 220), (_) => tick());
    _flush = Timer.periodic(const Duration(milliseconds: 900), (_) => _sendBatch());
  }

  void _comboEnd() {
    _repeat?.cancel();
    _flush?.cancel();
    _sendBatch();
    Future.delayed(const Duration(milliseconds: 1400), () {
      if (mounted && _repeat?.isActive != true) setState(() => _combo = 0);
    });
  }

  void _sendBatch() {
    if (_pending <= 0) return;
    final q = math.min(_pending, 99);
    _pending -= q;
    final g = _gift;
    _api.send(widget.streamId, g, qty: q, toUid: _to, requestId: const Uuid().v4()).then((r) {
      if (mounted) _onSent(r);
    }, onError: (Object e) {
      if (mounted) _onError(e);
    });
  }

  @override
  Widget build(BuildContext context) {
    final coins = _localBalance ?? ref.watch(studioMyCoinsProvider).value ?? 0;
    final members = ref.watch(studioMembersProvider(widget.streamId)).value ?? const <StageMember>[];
    final me = ref.watch(studioMyUidProvider);
    final deal = ref.watch(studioGiftExtrasProvider(widget.streamId)).value?.deal;
    final host = members.where((m) => m.role == StudioRole.host).firstOrNull;
    final guests = [for (final m in members) if ((m.role == StudioRole.coHost || m.role == StudioRole.guest) && m.uid != me) m];
    final cost = _gift.coins * _qty;
    final enough = coins >= cost;
    final h = MediaQuery.sizeOf(context).height;
    return Container(
      constraints: BoxConstraints(maxHeight: h * 0.78),
      decoration: const BoxDecoration(
        color: LiveStudioWorld.popHeader,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      child: SafeArea(
        top: false,
        child: Stack(clipBehavior: Clip.none, children: [
          Column(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 38, height: 4, decoration: BoxDecoration(color: LiveStudioWorld.textDim, borderRadius: BorderRadius.circular(2))),
            const SizedBox(height: 12),
            Row(children: [
              Text('Send a gift', style: LiveStudioType.s(18, FontWeight.w800, LiveStudioWorld.textHigh)),
              const Spacer(),
              const Icon(Icons.monetization_on_rounded, size: 16, color: LiveStudioAccent.pink),
              const SizedBox(width: 4),
              Text('$coins', style: LiveStudioType.s(14, FontWeight.w800, LiveStudioWorld.textHigh)),
              const SizedBox(width: 8),
              GestureDetector(
                onTap: () => CoinStoreSheet.show(context),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(color: LiveStudioAccent.pink, borderRadius: BorderRadius.circular(999)),
                  child: Text('Top up', style: LiveStudioType.s(12, FontWeight.w800, LiveStudioAccent.white)),
                ),
              ),
            ]),
            if (guests.isNotEmpty) ...[
              const SizedBox(height: 12),
              SizedBox(
                height: 34,
                child: ListView(scrollDirection: Axis.horizontal, children: [
                  _ToChip(
                    name: host?.displayName ?? 'Host',
                    url: host?.avatarUrl ?? '',
                    label: 'Host',
                    on: _to == null,
                    onTap: () => setState(() => _to = null),
                  ),
                  for (final g in guests)
                    _ToChip(name: g.displayName, url: g.avatarUrl, label: g.displayName, on: _to == g.uid, onTap: () => setState(() => _to = g.uid)),
                ]),
              ),
            ],
            if (deal != null && _to == null) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(color: LiveStudioAccent.blueA(0.18), borderRadius: BorderRadius.circular(12)),
                child: Row(children: [
                  const Icon(Icons.local_offer_rounded, size: 16, color: LiveStudioAccent.inWindowIcon),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('Send a ${deal.gift.label} or bigger and get ${deal.percentOff}% off in the shop',
                        style: LiveStudioType.s(12, FontWeight.w700, LiveStudioWorld.textHigh)),
                  ),
                ]),
              ),
            ],
            const SizedBox(height: 12),
            Flexible(
              child: GridView.builder(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 4,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 0.82,
                ),
                itemCount: giftCatalog.length,
                itemBuilder: (_, i) {
                  final g = giftCatalog[i];
                  final on = _gift == g;
                  return GestureDetector(
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() => _gift = g);
                    },
                    onLongPressStart: (_) => _comboStart(g),
                    onLongPressEnd: (_) => _comboEnd(),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 260),
                      curve: Curves.easeOutCubic,
                      decoration: BoxDecoration(
                        color: on ? giftColor(g).withValues(alpha: 0.18) : LiveStudioWorld.surface2,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: on ? giftColor(g) : LiveStudioWorld.nameplateBorder, width: on ? 2 : 1),
                        boxShadow: g.tier >= 3 ? [BoxShadow(color: LiveStudioAccent.cyanA(0.18), blurRadius: 12)] : null,
                      ),
                      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                        AnimatedScale(
                          scale: on ? 1.18 : 1,
                          duration: const Duration(milliseconds: 380),
                          curve: Curves.easeOutBack,
                          child: Icon(giftIcon(g), size: 28, color: giftColor(g)),
                        ),
                        const SizedBox(height: 5),
                        Text(g.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: LiveStudioType.s(11, FontWeight.w700, LiveStudioWorld.textHigh)),
                        Text('${g.coins}', style: LiveStudioType.s(10.5, FontWeight.w600, LiveStudioWorld.textMedium)),
                      ]),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 10),
            Row(children: [
              for (final q in const [1, 10, 99])
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: GestureDetector(
                    onTap: () => setState(() => _qty = q),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 220),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: _qty == q ? LiveStudioAccent.blue : LiveStudioWorld.surface2,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text('×$q', style: LiveStudioType.s(13, FontWeight.w800, LiveStudioAccent.white)),
                    ),
                  ),
                ),
              const Spacer(),
              StudioPillButton(
                label: _busy ? 'Sending…' : 'Send · $cost',
                icon: Icons.card_giftcard_rounded,
                onTap: _busy || !enough ? null : _send,
                fill: enough ? LiveStudioAccent.pink : LiveStudioWorld.surface3,
                textColor: LiveStudioAccent.white,
                height: 44,
              ),
            ]),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 300),
              child: Padding(
                key: ValueKey(_msg ?? (enough ? 'hint' : 'nocoins')),
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _msg ?? (enough ? 'Tip: hold a gift to send a combo.' : 'Not enough coins for this gift. Tap Top up.'),
                  textAlign: TextAlign.center,
                  style: LiveStudioType.s(12, FontWeight.w600, LiveStudioWorld.textMedium),
                ),
              ),
            ),
          ]),
          if (_combo > 0)
            Positioned(
              top: 40,
              right: 0,
              child: TweenAnimationBuilder<double>(
                key: ValueKey(_comboKey),
                tween: Tween(begin: 1.35, end: 1),
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutBack,
                builder: (_, s, c) => Transform.scale(scale: s, child: c),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(colors: [LiveStudioAccent.pink, LiveStudioAccent.blue]),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(giftIcon(_gift), size: 18, color: LiveStudioAccent.white),
                    const SizedBox(width: 4),
                    Text('×$_combo', style: LiveStudioType.s(20, FontWeight.w900, LiveStudioAccent.white)),
                  ]),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}

class _ToChip extends StatelessWidget {
  const _ToChip({required this.name, required this.url, required this.label, required this.on, required this.onTap});
  final String name;
  final String url;
  final String label;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(right: 6),
        child: GestureDetector(
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 220),
            padding: const EdgeInsets.fromLTRB(3, 3, 10, 3),
            decoration: BoxDecoration(
              color: on ? LiveStudioAccent.blue : LiveStudioWorld.surface2,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              StudioAvatar(name: name, url: url, size: 26, fill: LiveStudioWorld.surface3),
              const SizedBox(width: 6),
              Text(label, style: LiveStudioType.s(12, FontWeight.w700, LiveStudioAccent.white)),
            ]),
          ),
        ),
      );
}

/// Everyone's view of gifts arriving, the host's thank-yous and the moment a
/// gift goal is reached.
class StudioGiftOverlay extends ConsumerStatefulWidget {
  const StudioGiftOverlay({super.key, required this.streamId, required this.phone});
  final String streamId;
  final bool phone;

  @override
  ConsumerState<StudioGiftOverlay> createState() => _StudioGiftOverlayState();
}

class _StudioGiftOverlayState extends ConsumerState<StudioGiftOverlay> {
  final List<StudioRecentGift> _banners = [];
  final Set<String> _seen = {};
  final Set<String> _seenThanks = {};
  bool _primed = false;
  final List<StudioRecentGift> _moments = []; // tier 2–3, one at a time
  StudioRecentGift? _moment;
  Timer? _momentTimer;
  final List<(String, int)> _bursts = [];
  StudioGiftThanks? _thanks;
  Timer? _thanksTimer;
  String? _goalDone;
  Timer? _goalTimer;

  @override
  void dispose() {
    _momentTimer?.cancel();
    _thanksTimer?.cancel();
    _goalTimer?.cancel();
    super.dispose();
  }

  bool get _fx => ref.read(studioViewPrefsProvider).showEffects;

  void _onFeed(StudioGiftFeed feed) {
    if (!_primed) {
      // Don't replay gifts or thanks from before we joined.
      _seen.addAll(feed.recent.map((g) => g.id));
      _seenThanks.addAll(feed.thanks.map((t) => t.id));
      _primed = true;
      return;
    }
    for (final g in feed.recent.reversed) {
      if (!_seen.add(g.id)) continue;
      setState(() {
        _banners.insert(0, g);
        if (_banners.length > 3) _banners.removeLast();
      });
      Timer(const Duration(seconds: 4), () {
        if (mounted) setState(() => _banners.remove(g));
      });
      final tier = math.max(g.gift.tier, g.coins >= 1000 ? 3 : g.coins >= 100 ? 2 : 0);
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
      if (!_fx) continue;
      if (tier >= 1) {
        final burst = (g.id, g.coins);
        setState(() => _bursts.add(burst));
        Timer(const Duration(milliseconds: 1700), () {
          if (mounted) setState(() => _bursts.remove(burst));
        });
      }
      if (tier >= 2) {
        _moments.add(g);
        _nextMoment();
      }
    }
    for (final t in feed.thanks.reversed) {
      if (!_seenThanks.add(t.id)) continue;
      HapticFeedback.lightImpact();
      _thanksTimer?.cancel();
      setState(() => _thanks = t);
      _thanksTimer = Timer(const Duration(milliseconds: 3200), () {
        if (mounted) setState(() => _thanks = null);
      });
    }
  }

  void _nextMoment() {
    if (_moment != null || _moments.isEmpty) return;
    final g = _moments.removeAt(0);
    final legendary = g.gift.tier >= 3 || g.coins >= 1000;
    if (legendary) {
      HapticFeedback.heavyImpact();
      Future.delayed(const Duration(milliseconds: 260), HapticFeedback.heavyImpact);
    }
    setState(() => _moment = g);
    _momentTimer = Timer(Duration(milliseconds: legendary ? 3600 : 2400), () {
      if (!mounted) return;
      setState(() => _moment = null);
      Future.delayed(const Duration(milliseconds: 350), () {
        if (mounted) _nextMoment();
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(studioGiftDocProvider(widget.streamId), (_, next) {
      final v = next.value;
      if (v != null) _onFeed(v);
    });
    ref.listen(studioGiftExtrasProvider(widget.streamId), (prev, next) {
      final was = prev?.value?.goal;
      final now = next.value?.goal;
      if (now != null && now.reached && (was == null || !was.reached) && was?.title == now.title) {
        HapticFeedback.heavyImpact();
        _goalTimer?.cancel();
        setState(() => _goalDone = now.title);
        _goalTimer = Timer(const Duration(milliseconds: 3800), () {
          if (mounted) setState(() => _goalDone = null);
        });
      }
    });
    ref.watch(studioGiftDocProvider(widget.streamId));
    final m = _moment;
    final legendary = m != null && (m.gift.tier >= 3 || m.coins >= 1000);
    return IgnorePointer(
      child: Stack(children: [
        for (final (id, coins) in _bursts) Positioned.fill(key: ValueKey('burst_$id'), child: _CoinBurst(seed: id.hashCode, coins: coins)),
        Positioned(
          left: 10,
          bottom: widget.phone ? 300 : 220,
          width: 250,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (final g in _banners.reversed)
              TweenAnimationBuilder<double>(
                key: ValueKey(g.id),
                tween: Tween(begin: 0, end: 1),
                duration: const Duration(milliseconds: 600),
                curve: Curves.easeOutQuart,
                builder: (_, t, child) => Opacity(
                  opacity: t,
                  child: Transform.translate(offset: Offset(-40 * (1 - t), 0), child: child),
                ),
                child: _GiftBanner(gift: g),
              ),
          ]),
        ),
        if (m != null && legendary)
          Positioned.fill(key: ValueKey('legend_${m.id}'), child: _LegendaryMoment(gift: m))
        else if (m != null)
          Positioned.fill(key: ValueKey('float_${m.id}'), child: _FloatUp(gift: m)),
        Positioned(
          top: 200,
          left: 0,
          right: 0,
          child: Center(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 380),
              transitionBuilder: (c, a) => FadeTransition(
                opacity: a,
                child: SlideTransition(position: Tween(begin: const Offset(0, -0.4), end: Offset.zero).animate(a), child: c),
              ),
              child: _thanks == null
                  ? const SizedBox.shrink()
                  : Container(
                      key: ValueKey(_thanks!.id),
                      padding: const EdgeInsets.fromLTRB(4, 4, 14, 4),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(colors: [LiveStudioAccent.pink, LiveStudioAccent.blue]),
                        borderRadius: BorderRadius.circular(999),
                        boxShadow: [BoxShadow(color: LiveStudioAccent.pinkA(0.35), blurRadius: 18)],
                      ),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        StudioAvatar(name: _thanks!.name, url: _thanks!.avatarUrl, size: 30, fill: LiveStudioWorld.surface3),
                        const SizedBox(width: 8),
                        const Icon(Icons.favorite_rounded, size: 16, color: LiveStudioAccent.white),
                        const SizedBox(width: 6),
                        Text('Thank you, ${_thanks!.name}!', style: LiveStudioType.s(14, FontWeight.w900, LiveStudioAccent.white)),
                      ]),
                    ),
            ),
          ),
        ),
        if (_goalDone != null) Positioned.fill(key: ValueKey('goal_$_goalDone'), child: _GoalReached(title: _goalDone!)),
      ]),
    );
  }
}

/// Tier 2: the gift rises from the bottom with the sender's name.
class _FloatUp extends StatelessWidget {
  const _FloatUp({required this.gift});
  final StudioRecentGift gift;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: const Duration(milliseconds: 2300),
        builder: (_, t, _) {
          final rise = Curves.easeOutCubic.transform(math.min(1, t / 0.45));
          final fade = t < 0.8 ? 1.0 : (1 - t) / 0.2;
          return LayoutBuilder(
            builder: (_, box) => Stack(children: [
              Positioned(
                left: 0,
                right: 0,
                top: box.maxHeight * (0.6 - 0.32 * rise),
                child: Opacity(
                  opacity: fade.clamp(0.0, 1.0),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Transform.scale(
                      scale: 0.6 + 0.4 * Curves.easeOutBack.transform(math.min(1, t / 0.35)),
                      child: Container(
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: RadialGradient(colors: [giftColor(gift.gift).withValues(alpha: 0.45), LiveStudioAccent.clear]),
                        ),
                        child: Icon(giftIcon(gift.gift), size: 96, color: giftColor(gift.gift)),
                      ),
                    ),
                    const SizedBox(height: 4),
                    _MomentLabel(gift: gift, size: 16),
                  ]),
                ),
              ),
            ]),
          );
        },
      );
}

/// Tier 3: dim the screen, light rays turn behind a giant gift.
class _LegendaryMoment extends StatefulWidget {
  const _LegendaryMoment({required this.gift});
  final StudioRecentGift gift;

  @override
  State<_LegendaryMoment> createState() => _LegendaryMomentState();
}

class _LegendaryMomentState extends State<_LegendaryMoment> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 3600))..forward();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        builder: (_, _) {
          final t = _c.value;
          final inT = Curves.easeOutBack.transform(math.min(1, t / 0.22));
          final fade = t < 0.85 ? math.min(1.0, t / 0.08) : (1 - t) / 0.15;
          final color = giftColor(widget.gift.gift);
          return Opacity(
            opacity: fade.clamp(0.0, 1.0),
            child: Stack(fit: StackFit.expand, children: [
              ColoredBox(color: LiveStudioTokens.dimTint(0.55)),
              Center(
                child: Transform.rotate(
                  angle: t * math.pi * 0.9,
                  child: CustomPaint(size: const Size(420, 420), painter: _RaysPainter(color: color)),
                ),
              ),
              Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Transform.scale(
                    scale: 0.3 + 0.7 * inT,
                    child: Icon(giftIcon(widget.gift.gift), size: 170, color: color, shadows: [Shadow(color: color, blurRadius: 40)]),
                  ),
                  const SizedBox(height: 10),
                  Opacity(opacity: math.min(1, math.max(0, (t - 0.15) / 0.15)), child: _MomentLabel(gift: widget.gift, size: 20)),
                ]),
              ),
            ]),
          );
        },
      );
}

class _RaysPainter extends CustomPainter {
  _RaysPainter({required this.color});
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2;
    final p = Paint()
      ..shader = RadialGradient(colors: [color.withValues(alpha: 0.5), color.withValues(alpha: 0)]).createShader(Rect.fromCircle(center: c, radius: r));
    for (var i = 0; i < 12; i++) {
      final a = i * math.pi / 6;
      final path = Path()
        ..moveTo(c.dx, c.dy)
        ..lineTo(c.dx + r * math.cos(a - 0.09), c.dy + r * math.sin(a - 0.09))
        ..lineTo(c.dx + r * math.cos(a + 0.09), c.dy + r * math.sin(a + 0.09))
        ..close();
      canvas.drawPath(path, p);
    }
  }

  @override
  bool shouldRepaint(_RaysPainter old) => old.color != color;
}

class _MomentLabel extends StatelessWidget {
  const _MomentLabel({required this.gift, required this.size});
  final StudioRecentGift gift;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.fromLTRB(4, 4, 14, 4),
        decoration: BoxDecoration(color: LiveStudioWorld.inWindow, borderRadius: BorderRadius.circular(999)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          StudioAvatar(name: gift.name, url: gift.avatarUrl, size: size + 14, fill: LiveStudioWorld.surface3),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              '${gift.name} sent ${gift.gift.label}${gift.qty > 1 ? ' ×${gift.qty}' : ''}${gift.toName != null ? ' to ${gift.toName}' : ''}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: LiveStudioType.s(size - 3, FontWeight.w900, LiveStudioAccent.white),
            ),
          ),
        ]),
      );
}

class _GoalReached extends StatelessWidget {
  const _GoalReached({required this.title});
  final String title;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: const Duration(milliseconds: 3800),
        builder: (_, t, _) {
          final fade = t < 0.85 ? math.min(1.0, t / 0.1) : (1 - t) / 0.15;
          return Opacity(
            opacity: fade.clamp(0.0, 1.0),
            child: Stack(fit: StackFit.expand, children: [
              _CoinBurst(seed: title.hashCode, coins: 120),
              Center(
                child: Transform.scale(
                  scale: 0.7 + 0.3 * Curves.easeOutBack.transform(math.min(1, t / 0.25)),
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 28),
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(colors: [LiveStudioAccent.blue, LiveStudioAccent.pink]),
                      borderRadius: BorderRadius.circular(22),
                    ),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.emoji_events_rounded, size: 40, color: LiveStudioAccent.white),
                      const SizedBox(height: 6),
                      Text('Goal reached!', style: LiveStudioType.s(20, FontWeight.w900, LiveStudioAccent.white)),
                      const SizedBox(height: 2),
                      Text(title, textAlign: TextAlign.center, style: LiveStudioType.s(14, FontWeight.w700, LiveStudioAccent.white)),
                    ]),
                  ),
                ),
              ),
            ]),
          );
        },
      );
}

/// Coins that fly up from the bottom and spin out when a gift lands; bigger
/// gifts throw more coins (4–24).
class _CoinBurst extends StatefulWidget {
  const _CoinBurst({required this.seed, required this.coins});
  final int seed;
  final int coins;

  @override
  State<_CoinBurst> createState() => _CoinBurstState();
}

class _CoinBurstState extends State<_CoinBurst> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600))..forward();
  late final List<(double, double, double, double)> _coins = () {
    final r = math.Random(widget.seed);
    final n = (4 + widget.coins ~/ 5).clamp(4, 24);
    // (start x 0..1, sideways drift, height 0..1, delay 0..0.35)
    return [for (var i = 0; i < n; i++) (0.25 + r.nextDouble() * 0.5, (r.nextDouble() - 0.5) * 0.5, 0.45 + r.nextDouble() * 0.4, r.nextDouble() * 0.35)];
  }();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (_, box) => AnimatedBuilder(
          animation: _c,
          builder: (_, _) => Stack(children: [
            for (final (x, drift, height, delay) in _coins)
              Builder(builder: (_) {
                final t = ((_c.value - delay) / (1 - delay)).clamp(0.0, 1.0);
                if (t <= 0) return const SizedBox.shrink();
                final rise = Curves.easeOutCubic.transform(t);
                return Positioned(
                  left: box.maxWidth * (x + drift * rise) - 11,
                  top: box.maxHeight * (1 - height * rise),
                  child: Opacity(
                    opacity: t < 0.75 ? 1 : (1 - t) / 0.25,
                    child: Transform(
                      alignment: Alignment.center,
                      transform: Matrix4.identity()..rotateY(t * math.pi * 4),
                      child: const Icon(Icons.monetization_on_rounded, size: 22, color: LiveStudioAccent.pinkLight),
                    ),
                  ),
                );
              }),
          ]),
        ),
      );
}

class _GiftBanner extends StatelessWidget {
  const _GiftBanner({required this.gift});
  final StudioRecentGift gift;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(top: 6),
        padding: const EdgeInsets.fromLTRB(4, 4, 12, 4),
        decoration: BoxDecoration(
          gradient: LinearGradient(colors: [giftColor(gift.gift).withValues(alpha: 0.85), LiveStudioWorld.inWindow]),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          StudioAvatar(name: gift.name, url: gift.avatarUrl, size: 28, fill: LiveStudioWorld.surface3),
          const SizedBox(width: 8),
          Flexible(
            child: Text('${gift.name} sent ${gift.gift.label}${gift.toName != null ? ' to ${gift.toName}' : ''}',
                maxLines: 1, overflow: TextOverflow.ellipsis, style: LiveStudioType.s(12.5, FontWeight.w800, LiveStudioAccent.white)),
          ),
          const SizedBox(width: 6),
          Icon(giftIcon(gift.gift), size: 20, color: LiveStudioAccent.white),
          if (gift.qty > 1) ...[
            const SizedBox(width: 4),
            Text('×${gift.qty}', style: LiveStudioType.s(15, FontWeight.w900, LiveStudioAccent.white)),
          ],
        ]),
      );
}

/// Gift goal progress for everyone ("I'll sing · 640 / 1,000").
class StudioGiftGoalBar extends ConsumerWidget {
  const StudioGiftGoalBar({super.key, required this.streamId});
  final String streamId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final goal = ref.watch(studioGiftExtrasProvider(streamId)).value?.goal;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 350),
      child: goal == null
          ? const SizedBox.shrink()
          : Container(
              key: ValueKey(goal.title),
              width: 210,
              padding: const EdgeInsets.fromLTRB(10, 7, 10, 8),
              decoration: BoxDecoration(color: LiveStudioWorld.inWindow, borderRadius: BorderRadius.circular(14)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Row(children: [
                  Icon(goal.reached ? Icons.emoji_events_rounded : Icons.flag_rounded,
                      size: 14, color: goal.reached ? LiveStudioAccent.cyan : LiveStudioAccent.pinkLight),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(goal.title,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: LiveStudioType.s(12, FontWeight.w800, LiveStudioAccent.white)),
                  ),
                ]),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(end: goal.fraction),
                    duration: const Duration(milliseconds: 700),
                    curve: Curves.easeOutCubic,
                    builder: (_, f, _) => Stack(children: [
                      Container(height: 6, color: LiveStudioWorld.surface3),
                      FractionallySizedBox(
                        widthFactor: f,
                        child: Container(
                          height: 6,
                          decoration: const BoxDecoration(gradient: LinearGradient(colors: [LiveStudioAccent.blue, LiveStudioAccent.pink])),
                        ),
                      ),
                    ]),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  goal.reached ? 'Goal reached!' : '${_fmt(goal.progress)} / ${_fmt(goal.target)} coins',
                  style: LiveStudioType.s(10.5, FontWeight.w700, LiveStudioWorld.textMedium),
                ),
              ]),
            ),
    );
  }
}

String _fmt(int n) {
  final s = n.toString();
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return b.toString();
}

/// Top gifters + a one-tap "Thank you" for the host (Live controls).
class StudioTopGifters extends ConsumerStatefulWidget {
  const StudioTopGifters({super.key, required this.streamId, this.canThank = false});
  final String streamId;
  final bool canThank;

  @override
  ConsumerState<StudioTopGifters> createState() => _StudioTopGiftersState();
}

class _StudioTopGiftersState extends ConsumerState<StudioTopGifters> {
  final Set<String> _thanked = {};

  Future<void> _thank(StudioGifter g) async {
    HapticFeedback.lightImpact();
    setState(() => _thanked.add(g.uid));
    try {
      await ref.read(studioGiftApiProvider).thank(widget.streamId, g.uid);
    } catch (e) {
      if (mounted) {
        setState(() => _thanked.remove(g.uid));
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
          content: Text(e is FirebaseFunctionsException && (e.message ?? '').isNotEmpty ? e.message! : 'Could not send the thank-you.'),
        ));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final top = ref.watch(studioTopGiftersProvider(widget.streamId)).value ?? const [];
    if (top.isEmpty) {
      return Text('No gifts yet. Viewers send them with the gift button.',
          style: LiveStudioType.s(12, FontWeight.w500, LiveStudioWorld.textMedium));
    }
    return Column(children: [
      for (final (i, g) in top.take(5).indexed)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(children: [
            SizedBox(
              width: 18,
              child: Text('${i + 1}', style: LiveStudioType.s(13, FontWeight.w900, i == 0 ? LiveStudioAccent.pink : LiveStudioWorld.textMedium)),
            ),
            StudioAvatar(name: g.name, url: g.avatarUrl, size: 26, fill: LiveStudioWorld.surface3),
            const SizedBox(width: 8),
            Expanded(child: Text(g.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: LiveStudioType.s(13, FontWeight.w700, LiveStudioWorld.textHigh))),
            const Icon(Icons.monetization_on_rounded, size: 14, color: LiveStudioAccent.pink),
            const SizedBox(width: 3),
            Text('${g.coins}', style: LiveStudioType.s(13, FontWeight.w800, LiveStudioWorld.textHigh)),
            if (widget.canThank) ...[
              const SizedBox(width: 8),
              GestureDetector(
                onTap: _thanked.contains(g.uid) ? null : () => _thank(g),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 220),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: _thanked.contains(g.uid) ? LiveStudioWorld.surface3 : LiveStudioAccent.pink,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(_thanked.contains(g.uid) ? 'Thanked' : 'Thank',
                      style: LiveStudioType.s(11.5, FontWeight.w800, LiveStudioAccent.white)),
                ),
              ),
            ],
          ]),
        ),
    ]);
  }
}
