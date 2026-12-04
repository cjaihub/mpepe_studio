import 'money_models.dart';

/// Pure sums for the Dashboard's Audience and Engagement tabs.
/// Everything comes from real counters (`creator_daily`, the creator's own
/// clips, the wallet ledger); nothing is estimated or filled in.

const weekdayNames = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

/// Splits [days] (oldest first) into the period before and the current one.
({List<DayStat> before, List<DayStat> now}) splitPeriod(List<DayStat> days, int period) {
  final n = period < days.length ? period : days.length;
  return (before: days.sublist(0, days.length - n), now: days.sublist(days.length - n));
}

/// Likes + comments + shares for every view, as a 0–1 share; null with no views.
double? engagementRate(Iterable<DayStat> days) {
  var views = 0, acts = 0;
  for (final d in days) {
    views += d.views;
    acts += d.likes + d.comments + d.shares;
  }
  return views == 0 ? null : acts / views;
}

/// The daily engagement rate (null on days without views).
List<double?> dailyEngagement(List<DayStat> days) => [for (final d in days) engagementRate([d])];

/// Share of plays watched to the end, 0–1; null with no plays.
double? finishRate(Iterable<DayStat> days) {
  var plays = 0, completes = 0;
  for (final d in days) {
    plays += d.plays;
    completes += d.completes;
  }
  return plays == 0 ? null : (completes / plays).clamp(0, 1).toDouble();
}

/// New followers for every 1,000 views; null with no views.
double? followsPerThousandViews(Iterable<DayStat> days) {
  var views = 0, gained = 0;
  for (final d in days) {
    views += d.views;
    gained += d.followsGained;
  }
  return views == 0 ? null : gained * 1000 / views;
}

/// Average views per weekday (index 0 = Monday) over [days].
List<double> viewsByWeekday(Iterable<DayStat> days) {
  final sum = List<int>.filled(7, 0);
  final count = List<int>.filled(7, 0);
  for (final d in days) {
    sum[d.date.weekday - 1] += d.views;
    count[d.date.weekday - 1]++;
  }
  return [for (var i = 0; i < 7; i++) count[i] == 0 ? 0 : sum[i] / count[i]];
}

/// Index of the biggest value, or null when all are zero.
int? bestIndex(List<num> xs) {
  int? best;
  for (var i = 0; i < xs.length; i++) {
    if (xs[i] > 0 && (best == null || xs[i] > xs[best])) best = i;
  }
  return best;
}

/// Parts of the day a clip can be posted in, in order.
const postTimes = ['Morning', 'Afternoon', 'Evening', 'Night'];

int postTimeOf(DateTime t) {
  final h = t.toLocal().hour;
  if (h >= 6 && h < 12) return 0;
  if (h >= 12 && h < 18) return 1;
  if (h >= 18) return 2;
  return 3;
}

/// Average views of clips by the part of the day they were posted
/// (null where no clip was posted then).
List<double?> viewsByPostTime(Iterable<ClipStat> clips) {
  final sum = List<int>.filled(4, 0);
  final count = List<int>.filled(4, 0);
  for (final c in clips) {
    final i = postTimeOf(c.createdAt);
    sum[i] += c.views;
    count[i]++;
  }
  return [for (var i = 0; i < 4; i++) count[i] == 0 ? null : sum[i] / count[i]];
}

/// Clips people reacted to most for their views. Only clips with at least
/// [minViews] views count, so one like on two views doesn't win.
List<ClipStat> mostEngaging(Iterable<ClipStat> clips, {int minViews = 20, int take = 5}) {
  final ok = clips.where((c) => c.views >= minViews).toList()
    ..sort((a, b) => (b.engagements / b.views).compareTo(a.engagements / a.views));
  return ok.take(take).toList();
}

/// People who sent the most gifts in [items], biggest first.
List<({String uid, int diamonds, int gifts})> topSupporters(Iterable<LedgerItem> items, {int take = 5}) {
  final diamonds = <String, int>{};
  final gifts = <String, int>{};
  for (final e in items) {
    final from = e.fromUid;
    if (from == null || from.isEmpty) continue;
    if (e.type != 'live_gift_received' && e.type != 'user_gift_received') continue;
    diamonds[from] = (diamonds[from] ?? 0) + e.amount.abs();
    gifts[from] = (gifts[from] ?? 0) + e.qty;
  }
  final list = [for (final k in diamonds.keys) (uid: k, diamonds: diamonds[k]!, gifts: gifts[k]!)]
    ..sort((a, b) => b.diamonds.compareTo(a.diamonds));
  return list.take(take).toList();
}

/// Plain change from [before] to [now] in percent, rounded; null when there's nothing to compare.
int? changePercent(num? now, num? before) {
  if (now == null || before == null || before == 0) return null;
  return ((now - before) * 100 / before).round();
}

/// Fewer people than this in a group are shown as "Other", so nobody can be picked out.
const minGroup = 10;

/// Audience groups are shown only once this many followers are counted.
const minAudience = 100;

/// Groups biggest first, with small groups (and 'unknown') folded into
/// "Other". Null while fewer than [minAudience] followers are counted.
List<({String key, int count})>? audienceGroups(Map<String, int> counts, int total, {int take = 6}) {
  if (total < minAudience) return null;
  final known = counts.entries.where((e) => e.key != 'unknown' && e.value >= minGroup).toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final shown = known.take(take).toList();
  final shownSum = shown.fold<int>(0, (a, e) => a + e.value);
  final other = counts.values.fold<int>(0, (a, v) => a + (v > 0 ? v : 0)) - shownSum;
  return [
    for (final e in shown) (key: e.key, count: e.value),
    if (other > 0) (key: 'Other', count: other),
  ];
}

/// Views in eight 3-hour blocks of the creator's own day (block 0 = 00–03),
/// from UTC hour counters shifted by [utcOffsetHours].
List<int> viewsByLocalBlock(Iterable<DayStat> days, int utcOffsetHours) {
  final out = List<int>.filled(8, 0);
  for (final d in days) {
    for (var h = 0; h < d.hoursUtc.length && h < 24; h++) {
      final local = ((h + utcOffsetHours) % 24 + 24) % 24;
      out[local ~/ 3] += d.hoursUtc[h];
    }
  }
  return out;
}

/// Plays by where they came from, summed over [days].
Map<String, int> sumSources(Iterable<DayStat> days) {
  final out = <String, int>{};
  for (final d in days) {
    d.sources.forEach((k, v) => out[k] = (out[k] ?? 0) + v);
  }
  return out;
}

/// Plain names for play sources.
String sourceName(String key) => switch (key) {
      'forYou' => 'For You',
      'following' => 'Following',
      'profile' => 'Your profile',
      'search' => 'Search',
      'share' => 'Shared links',
      _ => 'Other places',
    };

/// Share of people still watching at the start of each 5% of the clip
/// (21 values: 0%, 5%, … 100%). Empty with no plays.
List<double> stillWatching(StopPoints p) {
  final total = p.total;
  if (total == 0) return const [];
  var left = total;
  final out = <double>[1];
  for (var i = 0; i < 20; i++) {
    left -= i < p.steps.length ? p.steps[i] : 0;
    out.add(left / total);
  }
  return out;
}

/// The 5% step where the most people left (0–19), or null.
int? biggestDrop(StopPoints p) => bestIndex(p.steps);
