// LIVE STUDIO v2 — the host's gift tools (Live controls) and the gift battle
// bar everyone sees.
//  - Gift goal:   "1,000 coins → I'll sing", progress shown to everyone.
//  - Gift deal:   Sell Live only. "Send a Crown, get 10% off" (one-use codes).
//  - Gift battle: challenge another live host to 5 minutes of gifting.

import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../backend/coins/gift_catalog.dart';
import '../../../../backend/live_studio/fun/studio_fun.dart';
import '../../../../backend/live_studio/session/studio_session_controller.dart';
import '../shell/shell_widgets.dart';
import '../theme/live_studio_tokens.dart';
import 'gifts_ui.dart';

String _errText(Object e, String fallback) =>
    e is FirebaseFunctionsException && (e.message ?? '').isNotEmpty ? e.message! : fallback;

void _snack(BuildContext context, String text) =>
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(text), behavior: SnackBarBehavior.floating));

Widget _pill(String label, IconData icon, VoidCallback? onTap, {Color fill = LiveStudioAccent.pink}) => StudioPillButton(
      label: label,
      icon: icon,
      onTap: onTap,
      fill: onTap == null ? LiveStudioWorld.surface3 : fill,
      textColor: LiveStudioAccent.white,
      height: 38,
      fontSize: 12.5,
    );

InputDecoration _field(String hint) => InputDecoration(
      hintText: hint,
      hintStyle: LiveStudioType.s(13, FontWeight.w500, LiveStudioWorld.textDim),
      isDense: true,
      filled: true,
      fillColor: LiveStudioWorld.surface3,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    );

/// Host: set or clear the gift goal.
class StudioGiftGoalEditor extends ConsumerStatefulWidget {
  const StudioGiftGoalEditor({super.key, required this.streamId});
  final String streamId;

  @override
  ConsumerState<StudioGiftGoalEditor> createState() => _StudioGiftGoalEditorState();
}

class _StudioGiftGoalEditorState extends ConsumerState<StudioGiftGoalEditor> {
  final _title = TextEditingController();
  int _target = 1000;
  bool _busy = false;

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() f, String ok) async {
    setState(() => _busy = true);
    try {
      await f();
      HapticFeedback.lightImpact();
      if (mounted) _snack(context, ok);
    } catch (e) {
      if (mounted) _snack(context, _errText(e, 'Could not update the goal.'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final goal = ref.watch(studioGiftExtrasProvider(widget.streamId)).value?.goal;
    if (goal != null) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        StudioGiftGoalBar(streamId: widget.streamId),
        const SizedBox(height: 10),
        _pill('End goal', Icons.close_rounded, _busy ? null : () => _run(() => ref.read(studioGiftApiProvider).clearGoal(widget.streamId), 'Goal removed.'),
            fill: LiveStudioWorld.surface3),
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Give viewers something to gift towards. Everyone sees the bar fill up.',
          style: LiveStudioType.s(12, FontWeight.w500, LiveStudioWorld.textMedium)),
      const SizedBox(height: 10),
      TextField(
        controller: _title,
        maxLength: 60,
        style: LiveStudioType.s(13, FontWeight.w600, LiveStudioWorld.textHigh),
        decoration: _field('What happens? e.g. I’ll sing your request').copyWith(counterText: ''),
      ),
      const SizedBox(height: 8),
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (final t in const [100, 500, 1000, 5000, 10000])
          ChoiceChip(
            label: Text('$t coins'),
            selected: _target == t,
            onSelected: (_) => setState(() => _target = t),
            labelStyle: LiveStudioType.s(12, FontWeight.w700, LiveStudioAccent.white),
            selectedColor: LiveStudioAccent.blue,
            backgroundColor: LiveStudioWorld.surface3,
            side: BorderSide.none,
            showCheckmark: false,
          ),
      ]),
      const SizedBox(height: 10),
      _pill(
        'Start goal',
        Icons.flag_rounded,
        _busy
            ? null
            : () {
                final title = _title.text.trim();
                if (title.length < 2) return _snack(context, 'Say what happens when the goal is reached.');
                _run(() => ref.read(studioGiftApiProvider).setGoal(widget.streamId, title: title, target: _target), 'Goal started.');
              },
      ),
    ]);
  }
}

/// Host (Sell Live): "send this gift, get this % off".
class StudioGiftDealEditor extends ConsumerStatefulWidget {
  const StudioGiftDealEditor({super.key, required this.streamId});
  final String streamId;

  @override
  ConsumerState<StudioGiftDealEditor> createState() => _StudioGiftDealEditorState();
}

class _StudioGiftDealEditorState extends ConsumerState<StudioGiftDealEditor> {
  GiftType _gift = giftById('crown');
  int _pct = 10;
  bool _busy = false;

