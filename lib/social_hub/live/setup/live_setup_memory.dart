// The host's last live setup, kept on this phone so "Go live again" opens the
// wizard ready at Review (per signed-in account).

import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'live_setup_config.dart';

class LiveSetupMemory {
  const LiveSetupMemory();

  static String? _key() {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    return uid == null ? null : 'live_setup_last_$uid';
  }

  Future<LiveSetupConfig?> load() async {
    final k = _key();
    if (k == null) return null;
    try {
      final raw = (await SharedPreferences.getInstance()).getString(k);
      if (raw == null) return null;
      final m = jsonDecode(raw);
      return m is Map<String, dynamic> ? LiveSetupConfig.fromMemory(m) : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> save(LiveSetupConfig cfg) async {
    final k = _key();
    if (k == null) return;
    try {
      await (await SharedPreferences.getInstance()).setString(k, jsonEncode(cfg.toMemory()));
    } catch (_) {}
  }
}

final liveSetupMemoryProvider = Provider<LiveSetupMemory>((ref) => const LiveSetupMemory());

/// The remembered setup, or null before the first live on this phone.
final lastLiveSetupProvider = FutureProvider.autoDispose<LiveSetupConfig?>(
  (ref) => ref.watch(liveSetupMemoryProvider).load(),
);
