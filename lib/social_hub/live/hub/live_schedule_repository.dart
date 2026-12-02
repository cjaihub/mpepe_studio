// Scheduled lives (live_schedules, written by the lsSchedule callable) and
// recently ended lives, for the Live page.

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../auth/auth_repository.dart';
import '../../../backend/live/models/live_models.dart';
import '../setup/live_setup_config.dart';

enum LiveScheduleStatus { upcoming, live, done, missed, cancelled }

@immutable
class LiveSchedule {
  const LiveSchedule({
    required this.id,
    required this.hostId,
    required this.hostName,
    required this.hostAvatarUrl,
    required this.title,
    required this.description,
    required this.category,
    required this.mode,
    required this.startAt,
    required this.status,
    this.coverUrl,
    this.audienceMode = 'public',
    this.reminderCount = 0,
    this.streamId,
    this.youtubeStatus,
    this.youtubeUrl,
    this.youtubeError,
  });

  final String id;
  final String hostId;
  final String hostName;
  final String hostAvatarUrl;
  final String title;
  final String description;
  final String category;
  final LiveSetupMode mode;
  final DateTime startAt;
  final LiveScheduleStatus status;
  final String? coverUrl;
  final String audienceMode;
  final int reminderCount;
  final String? streamId;

  /// `scheduled`, `failed` or `notLinked` when YouTube was asked for.
  final String? youtubeStatus;
  final String? youtubeUrl;
  final String? youtubeError;

  bool get onYoutube => youtubeStatus == 'scheduled';

  factory LiveSchedule.fromDoc(String id, Map<String, dynamic> d) {
    final yt = (d['platforms'] is Map ? (d['platforms'] as Map)['youtube'] : null);
    final ytMap = yt is Map ? yt : const {};
    final ts = d['startAt'];
    return LiveSchedule(
      id: id,
      hostId: d['hostId'] as String? ?? '',
      hostName: d['hostName'] as String? ?? 'Creator',
      hostAvatarUrl: d['hostAvatarUrl'] as String? ?? '',
      title: d['title'] as String? ?? 'Live',
      description: d['description'] as String? ?? '',
      category: d['category'] as String? ?? 'Entertainment',
      mode: LiveSetupMode.fromQuery(d['mode'] as String?),
      startAt: ts is Timestamp ? ts.toDate() : DateTime.fromMillisecondsSinceEpoch(0),
      status: LiveScheduleStatus.values.firstWhere(
        (s) => s.name == d['status'],
        orElse: () => LiveScheduleStatus.upcoming,
      ),
      coverUrl: (d['coverUrl'] as String?)?.isNotEmpty == true ? d['coverUrl'] as String : null,
      audienceMode: d['audienceMode'] as String? ?? 'public',
      reminderCount: (d['reminderCount'] as num?)?.toInt().clamp(0, 1 << 30) ?? 0,
      streamId: d['streamId'] as String?,
      youtubeStatus: ytMap['status'] as String?,
      youtubeUrl: ytMap['watchUrl'] as String?,
      youtubeError: ytMap['error'] as String?,
    );
  }
}

/// Result of creating a schedule.
typedef ScheduleCreated = ({String id, String? youtubeStatus, String? youtubeError});

class LiveScheduleRepository {
  LiveScheduleRepository({FirebaseFirestore? db, FirebaseFunctions? fns})
    : _db = db ?? FirebaseFirestore.instance,
      _fns = fns ?? FirebaseFunctions.instance;

  final FirebaseFirestore _db;
  final FirebaseFunctions _fns;

  CollectionReference<Map<String, dynamic>> get _col => _db.collection('live_schedules');

  /// Upcoming lives from everyone, soonest first (next 30 days).
  Stream<List<LiveSchedule>> watchUpcoming({int limit = 40}) => _col
      .where('status', isEqualTo: 'upcoming')
      .where('startAt', isGreaterThan: Timestamp.fromDate(DateTime.now().subtract(const Duration(hours: 2))))
      .orderBy('startAt')
      .limit(limit)
      .snapshots()
      .map((q) => [for (final d in q.docs) LiveSchedule.fromDoc(d.id, d.data())]);

  /// The signed-in host's own upcoming lives.
  Stream<List<LiveSchedule>> watchMine(String uid) => _col
      .where('hostId', isEqualTo: uid)
      .where('status', isEqualTo: 'upcoming')
      .orderBy('startAt')
      .limit(10)
      .snapshots()
      .map((q) => [for (final d in q.docs) LiveSchedule.fromDoc(d.id, d.data())]);

