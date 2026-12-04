import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../backend/pay/oneova_card_service.dart';
import '../../backend/pay/oneova_pay_service.dart';
import '../../shared/theme/app_theme.dart';
import 'oneova_card_face.dart';
import 'oneova_cards_screen.dart';

/// Make an Oneova card in a few taps: the server checks 18+ and the ID check,
/// the person picks a colour and the name, then approves with face or fingerprint.
class CreateCardScreen extends ConsumerStatefulWidget {
  const CreateCardScreen({super.key});

  @override
  ConsumerState<CreateCardScreen> createState() => _CreateCardScreenState();
}

class _CreateCardScreenState extends ConsumerState<CreateCardScreen> {
  late final Future<CardEligibility> _check = ref.read(oneovaCardServiceProvider).eligibility();
  final _name = TextEditingController(text: _suggestedName());
  String _colour = 'ocean';
  bool _busy = false;
  bool _done = false;

  static String _suggestedName() {
    final n = (FirebaseAuth.instance.currentUser?.displayName ?? '').trim().toUpperCase();
    final clean = n.replaceAll(RegExp(r"[^\p{L} .'-]", unicode: true), '').replaceAll(RegExp(r'\s+'), ' ').trim();
    return clean.length > 26 ? clean.substring(0, 26).trim() : clean;
  }

  bool get _nameOk => RegExp(r"^\p{L}[\p{L} .'-]{1,25}$", unicode: true).hasMatch(_name.text.trim().toUpperCase());

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _make() async {
    setState(() => _busy = true);
    try {
      await ref.read(oneovaCardServiceProvider).create(nameOnCard: _name.text.trim(), colour: _colour);
      HapticFeedback.heavyImpact();
      if (!mounted) return;
      setState(() => _done = true);
      await Future<void>.delayed(const Duration(milliseconds: 1400));
      if (mounted) context.pop();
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.bg,
      appBar: AppBar(
        backgroundColor: context.bg,
        elevation: 0,
        leading: IconButton(icon: Icon(Icons.close_rounded, color: context.textPrimary), onPressed: () => context.pop()),
        title: Text('New Oneova card', style: GoogleFonts.inter(color: context.textPrimary, fontWeight: FontWeight.w800)),
      ),
      body: FutureBuilder<CardEligibility>(
        future: _check,
        builder: (context, snap) {
          if (snap.hasError) return _Blocked(icon: Icons.cloud_off_rounded, title: 'Couldn’t check right now', text: cardErrorText(snap.error!));
          if (!snap.hasData) return const Center(child: CircularProgressIndicator(color: AppColors.brandBlue));
          final e = snap.data!;
          if (!e.canCreate) {
            return switch (e.reason) {
              'verify' => _Blocked(
                  icon: Icons.verified_user_rounded,
                  title: 'Verify your identity first',
                  text: 'Cards are for people 18 and over with an approved ID and selfie. It takes a few minutes, then come back here.',
                  action: 'Verify my identity',
                  onAction: () => context.push('/wallet/verify'),
                ),
              'max' => _Blocked(
                  icon: Icons.credit_card_rounded,
                  title: 'You have ${e.maxCards} cards',
                  text: 'That’s the most for now. Close a card in its settings to make a new one.',
                ),
              'country' => const _Blocked(
                  icon: Icons.public_rounded,
                  title: 'Opening soon in your country',
                  text: 'Oneova cards are coming to your country with our card partner. We’ll let you know.',
                ),
              _ => const _Blocked(icon: Icons.hourglass_top_rounded, title: 'Paused for a moment', text: 'Try again in a little while.'),
            };
          }
          return _form(e);
        },
      ),
    );
  }

