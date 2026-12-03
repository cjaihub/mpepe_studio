import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../backend/pay/oneova_card_service.dart';
import '../../backend/pay/oneova_pay_service.dart';
import '../../shared/theme/app_theme.dart';
import 'oneova_card_face.dart';

/// Wallet → Cards: every Oneova card the person has, its controls and its
/// purchases, all live from the server.
class OneovaCardsScreen extends ConsumerStatefulWidget {
  const OneovaCardsScreen({super.key});

  @override
  ConsumerState<OneovaCardsScreen> createState() => _OneovaCardsScreenState();
}

class _OneovaCardsScreenState extends ConsumerState<OneovaCardsScreen> {
  final _pages = PageController(viewportFraction: 0.88);
  int _index = 0;
  bool _busy = false;

  OneovaCardService get _svc => ref.read(oneovaCardServiceProvider);

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() task, {String? done}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await task();
      if (done != null && mounted) _toast(done);
    } catch (e) {
      if (!mounted) return;
      if (e is CardPhoneNotReady) {
        await showPhoneSetup(context);
      } else {
        _toast(cardErrorText(e));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toast(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text), behavior: SnackBarBehavior.floating));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.bg,
      appBar: AppBar(
        backgroundColor: context.bg,
        elevation: 0,
        leading: IconButton(icon: Icon(Icons.arrow_back_rounded, color: context.textPrimary), onPressed: () => context.pop()),
        title: Text('Your cards', style: GoogleFonts.inter(color: context.textPrimary, fontWeight: FontWeight.w800)),
      ),
      body: StreamBuilder<List<OneovaCard>>(
        stream: _svc.watchCards(),
        builder: (context, snap) {
          if (!snap.hasData) return const Center(child: CircularProgressIndicator(color: AppColors.brandBlue));
          final cards = snap.data!;
          if (cards.isEmpty) return const _NoCardYet();
          if (_index >= cards.length) _index = cards.length - 1;
          final card = cards[_index];
          return Stack(children: [
            ListView(padding: const EdgeInsets.only(bottom: 40), children: [
              const SizedBox(height: 6),
              SizedBox(
                height: (MediaQuery.of(context).size.width * 0.88 - 16) / 1.586 + 30,
                child: PageView.builder(
                  controller: _pages,
                  itemCount: cards.length + (cards.length < 3 ? 1 : 0),
                  onPageChanged: (i) {
                    if (i < cards.length) setState(() => _index = i);
                  },
                  itemBuilder: (context, i) {
                    if (i == cards.length) return const _AddCardTile();
                    final c = cards[i];
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(8, 4, 8, 26),
                      child: OneovaCardFace(
                        colour: c.colour,
                        nameOnCard: c.nameOnCard,
                        last4: c.last4,
                        expiry: c.expiry,
                        test: c.test,
                        frozen: c.frozen,
                        brand: c.brand,
                      ),
                    );
                  },
                ),
              ),
              _Dots(count: cards.length + (cards.length < 3 ? 1 : 0), index: _index),
              if (card.test) const _TestBanner(),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                child: Row(children: [
                  _Control(icon: Icons.visibility_rounded, label: 'Details', onTap: card.frozen ? null : () => _showDetails(card)),
                  _Control(
                    icon: card.frozen ? Icons.lock_open_rounded : Icons.ac_unit_rounded,
                    label: card.frozen ? 'Unfreeze' : 'Freeze',
                    highlight: card.frozen,
                    onTap: () => _run(
                      () => card.frozen ? _svc.unfreeze(card.id) : _svc.freeze(card.id),
                      done: card.frozen ? 'Card unfrozen' : 'Card frozen. Every purchase is refused until you unfreeze it.',
                    ),
                  ),
                  _Control(icon: Icons.savings_rounded, label: 'Pocket', onTap: () => _pocket(card)),
                  _Control(icon: Icons.tune_rounded, label: 'Settings', onTap: () => context.push('/wallet/cards/${card.id}/settings')),
                ]),
              ),
              _SpendCard(card: card),
              if (card.test)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: OutlinedButton.icon(
                    onPressed: card.frozen ? null : () => _testPurchase(card),
                    icon: const Icon(Icons.shopping_bag_rounded),
                    label: const Text('Try a test purchase'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.brandBlue,
                      side: BorderSide(color: AppColors.brandBlue.withValues(alpha: 0.4)),
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                      textStyle: GoogleFonts.inter(fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
              _Purchases(card: card, onRefund: (p) => _run(() => _svc.testRefund(p.purchaseId), done: 'The shop refunded it. The money is back in your balance.')),
            ]),
            if (_busy) const Positioned(top: 0, left: 0, right: 0, child: LinearProgressIndicator(minHeight: 2, color: AppColors.brandPink)),
          ]);
        },
      ),
    );
  }

  Future<void> _showDetails(OneovaCard card) => _run(() async {
        final details = await _svc.details(card.id);
        if (!mounted) return;
        await showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          backgroundColor: Colors.transparent,
          builder: (_) => CardDetailsSheet(card: card, details: details, service: _svc),
        );
      });

  Future<void> _pocket(OneovaCard card) async {
    final r = await showModalBottomSheet<({num amount, bool toCard})>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _PocketSheet(card: card),
    );
    if (r == null) return;
    await _run(
      () => _svc.movePocket(card.id, r.amount, toCard: r.toCard),
      done: r.toCard ? 'Moved to your card pocket' : 'Moved back to your balance',
    );
  }

  Future<void> _testPurchase(OneovaCard card) async {
    final r = await showModalBottomSheet<({num amount, String merchant, bool online, bool abroad})>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _TestPurchaseSheet(card: card),
    );
    if (r == null) return;
    await _run(() async {
      final res = await _svc.testPurchase(card.id, amount: r.amount, merchant: r.merchant, online: r.online, abroad: r.abroad);
      HapticFeedback.mediumImpact();
      if (mounted) _toast(res.approved ? 'Test purchase paid at ${r.merchant}' : 'Refused: ${res.text}');
    });
  }
}

