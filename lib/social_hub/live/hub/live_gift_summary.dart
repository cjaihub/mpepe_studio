// GIFT SUMMARY after a live — /live/summary/:streamId (from the "Your live
// gift summary" notification) and a compact card on the host's end screen.
// Coins, gifts, gifters, the goal and the top fans. Thank-you notes go to
// every gifter automatically (lsGiftWrapUp).

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../../backend/live_studio/fun/studio_fun.dart';
import '../../../shared/theme/app_theme.dart';
import 'live_hub_widgets.dart';

/// Stream title and goal result (stream doc + `studio/summary`).
final liveStreamDocProvider = StreamProvider.autoDispose.family<Map<String, dynamic>?, String>(
  (ref, id) => FirebaseFirestore.instance.doc('live_streams/$id').snapshots().map((d) => d.data()),
);

class LiveGiftSummaryScreen extends ConsumerWidget {
  const LiveGiftSummaryScreen({super.key, required this.streamId});
  final String streamId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final doc = ref.watch(liveStreamDocProvider(streamId)).value;
    final totals = ref.watch(studioGiftTotalsProvider(streamId)).value ?? (coins: 0, count: 0);
    final top = ref.watch(studioTopGiftersProvider(streamId)).value ?? const [];
    final goal = StudioGiftGoal.fromJson(doc?['giftGoal']);
    final title = (doc?['title'] as String?)?.trim();
    return Scaffold(
      backgroundColor: context.bg,
      appBar: AppBar(
        backgroundColor: context.bg,
        surfaceTintColor: Colors.transparent,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_rounded, color: context.textPrimary),
          onPressed: () => context.canPop() ? context.pop() : context.go('/live'),
        ),
        title: Text('Gift summary', style: GoogleFonts.inter(fontWeight: FontWeight.w800, color: context.textPrimary)),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
        children: [
          if (title != null && title.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(title, style: GoogleFonts.inter(fontSize: 15, fontWeight: FontWeight.w700, color: context.textSecondary)),
            ),
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              gradient: const LinearGradient(colors: [AppColors.brandBlue, AppColors.brandPink], begin: Alignment.topLeft, end: Alignment.bottomRight),
              borderRadius: BorderRadius.circular(AppRadius.lg),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Coins from gifts', style: GoogleFonts.inter(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white70)),
              const SizedBox(height: 4),
              Row(children: [
                const Icon(Icons.monetization_on_rounded, color: Colors.white, size: 30),
                const SizedBox(width: 8),
                Text(compactCount(totals.coins), style: GoogleFonts.inter(fontSize: 34, fontWeight: FontWeight.w900, color: Colors.white)),
              ]),
              const SizedBox(height: 10),
              Text(
                '${totals.count} ${totals.count == 1 ? 'gift' : 'gifts'} from ${top.length >= 10 ? '10+' : top.length} ${top.length == 1 ? 'person' : 'people'}. '
                'You keep 80%; it becomes withdrawable after the usual hold.',
                style: GoogleFonts.inter(fontSize: 12.5, height: 1.4, color: Colors.white),
              ),
            ]),
          ),
          if (goal != null) ...[
            const SizedBox(height: 12),
            _Tile(
              icon: goal.reached ? Icons.emoji_events_rounded : Icons.flag_rounded,
              color: goal.reached ? AppColors.brandPink : AppColors.brandBlue,
              title: goal.reached ? 'Goal reached: ${goal.title}' : 'Goal: ${goal.title}',
              subtitle: '${compactCount(goal.progress)} of ${compactCount(goal.target)} coins',
            ),
          ],
          HubSection(title: 'Top fans', icon: Icons.workspace_premium_rounded),
          if (top.isEmpty)
            Text('No gifts in this live.', style: GoogleFonts.inter(color: context.textSecondary))
          else
            for (final (i, g) in top.take(10).indexed)
              ListTile(
                contentPadding: EdgeInsets.zero,
                onTap: () => context.push('/profile/${g.uid}'),
                leading: Stack(clipBehavior: Clip.none, children: [
                  HubAvatar(url: g.avatarUrl, name: g.name, size: 40),
                  if (i < 3)
                    Positioned(
                      right: -4,
                      bottom: -4,
                      child: Icon(Icons.workspace_premium_rounded, size: 18, color: i == 0 ? AppColors.brandPink : AppColors.brandBlue),
                    ),
                ]),
                title: Text(g.name, style: GoogleFonts.inter(fontWeight: FontWeight.w700, color: context.textPrimary)),
                trailing: Text('${compactCount(g.coins)} coins',
                    style: GoogleFonts.inter(fontWeight: FontWeight.w800, color: context.textPrimary)),
              ),
          const SizedBox(height: 12),
          _Tile(
            icon: Icons.favorite_rounded,
            color: AppColors.brandPink,
            title: 'Thank-you notes sent',
            subtitle: 'Everyone who sent a gift got a thank-you from you.',
          ),
          const SizedBox(height: 18),
          SizedBox(
            height: 48,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.brandPink,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.full)),
              ),
              onPressed: () => context.push('/live/setup?quick=1'),
              icon: const Icon(Icons.sensors_rounded),
              label: Text('Go live again', style: GoogleFonts.inter(fontWeight: FontWeight.w800)),
            ),
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => context.push('/settings/live_recordings'),
            child: Text('Your recordings', style: GoogleFonts.inter(fontWeight: FontWeight.w700, color: AppColors.brandBlue)),
          ),
        ],
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({required this.icon, required this.color, required this.title, required this.subtitle});
  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: context.surface,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: context.border),
        ),
        child: Row(children: [
          Icon(icon, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: GoogleFonts.inter(fontSize: 13.5, fontWeight: FontWeight.w800, color: context.textPrimary)),
              const SizedBox(height: 2),
              Text(subtitle, style: GoogleFonts.inter(fontSize: 12, color: context.textSecondary)),
            ]),
          ),
        ]),
      );
}

/// Compact card for the host's end screen (dark studio look).
class LiveGiftSummaryCard extends ConsumerWidget {
  const LiveGiftSummaryCard({super.key, required this.streamId});
  final String streamId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final totals = ref.watch(studioGiftTotalsProvider(streamId)).value ?? (coins: 0, count: 0);
    final top = ref.watch(studioTopGiftersProvider(streamId)).value ?? const [];
    if (totals.count == 0) return const SizedBox.shrink();
    return GestureDetector(
      onTap: () => context.push('/live/summary/$streamId'),
      child: Container(
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          gradient: LinearGradient(colors: [AppColors.brandBlue.withValues(alpha: 0.35), AppColors.brandPink.withValues(alpha: 0.35)]),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(children: [
          const Icon(Icons.card_giftcard_rounded, color: Colors.white),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${compactCount(totals.coins)} coins from ${totals.count} gifts',
                  style: GoogleFonts.inter(fontSize: 14, fontWeight: FontWeight.w800, color: Colors.white)),
              if (top.isNotEmpty)
                Text('Top fan: ${top.first.name}', style: GoogleFonts.inter(fontSize: 12, color: Colors.white70)),
            ]),
          ),
          for (final g in top.take(3))
            Padding(padding: const EdgeInsets.only(left: 4), child: HubAvatar(url: g.avatarUrl, name: g.name, size: 26)),
          const SizedBox(width: 4),
          const Icon(Icons.chevron_right_rounded, color: Colors.white),
        ]),
      ),
    );
  }
}
