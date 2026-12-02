// LIVE STUDIO v2 — host entertainment + recording / restream (client side).
//
// - [studioFunProvider] (streamId) → live FunState from `studio/fun`;
// - [StudioFunApi] → lsFun (polls, timers, spotlight, celebrate, raffle);
// - [StudioBroadcastApi] → lsBroadcast / lsDestinations / lsRecordingDecision.
// Server: functions/src/liveStudio/fun.ts, broadcast.ts.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../coins/gift_catalog.dart';
import '../contracts/studio_contracts.dart';
import '../contracts/studio_ports.dart';
import '../session/studio_session_controller.dart';

int _int(Object? v) => v is num ? v.toInt() : 0;
String _str(Object? v) => v is String ? v : '';

@immutable
class StudioPoll {
  const StudioPoll({
    required this.id,
    required this.question,
    required this.options,
    required this.counts,
    required this.endsAtMs,
    required this.open,
  });
  final String id;
  final String question;
  final List<String> options;
  final List<int> counts;
  final int endsAtMs;
  final bool open;

  int get total => counts.fold(0, (a, b) => a + b);
  bool acceptingAt(int nowMs) => open && nowMs < endsAtMs;

  static StudioPoll? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final options = [for (final o in (raw['options'] as List? ?? const [])) _str(o)];
    final counts = [for (final c in (raw['counts'] as List? ?? const [])) _int(c)];
    while (counts.length < options.length) {
      counts.add(0);
    }
    return StudioPoll(
      id: _str(raw['id']),
      question: _str(raw['question']),
      options: options,
      counts: counts,
      endsAtMs: _int(raw['endsAtMs']),
      open: raw['open'] == true,
    );
  }
}

@immutable
class StudioFunState {
  const StudioFunState({
    this.poll,
    this.timerLabel,
    this.timerEndsAtMs,
    this.spotlightText,
    this.spotlightName = '',
    this.spotlightAvatarUrl = '',
    this.spotlightAtMs = 0,
    this.celebrateKind,
    this.celebrateAtMs = 0,
    this.raffleWinnerName,
    this.raffleWinnerAvatarUrl = '',
    this.raffleEntrants = 0,
    this.raffleAtMs = 0,
  });

  final StudioPoll? poll;
  final String? timerLabel;
  final int? timerEndsAtMs;
  final String? spotlightText;
  final String spotlightName;
  final String spotlightAvatarUrl;
  final int spotlightAtMs;
  final String? celebrateKind;
  final int celebrateAtMs;
  final String? raffleWinnerName;
  final String raffleWinnerAvatarUrl;
  final int raffleEntrants;
  final int raffleAtMs;

  factory StudioFunState.fromJson(Map<String, dynamic>? j) {
    if (j == null) return const StudioFunState();
    final t = j['timer'], s = j['spotlight'], c = j['celebrate'], r = j['raffle'];
    return StudioFunState(
      poll: StudioPoll.fromJson(j['poll']),
      timerLabel: t is Map ? _str(t['label']) : null,
      timerEndsAtMs: t is Map ? _int(t['endsAtMs']) : null,
      spotlightText: s is Map ? _str(s['text']) : null,
      spotlightName: s is Map ? _str(s['name']) : '',
      spotlightAvatarUrl: s is Map ? _str(s['avatarUrl']) : '',
      spotlightAtMs: s is Map ? _int(s['atMs']) : 0,
      celebrateKind: c is Map ? _str(c['kind']) : null,
      celebrateAtMs: c is Map ? _int(c['atMs']) : 0,
      raffleWinnerName: r is Map ? _str(r['winnerName']) : null,
      raffleWinnerAvatarUrl: r is Map ? _str(r['winnerAvatarUrl']) : '',
      raffleEntrants: r is Map ? _int(r['entrants']) : 0,
      raffleAtMs: r is Map ? _int(r['atMs']) : 0,
    );
  }
}