/// Shown when this phone hasn't been set up to approve payments.
Future<void> showPhoneSetup(BuildContext context) => showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.fingerprint_rounded, color: AppColors.brandBlue, size: 36),
        title: const Text('Set up this phone first'),
        content: const Text('Card actions are approved with your face or fingerprint on a phone you set up for payments. It takes a minute.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Not now')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.brandBlue),
            onPressed: () {
              Navigator.pop(ctx);
              context.push('/id/devices');
            },
            child: const Text('Set up'),
          ),
        ],
      ),
    );

// ───────────────────────────── No card yet ─────────────────────────────

class _NoCardYet extends StatelessWidget {
  const _NoCardYet();

  @override
  Widget build(BuildContext context) {
    Widget point(IconData icon, String title, String text) => Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(color: AppColors.brandBlue.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(12)),
              child: Icon(icon, color: AppColors.brandBlue, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: GoogleFonts.inter(color: context.textPrimary, fontWeight: FontWeight.w800, fontSize: 15)),
                const SizedBox(height: 2),
                Text(text, style: GoogleFonts.inter(color: context.textSecondary, fontSize: 13.5, height: 1.35)),
              ]),
            ),
          ]),
        );
    return ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 32), children: [
      Transform.rotate(angle: -0.05, child: const OneovaCardFace(colour: 'bloom', nameOnCard: '')),
      const SizedBox(height: 28),
      Text('Your own Oneova Visa card', style: GoogleFonts.inter(color: context.textPrimary, fontSize: 24, fontWeight: FontWeight.w900, letterSpacing: -0.6)),
      const SizedBox(height: 6),
      Text('Ready in a few taps. Pay online and in apps, straight from your Oneova balance.',
          style: GoogleFonts.inter(color: context.textSecondary, fontSize: 15, height: 1.4)),
      const SizedBox(height: 22),
      point(Icons.bolt_rounded, 'Ready at once', 'Your card appears the moment you make it.'),
      point(Icons.fingerprint_rounded, 'Only you see the details', 'Card number shows for 30 seconds after your face or fingerprint. Screenshots are blocked.'),
      point(Icons.ac_unit_rounded, 'Freeze in one tap', 'Every purchase stops at once, and you set your own limits.'),
      point(Icons.savings_rounded, 'Card pocket', 'Set money aside for the card, so it can never take more.'),
      const SizedBox(height: 10),
      FilledButton.icon(
        onPressed: () => context.push('/wallet/cards/new'),
        icon: const Icon(Icons.add_card_rounded),
        label: const Text('Get your Oneova card'),
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.brandBlue,
          padding: const EdgeInsets.symmetric(vertical: 16),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          textStyle: GoogleFonts.inter(fontWeight: FontWeight.w800, fontSize: 16),
        ),
      ),
    ]);
  }
}

