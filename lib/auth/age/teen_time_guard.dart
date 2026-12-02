import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../shared/theme/app_theme.dart';
import 'age_gate.dart';

/// Daily time limit and quiet hours for teen accounts
/// (teen_settings/{uid}: dailyLimitMinutes, quietHours {start,end} "HH:mm").
///
/// Counts minutes while the app is open, per day, on this phone. When the
/// limit is reached or it's quiet hours, a screen covers the app. 13–15 teens
/// can't dismiss it; 16–17 teens can snooze it for 15 minutes.
class TeenTimeGuard extends StatefulWidget {
  const TeenTimeGuard({super.key, required this.child});
  final Widget child;

  @override
  State<TeenTimeGuard> createState() => _TeenTimeGuardState();
}

enum _Block { none, limit, quiet }

/// Pure check, exposed for tests.
bool inQuietHours(Map? quiet, DateTime now) {
  if (quiet == null) return false;
  int? mins(Object? v) {
    final m = RegExp(r'^(\d{2}):(\d{2})$').firstMatch('$v');
    return m == null ? null : int.parse(m[1]!) * 60 + int.parse(m[2]!);
  }

  final s = mins(quiet['start']), e = mins(quiet['end']);
  if (s == null || e == null || s == e) return false;
  final n = now.hour * 60 + now.minute;
  return s < e ? (n >= s && n < e) : (n >= s || n < e);
}

class _TeenTimeGuardState extends State<TeenTimeGuard> with WidgetsBindingObserver {
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _sub;
  Timer? _tick;
  Map<String, dynamic>? _settings;
  String? _uid;
  int _usedSeconds = 0;
  DateTime? _snoozedUntil;
  bool _foreground = true;

  String get _dayKey {
    final n = DateTime.now();
    return 'teen_time_${_uid}_${n.year}${n.month.toString().padLeft(2, '0')}${n.day.toString().padLeft(2, '0')}';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AgeGate.instance.addListener(_sync);
    _sync();
    _tick = Timer.periodic(const Duration(seconds: 30), (_) => _onTick());
  }

  void _sync() {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final teen = AgeGate.instance.isTeen;
    if (!teen || uid == null) {
      _sub?.cancel();
      _sub = null;
      _uid = null;
      if (_settings != null) setState(() => _settings = null);
      return;
    }
    if (uid == _uid) return;
    _uid = uid;
    _sub?.cancel();
    _sub = FirebaseFirestore.instance.collection('teen_settings').doc(uid).snapshots().listen(
          (d) => mounted ? setState(() => _settings = d.data()) : null,
          onError: (_) {},
        );
    SharedPreferences.getInstance().then((p) {
      if (mounted) setState(() => _usedSeconds = p.getInt(_dayKey) ?? 0);
    }).catchError((_) {});
  }

  Future<void> _onTick() async {
    if (_uid == null || !_foreground) return;
    _usedSeconds += 30;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setInt(_dayKey, _usedSeconds);
    } catch (_) {}
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground && _uid != null) {
      // New day → start counting again.
      SharedPreferences.getInstance().then((p) {
        if (mounted) setState(() => _usedSeconds = p.getInt(_dayKey) ?? 0);
      }).catchError((_) {});
    }
  }

  _Block get _block {
    final s = _settings;
    if (s == null) return _Block.none;
    if (_snoozedUntil != null && DateTime.now().isBefore(_snoozedUntil!)) return _Block.none;
    if (inQuietHours(s['quietHours'] as Map?, DateTime.now())) return _Block.quiet;
    final limit = s['dailyLimitMinutes'];
    if (limit is int && _usedSeconds >= limit * 60) return _Block.limit;
    return _Block.none;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    AgeGate.instance.removeListener(_sync);
    _sub?.cancel();
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final block = _block;
    if (block == _Block.none) return widget.child;
    final canSnooze = !AgeGate.instance.isYoungTeen;
    return Stack(children: [
      widget.child,
      Positioned.fill(
        child: Material(
          color: context.bg,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(block == _Block.quiet ? Icons.bedtime_outlined : Icons.timer_off_outlined,
                    size: 54, color: context.brandBlue),
                const SizedBox(height: 18),
                Text(block == _Block.quiet ? 'It’s quiet hours' : 'Time’s up for today',
                    textAlign: TextAlign.center, style: AppTheme.h1Style.copyWith(color: context.textPrimary)),
                const SizedBox(height: 10),
                Text(
                  block == _Block.quiet
                      ? 'Oneova is paused until quiet hours end. Get some rest.'
                      : 'You’ve reached your daily time on Oneova. See you tomorrow.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: context.textSecondary, fontSize: 15, height: 1.4),
                ),
                if (canSnooze) ...[
                  const SizedBox(height: 22),
                  TextButton(
                    onPressed: () => setState(() => _snoozedUntil = DateTime.now().add(const Duration(minutes: 15))),
                    child: const Text('15 more minutes'),
                  ),
                ],
              ]),
            ),
          ),
        ),
      ),
    ]);
  }
}
