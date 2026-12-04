import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../backend/money/dashboard_logic.dart';
import '../../backend/money/insights_logic.dart';
import '../../backend/money/money_models.dart';
import '../../backend/money/money_service.dart';
import '../../shared/theme/app_theme.dart';
import '../money/creator_insights_screen.dart';
import '../money/money_widgets.dart';

/// Audience and Engagement tabs of the Dashboard (`/dashboard?tab=audience|engagement`).
/// Real counters only (see docs/plans/DASHBOARD_PLAN.md). Audience groups
/// show once 100 followers are counted, with groups under 10 people folded
/// into "Other" so nobody can be picked out.

// ───────────────────────────── Shared parts ─────────────────────────────

class _PeriodChips extends StatelessWidget {
  const _PeriodChips({required this.days, required this.onChanged});
  final int days;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
      child: Row(
        children: [
          for (final d in const [7, 28, 90])
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                label: Text('$d days'),
                selected: days == d,
                showCheckmark: false,
                selectedColor: AppColors.brandBlue,
                visualDensity: VisualDensity.compact,
                labelStyle: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: days == d ? Colors.white : context.textPrimary),
                onSelected: (_) {
                  HapticFeedback.selectionClick();
                  onChanged(d);
                },
              ),
            ),
        ],
      ),
    );
  }
}

/// A headline number with its change against the period before.
class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value, this.change, this.hint});
  final String label;
  final String value;
  final int? change;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final up = (change ?? 0) >= 0;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: context.textSecondary)),
          const SizedBox(height: 2),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Flexible(
                child: Text(value,
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: context.textPrimary)),
              ),
              if (change != null) ...[
                const SizedBox(width: 6),
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Text('${up ? '▲' : '▼'} ${change!.abs()}%',
                      style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: up ? chartBlue(context) : AppColors.brandPink)),
                ),
              ],
            ],
          ),
          if (hint != null) Text(hint!, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10, color: context.textMuted)),
        ],
      ),
    );
  }
}

Widget _grid(List<Widget> tiles) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: GridView.count(
        crossAxisCount: 2,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
        childAspectRatio: 2.15,
        children: tiles,
      ),
    );

/// Simple labelled bars (values ≥ 0; [highlight] drawn in pink).
class _Bars extends StatelessWidget {
  const _Bars({required this.labels, required this.values, required this.format, this.highlight});
  final List<String> labels;
  final List<double?> values;
  final String Function(double) format;
  final int? highlight;

