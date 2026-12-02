import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../shared/theme/app_theme.dart';
import 'age_gate.dart';

const _blockedKey = 'age_gate_blocked_until_ms';

/// Neutral age screen (Google Play Families policy): asks for a birthday
/// without saying what age is needed, and doesn't start on a "passing" date.
/// Shown once after sign-in when the account has no birth date yet.
class BirthdayScreen extends StatefulWidget {
  const BirthdayScreen({super.key});

  static const route = '/auth/birthday';

  @override
  State<BirthdayScreen> createState() => _BirthdayScreenState();
}

class _BirthdayScreenState extends State<BirthdayScreen> {
  DateTime? _date;
  bool _saving = false;
  bool _blocked = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _checkDevice();
  }

  // Someone under 13 on this phone can't simply try another date right away.
  Future<void> _checkDevice() async {
    try {
      final p = await SharedPreferences.getInstance();
      final until = p.getInt(_blockedKey) ?? 0;
      if (until > DateTime.now().millisecondsSinceEpoch && mounted) setState(() => _blocked = true);
    } catch (_) {}
  }

  Future<void> _pick() async {
    final now = DateTime.now();
    var picked = _date ?? now;
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => Container(
        height: 300,
        color: ctx.surface,
        child: Column(
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Done'),
              ),
            ),
            Expanded(
              child: CupertinoDatePicker(
                mode: CupertinoDatePickerMode.date,
                initialDateTime: picked,
                minimumDate: DateTime(now.year - 120),
                maximumDate: now,
                onDateTimeChanged: (d) => picked = d,
              ),
            ),
          ],
        ),
      ),
    );
    if (mounted) setState(() => _date = DateTime(picked.year, picked.month, picked.day));
  }

  Future<void> _submit() async {
    final d = _date;
    if (d == null) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final band = await AgeGate.instance.submitBirthDate(d);
      if (!mounted) return;
      if (band == AgeBand.under13) {
        try {
          final p = await SharedPreferences.getInstance();
          await p.setInt(_blockedKey, DateTime.now().add(const Duration(days: 1)).millisecondsSinceEpoch);
        } catch (_) {}
        await FirebaseAuth.instance.signOut();
        if (mounted) setState(() => _blocked = true);
        return;
      }
      // Opened from a screen (e.g. buying coins): go back there.
      if (context.canPop()) {
        context.pop(band);
      } else {
        context.go('/hub/home');
      }
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.message ?? 'Something went wrong. Try again.');
    } catch (_) {
      setState(() => _error = 'Something went wrong. Check your connection and try again.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: context.bg,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
            child: _blocked ? _blockedView(context) : _askView(context),
          ),
        ),
      ),
    );
  }

  Widget _askView(BuildContext context) {
    final d = _date;
    final label = d == null
        ? 'Choose your birthday'
        : MaterialLocalizations.of(context).formatMediumDate(d);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.cake_outlined, size: 44, color: context.brandBlue),
        const SizedBox(height: 20),
        Text("When's your birthday?", style: AppTheme.h1Style.copyWith(color: context.textPrimary)),
        const SizedBox(height: 10),
        Text(
          'We use it to give you the right experience and keep Oneova safe. '
          'It isn’t shown on your profile.',
          style: TextStyle(color: context.textSecondary, fontSize: 15, height: 1.4),
        ),
        const SizedBox(height: 28),
        InkWell(
          onTap: _saving ? null : _pick,
          borderRadius: BorderRadius.circular(14),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
            decoration: BoxDecoration(
              color: context.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: context.border),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(label,
                      style: TextStyle(
                          color: d == null ? context.textMuted : context.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w600)),
                ),
                Icon(Icons.calendar_month_outlined, color: context.textSecondary),
              ],
            ),
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(_error!, style: const TextStyle(color: Colors.redAccent, fontSize: 14)),
        ],
        const Spacer(),
        Text(
          'You can’t change your birthday later in the app. If you make a mistake, contact support.',
          style: TextStyle(color: context.textMuted, fontSize: 13, height: 1.4),
        ),
        const SizedBox(height: 14),
        SizedBox(
          width: double.infinity,
          height: 52,
          child: FilledButton(
            onPressed: d == null || _saving ? null : _submit,
            style: FilledButton.styleFrom(
              backgroundColor: context.brandBlue,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            child: _saving
                ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white))
                : const Text('Continue', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          ),
        ),
      ],
    );
  }

  Widget _blockedView(BuildContext context) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(Icons.lock_clock_outlined, size: 52, color: context.textSecondary),
        const SizedBox(height: 20),
        Text('You can’t use Oneova right now',
            textAlign: TextAlign.center, style: AppTheme.h2Style.copyWith(color: context.textPrimary)),
        const SizedBox(height: 12),
        Text(
          'Based on your birthday, you’re not old enough for an Oneova account yet. '
          'If this is a mistake, contact support@oneova.site.',
          textAlign: TextAlign.center,
          style: TextStyle(color: context.textSecondary, fontSize: 15, height: 1.4),
        ),
      ],
    );
  }
}