/// Live entertainment state for a stream (server-written `studio/fun`).
final studioFunProvider = StreamProvider.autoDispose.family<StudioFunState, String>((ref, streamId) {
  final db = ref.watch(studioFirestoreProvider);
  return db
      .doc('${StudioPaths.streams}/$streamId/studio/fun')
      .snapshots()
      .map((d) => StudioFunState.fromJson(d.data()));
});

class StudioFunApi {
  const StudioFunApi(this._call);
  final StudioCallPort _call;

  Future<Map<String, dynamic>> _op(String streamId, String op, [Map<String, dynamic> args = const {}]) =>
      _call.call('lsFun', {'streamId': streamId, 'op': op, ...args});

  Future<void> startPoll(String streamId, String question, List<String> options, {int seconds = 60}) =>
      _op(streamId, 'pollStart', {'question': question, 'options': options, 'seconds': seconds});
  Future<void> endPoll(String streamId) => _op(streamId, 'pollEnd');
  Future<void> vote(String streamId, int option) => _op(streamId, 'pollVote', {'option': option});
  Future<void> startTimer(String streamId, int seconds, {String? label}) =>
      _op(streamId, 'timerStart', {'seconds': seconds, 'label': ?label});
  Future<void> stopTimer(String streamId) => _op(streamId, 'timerStop');
  Future<void> spotlight(String streamId, {String? text, String? commentId}) =>
      _op(streamId, 'spotlight', {'text': ?text, 'commentId': ?commentId});
  Future<void> clearSpotlight(String streamId) => _op(streamId, 'spotlightClear');
  Future<void> celebrate(String streamId, String kind) => _op(streamId, 'celebrate', {'kind': kind});
  Future<void> raffle(String streamId) => _op(streamId, 'raffle');
}

final studioFunApiProvider = Provider<StudioFunApi>((ref) => StudioFunApi(ref.watch(studioCallPortProvider)));

/// A saved restream destination, as the server shows it (key masked).
@immutable
class LiveDestination {
  const LiveDestination({
    required this.id,
    required this.platform,
    required this.label,
    required this.url,
    required this.keyHint,
    required this.enabled,
  });
  final String id;
  final String platform;
  final String label;
  final String url;
  final String keyHint;
  final bool enabled;

  factory LiveDestination.fromJson(Map<String, dynamic> j) => LiveDestination(
        id: _str(j['id']),
        platform: _str(j['platform']),
        label: _str(j['label']),
        url: _str(j['url']),
        keyHint: _str(j['keyHint']),
        enabled: j['enabled'] != false,
      );
}

@immutable
class LiveRecordingStatus {
  const LiveRecordingStatus({
    required this.status,
    required this.record,
    required this.platforms,
    this.durationMs,
    this.sizeBytes,
    this.decision,
    this.path,
    this.error,
  });
  final String? status; // active · stopping · ready · failed
  final bool record;
  final List<String> platforms;
  final int? durationMs;
  final int? sizeBytes;
  final String? decision; // kept · discarded
  final String? path;
  final String? error;

  bool get active => status == 'active';
  bool get ready => status == 'ready';

  static LiveRecordingStatus? fromJson(Object? raw) {
    if (raw is! Map) return null;
    return LiveRecordingStatus(
      status: raw['status'] as String?,
      record: raw['record'] == true,
      platforms: [for (final p in (raw['platforms'] as List? ?? const [])) _str(p)],
      durationMs: raw['durationMs'] is num ? (raw['durationMs'] as num).toInt() : null,
      sizeBytes: raw['sizeBytes'] is num ? (raw['sizeBytes'] as num).toInt() : null,
      decision: raw['decision'] as String?,
      path: raw['path'] as String?,
      error: raw['error'] as String?,
    );
  }
}

class StudioBroadcastApi {
  const StudioBroadcastApi(this._call);
  final StudioCallPort _call;

  List<LiveDestination> _list(Map<String, dynamic> r) => [
        for (final d in (r['destinations'] as List? ?? const []))
          if (d is Map) LiveDestination.fromJson(Map<String, dynamic>.from(d)),
      ];

  Future<List<LiveDestination>> destinations() async => _list(await _call.call('lsDestinations', {'op': 'list'}));