  @override
  Widget build(BuildContext context) {
    final top = values.fold<double>(0, (a, v) => v != null && v > a ? v : a);
    return SizedBox(
      height: 128,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < values.length; i++)
            Expanded(
              child: Semantics(
                label: '${labels[i]}: ${values[i] == null ? 'no data' : format(values[i]!)}',
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Text(values[i] == null ? '–' : format(values[i]!), style: TextStyle(fontSize: 9.5, color: context.textMuted)),
                    const SizedBox(height: 3),
                    TweenAnimationBuilder<double>(
                      tween: Tween(begin: 0, end: top <= 0 || values[i] == null ? 0 : values[i]! / top),
                      duration: const Duration(milliseconds: 220),
                      curve: Curves.easeOut,
                      builder: (_, f, _) => Container(
                        height: 4 + 76 * f,
                        margin: const EdgeInsets.symmetric(horizontal: 4),
                        decoration: BoxDecoration(
                          color: i == highlight ? AppColors.brandPink : chartBlue(context),
                          borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(labels[i], maxLines: 1, overflow: TextOverflow.clip, style: TextStyle(fontSize: 10, color: context.textSecondary)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

Widget _sentence(BuildContext context, String text) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Text(text, style: TextStyle(fontSize: 12, height: 1.35, color: context.textSecondary)),
    );

String _pct(double? v) => v == null ? '—' : '${(v * 100).toStringAsFixed(v < 0.1 ? 1 : 0)}%';

// ───────────────────────────── Audience ─────────────────────────────

class AudienceTab extends ConsumerStatefulWidget {
  const AudienceTab({super.key});

  @override
  ConsumerState<AudienceTab> createState() => _AudienceTabState();
}

class _AudienceTabState extends ConsumerState<AudienceTab> {
  int _days = 28;

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(creatorDaysProvider(_days * 2));
    final all = async.value ?? const <DayStat>[];
    final p = splitPeriod(all, _days);
    final week90 = ref.watch(creatorDaysProvider(91)).value ?? const <DayStat>[];
    final followers = ref.watch(followerCountProvider).value;
    final ledger = ref.watch(walletLedgerProvider).value ?? const <LedgerItem>[];
    final fans = topSupporters(ledger);
    final audience = ref.watch(creatorAudienceProvider).value ?? const AudienceTotals();
    final sources = sumSources(p.now);
    final sourceTotal = sources.values.fold<int>(0, (a, b) => a + b);
    final blocks = viewsByLocalBlock(p.now, DateTime.now().timeZoneOffset.inHours);
    final bestBlock = bestIndex(blocks);

    final gained = p.now.fold<int>(0, (a, d) => a + d.followsGained);
    final lost = p.now.fold<int>(0, (a, d) => a + d.followsLost);
    final gainedBefore = p.before.fold<int>(0, (a, d) => a + d.followsGained);
    final rate = followsPerThousandViews(p.now);
    final rateBefore = followsPerThousandViews(p.before);
    final byDay = viewsByWeekday(week90);
    final best = bestIndex(byDay);

    if (async.isLoading && all.isEmpty) {
      return const Center(child: CircularProgressIndicator(color: AppColors.brandBlue));
    }

    return ListView(
      padding: const EdgeInsets.only(top: 8, bottom: 32),
      children: [
        _PeriodChips(days: _days, onChanged: (d) => setState(() => _days = d)),
        const SizedBox(height: 12),
        _grid([
          _Stat(label: 'Followers', value: followers == null ? '—' : compact(followers)),
          _Stat(label: 'Net change', value: '${gained - lost >= 0 ? '+' : ''}${compact(gained - lost)}', hint: 'In $_days days'),
          _Stat(label: 'New followers', value: compact(gained), change: changePercent(gained, gainedBefore)),
          _Stat(label: 'Unfollowed', value: compact(lost)),
          _Stat(
            label: 'Follows per 1,000 views',
            value: rate == null ? '—' : rate.toStringAsFixed(rate < 10 ? 1 : 0),
            change: changePercent(rate, rateBefore),
            hint: 'How often viewers follow you',
          ),
        ]),
        const SectionTitle('Gained and lost each day'),
        MoneyCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _sentence(
                context,
                gained + lost == 0
                    ? 'No follows or unfollows in these $_days days yet.'
                    : 'Blue is people who followed you, pink is people who left.',
              ),
              _FollowBars(days: p.now),
            ],
          ),
        ),
        const SectionTitle('Best days for views'),
        MoneyCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _sentence(
                context,
                best == null
                    ? 'Shows once your posts get views on a few different days.'
                    : 'Over the last 90 days your posts get the most views on ${weekdayNames[best]}s.',
              ),
              _Bars(
                labels: [for (final n in weekdayNames) n.substring(0, 3)],
                values: byDay,
                format: (v) => compact(v.round()),
                highlight: best,
              ),
            ],
          ),
        ),
        SectionTitle('Top supporters', trailing: Text('From recent gifts', style: TextStyle(fontSize: 11, color: context.textMuted))),
        if (fans.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text('People who send you gifts show here.', style: TextStyle(fontSize: 12.5, color: context.textSecondary)),
          )
        else
          MoneyCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (final (i, f) in fans.indexed) ...[
                  if (i > 0) Divider(height: 1, color: context.border, indent: 56),
                  _SupporterRow(uid: f.uid, gifts: f.gifts, usd: f.diamonds * diamondUsd),
                ],
              ],
            ),
          ),
        const SectionTitle('Where viewers come from'),
        MoneyCard(
          child: sourceTotal == 0
              ? _sentence(context, 'Shows as people watch your clips. Counting started with this update.')
              : Column(
                  children: [
                    for (final e in (sources.entries.toList()..sort((a, b) => b.value.compareTo(a.value))))
                      _ShareRow(label: sourceName(e.key), value: e.value, total: sourceTotal),
                  ],
                ),
        ),
        const SectionTitle('When your viewers watch'),
        MoneyCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _sentence(
                context,
                bestBlock == null
                    ? 'Shows as people watch your clips. Counting started with this update.'
                    : 'Most of your views come between ${bestBlock * 3}:00 and ${bestBlock * 3 + 3}:00 your time. Posting a little before then helps.',
              ),
              _Bars(
                labels: const ['0–3', '3–6', '6–9', '9–12', '12–15', '15–18', '18–21', '21–24'],
                values: [for (final b in blocks) b.toDouble()],
                format: (v) => compact(v.round()),
                highlight: bestBlock,
              ),
            ],
          ),
        ),
        _groups(context, 'Countries', audience.countries, audience.total, _countryName),
        _groups(context, 'Languages', audience.languages, audience.total, _languageName),
        _groups(context, 'Age groups', audience.ages, audience.total, (k) => k == 'Other' ? 'Other' : '$k years'),
      ],
    );
  }
}

