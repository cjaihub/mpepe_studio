import 'package:flutter_test/flutter_test.dart';
import 'package:oneova/backend/money/dashboard_logic.dart';
import 'package:oneova/backend/money/money_models.dart';

DayStat day(int d, {int views = 0, int plays = 0, int completes = 0, int likes = 0, int comments = 0, int shares = 0, int gained = 0, int lost = 0}) =>
    DayStat(
      date: DateTime.utc(2026, 11, d),
      views: views,
      plays: plays,
      completes: completes,
      likes: likes,
      comments: comments,
      shares: shares,
      followsGained: gained,
      followsLost: lost,
    );

ClipStat clip(String id, {required int hour, int views = 0, int likes = 0}) =>
    ClipStat(id: id, caption: id, createdAt: DateTime(2026, 11, 2, hour), views: views, likes: likes);

void main() {
  test('splitPeriod keeps the newest days as now', () {
    final days = [for (var i = 1; i <= 6; i++) day(i)];
    final p = splitPeriod(days, 4);
    expect(p.now.map((d) => d.date.day), [3, 4, 5, 6]);
    expect(p.before.map((d) => d.date.day), [1, 2]);
    expect(splitPeriod(days.take(2).toList(), 4).before, isEmpty);
  });

  test('rates are null without views or plays, never 0', () {
    expect(engagementRate([day(1)]), isNull);
    expect(finishRate([day(1)]), isNull);
    expect(followsPerThousandViews([day(1)]), isNull);
    expect(engagementRate([day(1, views: 100, likes: 8, comments: 1, shares: 1)]), closeTo(0.10, 1e-9));
    expect(finishRate([day(1, plays: 10, completes: 4)]), closeTo(0.4, 1e-9));
    expect(followsPerThousandViews([day(1, views: 2000, gained: 5)]), closeTo(2.5, 1e-9));
  });

  test('viewsByWeekday averages per weekday and bestIndex picks the top', () {
    // 2 Nov 2026 is a Monday.
    final days = [day(2, views: 10), day(9, views: 30), day(7, views: 50)];
    final w = viewsByWeekday(days);
    expect(w[0], 20); // Mondays: (10 + 30) / 2
    expect(w[5], 50); // Saturday
    expect(bestIndex(w), 5);
    expect(bestIndex([0, 0, 0]), isNull);
  });

  test('viewsByPostTime groups clips by the part of the day they were posted', () {
    final t = viewsByPostTime([clip('a', hour: 8, views: 10), clip('b', hour: 9, views: 30), clip('c', hour: 20, views: 5)]);
    expect(t, [20, null, 5, null]);
    expect(postTimeOf(DateTime(2026, 1, 1, 3)), 3);
  });

  test('mostEngaging ignores clips with too few views', () {
    final top = mostEngaging([
      clip('tiny', hour: 1, views: 2, likes: 2),
      clip('ok', hour: 1, views: 100, likes: 10),
      clip('best', hour: 1, views: 50, likes: 10),
    ]);
    expect(top.map((c) => c.id), ['best', 'ok']);
  });

  test('topSupporters adds up gifts per sender and skips other entries', () {
    final items = [
      LedgerItem(id: '1', amount: 100, type: 'live_gift_received', status: 'pending', qty: 2, fromUid: 'amina'),
      LedgerItem(id: '2', amount: 50, type: 'user_gift_received', status: 'pending', fromUid: 'amina'),
      LedgerItem(id: '3', amount: 500, type: 'user_gift_received', status: 'pending', fromUid: 'kofi'),
      LedgerItem(id: '4', amount: -900, type: 'withdrawal', status: 'pending', fromUid: 'x'),
      LedgerItem(id: '5', amount: 10, type: 'user_gift_received', status: 'pending'),
    ];
    final fans = topSupporters(items);
    expect(fans.map((f) => f.uid), ['kofi', 'amina']);
    expect(fans.last.diamonds, 150);
    expect(fans.last.gifts, 3);
  });

  test('audienceGroups waits for 100 followers and hides small groups', () {
    expect(audienceGroups({'KE': 90}, 90), isNull);
    final g = audienceGroups({'KE': 80, 'NG': 30, 'GH': 5, 'unknown': 10}, 125)!;
    expect(g.map((e) => e.key), ['KE', 'NG', 'Other']);
    expect(g.last.count, 15);
  });

  test('viewsByLocalBlock shifts UTC hours to local blocks', () {
    final hours = List<int>.filled(24, 0)..[22] = 4..[1] = 2;
    final d = DayStat(date: DateTime.utc(2026, 11, 1), hoursUtc: hours);
    final b = viewsByLocalBlock([d], 3); // UTC 22 → 01 local, UTC 01 → 04 local
    expect(b[0], 4);
    expect(b[1], 2);
  });

  test('stillWatching and biggestDrop', () {
    final p = StopPoints(steps: List<int>.filled(20, 0)..[0] = 5..[10] = 3, finished: 2);
    final s = stillWatching(p);
    expect(s.first, 1);
    expect(s[1], closeTo(0.5, 1e-9));
    expect(s.last, closeTo(0.2, 1e-9));
    expect(biggestDrop(p), 0);
    expect(stillWatching(const StopPoints()), isEmpty);
  });

  test('sumSources adds plays per source', () {
    final days = [
      DayStat(date: DateTime.utc(2026, 11, 1), sources: const {'forYou': 3}),
      DayStat(date: DateTime.utc(2026, 11, 2), sources: const {'forYou': 1, 'search': 2}),
    ];
    expect(sumSources(days), {'forYou': 4, 'search': 2});
    expect(sourceName('weird'), 'Other places');
  });

  test('changePercent', () {
    expect(changePercent(150, 100), 50);
    expect(changePercent(5, 0), isNull);
    expect(changePercent(null, 3), isNull);
  });
}
