// LIVE PAGE — /live
//
// Where the LIVE tab goes when nobody is on air (and a home for everything
// live): lives on air now (ranked, real time), going live in one tap with the
// last setup, a setup per type of live, the host's scheduled lives, what's
// coming up with "Remind me", and who was live in the last 24 hours.

import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../../auth/auth_repository.dart';
import '../../../backend/live/models/live_models.dart';
import '../../../backend/live/services/live_service.dart';
import '../../../backend/notifications/services/follower_alert_service.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../shops3d/data/shop3d_repository.dart';
import '../setup/live_setup_config.dart';
import '../setup/live_setup_memory.dart';
import 'live_hub_widgets.dart';
import 'live_ranking.dart';
import 'live_schedule_repository.dart';
import 'schedule_live_sheet.dart';

/// Lives on air now, best first for this person (excludes their own).
final rankedLivesProvider = Provider.autoDispose<AsyncValue<List<LiveStream>>>((ref) {
  final lives = ref.watch(activeLiveStreamsProvider);
  final followed = (ref.watch(followedCreatorAlertsProvider).value ?? const []).map((c) => c.creatorId).toSet();
  final taste = ref.watch(liveTasteProvider).value ?? const {};
  final me = ref.watch(authStateProvider.select((a) => a.value?.uid));
  return lives.whenData(
    (l) => LiveRanker(
      followed: followed,
      taste: taste,
    ).rank(l.where((s) => s.hostId != me && s.audienceMode != 'private')),
  );
});

class LiveHubScreen extends ConsumerStatefulWidget {
  const LiveHubScreen({super.key});

  @override
  ConsumerState<LiveHubScreen> createState() => _LiveHubScreenState();
}

