import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../backend/pay/oneova_card_service.dart';
import '../../backend/pay/oneova_pay_service.dart';
import '../../shared/theme/app_theme.dart';
import 'oneova_card_face.dart';
import 'oneova_cards_screen.dart';

/// One card's limits and switches, and closing it. Saving is approved with
/// face or fingerprint; the server checks the limits fit the person's level.
class CardSettingsScreen extends ConsumerStatefulWidget {
  const CardSettingsScreen({super.key, required this.cardId});
  final String cardId;

  @override
  ConsumerState<CardSettingsScreen> createState() => _CardSettingsScreenState();
}

class _CardSettingsScreenState extends ConsumerState<CardSettingsScreen> {
  final _perTx = TextEditingController();
  final _daily = TextEditingController();
  bool _online = true;
  bool _abroad = false;
  bool _fromBalance = true;
  bool _loaded = false;
  bool _busy = false;

  OneovaCardService get _svc => ref.read(oneovaCardServiceProvider);

  @override
  void dispose() {
    _perTx.dispose();
    _daily.dispose();
    super.dispose();
  }

  String _major(int minor, String currency) {
    final e = currencyExponent(currency);
    final v = minor / (e == 0 ? 1 : 100);
    return v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(e);
  }

  void _fill(OneovaCard c) {
    if (_loaded) return;
    _loaded = true;
    _perTx.text = _major(c.perTxMinor, c.currency);
    _daily.text = _major(c.dailyMinor, c.currency);
    _online = c.online;
    _abroad = c.abroad;
    _fromBalance = c.spendFromBalance;
  }