  Future<void> _run(Future<void> Function() f, String ok) async {
    setState(() => _busy = true);
    try {
      await f();
      HapticFeedback.lightImpact();
      if (mounted) _snack(context, ok);
    } catch (e) {
      if (mounted) _snack(context, _errText(e, 'Could not update the deal.'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final deal = ref.watch(studioGiftExtrasProvider(widget.streamId)).value?.deal;
    if (deal != null) {
      return Row(children: [
        Icon(giftIcon(deal.gift), color: giftColor(deal.gift)),
        const SizedBox(width: 8),
        Expanded(
          child: Text('${deal.gift.label} or bigger gets ${deal.percentOff}% off for ${deal.validDays} days',
              style: LiveStudioType.s(13, FontWeight.w700, LiveStudioWorld.textHigh)),
        ),
        _pill('Stop', Icons.close_rounded, _busy ? null : () => _run(() => ref.read(studioGiftApiProvider).clearDeal(widget.streamId), 'Deal stopped.'),
            fill: LiveStudioWorld.surface3),
      ]);
    }
    final options = [for (final id in const ['heart', 'star', 'crown', 'rocket', 'diamond']) giftById(id)];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Buyers who send this gift get a one-use discount code for your shop.',
          style: LiveStudioType.s(12, FontWeight.w500, LiveStudioWorld.textMedium)),
      const SizedBox(height: 10),
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (final g in options)
          ChoiceChip(
            avatar: Icon(giftIcon(g), size: 16, color: giftColor(g)),
            label: Text('${g.label} · ${g.coins}'),
            selected: _gift == g,
            onSelected: (_) => setState(() => _gift = g),
            labelStyle: LiveStudioType.s(12, FontWeight.w700, LiveStudioAccent.white),
            selectedColor: LiveStudioAccent.blue,
            backgroundColor: LiveStudioWorld.surface3,
            side: BorderSide.none,
            showCheckmark: false,
          ),
      ]),
      const SizedBox(height: 8),
      Wrap(spacing: 6, children: [
        for (final p in const [5, 10, 15, 20, 30])
          ChoiceChip(
            label: Text('$p% off'),
            selected: _pct == p,
            onSelected: (_) => setState(() => _pct = p),
            labelStyle: LiveStudioType.s(12, FontWeight.w700, LiveStudioAccent.white),
            selectedColor: LiveStudioAccent.pink,
            backgroundColor: LiveStudioWorld.surface3,
            side: BorderSide.none,
            showCheckmark: false,
          ),
      ]),
      const SizedBox(height: 10),
      _pill('Start deal', Icons.local_offer_rounded,
          _busy ? null : () => _run(() => ref.read(studioGiftApiProvider).setDeal(widget.streamId, gift: _gift, percentOff: _pct), 'Deal is on.')),
    ]);
  }
}

/// Host: challenge another live, or answer / follow a battle.
class StudioBattlePicker extends ConsumerStatefulWidget {
  const StudioBattlePicker({super.key, required this.streamId});
  final String streamId;

  @override
  ConsumerState<StudioBattlePicker> createState() => _StudioBattlePickerState();
}

class _StudioBattlePickerState extends ConsumerState<StudioBattlePicker> {
  bool _busy = false;

  Future<void> _invite(String other, String name) async {
    setState(() => _busy = true);
    try {
      await ref.read(studioGiftApiProvider).inviteBattle(widget.streamId, other);
      HapticFeedback.mediumImpact();
      if (mounted) _snack(context, 'Challenge sent to $name. They have a minute to accept.');
    } catch (e) {
      if (mounted) _snack(context, _errText(e, 'Could not send the challenge.'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final battle = ref.watch(studioBattleProvider(widget.streamId)).value;
    if (battle != null && (battle.status == StudioBattleStatus.on || battle.status == StudioBattleStatus.invited)) {
      return Text(
        battle.status == StudioBattleStatus.on
            ? 'A battle is on. Follow it at the top of your screen.'
            : 'A challenge is waiting at the top of your screen.',
        style: LiveStudioType.s(12.5, FontWeight.w600, LiveStudioWorld.textMedium),
      );
    }
    final others = ref.watch(studioBattleOpponentsProvider(widget.streamId)).value ?? const [];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('5 minutes. Whoever gets more gifts wins. Gifts to you count for your side.',
          style: LiveStudioType.s(12, FontWeight.w500, LiveStudioWorld.textMedium)),
      const SizedBox(height: 10),
      if (others.isEmpty)
        Text('No one else is live right now.', style: LiveStudioType.s(12.5, FontWeight.w600, LiveStudioWorld.textHigh))
      else
        for (final o in others.take(8))
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(children: [
              StudioAvatar(name: o.name, url: o.avatarUrl, size: 30, fill: LiveStudioWorld.surface3),
              const SizedBox(width: 8),
              Expanded(
                child: Text(o.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: LiveStudioType.s(13, FontWeight.w700, LiveStudioWorld.textHigh)),
              ),
              Text('${o.viewers} watching', style: LiveStudioType.s(11, FontWeight.w500, LiveStudioWorld.textMedium)),
              const SizedBox(width: 8),
              _pill('Challenge', Icons.bolt_rounded, _busy ? null : () => _invite(o.streamId, o.name)),
            ]),
          ),
    ]);
  }
}

