// LIVE STUDIO v2 — gifting: the gift tray (viewers / guests), the on-stage
// gift moments everyone sees, the host's thank-yous, the gift goal bar and
// the top gifters list.
//
// The tray is Oneova's shared GiftPicker (lib/social_hub/gifts) in live mode
// (combos on). Gift moments play through GiftShowController: streak lanes on
// the left, and one stage moment at a time that grows with the gift's tier.

import 'dart:async';
import 'dart:math' as math;

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../backend/coins/gift_catalog.dart';
import '../../../../backend/live_studio/contracts/studio_contracts.dart';
import '../../../../backend/live_studio/fun/studio_fun.dart';
import '../../../../backend/live_studio/session/studio_session_controller.dart';
import '../../../../shared/theme/app_theme.dart';
import '../../../coins/coin_screens.dart';
import '../../../gifts/gift_picker.dart';
import '../../../gifts/gift_show.dart';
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
  String? _to; // null = host
  late final StudioGiftApi _api = ref.read(studioGiftApiProvider);

  @override
  void initState() {
    super.initState();
    _to = widget.toUid;
  }

  Future<int> _send(GiftType g, int qty, String requestId, String _) async {
    final r = await _api.send(widget.streamId, g, qty: qty, toUid: _to, requestId: requestId);
    if (r.dealCode != null && mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text('You earned ${r.dealPercent ?? ''}% off in the shop! Code ${r.dealCode} (also in your notifications).'),
        behavior: SnackBarBehavior.floating,
        backgroundColor: AppColors.brandBlue,
      ));
    }
    return r.balance;
  }

  @override
  Widget build(BuildContext context) {
    final coins = ref.watch(studioMyCoinsProvider).value ?? 0;
    final members = ref.watch(studioMembersProvider(widget.streamId)).value ?? const <StageMember>[];
    final me = ref.watch(studioMyUidProvider);
    final deal = ref.watch(studioGiftExtrasProvider(widget.streamId)).value?.deal;
    final host = members.where((m) => m.role == StudioRole.host).firstOrNull;
    final guests = [for (final m in members) if ((m.role == StudioRole.coHost || m.role == StudioRole.guest) && m.uid != me) m];
    final toName = _to == null ? (host?.displayName ?? 'the host') : (guests.where((g) => g.uid == _to).firstOrNull?.displayName ?? 'the host');
    return GiftPicker(
      balance: coins,
      combos: true,
      toName: toName,
      onSend: _send,
      onTopUp: () => CoinStoreSheet.show(context),
      header: guests.isEmpty
          ? null
          : SizedBox(
              height: 36,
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
      banner: deal == null || _to != null
          ? null
          : Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: [AppColors.brandBlue.withValues(alpha: 0.45), AppColors.brandPink.withValues(alpha: 0.25)]),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(children: [
                const Icon(Icons.local_offer_rounded, size: 16, color: AppColors.brandWhite),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('Send a ${deal.gift.label} or bigger and get ${deal.percentOff}% off in the shop',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AppColors.brandWhite)),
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
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 220),
            padding: const EdgeInsets.fromLTRB(3, 3, 12, 3),
            decoration: BoxDecoration(
              gradient: on ? const LinearGradient(colors: [AppColors.brandBlue, AppColors.brandPink]) : null,
              color: on ? null : AppColors.brandWhite.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              StudioAvatar(name: name, url: url, size: 28, fill: LiveStudioWorld.surface3),
              const SizedBox(width: 6),
              Text(label, style: LiveStudioType.s(12, FontWeight.w800, LiveStudioAccent.white)),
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
  final Set<String> _seen = {};
  final Set<String> _seenThanks = {};
  bool _primed = false;
  final GiftShowController _show = GiftShowController();
  StudioGiftThanks? _thanks;
  Timer? _thanksTimer;
  String? _goalDone;
  Timer? _goalTimer;

  @override
  void dispose() {
    _thanksTimer?.cancel();
    _goalTimer?.cancel();
    _show.dispose();
    super.dispose();
  }

  void _onFeed(StudioGiftFeed feed) {
    if (!_primed) {
      // Don't replay gifts or thanks from before we joined.
      _seen.addAll(feed.recent.map((g) => g.id));
      _seenThanks.addAll(feed.thanks.map((t) => t.id));
      _primed = true;
      return;
    }
    _show.effects = ref.read(studioViewPrefsProvider).showEffects;
    for (final g in feed.recent.reversed) {
      if (!_seen.add(g.id)) continue;
      _show.add(GiftShowEvent(
        senderId: g.uid,
        senderName: g.name,
        senderAvatar: g.avatarUrl,
        gift: g.gift,
        qty: g.qty,
        toName: g.toName,
      ));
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
    return IgnorePointer(
      child: Stack(children: [
        Positioned.fill(child: GiftShowLayer(controller: _show, laneBottom: widget.phone ? 290 : 210)),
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