  /// Saves (adds when [id] is null). An empty [key] keeps the saved key.
  Future<List<LiveDestination>> saveDestination({
    String? id,
    required String platform,
    required String label,
    required String url,
    required String key,
    bool enabled = true,
  }) async =>
      _list(await _call.call('lsDestinations', {
        'op': 'save',
        'id': ?id,
        'destination': {'platform': platform, 'label': label, 'url': url, 'key': key, 'enabled': enabled},
      }));

  Future<List<LiveDestination>> deleteDestination(String id) async =>
      _list(await _call.call('lsDestinations', {'op': 'delete', 'id': id}));

  Future<LiveRecordingStatus?> start(String streamId,
          {bool record = true, bool restream = true, String frame = 'portrait'}) async =>
      LiveRecordingStatus.fromJson((await _call.call('lsBroadcast', {
        'streamId': streamId,
        'op': 'start',
        'record': record,
        'restream': restream,
        'frame': frame,
      }))['recording']);

  Future<void> stop(String streamId) => _call.call('lsBroadcast', {'streamId': streamId, 'op': 'stop'});

  Future<LiveRecordingStatus?> status(String streamId) async =>
      LiveRecordingStatus.fromJson((await _call.call('lsBroadcast', {'streamId': streamId, 'op': 'status'}))['recording']);

  /// Returns the Storage path when kept.
  Future<String?> decide(String streamId, {required bool keep}) async {
    final r = await _call.call('lsRecordingDecision', {'streamId': streamId, 'keep': keep});
    return r['storagePath'] as String?;
  }
}

final studioBroadcastApiProvider =
    Provider<StudioBroadcastApi>((ref) => StudioBroadcastApi(ref.watch(studioCallPortProvider)));

/// Per-viewer display preferences for the studio (local only).
@immutable
class StudioViewPrefs {
  const StudioViewPrefs({this.cleanView = false, this.showEffects = true});
  final bool cleanView;
  final bool showEffects;
  StudioViewPrefs copyWith({bool? cleanView, bool? showEffects}) =>
      StudioViewPrefs(cleanView: cleanView ?? this.cleanView, showEffects: showEffects ?? this.showEffects);
}

class StudioViewPrefsController extends Notifier<StudioViewPrefs> {
  @override
  StudioViewPrefs build() => const StudioViewPrefs();
  void set(StudioViewPrefs p) => state = p;
}

final studioViewPrefsProvider =
    NotifierProvider<StudioViewPrefsController, StudioViewPrefs>(StudioViewPrefsController.new);

// ─── Gifts (server: functions/src/liveStudio/gifts.ts, battles.ts) ───────────
//
// One catalog for the whole app: lib/backend/coins/gift_catalog.dart (17
// gifts, same ids as the server's GIFT_CATALOG; the server sets the price).

@immutable
class StudioRecentGift {
  const StudioRecentGift({
    required this.id,
    required this.uid,
    required this.name,
    required this.avatarUrl,
    required this.gift,
    required this.qty,
    required this.atMs,
    this.toUid,
    this.toName,
  });
  final String id;
  final String uid;
  final String name;
  final String avatarUrl;
  final GiftType gift;
  final int qty;
  final int atMs;

  /// Set when the gift went to a guest on stage instead of the host.
  final String? toUid;
  final String? toName;

  int get coins => gift.coins * qty;
}

/// "Thank you" the host sent to a gifter (shown on everyone's screen).
@immutable
class StudioGiftThanks {
  const StudioGiftThanks({required this.id, required this.uid, required this.name, required this.avatarUrl, required this.atMs});
  final String id;
  final String uid;
  final String name;
  final String avatarUrl;
  final int atMs;
}

@immutable
class StudioGiftFeed {
  const StudioGiftFeed({this.recent = const [], this.thanks = const []});
  final List<StudioRecentGift> recent;
  final List<StudioGiftThanks> thanks;
}

