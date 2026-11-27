import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oneova/backend/live/models/live_models.dart';
import 'package:oneova/social_hub/live/hub/live_hub_widgets.dart';
import 'package:oneova/social_hub/live/hub/live_ranking.dart';
import 'package:oneova/social_hub/live/hub/live_schedule_repository.dart';
import 'package:oneova/social_hub/live/setup/live_setup_config.dart';

LiveStream live(
  String id, {
  String host = 'h',
  int viewers = 0,
  int likes = 0,
  int comments = 0,
  int ageMin = 30,
  String category = 'Music',
  DateTime? now,
}) => LiveStream.fromJson({
  'id': id,
  'hostId': host,
  'title': id,
  'category': category,
  'status': 'live',
  'viewerCount': viewers,
  'totalLikes': likes,
  'totalComments': comments,
  'createdAt': Timestamp.fromDate((now ?? DateTime(2026, 11, 27, 12)).subtract(Duration(minutes: ageMin))),
});

void main() {
  final now = DateTime(2026, 11, 27, 12);

  group('LiveRanker', () {
    test('people you follow come first', () {
      final r = const LiveRanker(
        followed: {'friend'},
      ).rank([live('big', host: 'x', viewers: 5000), live('mine', host: 'friend', viewers: 3)], now: now);
      expect(r.first.id, 'mine');
    });

    test('engagement per minute beats a bigger but quiet live', () {
      final r = const LiveRanker().rank([
        live('quiet', host: 'a', viewers: 200, likes: 5, ageMin: 60),
        live('buzzing', host: 'b', viewers: 120, likes: 900, comments: 300, ageMin: 30),
      ], now: now);
      expect(r.first.id, 'buzzing');
    });

    test('a category you watch lifts a live', () {
      final r = const LiveRanker(taste: {'Gaming': 0.8, 'Music': 0.2}).rank([
        live('music', host: 'a', viewers: 40, category: 'Music'),
        live('game', host: 'b', viewers: 40, category: 'Gaming'),
      ], now: now);
      expect(r.first.id, 'game');
    });

    test('a brand-new small live is not buried by an old small one', () {
      final r = const LiveRanker().rank([
        live('old', host: 'a', viewers: 2, ageMin: 90),
        live('new', host: 'b', viewers: 1, ageMin: 2),
      ], now: now);
      expect(r.first.id, 'new');
    });
  });

  test('taste shares', () {
    expect(LiveTasteStore.shares(const []), isEmpty);
    final s = LiveTasteStore.shares(['Music', 'Music', 'Gaming', 'Talk']);
    expect(s['Music'], 0.5);
    expect(s['Gaming'], 0.25);
  });

  test('setup memory round-trip keeps choices, drops schedule and products', () {
    const cfg = LiveSetupConfig(
      mode: LiveSetupMode.shop,
      title: 'Friday drop',
      category: 'Biz & Shop',
      audience: LiveAudience.followers,
      chatMode: LiveChatMode.slow,
      slowSeconds: 20,
      record: false,
      landscape: true,
      beauty: LiveBeauty.glowUp,
      scheduleId: 'sch1',
      productIds: ['p1'],
    );
    final back = LiveSetupConfig.fromMemory(Map<String, dynamic>.from(cfg.toMemory()));
    expect(back.mode, LiveSetupMode.shop);
    expect(back.title, 'Friday drop');
    expect(back.audience, LiveAudience.followers);
    expect(back.chatMode, LiveChatMode.slow);
    expect(back.slowSeconds, 20);
    expect(back.record, isFalse);
    expect(back.landscape, isTrue);
    expect(back.beauty, LiveBeauty.glowUp);
    expect(back.scheduleId, isNull);
    expect(back.productIds, isEmpty);
  });

  test('recording is on by default; sell mode links', () {
    expect(const LiveSetupConfig().record, isTrue);
    expect(LiveSetupMode.fromQuery('shop'), LiveSetupMode.shop);
    expect(LiveSetupMode.fromQuery('sell'), LiveSetupMode.shop);
    expect(LiveSetupMode.shop.wire, 'shop');
    expect(LiveSetupConfig.fromMemory(const {'mode': 'nope', 'slowSeconds': 999}).slowSeconds, 60);
  });

  test('schedule card parsing', () {
    final s = LiveSchedule.fromDoc('a', {
      'hostId': 'h',
      'title': 'Q&A',
      'mode': 'studio',
      'status': 'upcoming',
      'startAt': Timestamp.fromDate(now),
      'reminderCount': 12,
      'platforms': {
        'youtube': {'status': 'scheduled', 'watchUrl': 'https://www.youtube.com/watch?v=x'},
      },
    });
    expect(s.mode, LiveSetupMode.studio);
    expect(s.onYoutube, isTrue);
    expect(s.reminderCount, 12);
    expect(LiveSchedule.fromDoc('b', const {'status': 'weird'}).status, LiveScheduleStatus.upcoming);
  });

  test('time labels', () {
    expect(startsLabel(now.add(const Duration(minutes: 25)), now: now), 'in 25 min');
    expect(startsLabel(now.add(const Duration(hours: 2, minutes: 10)), now: now), 'in 2 h 10 min');
    expect(startsLabel(now.subtract(const Duration(minutes: 1)), now: now), 'Starting now');
    expect(startsLabel(DateTime(2026, 11, 28, 19, 30), now: now), startsWith('Tomorrow'));
    expect(agoLabel(now.subtract(const Duration(hours: 3)), now: now), '3 h ago');
    expect(compactCount(12500), '13K');
    expect(compactCount(1500), '1.5K');
  });
}
