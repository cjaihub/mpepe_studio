import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../backend/money/insights_logic.dart';
import '../../backend/money/money_models.dart';
import '../../backend/money/money_service.dart';
import '../../shared/theme/app_theme.dart';
import '../../shops3d/business/business_insights_screen.dart';
import '../../shops3d/data/shop3d_repository.dart';
import '../analytics_command_center.dart';
import '../money/creator_insights_screen.dart';
import '../money/money_widgets.dart';
import 'dashboard_tabs.dart';

/// Tabs of the Dashboard, in order. The name is what `?tab=` takes.
enum DashboardTab {
  overview('Overview'),
  money('Money'),
  content('Content'),
  audience('Audience'),
  engagement('Engagement'),
  shop('Shop'),
  apps('Other apps');

  const DashboardTab(this.label);
  final String label;

  static DashboardTab parse(String? name) =>
      DashboardTab.values.firstWhere((t) => t.name == name, orElse: () => DashboardTab.overview);
}

/// One place for your numbers and your money (`/dashboard`).
///
/// Replaces the old Earnings button, Monetize screen and Insights screen:
/// those links now open a tab here. Real data only: `creator_daily`, the
/// creator's own clips, the wallet and withdrawals. Plan: docs/plans/DASHBOARD_PLAN.md.
class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key, this.initialTab = DashboardTab.overview});
  final DashboardTab initialTab;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The Shop tab shows only for people with a shop: there is one Dashboard,
    // not a second one for the shop.
    final hasShop = ref.watch(myShopProvider).value != null;
    final tabs = [for (final t in DashboardTab.values) if (t != DashboardTab.shop || hasShop) t];
    final start = tabs.indexOf(initialTab);
    return DefaultTabController(
      key: ValueKey(tabs.length),
      length: tabs.length,
      initialIndex: start < 0 ? 0 : start,
      child: Scaffold(
        backgroundColor: context.bg,
        appBar: AppBar(
          backgroundColor: context.bg,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          toolbarHeight: 50,
          leading: IconButton(
            tooltip: 'Back',
            icon: Icon(Icons.arrow_back_rounded, color: context.textPrimary, size: 20),
            onPressed: () => context.canPop() ? context.pop() : context.go('/profile/me'),
          ),
          title: Text('Dashboard',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, letterSpacing: -0.3, color: context.textPrimary)),
          bottom: TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            labelColor: context.textPrimary,
            unselectedLabelColor: context.textMuted,
            labelStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
            unselectedLabelStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
            indicatorColor: AppColors.brandBlue,
            indicatorSize: TabBarIndicatorSize.label,
            dividerColor: context.border,
            onTap: (_) => HapticFeedback.selectionClick(),
            tabs: [for (final t in tabs) Tab(text: t.label, height: 40)],
          ),
        ),
        body: TabBarView(
          children: [
            for (final t in tabs)
              switch (t) {
                DashboardTab.overview => const CreatorInsightsScreen(embedded: true, showClips: false),
                DashboardTab.money => const _MoneyTab(),
                DashboardTab.content => const _ContentTab(),
                DashboardTab.audience => const AudienceTab(),
                DashboardTab.engagement => const EngagementTab(),
                DashboardTab.shop => const BusinessInsightsScreen(embedded: true),
                DashboardTab.apps => const AnalyticsCommandCenter(embedded: true),
              },
          ],
        ),
      ),
    );
  }
}

// ───────────────────────────── Money ─────────────────────────────

class _MoneyTab extends ConsumerWidget {
  const _MoneyTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final walletAsync = ref.watch(creatorWalletProvider);
    final w = walletAsync.value ?? const CreatorWallet();
    final days = ref.watch(creatorDaysProvider(28)).value ?? const <DayStat>[];
    final gifts28 = days.fold<int>(0, (a, d) => a + d.giftDiamonds) * diamondUsd;
    final earnings = (ref.watch(walletLedgerProvider).value ?? const <LedgerItem>[])
        .where((e) => e.isDiamonds && !e.isWithdrawal)
        .take(10)
        .toList();
    final payouts = (ref.watch(withdrawalsProvider).value ?? const <Withdrawal>[]).take(5).toList();
    final dateFmt = DateFormat('d MMM');

    if (walletAsync.isLoading && walletAsync.value == null) {
      return const Center(child: CircularProgressIndicator(color: AppColors.brandBlue));
    }