class _AddCardTile extends StatelessWidget {
  const _AddCardTile();

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 26),
        child: Material(
          color: context.surface,
          borderRadius: BorderRadius.circular(22),
          child: InkWell(
            borderRadius: BorderRadius.circular(22),
            onTap: () => context.push('/wallet/cards/new'),
            child: Container(
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(22), border: Border.all(color: context.border, width: 1.5)),
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                const Icon(Icons.add_card_rounded, color: AppColors.brandBlue, size: 36),
                const SizedBox(height: 8),
                Text('Add another card', style: GoogleFonts.inter(color: context.textPrimary, fontWeight: FontWeight.w800)),
                Text('One for shopping, one for subscriptions…', style: GoogleFonts.inter(color: context.textMuted, fontSize: 12.5)),
              ]),
            ),
          ),
        ),
      );
}

class _Dots extends StatelessWidget {
  const _Dots({required this.count, required this.index});
  final int count;
  final int index;

  @override
  Widget build(BuildContext context) => Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < count; i++)
            AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              margin: const EdgeInsets.symmetric(horizontal: 3),
              width: i == index ? 18 : 6,
              height: 6,
              decoration: BoxDecoration(color: i == index ? AppColors.brandBlue : context.border, borderRadius: BorderRadius.circular(99)),
            ),
        ],
      );
}

class _TestBanner extends StatelessWidget {
  const _TestBanner();

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.fromLTRB(16, 14, 16, 0),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: AppColors.brandPink.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(14)),
        child: Row(children: [
          const Icon(Icons.science_rounded, color: AppColors.brandPink, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text('Test card. It spends test money only and doesn’t work in real shops yet.',
                style: GoogleFonts.inter(color: context.textPrimary, fontSize: 13, fontWeight: FontWeight.w600)),
          ),
        ]),
      );
}

class _Control extends StatelessWidget {
  const _Control({required this.icon, required this.label, required this.onTap, this.highlight = false});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final colour = !enabled ? context.textMuted : (highlight ? AppColors.brandPink : AppColors.brandBlue);
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Material(
          color: context.surface,
          borderRadius: BorderRadius.circular(18),
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: onTap == null
                ? null
                : () {
                    HapticFeedback.selectionClick();
                    onTap!();
                  },
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 14),
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(18), border: Border.all(color: context.border)),
              child: Column(children: [
                Icon(icon, color: colour, size: 24),
                const SizedBox(height: 6),
                Text(label, style: GoogleFonts.inter(color: enabled ? context.textPrimary : context.textMuted, fontWeight: FontWeight.w700, fontSize: 12.5)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

class _SpendCard extends StatelessWidget {
  const _SpendCard({required this.card});
  final OneovaCard card;

  @override
  Widget build(BuildContext context) {
    final used = card.dailyMinor == 0 ? 0.0 : (card.spentTodayMinor / card.dailyMinor).clamp(0.0, 1.0);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: context.surface, borderRadius: BorderRadius.circular(20), border: Border.all(color: context.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text('Spent today', style: GoogleFonts.inter(color: context.textSecondary, fontSize: 13, fontWeight: FontWeight.w600)),
          const Spacer(),
          Text('${formatMinor(card.spentTodayMinor, card.currency)} of ${formatMinor(card.dailyMinor, card.currency)}',
              style: GoogleFonts.inter(color: context.textPrimary, fontSize: 13, fontWeight: FontWeight.w800)),
        ]),
        const SizedBox(height: 10),
        ClipRRect(
          borderRadius: BorderRadius.circular(99),
          child: LinearProgressIndicator(
            value: used,
            minHeight: 8,
            backgroundColor: context.border,
            color: used > 0.85 ? AppColors.brandPink : AppColors.brandBlue,
          ),
        ),
        const SizedBox(height: 14),
        Row(children: [
          Expanded(child: _Fact(label: 'Card pocket', value: formatMinor(card.pocketMinor, card.currency))),
          Expanded(child: _Fact(label: 'One purchase up to', value: formatMinor(card.perTxMinor, card.currency))),
        ]),
        const SizedBox(height: 10),
        Text(
          card.spendFromBalance
              ? 'Spends from the card pocket first, then your Oneova balance.'
              : 'Spends from the card pocket only.',
          style: GoogleFonts.inter(color: context.textMuted, fontSize: 12.5),
        ),
      ]),
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: GoogleFonts.inter(color: context.textMuted, fontSize: 12)),
        const SizedBox(height: 2),
        Text(value, style: GoogleFonts.inter(color: context.textPrimary, fontWeight: FontWeight.w800, fontSize: 15)),
      ]);
}