  Future<void> _run(Future<void> Function() task, String done, {bool leave = false}) async {
    setState(() => _busy = true);
    try {
      await task();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(done), behavior: SnackBarBehavior.floating));
      if (leave) context.pop();
    } catch (e) {
      if (!mounted) return;
      if (e is CardPhoneNotReady) {
        await showPhoneSetup(context);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(cardErrorText(e)), behavior: SnackBarBehavior.floating));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _close(OneovaCard c) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.delete_forever_rounded, color: AppColors.brandPink, size: 34),
        title: Text('Close the card ending ${c.last4}?'),
        content: Text(
          'The card stops working for good. ${c.pocketMinor > 0 ? '${formatMinor(c.pocketMinor, c.currency)} in its pocket goes back to your balance. ' : ''}'
          'Purchases already waiting still finish.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep card')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.brandPink),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Close card'),
          ),
        ],
      ),
    );
    if (yes == true) await _run(() => _svc.close(c.id), 'Card closed', leave: true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.bg,
      appBar: AppBar(
        backgroundColor: context.bg,
        elevation: 0,
        leading: IconButton(icon: Icon(Icons.arrow_back_rounded, color: context.textPrimary), onPressed: () => context.pop()),
        title: Text('Card settings', style: GoogleFonts.inter(color: context.textPrimary, fontWeight: FontWeight.w800)),
      ),
      body: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
        stream: FirebaseFirestore.instance.doc('pay_cards/${widget.cardId}').snapshots(),
        builder: (context, snap) {
          if (snap.hasError) return Center(child: Text('Card not found', style: GoogleFonts.inter(color: context.textSecondary)));
          if (!snap.hasData) return const Center(child: CircularProgressIndicator(color: AppColors.brandBlue));
          if (!snap.data!.exists) return Center(child: Text('Card not found', style: GoogleFonts.inter(color: context.textSecondary)));
          final c = OneovaCard.fromDoc(snap.data!);
          _fill(c);
          if (c.closed) return Center(child: Text('This card was closed.', style: GoogleFonts.inter(color: context.textSecondary)));
          return ListView(padding: const EdgeInsets.fromLTRB(20, 4, 20, 32), children: [
            SizedBox(
              height: 96,
              child: Row(children: [
                SizedBox(
                  width: 150,
                  child: OneovaCardFace(colour: c.colour, nameOnCard: c.nameOnCard, last4: c.last4, test: c.test, frozen: c.frozen),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${CardPalette.label(c.colour)} card ·· ${c.last4}', style: GoogleFonts.inter(color: context.textPrimary, fontWeight: FontWeight.w800, fontSize: 16)),
                    const SizedBox(height: 2),
                    Text(c.frozen ? 'Frozen' : 'Active', style: GoogleFonts.inter(color: c.frozen ? AppColors.brandPink : AppColors.brandBlue, fontWeight: FontWeight.w700)),
                  ]),
                ),
              ]),
            ),
            const SizedBox(height: 22),
            _Title('Limits'),
            Row(children: [
              Expanded(child: _Money(controller: _perTx, currency: c.currency, label: 'One purchase')),
              const SizedBox(width: 10),
              Expanded(child: _Money(controller: _daily, currency: c.currency, label: 'Each day')),
            ]),
            const SizedBox(height: 6),
            Text('The day’s limit can go up to what your level allows.', style: GoogleFonts.inter(color: context.textMuted, fontSize: 12.5)),
            const SizedBox(height: 20),
            _Title('Where it works'),
            _Switch(
              icon: Icons.language_rounded,
              title: 'Online purchases',
              subtitle: 'Shops, apps and subscriptions on the internet',
              value: _online,
              onChanged: (v) => setState(() => _online = v),
            ),
            _Switch(
              icon: Icons.flight_takeoff_rounded,
              title: 'Purchases abroad',
              subtitle: 'Shops in other countries',
              value: _abroad,
              onChanged: (v) => setState(() => _abroad = v),
            ),
            _Switch(
              icon: Icons.account_balance_wallet_rounded,
              title: 'Also use my balance',
              subtitle: 'Off: the card spends only what is in its pocket',
              value: _fromBalance,
              onChanged: (v) => setState(() => _fromBalance = v),
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed: _busy
                  ? null
                  : () => _run(
                        () => _svc.saveSettings(
                          c.id,
                          perTx: num.tryParse(_perTx.text.replaceAll(',', '')) ?? 0,
                          daily: num.tryParse(_daily.text.replaceAll(',', '')) ?? 0,
                          online: _online,
                          abroad: _abroad,
                          spendFromBalance: _fromBalance,
                        ),
                        'Card settings saved',
                      ),
              icon: const Icon(Icons.fingerprint_rounded),
              label: const Text('Save'),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.brandBlue,
                padding: const EdgeInsets.symmetric(vertical: 15),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                textStyle: GoogleFonts.inter(fontWeight: FontWeight.w800, fontSize: 15),
              ),
            ),
            const SizedBox(height: 28),
            _Title('Card'),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.delete_forever_rounded, color: AppColors.brandPink),
              title: Text('Close this card', style: GoogleFonts.inter(color: AppColors.brandPink, fontWeight: FontWeight.w800)),
              subtitle: Text('Lost it or done with it? Close it for good.', style: GoogleFonts.inter(color: context.textMuted, fontSize: 12.5)),
              onTap: _busy ? null : () => _close(c),
            ),
          ]);
        },
      ),
    );
  }
}

class _Title extends StatelessWidget {
  const _Title(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Text(text, style: GoogleFonts.inter(color: context.textPrimary, fontSize: 17, fontWeight: FontWeight.w900)),
      );
}

class _Money extends StatelessWidget {
  const _Money({required this.controller, required this.currency, required this.label});
  final TextEditingController controller;
  final String currency;
  final String label;

  @override
  Widget build(BuildContext context) => TextField(
        controller: controller,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(
          labelText: label,
          prefixText: '$currency ',
          filled: true,
          fillColor: context.surface,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: context.border)),
          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: context.border)),
          focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: AppColors.brandBlue, width: 1.6)),
        ),
      );
}

class _Switch extends StatelessWidget {
  const _Switch({required this.icon, required this.title, required this.subtitle, required this.value, required this.onChanged});
  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        decoration: BoxDecoration(color: context.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: context.border)),
        child: SwitchListTile.adaptive(
          secondary: Icon(icon, color: AppColors.brandBlue),
          activeTrackColor: AppColors.brandBlue,
          title: Text(title, style: GoogleFonts.inter(color: context.textPrimary, fontWeight: FontWeight.w700)),
          subtitle: Text(subtitle, style: GoogleFonts.inter(color: context.textMuted, fontSize: 12.5)),
          value: value,
          onChanged: onChanged,
        ),
      );
}