  Stream<LiveSchedule?> watchOne(String id) =>
      _col.doc(id).snapshots().map((d) => d.exists ? LiveSchedule.fromDoc(d.id, d.data()!) : null);

  Future<LiveSchedule?> getOne(String id) async {
    final d = await _col.doc(id).get();
    return d.exists ? LiveSchedule.fromDoc(d.id, d.data()!) : null;
  }

  Stream<bool> watchReminder(String scheduleId, String uid) =>
      _col.doc(scheduleId).collection('reminders').doc(uid).snapshots().map((d) => d.exists);

  Future<void> setReminder(String scheduleId, bool on) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final ref = _col.doc(scheduleId).collection('reminders').doc(uid);
    if (on) {
      await ref.set({'createdAt': FieldValue.serverTimestamp()});
    } else {
      await ref.delete();
    }
  }

  /// Lives that ended in the last 24 hours (public ones), newest first.
  Stream<List<LiveStream>> watchRecentlyEnded({int limit = 20}) => _db
      .collection('live_streams')
      .where('status', isEqualTo: 'ended')
      .orderBy('endedAt', descending: true)
      .limit(limit * 2)
      .snapshots()
      .map((q) {
        final cutoff = DateTime.now().subtract(const Duration(hours: 24));
        final seen = <String>{};
        final out = <LiveStream>[];
        for (final d in q.docs) {
          try {
            final s = LiveStream.fromJson({...d.data(), 'id': d.id});
            final ended = s.endedAt;
            if (ended == null || ended.isBefore(cutoff) || s.audienceMode != 'public') continue;
            if (!seen.add(s.hostId)) continue; // one card per creator
            out.add(s);
          } catch (_) {}
          if (out.length >= limit) break;
        }
        return out;
      });

  Future<ScheduleCreated> create({
    required String title,
    String description = '',
    required String category,
    required LiveSetupMode mode,
    required DateTime startAt,
    String? coverUrl,
    String audienceMode = 'public',
    bool youtube = false,
  }) async {
    final res = await _fns.httpsCallable('lsSchedule').call<Map<String, dynamic>>({
      'op': 'create',
      'title': title,
      'description': description,
      'category': category,
      'mode': mode.wire,
      'startAtMs': startAt.millisecondsSinceEpoch,
      'coverUrl': coverUrl,
      'audienceMode': audienceMode,
      'platforms': [if (youtube) 'youtube'],
    });
    final data = Map<String, dynamic>.from(res.data);
    final yt = data['youtube'] is Map ? Map<String, dynamic>.from(data['youtube'] as Map) : null;
    return (
      id: data['scheduleId'] as String,
      youtubeStatus: yt?['status'] as String?,
      youtubeError: yt?['error'] as String?,
    );
  }

  Future<void> cancel(String scheduleId) =>
      _fns.httpsCallable('lsSchedule').call<Object?>({'op': 'cancel', 'scheduleId': scheduleId});

  Future<void> markStarted(String scheduleId, String streamId) =>
      _fns.httpsCallable('lsSchedule').call<Object?>({'op': 'started', 'scheduleId': scheduleId, 'streamId': streamId});
}

final liveScheduleRepositoryProvider = Provider<LiveScheduleRepository>((ref) => LiveScheduleRepository());

final upcomingLivesProvider = StreamProvider.autoDispose<List<LiveSchedule>>(
  (ref) => ref.watch(liveScheduleRepositoryProvider).watchUpcoming(),
);

final myUpcomingLivesProvider = StreamProvider.autoDispose<List<LiveSchedule>>((ref) {
  final uid = ref.watch(authStateProvider.select((a) => a.value?.uid));
  if (uid == null) return Stream.value(const []);
  return ref.watch(liveScheduleRepositoryProvider).watchMine(uid);
});

final liveScheduleProvider = StreamProvider.autoDispose.family<LiveSchedule?, String>(
  (ref, id) => ref.watch(liveScheduleRepositoryProvider).watchOne(id),
);

final liveReminderProvider = StreamProvider.autoDispose.family<bool, String>((ref, scheduleId) {
  final uid = ref.watch(authStateProvider.select((a) => a.value?.uid));
  if (uid == null) return Stream.value(false);
  return ref.watch(liveScheduleRepositoryProvider).watchReminder(scheduleId, uid);
});

final recentlyEndedLivesProvider = StreamProvider.autoDispose<List<LiveStream>>(
  (ref) => ref.watch(liveScheduleRepositoryProvider).watchRecentlyEnded(),
);