Widget _groups(BuildContext context, String title, Map<String, int> counts, int total, String Function(String) name) {
  final g = audienceGroups(counts, total);
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SectionTitle(title),
      MoneyCard(
        child: g == null
            ? _sentence(context, 'Shows once 100 of your followers are counted (${compact(total)} so far), so nobody can be picked out.')
            : Column(children: [for (final e in g) _ShareRow(label: name(e.key), value: e.count, total: total)]),
      ),
    ],
  );
}

String _countryName(String code) {
  if (code.length != 2) return code;
  final flag = String.fromCharCodes(code.toUpperCase().codeUnits.map((c) => 0x1F1E6 + c - 65));
  return '$flag  $code';
}

String _languageName(String code) => const {
      'en': 'English', 'sw': 'Swahili', 'fr': 'French', 'ar': 'Arabic', 'pt': 'Portuguese', 'ha': 'Hausa',
      'yo': 'Yoruba', 'ig': 'Igbo', 'am': 'Amharic', 'zu': 'Zulu', 'xh': 'Xhosa', 'rw': 'Kinyarwanda',
      'so': 'Somali', 'es': 'Spanish', 'de': 'German', 'zh': 'Chinese', 'hi': 'Hindi',
    }[code] ??
    code.toUpperCase();

/// A label, a thin bar for its share of [total], and the count.
class _ShareRow extends StatelessWidget {
  const _ShareRow({required this.label, required this.value, required this.total});
  final String label;
  final int value;
  final int total;

  @override
  Widget build(BuildContext context) {
    final f = total == 0 ? 0.0 : (value / total).clamp(0.0, 1.0);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          SizedBox(
            width: 104,
            child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: context.textPrimary)),
          ),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.full),
              child: LinearProgressIndicator(value: f, minHeight: 6, backgroundColor: context.surfaceMid, color: chartBlue(context)),
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: 40,
            child: Text('${(f * 100).round()}%',
                textAlign: TextAlign.right, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: context.textPrimary)),
          ),
        ],
      ),
    );
  }
}

/// Where people stop watching one clip, and where its plays came from.
/// Shown on the clip's page (`/creator/insights/clip/:id`).
class ClipWatchDetails extends ConsumerWidget {
  const ClipWatchDetails({super.key, required this.id});
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stops = ref.watch(clipStopsProvider(id)).value ?? const StopPoints();
    final sources = ref.watch(clipSourcesProvider(id)).value ?? const <String, int>{};
    final curve = stillWatching(stops);
    final drop = biggestDrop(stops);
    final sourceTotal = sources.values.fold<int>(0, (a, b) => a + b);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionTitle('Where people stop watching'),
        MoneyCard(
          child: curve.isEmpty
              ? _sentence(context, 'Shows as people watch this clip. Counting started with this update.')
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _sentence(
                      context,
                      '${(curve.last * 100).round()}% watched to the end.'
                      '${drop == null ? '' : ' Most people left around ${drop * 5}% of the way in.'}',
                    ),
                    _Bars(
                      labels: [for (var i = 0; i <= 20; i++) i % 5 == 0 ? '${i * 5}%' : ''],
                      values: curve,
                      format: (v) => '',
                    ),
                  ],
                ),
        ),
        const SectionTitle('Where its viewers came from'),
        MoneyCard(
          child: sourceTotal == 0
              ? _sentence(context, 'Shows as people watch this clip. Counting started with this update.')
              : Column(
                  children: [
                    for (final e in (sources.entries.toList()..sort((a, b) => b.value.compareTo(a.value))))
                      _ShareRow(label: sourceName(e.key), value: e.value, total: sourceTotal),
                  ],
                ),
        ),
      ],
    );
  }
}