StudioGiftFeed parseGiftFeed(Map<String, dynamic>? d) {
  final recent = <StudioRecentGift>[];
  for (final r in (d?['recent'] as List? ?? const [])) {
    if (r is! Map) continue;
    final id = r['giftId'];
    if (id is! String || !giftCatalog.any((g) => g.id == id)) continue;
    recent.add(StudioRecentGift(
      id: _str(r['id']),
      uid: _str(r['uid']),
      name: _str(r['name']),
      avatarUrl: _str(r['avatarUrl']),
      gift: giftById(id),
      qty: _int(r['qty']).clamp(1, 99),
      atMs: _int(r['atMs']),
      toUid: r['toUid'] is String ? r['toUid'] as String : null,
      toName: r['toName'] is String ? r['toName'] as String : null,
    ));
  }
  final thanks = <StudioGiftThanks>[
    for (final t in (d?['thanks'] as List? ?? const []))
      if (t is Map)
        StudioGiftThanks(id: _str(t['id']), uid: _str(t['uid']), name: _str(t['name']), avatarUrl: _str(t['avatarUrl']), atMs: _int(t['atMs'])),
  ];
  return StudioGiftFeed(recent: recent, thanks: thanks);
}

/// Recent gifts (newest first) and host thank-yous (`studio/gifts`).
final studioGiftDocProvider = StreamProvider.autoDispose.family<StudioGiftFeed, String>((ref, streamId) {
  final db = ref.watch(studioFirestoreProvider);
  return db.doc('${StudioPaths.streams}/$streamId/studio/gifts').snapshots().map((d) => parseGiftFeed(d.data()));
});

/// Recent gifts, newest first.
final studioGiftFeedProvider = Provider.autoDispose.family<AsyncValue<List<StudioRecentGift>>, String>(
  (ref, streamId) => ref.watch(studioGiftDocProvider(streamId)).whenData((f) => f.recent),
);

typedef StudioGifter = ({String uid, String name, String avatarUrl, int coins});

/// Top gifters of a live, most coins first.
final studioTopGiftersProvider = StreamProvider.autoDispose.family<List<StudioGifter>, String>((ref, streamId) {
  final db = ref.watch(studioFirestoreProvider);
  return db
      .collection('${StudioPaths.streams}/$streamId/studio_gift_totals')
      .orderBy('coins', descending: true)
      .limit(10)
      .snapshots()
      .map((q) => [
            for (final d in q.docs)
              (uid: d.id, name: _str(d.data()['name']), avatarUrl: _str(d.data()['avatarUrl']), coins: _int(d.data()['coins'])),
          ]);
});

/// uid → place (1–3) of this live's top three gifters, for the chat crowns.
final studioTopThreeProvider = Provider.autoDispose.family<Map<String, int>, String>((ref, streamId) {
  final top = ref.watch(studioTopGiftersProvider(streamId)).value ?? const [];
  return {for (final (i, g) in top.take(3).indexed) g.uid: i + 1};
});

/// My coin balance (`wallets/{uid}.balanceCoins`, server-written).
final studioMyCoinsProvider = StreamProvider.autoDispose<int>((ref) {
  final uid = ref.watch(studioMyUidProvider);
  if (uid == null) return Stream.value(0);
  return ref.watch(studioFirestoreProvider).doc('wallets/$uid').snapshots().map((d) => _int(d.data()?['balanceCoins']));
});

@immutable
class StudioGiftGoal {
  const StudioGiftGoal({required this.title, required this.target, required this.progress, this.reached = false});
  final String title;
  final int target;
  final int progress;
  final bool reached;
  double get fraction => target <= 0 ? 0 : (progress / target).clamp(0.0, 1.0);

  static StudioGiftGoal? fromJson(Object? v) {
    if (v is! Map || v['title'] is! String) return null;
    final target = _int(v['target']);
    if (target <= 0) return null;
    return StudioGiftGoal(title: v['title'] as String, target: target, progress: _int(v['progress']), reached: v['reachedAtMs'] != null);
  }
}

@immutable
class StudioGiftDeal {
  const StudioGiftDeal({required this.gift, required this.percentOff, required this.validDays});
  final GiftType gift;
  final int percentOff;
  final int validDays;