class _LiveHubScreenState extends ConsumerState<LiveHubScreen> {
  Set<String>? _seen;
  LiveStream? _justLive;
  Timer? _bannerTimer;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // Countdowns on schedule cards stay current.
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _bannerTimer?.cancel();
    _tick?.cancel();
    super.dispose();
  }

  void _watch(LiveStream s) {
    HapticFeedback.selectionClick();
    unawaited(ref.read(liveTasteStoreProvider).noteWatched(s.category));
    context.push('/live/viewer/${s.id}');
  }

  /// A live that starts while this page is open gets a banner.
  void _onLives(List<LiveStream> lives) {
    final ids = lives.map((l) => l.id).toSet();
    final seen = _seen;
    _seen = ids;
    if (seen == null) return;
    final fresh = lives.where((l) => !seen.contains(l.id)).toList();
    if (fresh.isEmpty) return;
    HapticFeedback.lightImpact();
    setState(() => _justLive = fresh.first);
    _bannerTimer?.cancel();
    _bannerTimer = Timer(const Duration(seconds: 8), () {
      if (mounted) setState(() => _justLive = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<List<LiveStream>>>(rankedLivesProvider, (_, next) {
      final v = next.value;
      if (v != null) _onLives(v);
    });
    final lives = ref.watch(rankedLivesProvider);
    final mine = ref.watch(myUpcomingLivesProvider).value ?? const <LiveSchedule>[];
    final me = ref.watch(authStateProvider.select((a) => a.value?.uid));
    final upcoming = (ref.watch(upcomingLivesProvider).value ?? const <LiveSchedule>[])
        .where((s) => s.hostId != me && s.status == LiveScheduleStatus.upcoming)
        .toList();
    final recent = ref.watch(recentlyEndedLivesProvider).value ?? const <LiveStream>[];
    final onAir = lives.value?.map((l) => l.hostId).toSet() ?? const <String>{};

    return Scaffold(
      backgroundColor: context.bg,
      body: Stack(
        children: [
          RefreshIndicator(
            color: AppColors.brandBlue,
            onRefresh: () async {
              ref.invalidate(upcomingLivesProvider);
              ref.invalidate(recentlyEndedLivesProvider);
              ref.invalidate(liveTasteProvider);
            },
            child: CustomScrollView(
              slivers: [
                SliverAppBar(
                  pinned: true,
                  backgroundColor: context.bg,
                  surfaceTintColor: Colors.transparent,
                  leading: IconButton(
                    icon: Icon(Icons.arrow_back_rounded, color: context.textPrimary),
                    onPressed: () => context.canPop() ? context.pop() : context.go('/hub/home'),
                  ),
                  titleSpacing: 0,
                  title: Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: const BoxDecoration(shape: BoxShape.circle, color: AppColors.brandPink),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'Live',
                        style: GoogleFonts.inter(fontSize: 20, fontWeight: FontWeight.w800, color: context.textPrimary),
                      ),
                    ],
                  ),
                  actions: [
                    IconButton(
                      tooltip: 'Your recordings',
                      icon: Icon(Icons.video_library_outlined, color: context.textPrimary),
                      onPressed: () => context.push('/settings/live_recordings'),
                    ),
                    IconButton(
                      tooltip: 'Schedule a live',
                      icon: Icon(Icons.event_rounded, color: context.textPrimary),
                      onPressed: () => showScheduleLiveSheet(context),
                    ),
                  ],
                ),
                SliverToBoxAdapter(
                  child: _LiveNow(lives: lives, onWatch: _watch),
                ),
                const SliverToBoxAdapter(child: _GoLivePanel()),
                if (mine.isNotEmpty) ...[
                  const SliverToBoxAdapter(
                    child: HubSection(title: 'Your scheduled lives', icon: Icons.event_available_rounded),
                  ),
                  SliverList.separated(
                    itemCount: mine.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (_, i) => Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: _ScheduleCard(s: mine[i], mine: true),
                    ),
                  ),
                ],
                SliverToBoxAdapter(
                  child: HubSection(
                    title: 'Coming up',
                    icon: Icons.upcoming_rounded,
                    trailing: TextButton(
                      onPressed: () => showScheduleLiveSheet(context),
                      child: Text(
                        'Schedule yours',
                        style: GoogleFonts.inter(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.brandBlue,
                        ),
                      ),
                    ),
                  ),
                ),
                if (upcoming.isEmpty)
                  SliverToBoxAdapter(
                    child: _Quiet(
                      icon: Icons.event_note_rounded,
                      text: 'No scheduled lives yet. Schedule one and your followers get told right away.',
                    ),
                  )
                else
                  SliverList.separated(
                    itemCount: upcoming.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (_, i) => Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: _ScheduleCard(s: upcoming[i]),
                    ),
                  ),
                if (recent.where((r) => !onAir.contains(r.hostId)).isNotEmpty) ...[
                  const SliverToBoxAdapter(
                    child: HubSection(title: 'Live in the last 24 hours', icon: Icons.history_rounded),
                  ),
                  SliverToBoxAdapter(child: _Recent(lives: recent.where((r) => !onAir.contains(r.hostId)).toList())),
                ],
                SliverToBoxAdapter(child: SizedBox(height: 24 + MediaQuery.paddingOf(context).bottom)),
              ],
            ),
          ),
          // "X just went live" banner.
          Positioned(
            left: 12,
            right: 12,
            top: MediaQuery.paddingOf(context).top + 62,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 260),
              transitionBuilder: (c, a) => SlideTransition(
                position: Tween(begin: const Offset(0, -0.4), end: Offset.zero).animate(a),
                child: FadeTransition(opacity: a, child: c),
              ),
              child: _justLive == null
                  ? const SizedBox.shrink()
                  : _JustLiveBanner(
                      key: ValueKey(_justLive!.id),
                      live: _justLive!,
                      onWatch: () => _watch(_justLive!),
                      onClose: () => setState(() => _justLive = null),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─── Live now ────────────────────────────────────────────────────────────────

class _LiveNow extends StatelessWidget {
  const _LiveNow({required this.lives, required this.onWatch});
  final AsyncValue<List<LiveStream>> lives;
  final ValueChanged<LiveStream> onWatch;

  @override
  Widget build(BuildContext context) {
    final list = lives.value ?? const <LiveStream>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        HubSection(title: list.isEmpty ? 'Live now' : 'Live now · ${list.length}', icon: Icons.sensors_rounded),
        if (lives.isLoading && list.isEmpty)
          const SizedBox(
            height: 150,
            child: Center(child: CircularProgressIndicator(color: AppColors.brandBlue, strokeWidth: 2.4)),
          )
        else if (list.isEmpty)
          const _NobodyLive()
        else
          SizedBox(
            height: 214,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              scrollDirection: Axis.horizontal,
              itemCount: list.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (_, i) => _LiveCard(live: list[i], onTap: () => onWatch(list[i])),
            ),
          ),
      ],
    );
  }
}