/// Top-of-screen battle bar for everyone in either live. The invited host
/// gets Accept / Decline here.
class StudioBattleBar extends ConsumerStatefulWidget {
  const StudioBattleBar({super.key, required this.streamId});
  final String streamId;

  @override
  ConsumerState<StudioBattleBar> createState() => _StudioBattleBarState();
}

class _StudioBattleBarState extends ConsumerState<StudioBattleBar> {
  Timer? _tick;
  bool _finishing = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _op(String op, String id) async {
    setState(() => _busy = true);
    try {
      await ref.read(studioGiftApiProvider).battle(op, id);
    } catch (e) {
      if (mounted) _snack(context, _errText(e, 'Could not update the battle.'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final b = ref.watch(studioBattleProvider(widget.streamId)).value;
    final me = ref.watch(studioMyUidProvider);
    if (b == null) return const SizedBox.shrink();
    final now = DateTime.now().millisecondsSinceEpoch;
    final (mine, other) = b.sidesFor(widget.streamId);
    final iAmHost = me == mine.uid;

    if (b.status == StudioBattleStatus.invited) {
      if (now > b.inviteEndsAtMs) return const SizedBox.shrink();
      final invited = me == b.b.uid;
      final inviter = me == b.a.uid;
      if (!invited && !inviter) return const SizedBox.shrink();
      final left = ((b.inviteEndsAtMs - now) / 1000).ceil();
      return _Shell(
        child: Row(children: [
          const Icon(Icons.bolt_rounded, color: LiveStudioAccent.pink, size: 20),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              invited ? '${b.a.name} challenges you to a gift battle · ${left}s' : 'Waiting for ${b.b.name} to accept · ${left}s',
              maxLines: 2,
              style: LiveStudioType.s(12.5, FontWeight.w800, LiveStudioAccent.white),
            ),
          ),
          if (invited) ...[
            _pill('Accept', Icons.check_rounded, _busy ? null : () => _op('accept', b.id)),
            const SizedBox(width: 6),
            _pill('No', Icons.close_rounded, _busy ? null : () => _op('decline', b.id), fill: LiveStudioWorld.surface3),
          ] else
            _pill('Cancel', Icons.close_rounded, _busy ? null : () => _op('cancel', b.id), fill: LiveStudioWorld.surface3),
        ]),
      );
    }

    if (b.status != StudioBattleStatus.on && b.status != StudioBattleStatus.done) return const SizedBox.shrink();
    final over = b.status == StudioBattleStatus.done || now >= b.endsAtMs;
    if (b.status == StudioBattleStatus.on && over && iAmHost && !_finishing) {
      _finishing = true;
      Future.delayed(const Duration(seconds: 1), () => _op('finish', b.id));
    }
    final total = mine.score + other.score;
    final share = total == 0 ? 0.5 : (mine.score / total).clamp(0.06, 0.94);
    final left = ((b.endsAtMs - now) / 1000).ceil().clamp(0, 999);
    final result = !over
        ? '${left ~/ 60}:${(left % 60).toString().padLeft(2, '0')}'
        : mine.score == other.score
            ? 'Draw'
            : (mine.score > other.score ? '${mine.name} wins!' : '${other.name} wins!');
    return _Shell(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          StudioAvatar(name: mine.name, url: mine.avatarUrl, size: 24, fill: LiveStudioWorld.surface3, ring: LiveStudioAccent.blue),
          const SizedBox(width: 6),
          Text('${mine.score}', style: LiveStudioType.s(13, FontWeight.w900, LiveStudioAccent.white)),
          Expanded(
            child: Center(
              child: Text(over ? result : 'Gift battle · $result',
                  style: LiveStudioType.s(12, FontWeight.w800, over ? LiveStudioAccent.cyan : LiveStudioAccent.white)),
            ),
          ),
          Text('${other.score}', style: LiveStudioType.s(13, FontWeight.w900, LiveStudioAccent.white)),
          const SizedBox(width: 6),
          StudioAvatar(name: other.name, url: other.avatarUrl, size: 24, fill: LiveStudioWorld.surface3, ring: LiveStudioAccent.pink),
        ]),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(99),
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: share),
            duration: const Duration(milliseconds: 600),
            curve: Curves.easeOutCubic,
            builder: (_, f, _) => Row(children: [
              Expanded(flex: (f * 1000).round(), child: Container(height: 7, color: LiveStudioAccent.blue)),
              Expanded(flex: ((1 - f) * 1000).round(), child: Container(height: 7, color: LiveStudioAccent.pink)),
            ]),
          ),
        ),
      ]),
    );
  }
}

class _Shell extends StatelessWidget {
  const _Shell({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.symmetric(horizontal: 12),
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
        decoration: BoxDecoration(color: LiveStudioWorld.inWindow, borderRadius: BorderRadius.circular(16)),
        child: child,
      );
}