  static StudioGiftDeal? fromJson(Object? v) {
    if (v is! Map || v['giftId'] is! String) return null;
    final pct = _int(v['percentOff']);
    if (pct <= 0) return null;
    return StudioGiftDeal(gift: giftById(v['giftId'] as String), percentOff: pct, validDays: _int(v['validDays']).clamp(1, 30));
  }
}

/// Gift goal, Sell Live gift deal and battle id from the stream doc.
typedef StudioGiftExtras = ({StudioGiftGoal? goal, StudioGiftDeal? deal, String? battleId, String hostId, bool isShop});

final studioGiftExtrasProvider = StreamProvider.autoDispose.family<StudioGiftExtras, String>((ref, streamId) {
  return ref.watch(studioFirestoreProvider).doc('${StudioPaths.streams}/$streamId').snapshots().map((d) {
    final m = d.data();
    final b = m?['battleId'];
    return (
      goal: StudioGiftGoal.fromJson(m?['giftGoal']),
      deal: StudioGiftDeal.fromJson(m?['giftDeal']),
      battleId: b is String && b.isNotEmpty ? b : null,
      hostId: _str(m?['hostId']),
      isShop: m?['liveKind'] == 'shop',
    );
  });
});

enum StudioBattleStatus { invited, on, done, declined, cancelled }

@immutable
class StudioBattleSide {
  const StudioBattleSide({required this.uid, required this.streamId, required this.name, required this.avatarUrl, required this.score});
  final String uid;
  final String streamId;
  final String name;
  final String avatarUrl;
  final int score;

  static StudioBattleSide fromJson(Object? v) {
    final m = v is Map ? v : const {};
    return StudioBattleSide(
      uid: _str(m['uid']),
      streamId: _str(m['streamId']),
      name: _str(m['name']).isEmpty ? 'Host' : _str(m['name']),
      avatarUrl: _str(m['avatarUrl']),
      score: _int(m['score']),
    );
  }
}

@immutable
class StudioBattle {
  const StudioBattle({
    required this.id,
    required this.a,
    required this.b,
    required this.status,
    required this.inviteEndsAtMs,
    required this.endsAtMs,
    this.winner,
  });
  final String id;
  final StudioBattleSide a;
  final StudioBattleSide b;
  final StudioBattleStatus status;
  final int inviteEndsAtMs;
  final int endsAtMs;
  final String? winner;

  /// Mine first when I am one of the two lives.
  (StudioBattleSide, StudioBattleSide) sidesFor(String streamId) => b.streamId == streamId ? (b, a) : (a, b);

  static StudioBattle fromDoc(String id, Map<String, dynamic> d) => StudioBattle(
        id: id,
        a: StudioBattleSide.fromJson(d['a']),
        b: StudioBattleSide.fromJson(d['b']),
        status: StudioBattleStatus.values.firstWhere((s) => s.name == d['status'], orElse: () => StudioBattleStatus.cancelled),
        inviteEndsAtMs: _int(d['inviteEndsAtMs']),
        endsAtMs: _int(d['endsAtMs']),
        winner: d['winner'] is String ? d['winner'] as String : null,
      );
}

/// The battle this live is in (invited, on, or just finished), if any.
final studioBattleProvider = StreamProvider.autoDispose.family<StudioBattle?, String>((ref, streamId) {
  final id = ref.watch(studioGiftExtrasProvider(streamId).select((v) => v.value?.battleId));
  if (id == null) return Stream.value(null);
  return ref
      .watch(studioFirestoreProvider)
      .doc('live_battles/$id')
      .snapshots()
      .map((d) => d.exists ? StudioBattle.fromDoc(d.id, d.data()!) : null);
});

/// Other lives on air right now that the host could challenge.
final studioBattleOpponentsProvider =
    StreamProvider.autoDispose.family<List<({String streamId, String name, String avatarUrl, int viewers})>, String>((ref, streamId) {
  final me = ref.watch(studioMyUidProvider);
  return ref
      .watch(studioFirestoreProvider)
      .collection(StudioPaths.streams)
      .where('status', isEqualTo: 'live')
      .limit(30)
      .snapshots()
      .map((q) => [
            for (final d in q.docs)
              if (d.id != streamId && d.data()['hostId'] != me && (d.data()['audienceMode'] ?? 'public') == 'public')
                (
                  streamId: d.id,
                  name: _str(d.data()['hostDisplayName']).isEmpty ? 'Host' : _str(d.data()['hostDisplayName']),
                  avatarUrl: _str(d.data()['hostAvatarUrl']),
                  viewers: _int(d.data()['viewerCount']),
                ),
          ]);
});