class _NobodyLive extends StatefulWidget {
  const _NobodyLive();

  @override
  State<_NobodyLive> createState() => _NobodyLiveState();
}

class _NobodyLiveState extends State<_NobodyLive> with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800))..repeat();

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: context.border),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 56,
            height: 56,
            child: AnimatedBuilder(
              animation: _pulse,
              builder: (_, _) => Stack(
                alignment: Alignment.center,
                children: [
                  for (final k in const [0.0, 0.5])
                    Opacity(
                      opacity: (1 - ((_pulse.value + k) % 1)).clamp(0.0, 1.0) * 0.5,
                      child: Container(
                        width: 24 + 32 * ((_pulse.value + k) % 1),
                        height: 24 + 32 * ((_pulse.value + k) % 1),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: AppColors.brandPink, width: 1.6),
                        ),
                      ),
                    ),
                  Container(
                    width: 30,
                    height: 30,
                    decoration: const BoxDecoration(shape: BoxShape.circle, color: AppColors.brandPink),
                    child: const Icon(Icons.sensors_rounded, color: Colors.white, size: 18),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'No one is live right now',
                  style: GoogleFonts.inter(fontSize: 14.5, fontWeight: FontWeight.w800, color: context.textPrimary),
                ),
                const SizedBox(height: 3),
                Text(
                  'This page updates by itself. Be the first: go live below, or see what’s coming up.',
                  style: GoogleFonts.inter(fontSize: 12, height: 1.35, color: context.textSecondary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _LiveCard extends StatelessWidget {
  const _LiveCard({required this.live, required this.onTap});
  final LiveStream live;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: 140,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [AppColors.brandBlue, AppColors.brandBlack],
                  ),
                ),
                alignment: Alignment.center,
                child: live.hostAvatarUrl.isEmpty
                    ? HubAvatar(url: '', name: live.hostDisplayName, size: 64)
                    : CachedNetworkImage(imageUrl: live.hostAvatarUrl, fit: BoxFit.cover, width: 140, height: 214),
              ),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: [0.45, 1],
                    colors: [Colors.transparent, Color(0xD9000000)],
                  ),
                ),
              ),
              Positioned(
                left: 8,
                top: 8,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppColors.brandPink,
                    borderRadius: BorderRadius.circular(AppRadius.xs),
                  ),
                  child: Text(
                    'LIVE',
                    style: GoogleFonts.inter(fontSize: 10, fontWeight: FontWeight.w900, color: Colors.white),
                  ),
                ),
              ),
              Positioned(
                right: 8,
                top: 8,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(AppRadius.xs)),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.visibility_rounded, size: 11, color: Colors.white),
                      const SizedBox(width: 3),
                      Text(
                        compactCount(live.viewerCount),
                        style: GoogleFonts.inter(fontSize: 10.5, fontWeight: FontWeight.w700, color: Colors.white),
                      ),
                    ],
                  ),
                ),
              ),
              Positioned(
                left: 8,
                right: 8,
                bottom: 8,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      live.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.inter(
                        fontSize: 12.5,
                        height: 1.2,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      live.hostDisplayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.inter(fontSize: 11, fontWeight: FontWeight.w600, color: Colors.white70),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _JustLiveBanner extends StatelessWidget {
  const _JustLiveBanner({super.key, required this.live, required this.onWatch, required this.onClose});
  final LiveStream live;
  final VoidCallback onWatch;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.transparent,
    child: Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
      decoration: BoxDecoration(
        color: AppColors.brandBlue,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        boxShadow: const [BoxShadow(color: Color(0x40000000), blurRadius: 16, offset: Offset(0, 6))],
      ),
      child: Row(
        children: [
          HubAvatar(url: live.hostAvatarUrl, name: live.hostDisplayName, size: 32, ring: AppColors.brandPink),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '${live.hostDisplayName} just went live',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.inter(fontSize: 13, fontWeight: FontWeight.w800, color: Colors.white),
            ),
          ),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: Colors.white,
              backgroundColor: Colors.white24,
              visualDensity: VisualDensity.compact,
            ),
            onPressed: onWatch,
            child: Text('Watch', style: GoogleFonts.inter(fontWeight: FontWeight.w800)),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: onClose,
            icon: const Icon(Icons.close_rounded, color: Colors.white70, size: 18),
          ),
        ],
      ),
    ),
  );
}