// ───────────────────────────── Purchases ─────────────────────────────

class _Purchases extends ConsumerWidget {
  const _Purchases({required this.card, required this.onRefund});
  final OneovaCard card;
  final ValueChanged<CardPurchase> onRefund;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 22, 16, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Purchases', style: GoogleFonts.inter(color: context.textPrimary, fontSize: 18, fontWeight: FontWeight.w900)),
        const SizedBox(height: 8),
        StreamBuilder<List<CardPurchase>>(
          stream: ref.read(oneovaCardServiceProvider).watchPurchases(card.id),
          builder: (context, snap) {
            final list = snap.data;
            if (list == null) return const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator(strokeWidth: 2)));
            if (list.isEmpty) {
              return Container(
                padding: const EdgeInsets.all(22),
                alignment: Alignment.center,
                child: Column(children: [
                  Icon(Icons.receipt_long_rounded, color: context.textMuted, size: 34),
                  const SizedBox(height: 8),
                  Text('No purchases yet', style: GoogleFonts.inter(color: context.textSecondary, fontWeight: FontWeight.w700)),
                ]),
              );
            }
            return Column(children: [for (final p in list) _PurchaseRow(p: p, onRefund: onRefund)]);
          },
        ),
      ]),
    );
  }
}

class _PurchaseRow extends StatelessWidget {
  const _PurchaseRow({required this.p, required this.onRefund});
  final CardPurchase p;
  final ValueChanged<CardPurchase> onRefund;

  @override
  Widget build(BuildContext context) {
    final (label, colour, icon) = switch (p.status) {
      'paid' => ('Paid', AppColors.brandBlue, Icons.check_circle_rounded),
      'held' => ('Waiting for the shop', AppColors.brandBlue, Icons.schedule_rounded),
      'returned' => ('Cancelled, money back', context.textMuted, Icons.undo_rounded),
      'refunded' => ('Refunded', context.textMuted, Icons.undo_rounded),
      _ => (p.reasonText ?? 'Refused', AppColors.brandPink, Icons.block_rounded),
    };
    final when = p.createdAt == null ? '' : MaterialLocalizations.of(context).formatShortDate(p.createdAt!);
    final canRefund = p.test && p.status == 'paid';
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: canRefund
          ? () async {
              final yes = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('Test a refund?'),
                  content: Text('The shop gives back ${formatMinor(p.amountMinor - p.refundedMinor, p.currency)} into your test balance.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                    FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Refund')),
                  ],
                ),
              );
              if (yes == true) onRefund(p);
            }
          : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
        child: Row(children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(color: colour.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(14)),
            child: Icon(p.online ? Icons.language_rounded : Icons.storefront_rounded, color: colour, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(p.merchant, maxLines: 1, overflow: TextOverflow.ellipsis, style: GoogleFonts.inter(color: context.textPrimary, fontWeight: FontWeight.w800)),
              const SizedBox(height: 2),
              Row(children: [
                Icon(icon, size: 13, color: colour),
                const SizedBox(width: 4),
                Flexible(child: Text([label, if (when.isNotEmpty) when].join(' · '), maxLines: 1, overflow: TextOverflow.ellipsis, style: GoogleFonts.inter(color: context.textMuted, fontSize: 12.5))),
              ]),
            ]),
          ),
          Text(
            '${p.status == 'declined' || p.status == 'returned' ? '' : '-'}${formatMinor(p.amountMinor, p.currency)}',
            style: GoogleFonts.inter(
              color: p.status == 'declined' || p.status == 'returned' ? context.textMuted : context.textPrimary,
              fontWeight: FontWeight.w800,
              decoration: p.status == 'declined' || p.status == 'returned' ? TextDecoration.lineThrough : null,
            ),
          ),
        ]),
      ),
    );
  }
}

// ───────────────────────────── Card details ─────────────────────────────

/// The card details, for 30 seconds, with screenshots blocked. Nothing is saved.
class CardDetailsSheet extends StatefulWidget {
  const CardDetailsSheet({super.key, required this.card, required this.details, required this.service});
  final OneovaCard card;
  final CardDetails details;
  final OneovaCardService service;