/// Result of one send.
typedef StudioGiftSent = ({int balance, String? dealCode, int? dealPercent});

class StudioGiftApi {
  const StudioGiftApi(this._call);
  final StudioCallPort _call;

  /// Pass the same [requestId] when retrying one tap; the server charges once.
  /// [toUid] = a co-host / guest on stage (null = the host).
  Future<StudioGiftSent> send(String streamId, GiftType gift, {int qty = 1, String? toUid, String? requestId}) async {
    final r = await _call.call('lsGift', {
      'streamId': streamId,
      'giftId': gift.id,
      'qty': qty,
      'toUid': ?toUid,
      'requestId': requestId ?? const Uuid().v4(),
    });
    return (
      balance: _int(r['balanceCoins']),
      dealCode: r['dealCode'] is String ? r['dealCode'] as String : null,
      dealPercent: r['dealPercent'] is num ? (r['dealPercent'] as num).toInt() : null,
    );
  }

  Future<void> setGoal(String streamId, {required String title, required int target}) async {
    await _call.call('lsGiftGoal', {'streamId': streamId, 'title': title, 'target': target});
  }
  Future<void> clearGoal(String streamId) async {
    await _call.call('lsGiftGoal', {'streamId': streamId, 'clear': true});
  }
  Future<void> thank(String streamId, String toUid) async {
    await _call.call('lsGiftThanks', {'streamId': streamId, 'toUid': toUid});
  }
  Future<void> setDeal(String streamId, {required GiftType gift, required int percentOff, int validDays = 7}) async {
    await _call.call('lsGiftDeal', {'streamId': streamId, 'giftId': gift.id, 'percentOff': percentOff, 'validDays': validDays});
  }
  Future<void> clearDeal(String streamId) async {
    await _call.call('lsGiftDeal', {'streamId': streamId, 'clear': true});
  }

  Future<void> inviteBattle(String streamId, String opponentStreamId) async {
    await _call.call('lsBattle', {'op': 'invite', 'streamId': streamId, 'opponentStreamId': opponentStreamId});
  }
  Future<void> battle(String op, String battleId) async {
    await _call.call('lsBattle', {'op': op, 'battleId': battleId});
  }
}

final studioGiftApiProvider = Provider<StudioGiftApi>((ref) => StudioGiftApi(ref.watch(studioCallPortProvider)));

// ─── GIF comments + live totals ──────────────────────────────────────────────

typedef StudioGif = ({String id, String url, int w, int h});

class StudioGifApi {
  const StudioGifApi(this._call);
  final StudioCallPort _call;

  /// Trending when [q] is empty. `enabled` is false until GIPHY is set up.
  Future<({bool enabled, List<StudioGif> gifs})> search(String q) async {
    final r = await _call.call('lsGifSearch', {'q': q});
    final gifs = <StudioGif>[
      for (final g in (r['gifs'] as List? ?? const []))
        if (g is Map) (id: _str(g['id']), url: _str(g['url']), w: _int(g['w']), h: _int(g['h'])),
    ];
    return (enabled: r['enabled'] == true, gifs: gifs);
  }
}

final studioGifApiProvider = Provider<StudioGifApi>((ref) => StudioGifApi(ref.watch(studioCallPortProvider)));

/// Gift totals of a live (stream doc `giftCoins` / `giftCount`, server-written).
final studioGiftTotalsProvider = StreamProvider.autoDispose.family<({int coins, int count}), String>((ref, streamId) {
  return ref
      .watch(studioFirestoreProvider)
      .doc('${StudioPaths.streams}/$streamId')
      .snapshots()
      .map((d) => (coins: _int(d.data()?['giftCoins']), count: _int(d.data()?['giftCount'])));
});