// ─── Go live ─────────────────────────────────────────────────────────────────

class _GoLivePanel extends ConsumerWidget {
  const _GoLivePanel();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final last = ref.watch(lastLiveSetupProvider).value;
    final hasShop = ref.watch(myShopProvider).value != null;
    final modes = [
      for (final m in LiveSetupMode.values)
        if (m != LiveSetupMode.shop || hasShop) m,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const HubSection(title: 'Go live', icon: Icons.videocam_rounded),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            children: [
              if (last != null) ...[_AgainCard(last: last), const SizedBox(height: 10)],
              GridView.count(
                crossAxisCount: 2,
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 2.3,
                children: [
                  for (final m in modes) _ModeTile(mode: m, onTap: () => context.push('/live/setup?mode=${m.wire}')),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                height: 42,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: context.textPrimary,
                    side: BorderSide(color: context.border),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
                  ),
                  onPressed: () => showScheduleLiveSheet(context, from: last),
                  icon: const Icon(Icons.event_rounded, size: 18, color: AppColors.brandBlue),
                  label: Text(
                    'Schedule for later',
                    style: GoogleFonts.inter(fontSize: 13, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _AgainCard extends StatelessWidget {
  const _AgainCard({required this.last});
  final LiveSetupConfig last;

  @override
  Widget build(BuildContext context) {
    final bits = [
      last.mode.label,
      if (last.title.trim().isNotEmpty) last.title.trim(),
      last.audience.label,
      if (last.record) 'Recording',
    ];
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.lg),
      onTap: () {
        HapticFeedback.mediumImpact();
        context.push('/live/setup?quick=1');
      },
      child: Ink(
        padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
        decoration: BoxDecoration(
          gradient: const LinearGradient(colors: [AppColors.brandBlue, Color(0xFF083A7E)]),
          borderRadius: BorderRadius.circular(AppRadius.lg),
        ),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.16), shape: BoxShape.circle),
              child: Icon(last.mode.icon, color: Colors.white, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Go live again',
                    style: GoogleFonts.inter(fontSize: 15, fontWeight: FontWeight.w800, color: Colors.white),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    bits.join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.inter(fontSize: 12, color: Colors.white.withValues(alpha: 0.85)),
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: AppColors.brandPink,
                borderRadius: BorderRadius.circular(AppRadius.full),
              ),
              child: Text(
                'Start',
                style: GoogleFonts.inter(fontSize: 12.5, fontWeight: FontWeight.w800, color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ModeTile extends StatelessWidget {
  const _ModeTile({required this.mode, required this.onTap});
  final LiveSetupMode mode;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    borderRadius: BorderRadius.circular(AppRadius.md),
    onTap: () {
      HapticFeedback.selectionClick();
      onTap();
    },
    child: Ink(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.border),
      ),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: (mode == LiveSetupMode.shop ? AppColors.brandPink : AppColors.brandBlue).withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: Icon(
              mode.icon,
              size: 18,
              color: mode == LiveSetupMode.shop ? AppColors.brandPink : AppColors.brandBlue,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  mode.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.inter(fontSize: 13, fontWeight: FontWeight.w800, color: context.textPrimary),
                ),
                Text(
                  _short(mode),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.inter(fontSize: 10.5, color: context.textSecondary),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );

  static String _short(LiveSetupMode m) => switch (m) {
    LiveSetupMode.solo => 'Just you on stage',
    LiveSetupMode.studio => 'Guests on the walls',
    LiveSetupMode.game => 'Your game + camera',
    LiveSetupMode.shop => 'Sell from your shop',
  };
}

// ─── Scheduled ───────────────────────────────────────────────────────────────

class _ScheduleCard extends ConsumerWidget {
  const _ScheduleCard({required this.s, this.mine = false});
  final LiveSchedule s;
  final bool mine;

  Future<void> _cancel(BuildContext context, WidgetRef ref) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Cancel this live?'),
        content: Text(
          'People who asked for a reminder will be told.${s.onYoutube ? ' The YouTube event is removed too.' : ''}',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep it')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Cancel live')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ref.read(liveScheduleRepositoryProvider).cancel(s.id);
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(e is FirebaseFunctionsException ? (e.message ?? 'Could not cancel.') : 'Could not cancel.'),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final soon = s.startAt.difference(DateTime.now()).inMinutes <= 15;
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.lg),
      onTap: () => context.push('/live/schedule/${s.id}'),
      child: Ink(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: context.surface,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: soon ? AppColors.brandPink.withValues(alpha: 0.6) : context.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                HubAvatar(url: s.hostAvatarUrl, name: s.hostName, size: 40),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.inter(
                          fontSize: 14,
                          height: 1.25,
                          fontWeight: FontWeight.w800,
                          color: context.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        mine ? 'You · ${s.mode.label}' : '${s.hostName} · ${s.mode.label}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.inter(fontSize: 12, color: context.textSecondary),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Icon(Icons.schedule_rounded, size: 14, color: soon ? AppColors.brandPink : AppColors.brandBlue),
                const SizedBox(width: 4),
                Text(
                  startsLabel(s.startAt),
                  style: GoogleFonts.inter(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: soon ? AppColors.brandPink : AppColors.brandBlue,
                  ),
                ),
                const SizedBox(width: 8),
                if (s.reminderCount > 0)
                  Flexible(
                    child: Text(
                      '${compactCount(s.reminderCount)} waiting',
                      maxLines: 1,
                      style: GoogleFonts.inter(fontSize: 11.5, color: context.textMuted),
                    ),
                  ),
                const Spacer(),
                if (s.onYoutube) ...[
                  const HubTag(icon: Icons.smart_display_rounded, label: 'YouTube'),
                  const SizedBox(width: 4),
                ],
                if (s.audienceMode == 'followers') const HubTag(icon: Icons.group_rounded, label: 'Followers'),
              ],
            ),
            const SizedBox(height: 10),
            if (mine)
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 38,
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.brandPink,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.full)),
                        ),
                        onPressed: () => context.push('/live/setup?schedule=${s.id}'),
                        icon: const Icon(Icons.sensors_rounded, size: 17),
                        label: Text('Go live now', style: GoogleFonts.inter(fontSize: 13, fontWeight: FontWeight.w800)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: () => _cancel(context, ref),
                    child: Text(
                      'Cancel',
                      style: GoogleFonts.inter(fontWeight: FontWeight.w700, color: context.textSecondary),
                    ),
                  ),
                ],
              )
            else
              Align(
                alignment: Alignment.centerLeft,
                child: RemindButton(scheduleId: s.id, dense: true),
              ),
          ],
        ),
      ),
    );
  }
}

