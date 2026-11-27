// Which lives to show first. Pure scoring (tested) + a small on-phone taste
// profile (the categories this person actually watches).
//
// Signals, strongest first:
//  1. people you follow (always ahead of everyone else);
//  2. categories you watch (share of your recent live views);
//  3. engagement per minute (likes + comments, comments count more);
//  4. audience size (log scale, so one huge live can't bury everyone);
//  5. just started (fresh lives get a short push so new creators are seen).

import 'dart:convert';
import 'dart:math' as math;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../backend/live/models/live_models.dart';

/// Category → share of this person's recent live views (0–1, sums to ≤ 1).
typedef LiveTaste = Map<String, double>;

class LiveRanker {
  const LiveRanker({this.followed = const {}, this.taste = const {}});

  final Set<String> followed;
  final LiveTaste taste;

  static double _log2(num x) => math.log(1 + math.max(0, x)) / math.ln2;

  double score(LiveStream s, DateTime now) {
    final minutes = math.max(1.0, now.difference(s.createdAt).inSeconds / 60.0);
    final engagement = (s.totalLikes + 3 * s.totalComments) / minutes;
    var v = 0.0;
    v += 15 * (taste[s.category] ?? 0);
    v += 10 * _log2(engagement);
    v += 12 * _log2(s.viewerCount);
    if (minutes < 20) v += 10 * (1 - minutes / 20);
    if (s.viewerCount < 3 && minutes < 15) v += 4;
    return v;
  }

  /// Highest score first; ties go to more viewers, then newer.
  List<LiveStream> rank(Iterable<LiveStream> lives, {DateTime? now}) {
    final t = now ?? DateTime.now();
    final scored = [for (final s in lives) (s, score(s, t))];
    scored.sort((a, b) {
      final fa = followed.contains(a.$1.hostId), fb = followed.contains(b.$1.hostId);
      if (fa != fb) return fa ? -1 : 1;
      final c = b.$2.compareTo(a.$2);
      if (c != 0) return c;
      final v = b.$1.viewerCount.compareTo(a.$1.viewerCount);
      return v != 0 ? v : b.$1.createdAt.compareTo(a.$1.createdAt);
    });
    return [for (final e in scored) e.$1];
  }
}

/// Remembers the last 60 live categories this person watched, on this phone.
class LiveTasteStore {
  const LiveTasteStore();
  static const _max = 60;

  static String? _key() {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    return uid == null ? null : 'live_taste_$uid';
  }

  static LiveTaste shares(List<String> recent) {
    if (recent.isEmpty) return const {};
    final counts = <String, int>{};
    for (final c in recent) {
      counts[c] = (counts[c] ?? 0) + 1;
    }
    return {for (final e in counts.entries) e.key: e.value / recent.length};
  }

  Future<List<String>> _recent() async {
    final k = _key();
    if (k == null) return const [];
    try {
      final raw = (await SharedPreferences.getInstance()).getString(k);
      final l = raw == null ? null : jsonDecode(raw);
      return l is List ? l.whereType<String>().toList() : const [];
    } catch (_) {
      return const [];
    }
  }

  Future<LiveTaste> load() async => shares(await _recent());

  Future<void> noteWatched(String category) async {
    final k = _key();
    if (k == null || category.isEmpty) return;
    final next = [...await _recent(), category];
    try {
      await (await SharedPreferences.getInstance()).setString(
        k,
        jsonEncode(next.length > _max ? next.sublist(next.length - _max) : next),
      );
    } catch (_) {}
  }
}

final liveTasteStoreProvider = Provider<LiveTasteStore>((ref) => const LiveTasteStore());
final liveTasteProvider = FutureProvider<LiveTaste>((ref) => ref.watch(liveTasteStoreProvider).load());