  @override
  State<CardDetailsSheet> createState() => _CardDetailsSheetState();
}

class _CardDetailsSheetState extends State<CardDetailsSheet> {
  Timer? _tick;
  int _left = 30;

  @override
  void initState() {
    super.initState();
    widget.service.secureScreen(true);
    _left = widget.details.expiresAt.difference(DateTime.now()).inSeconds.clamp(0, 30);
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _left--);
      if (_left <= 0) Navigator.of(context).maybePop();
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    widget.service.secureScreen(false);
    super.dispose();
  }

  Future<void> _copy(String label, String value) async {
    final copied = value.replaceAll(' ', '');
    await Clipboard.setData(ClipboardData(text: copied));
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$label copied'), duration: const Duration(seconds: 1)));
    // Clear it again soon after, unless something else was copied since.
    Future.delayed(const Duration(seconds: 45), () async {
      final now = await Clipboard.getData(Clipboard.kTextPlain);
      if (now?.text == copied) await Clipboard.setData(const ClipboardData(text: ''));
    });
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.details;
    Widget field(String label, String value, {bool copy = true}) => Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: GoogleFonts.inter(color: Colors.white70, fontSize: 10.5, fontWeight: FontWeight.w700, letterSpacing: 0.8)),
            const SizedBox(height: 2),
            GestureDetector(
              onTap: copy ? () => _copy(label, value) : null,
              child: Text(value, style: GoogleFonts.robotoMono(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700)),
            ),
          ]),
        );
    return Container(
      padding: EdgeInsets.fromLTRB(20, 14, 20, 24 + MediaQuery.of(context).padding.bottom),
      decoration: BoxDecoration(color: context.bg, borderRadius: const BorderRadius.vertical(top: Radius.circular(28))),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 40, height: 4, decoration: BoxDecoration(color: context.border, borderRadius: BorderRadius.circular(99))),
        const SizedBox(height: 16),
        OneovaCardFace(
          colour: widget.card.colour,
          nameOnCard: d.nameOnCard,
          test: d.test,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            GestureDetector(
              onTap: () => _copy('Card number', d.number),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(d.number, style: GoogleFonts.robotoMono(color: Colors.white, fontSize: 21, fontWeight: FontWeight.w700, letterSpacing: 1.5)),
              ),
            ),
            const SizedBox(height: 10),
            Row(children: [
              field('EXPIRES', d.expiry),
              field('SECURITY CODE', d.securityCode),
              field('NAME', d.nameOnCard, copy: false),
            ]),
          ]),
        ),
        const SizedBox(height: 18),
        Row(children: [
          SizedBox(
            width: 34,
            height: 34,
            child: Stack(alignment: Alignment.center, children: [
              CircularProgressIndicator(value: _left / 30, strokeWidth: 3, color: AppColors.brandBlue, backgroundColor: context.border),
              Text('$_left', style: GoogleFonts.inter(color: context.textPrimary, fontWeight: FontWeight.w800, fontSize: 12)),
            ]),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              d.test
                  ? 'Made-up test details: they start with 0000 and work nowhere. Tap a value to copy it.'
                  : 'Tap a value to copy it. Screenshots are blocked and these details hide on their own.',
              style: GoogleFonts.inter(color: context.textSecondary, fontSize: 13, height: 1.35),
            ),
          ),
        ]),
        const SizedBox(height: 16),
        SizedBox(
          width: double.infinity,
          child: FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.brandBlue,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            ),
            child: Text('Hide details', style: GoogleFonts.inter(fontWeight: FontWeight.w800)),
          ),
        ),
      ]),
    );
  }
}

// ───────────────────────────── Sheets ─────────────────────────────

class _Sheet extends StatelessWidget {
  const _Sheet({required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: Container(
          padding: EdgeInsets.fromLTRB(20, 14, 20, 20 + MediaQuery.of(context).padding.bottom),
          decoration: BoxDecoration(color: context.bg, borderRadius: const BorderRadius.vertical(top: Radius.circular(28))),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: context.border, borderRadius: BorderRadius.circular(99)))),
            const SizedBox(height: 16),
            Text(title, style: GoogleFonts.inter(color: context.textPrimary, fontSize: 20, fontWeight: FontWeight.w900)),
            const SizedBox(height: 14),
            ...children,
          ]),
        ),
      );
}