  Widget _form(CardEligibility e) {
    return ListView(padding: const EdgeInsets.fromLTRB(20, 4, 20, 32), children: [
      AnimatedScale(
        scale: _done ? 1.04 : 1,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutBack,
        child: Stack(children: [
          OneovaCardFace(colour: _colour, nameOnCard: _name.text.trim().toUpperCase(), test: e.testMoney),
          if (_done)
            Positioned.fill(
              child: Container(
                alignment: Alignment.center,
                decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.25), borderRadius: BorderRadius.circular(22)),
                child: const Icon(Icons.check_circle_rounded, color: Colors.white, size: 64),
              ),
            ),
        ]),
      ),
      const SizedBox(height: 24),
      Text('Colour', style: GoogleFonts.inter(color: context.textPrimary, fontWeight: FontWeight.w800, fontSize: 15)),
      const SizedBox(height: 10),
      Row(children: [
        for (final id in CardPalette.ids)
          Expanded(
            child: GestureDetector(
              onTap: () {
                HapticFeedback.selectionClick();
                setState(() => _colour = id);
              },
              child: Column(children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  height: 44,
                  margin: const EdgeInsets.symmetric(horizontal: 5),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    gradient: LinearGradient(colors: CardPalette.colours(id)),
                    border: Border.all(color: _colour == id ? AppColors.brandPink : Colors.transparent, width: 2.5),
                  ),
                  child: _colour == id ? const Icon(Icons.check_rounded, color: Colors.white) : null,
                ),
                const SizedBox(height: 4),
                Text(CardPalette.label(id), style: GoogleFonts.inter(color: context.textSecondary, fontSize: 12, fontWeight: FontWeight.w600)),
              ]),
            ),
          ),
      ]),
      const SizedBox(height: 20),
      Text('Name on the card', style: GoogleFonts.inter(color: context.textPrimary, fontWeight: FontWeight.w800, fontSize: 15)),
      const SizedBox(height: 8),
      TextField(
        controller: _name,
        maxLength: 26,
        textCapitalization: TextCapitalization.characters,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          hintText: 'AS ON YOUR ID',
          counterText: '',
          filled: true,
          fillColor: context.surface,
          errorText: _name.text.isEmpty || _nameOk ? null : 'Letters, spaces, dots and dashes only',
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: context.border)),
          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: context.border)),
          focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: AppColors.brandBlue, width: 1.6)),
        ),
      ),
      const SizedBox(height: 18),
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: context.surface, borderRadius: BorderRadius.circular(20), border: Border.all(color: context.border)),
        child: Column(children: [
          _Line(icon: Icons.account_balance_wallet_rounded, text: 'Spends from your Oneova balance, in ${e.currency}'),
          _Line(icon: Icons.speed_rounded, text: 'Up to ${formatMinor(e.levelDailyMinor, e.currency)} a day. You can lower it any time'),
          const _Line(icon: Icons.language_rounded, text: 'Online purchases on, purchases abroad off'),
          if (e.testMoney) const _Line(icon: Icons.science_rounded, text: 'Test card: test money only, no real shops yet', accent: true),
        ]),
      ),
      const SizedBox(height: 20),
      FilledButton.icon(
        onPressed: _busy || _done || !_nameOk ? null : _make,
        icon: _busy
            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
            : const Icon(Icons.fingerprint_rounded),
        label: Text(_done ? 'Your card is ready' : 'Make my card'),
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.brandBlue,
          padding: const EdgeInsets.symmetric(vertical: 16),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          textStyle: GoogleFonts.inter(fontWeight: FontWeight.w800, fontSize: 16),
        ),
      ),
      const SizedBox(height: 10),
      Text('You’ll approve with your face or fingerprint.', textAlign: TextAlign.center, style: GoogleFonts.inter(color: context.textMuted, fontSize: 12.5)),
    ]);
  }
}

class _Line extends StatelessWidget {
  const _Line({required this.icon, required this.text, this.accent = false});
  final IconData icon;
  final String text;
  final bool accent;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          Icon(icon, size: 20, color: accent ? AppColors.brandPink : AppColors.brandBlue),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: GoogleFonts.inter(color: context.textPrimary, fontSize: 13.5, fontWeight: FontWeight.w600))),
        ]),
      );
}

class _Blocked extends StatelessWidget {
  const _Blocked({required this.icon, required this.title, required this.text, this.action, this.onAction});
  final IconData icon;
  final String title;
  final String text;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 76,
              height: 76,
              decoration: BoxDecoration(color: AppColors.brandBlue.withValues(alpha: 0.10), shape: BoxShape.circle),
              child: Icon(icon, color: AppColors.brandBlue, size: 36),
            ),
            const SizedBox(height: 18),
            Text(title, textAlign: TextAlign.center, style: GoogleFonts.inter(color: context.textPrimary, fontSize: 20, fontWeight: FontWeight.w900)),
            const SizedBox(height: 8),
            Text(text, textAlign: TextAlign.center, style: GoogleFonts.inter(color: context.textSecondary, fontSize: 14.5, height: 1.4)),
            if (action != null) ...[
              const SizedBox(height: 22),
              FilledButton(
                onPressed: onAction,
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.brandBlue,
                  padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                ),
                child: Text(action!, style: GoogleFonts.inter(fontWeight: FontWeight.w800)),
              ),
            ],
          ]),
        ),
      );
}