    return ListView(
      padding: const EdgeInsets.only(top: 12, bottom: 32),
      children: [
        MoneyCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Ready to withdraw', style: TextStyle(fontSize: 12, color: context.textSecondary)),
              const SizedBox(height: 2),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Text(money(w.availableUsd, 'USD'),
                        style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, letterSpacing: -0.4, color: context.textPrimary)),
                  ),
                  FilledButton(
                    onPressed: () => context.push('/wallet/withdraw'),
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.brandBlue,
                      foregroundColor: Colors.white,
                      minimumSize: const Size(0, 38),
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                    ),
                    child: const Text('Withdraw', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                  ),
                ],
              ),
              Divider(height: 22, color: context.border),
              _line(context, 'Waiting', money(w.pendingUsd, 'USD'), 'Frees up 7 days after you earn it'),
              _line(context, 'Being sent', money(w.lockedUsd, 'USD'), null),
              _line(context, 'Paid out so far', money(w.withdrawnUsd, 'USD'), null),
              _line(context, 'Earned in total', money(w.lifetimeUsd, 'USD'), null),
            ],
          ),
        ),
        const SectionTitle('Where your money comes from'),
        MoneyCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              _sourceRow(context, Icons.diamond_rounded, 'Gifts', 'Lives and posts · last 28 days', money(gifts28, 'USD')),
              Divider(height: 1, color: context.border, indent: 52),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                child: Text(
                  'More ways to earn show here as they open: ads on your reels, subscriptions, films and shop sales.',
                  style: TextStyle(fontSize: 11.5, height: 1.35, color: context.textMuted),
                ),
              ),
            ],
          ),
        ),
        const SectionTitle('Recent earnings'),
        if (earnings.isEmpty)
          _empty(context, 'Gifts you receive in lives and on your posts show here.')
        else
          MoneyCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (final (i, e) in earnings.indexed) ...[
                  if (i > 0) Divider(height: 1, color: context.border, indent: 14),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(e.title, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: context.textPrimary)),
                        ),
                        if (e.createdAt != null)
                          Text(dateFmt.format(e.createdAt!), style: TextStyle(fontSize: 11, color: context.textMuted)),
                        const SizedBox(width: 10),
                        Text('+${money(e.amount.abs() * diamondUsd, 'USD')}',
                            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: context.textPrimary)),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        SectionTitle(
          'Payouts',
          trailing: TextButton(
            onPressed: () => context.push('/wallet/withdrawals'),
            child: const Text('See all', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.brandBlue)),
          ),
        ),
        if (payouts.isEmpty)
          _empty(context, 'No payouts yet.')
        else
          MoneyCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (final (i, p) in payouts.indexed) ...[
                  if (i > 0) Divider(height: 1, color: context.border, indent: 14),
                  InkWell(
                    onTap: () => context.push('/wallet/withdrawals/${p.id}'),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(money(p.netUsd, 'USD'),
                                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: context.textPrimary)),
                                Text(
                                  [p.methodLabel, if (p.createdAt != null) dateFmt.format(p.createdAt!)].where((s) => s.isNotEmpty).join(' · '),
                                  style: TextStyle(fontSize: 11, color: context.textMuted),
                                ),
                              ],
                            ),
                          ),
                          StatusPill(p.status, review: p.review),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _line(BuildContext context, String label, String value, String? hint) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: TextStyle(fontSize: 12.5, color: context.textPrimary)),
                if (hint != null) Text(hint, style: TextStyle(fontSize: 10.5, color: context.textMuted)),
              ],
            ),
          ),
          Text(value, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: context.textPrimary)),
        ],
      ),
    );
  }

  Widget _sourceRow(BuildContext context, IconData icon, String title, String sub, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(color: AppColors.brandBlue.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(AppRadius.sm)),
            child: Icon(icon, size: 16, color: AppColors.brandBlue),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: context.textPrimary)),
                Text(sub, style: TextStyle(fontSize: 11, color: context.textMuted)),
              ],
            ),
          ),
          Text(value, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: context.textPrimary)),
        ],
      ),
    );
  }
}

Widget _empty(BuildContext context, String text) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Text(text, style: TextStyle(fontSize: 12.5, color: context.textSecondary)),
    );

// ───────────────────────────── Content ─────────────────────────────

enum _Sort {
  views('Most viewed'),
  newest('Newest'),
  likes('Most liked'),
  gifts('Most gifts');

  const _Sort(this.label);
  final String label;

  int compare(ClipStat a, ClipStat b) => switch (this) {
        views => b.views.compareTo(a.views),
        newest => b.createdAt.compareTo(a.createdAt),
        likes => b.likes.compareTo(a.likes),
        gifts => b.giftDiamonds.compareTo(a.giftDiamonds),
      };
}

class _ContentTab extends ConsumerStatefulWidget {
  const _ContentTab();

  @override
  ConsumerState<_ContentTab> createState() => _ContentTabState();
}

class _ContentTabState extends ConsumerState<_ContentTab> {
  _Sort _sort = _Sort.views;

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(myClipsProvider);
    final clips = [...(async.value ?? const <ClipStat>[])]..sort(_sort.compare);

    return ListView(
      padding: const EdgeInsets.only(top: 8, bottom: 32),
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              for (final s in _Sort.values)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text(s.label),
                    selected: _sort == s,
                    showCheckmark: false,
                    selectedColor: AppColors.brandBlue,
                    visualDensity: VisualDensity.compact,
                    labelStyle: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: _sort == s ? Colors.white : context.textPrimary),
                    onSelected: (_) {
                      HapticFeedback.selectionClick();
                      setState(() => _sort = s);
                    },
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        if (async.isLoading && clips.isEmpty)
          const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator(color: AppColors.brandBlue)))
        else if (clips.isEmpty)
          _empty(context, 'Post your first clip to see how it does here.')
        else
          MoneyCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (final (i, c) in clips.indexed) ...[
                  if (i > 0) Divider(height: 1, color: context.border, indent: 64),
                  ClipRow(clip: c, rank: _sort == _Sort.newest ? null : i + 1),
                ],
              ],
            ),
          ),
      ],
    );
  }
}