InputDecoration _amountBox(BuildContext context, String currency, String label) => InputDecoration(
      labelText: label,
      prefixText: '$currency ',
      filled: true,
      fillColor: context.surface,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: context.border)),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: context.border)),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: AppColors.brandBlue, width: 1.6)),
    );

ButtonStyle _primary() => FilledButton.styleFrom(
      backgroundColor: AppColors.brandBlue,
      padding: const EdgeInsets.symmetric(vertical: 15),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      textStyle: GoogleFonts.inter(fontWeight: FontWeight.w800, fontSize: 15),
    );

class _PocketSheet extends StatefulWidget {
  const _PocketSheet({required this.card});
  final OneovaCard card;

  @override
  State<_PocketSheet> createState() => _PocketSheetState();
}

class _PocketSheetState extends State<_PocketSheet> {
  final _amount = TextEditingController();
  bool _toCard = true;

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.card;
    final amount = num.tryParse(_amount.text.replaceAll(',', ''));
    return _Sheet(title: 'Card pocket', children: [
      Text('Money in the pocket is set aside for this card. Turn off “Also use my balance” in settings and the card can never take more.',
          style: GoogleFonts.inter(color: context.textSecondary, fontSize: 13.5, height: 1.4)),
      const SizedBox(height: 14),
      SegmentedButton<bool>(
        segments: const [
          ButtonSegment(value: true, icon: Icon(Icons.south_rounded), label: Text('To card')),
          ButtonSegment(value: false, icon: Icon(Icons.north_rounded), label: Text('To balance')),
        ],
        selected: {_toCard},
        onSelectionChanged: (s) => setState(() => _toCard = s.first),
      ),
      const SizedBox(height: 14),
      TextField(
        controller: _amount,
        autofocus: true,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        onChanged: (_) => setState(() {}),
        decoration: _amountBox(context, c.currency, 'Amount'),
      ),
      const SizedBox(height: 6),
      Text('In the pocket now: ${formatMinor(c.pocketMinor, c.currency)}', style: GoogleFonts.inter(color: context.textMuted, fontSize: 12.5)),
      const SizedBox(height: 16),
      FilledButton.icon(
        style: _primary(),
        onPressed: amount == null || amount <= 0 ? null : () => Navigator.pop(context, (amount: amount, toCard: _toCard)),
        icon: const Icon(Icons.fingerprint_rounded),
        label: const Text('Approve'),
      ),
    ]);
  }
}

class _TestPurchaseSheet extends StatefulWidget {
  const _TestPurchaseSheet({required this.card});
  final OneovaCard card;

  @override
  State<_TestPurchaseSheet> createState() => _TestPurchaseSheetState();
}

class _TestPurchaseSheetState extends State<_TestPurchaseSheet> {
  final _amount = TextEditingController();
  final _merchant = TextEditingController(text: 'Test shop');
  bool _online = true;
  bool _abroad = false;

  @override
  void dispose() {
    _amount.dispose();
    _merchant.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final amount = num.tryParse(_amount.text.replaceAll(',', ''));
    return _Sheet(title: 'Try a test purchase', children: [
      Text('A pretend shop asks to be paid. Your card runs every real check: freeze, limits, switches and money.',
          style: GoogleFonts.inter(color: context.textSecondary, fontSize: 13.5, height: 1.4)),
      const SizedBox(height: 14),
      TextField(controller: _merchant, maxLength: 40, decoration: _amountBox(context, '', 'Shop name').copyWith(prefixText: '', counterText: '')),
      const SizedBox(height: 10),
      TextField(
        controller: _amount,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        onChanged: (_) => setState(() {}),
        decoration: _amountBox(context, widget.card.currency, 'Amount'),
      ),
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        activeTrackColor: AppColors.brandBlue,
        value: _online,
        onChanged: (v) => setState(() => _online = v),
        title: const Text('Online shop'),
      ),
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        activeTrackColor: AppColors.brandBlue,
        value: _abroad,
        onChanged: (v) => setState(() => _abroad = v),
        title: const Text('Shop in another country'),
      ),
      const SizedBox(height: 6),
      FilledButton.icon(
        style: _primary(),
        onPressed: amount == null || amount <= 0
            ? null
            : () => Navigator.pop(context, (amount: amount, merchant: _merchant.text.trim().isEmpty ? 'Test shop' : _merchant.text.trim(), online: _online, abroad: _abroad)),
        icon: const Icon(Icons.shopping_bag_rounded),
        label: const Text('Pay with test card'),
      ),
    ]);
  }
}