/// Followers gained (up, blue) and lost (down, pink) per day.
class _FollowBars extends StatelessWidget {
  const _FollowBars({required this.days});
  final List<DayStat> days;

  @override
  Widget build(BuildContext context) {
    final top = days.fold<int>(1, (a, d) => [a, d.followsGained, d.followsLost].reduce((x, y) => x > y ? x : y));
    return Semantics(
      label: 'Followers gained and lost per day',
      child: SizedBox(
        height: 96,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final d in days)
              Expanded(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: days.length > 30 ? 0.5 : 1.5),
                  child: Column(
                    children: [
                      Expanded(
                        child: Align(
                          alignment: Alignment.bottomCenter,
                          child: FractionallySizedBox(
                            heightFactor: d.followsGained / top,
                            child: Container(
                              decoration: BoxDecoration(
                                color: chartBlue(context),
                                borderRadius: const BorderRadius.vertical(top: Radius.circular(2)),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Container(height: 1, color: context.border),
                      Expanded(
                        child: Align(
                          alignment: Alignment.topCenter,
                          child: FractionallySizedBox(
                            heightFactor: d.followsLost / top,
                            child: Container(
                              decoration: const BoxDecoration(
                                color: AppColors.brandPink,
                                borderRadius: BorderRadius.vertical(bottom: Radius.circular(2)),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

final _personProvider = FutureProvider.autoDispose.family<({String name, String? photo}), String>((ref, uid) async {
  final d = await FirebaseFirestore.instance.doc('users/$uid').get();
  final m = d.data() ?? const <String, dynamic>{};
  String? s(String k) => (m[k] is String && (m[k] as String).trim().isNotEmpty) ? (m[k] as String).trim() : null;
  return (
    name: s('displayName') ?? s('fullName') ?? (s('username') != null ? '@${s('username')}' : 'Oneova member'),
    photo: s('avatarUrl') ?? s('profilePhotoUrl') ?? s('photoUrl'),
  );
});

class _SupporterRow extends ConsumerWidget {
  const _SupporterRow({required this.uid, required this.gifts, required this.usd});
  final String uid;
  final int gifts;
  final double usd;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = ref.watch(_personProvider(uid)).value;
    final photo = p?.photo;
    return InkWell(
      onTap: () => context.push('/profile/$uid'),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        child: Row(
          children: [
            CircleAvatar(
              radius: 15,
              backgroundColor: context.surfaceMid,
              backgroundImage: photo != null && photo.startsWith('http') ? NetworkImage(photo) : null,
              child: photo == null ? Icon(Icons.person_rounded, size: 16, color: context.textMuted) : null,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(p?.name ?? '…',
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: context.textPrimary)),
                  Text('$gifts gift${gifts == 1 ? '' : 's'}', style: TextStyle(fontSize: 11, color: context.textMuted)),
                ],
              ),
            ),
            Text(money(usd, 'USD'), style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: context.textPrimary)),
          ],
        ),
      ),
    );
  }
}

// ───────────────────────────── Engagement ─────────────────────────────

class EngagementTab extends ConsumerStatefulWidget {
  const EngagementTab({super.key});

  @override
  ConsumerState<EngagementTab> createState() => _EngagementTabState();
}

class _EngagementTabState extends ConsumerState<EngagementTab> {
  int _days = 28;

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(creatorDaysProvider(_days * 2));
    final all = async.value ?? const <DayStat>[];
    final p = splitPeriod(all, _days);
    final clips = ref.watch(myClipsProvider).value ?? const <ClipStat>[];

    final rate = engagementRate(p.now);
    final rateBefore = engagementRate(p.before);
    final finish = finishRate(p.now);
    final finishBefore = finishRate(p.before);
    final t = PeriodTotals.of(p.now);
    final acts = t.likes + t.comments + t.shares;
    final avgWatchMs = t.views == 0 ? null : t.watchMs ~/ t.views;
    final daily = dailyEngagement(p.now);
    final byTime = viewsByPostTime(clips);
    final bestTime = bestIndex([for (final v in byTime) v ?? 0]);
    final top = mostEngaging(clips);

    if (async.isLoading && all.isEmpty) {
      return const Center(child: CircularProgressIndicator(color: AppColors.brandBlue));
    }

    return ListView(
      padding: const EdgeInsets.only(top: 8, bottom: 32),
      children: [
        _PeriodChips(days: _days, onChanged: (d) => setState(() => _days = d)),
        const SizedBox(height: 12),
        _grid([
          _Stat(
            label: 'People who reacted',
            value: _pct(rate),
            change: changePercent(rate, rateBefore),
            hint: 'Likes, comments, shares per view',
          ),
          _Stat(label: 'Watched to the end', value: _pct(finish), change: changePercent(finish, finishBefore)),
          _Stat(label: 'Average watch', value: avgWatchMs == null ? '—' : watchTime(avgWatchMs), hint: 'Per view'),
          _Stat(label: 'Reactions', value: compact(acts), hint: 'In $_days days'),
        ]),
        const SectionTitle('How people react'),
        MoneyCard(
          child: Column(
            children: [
              _share(context, Icons.favorite_rounded, 'Likes', t.likes, acts),
              _share(context, Icons.chat_bubble_rounded, 'Comments', t.comments, acts),
              _share(context, Icons.share_rounded, 'Shares', t.shares, acts),
            ],
          ),
        ),
        const SectionTitle('Reactions per view, each day'),
        MoneyCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _sentence(context, rate == null ? 'Shows once your posts get views.' : 'Higher bars are days people reacted more to what they watched.'),
              _Bars(
                labels: [for (var i = 0; i < daily.length; i++) i == 0 || i == daily.length - 1 ? '${p.now[i].date.day}/${p.now[i].date.month}' : ''],
                values: daily,
                format: (v) => '',
              ),
            ],
          ),
        ),
        const SectionTitle('Best time to post'),
        MoneyCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _sentence(
                context,
                bestTime == null
                    ? 'Shows once you have posted a few clips.'
                    : 'Clips you post in the ${postTimes[bestTime].toLowerCase()} get the most views on average.',
              ),
              _Bars(labels: postTimes, values: byTime, format: (v) => compact(v.round()), highlight: bestTime),
            ],
          ),
        ),
        SectionTitle('Clips people react to most', trailing: Text('20+ views', style: TextStyle(fontSize: 11, color: context.textMuted))),
        if (top.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text('Shows once a clip has 20 views or more.', style: TextStyle(fontSize: 12.5, color: context.textSecondary)),
          )
        else
          MoneyCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (final (i, c) in top.indexed) ...[
                  if (i > 0) Divider(height: 1, color: context.border, indent: 64),
                  ClipRow(clip: c, rank: i + 1),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _share(BuildContext context, IconData icon, String label, int value, int total) {
    final f = total == 0 ? 0.0 : value / total;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Icon(icon, size: 15, color: context.textSecondary),
          const SizedBox(width: 8),
          SizedBox(width: 72, child: Text(label, style: TextStyle(fontSize: 12.5, color: context.textPrimary))),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.full),
              child: LinearProgressIndicator(
                value: f,
                minHeight: 6,
                backgroundColor: context.surfaceMid,
                color: chartBlue(context),
              ),
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: 48,
            child: Text(compact(value), textAlign: TextAlign.right, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: context.textPrimary)),
          ),
        ],
      ),
    );
  }
}