class _Recent extends StatelessWidget {
  const _Recent({required this.lives});
  final List<LiveStream> lives;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 112,
    child: ListView.separated(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      scrollDirection: Axis.horizontal,
      itemCount: lives.length,
      separatorBuilder: (_, _) => const SizedBox(width: 10),
      itemBuilder: (_, i) {
        final l = lives[i];
        return InkWell(
          borderRadius: BorderRadius.circular(AppRadius.md),
          onTap: () => context.push('/profile/${l.hostId}'),
          child: SizedBox(
            width: 92,
            child: Column(
              children: [
                HubAvatar(url: l.hostAvatarUrl, name: l.hostDisplayName, size: 54, ring: context.border),
                const SizedBox(height: 6),
                Text(
                  l.hostDisplayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.w700, color: context.textPrimary),
                ),
                Text(
                  l.endedAt == null ? '' : agoLabel(l.endedAt!),
                  maxLines: 1,
                  style: GoogleFonts.inter(fontSize: 10.5, color: context.textMuted),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

class _Quiet extends StatelessWidget {
  const _Quiet({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Row(
      children: [
        Icon(icon, size: 18, color: context.textMuted),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text, style: GoogleFonts.inter(fontSize: 12.5, color: context.textSecondary)),
        ),
      ],
    ),
  );
}
