// SCHEDULED LIVE — /live/schedule/:id (links from notifications and cards).
// Viewers: time, details, "Remind me", and "Watch" once it's on air.
// Host: "Go live now" (setup pre-filled) and cancel.

import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../shared/theme/app_theme.dart';
import 'live_hub_widgets.dart';
import 'live_schedule_repository.dart';

class LiveScheduleScreen extends ConsumerStatefulWidget {
  const LiveScheduleScreen({super.key, required this.scheduleId});
  final String scheduleId;

  @override
  ConsumerState<LiveScheduleScreen> createState() => _LiveScheduleScreenState();
}

class _LiveScheduleScreenState extends ConsumerState<LiveScheduleScreen> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  void _back() => context.canPop() ? context.pop() : context.go('/live');

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(liveScheduleProvider(widget.scheduleId));
    return Scaffold(
      backgroundColor: context.bg,
      appBar: AppBar(
        backgroundColor: context.bg,
        surfaceTintColor: Colors.transparent,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_rounded, color: context.textPrimary),
          onPressed: _back,
        ),
        title: Text(
          'Scheduled live',
          style: GoogleFonts.inter(fontWeight: FontWeight.w800, color: context.textPrimary),
        ),
        actions: [
          IconButton(
            tooltip: 'Share',
            icon: Icon(Icons.ios_share_rounded, color: context.textPrimary),
            onPressed: () {
              final s = async.value;
              if (s == null) return;
              SharePlus.instance.share(
                ShareParams(
                  text:
                      '${s.hostName} goes live on Oneova ${startsLabel(s.startAt)}: ${s.title}\n'
                      'https://oneova.web.app/live/schedule/${s.id}',
                ),
              );
            },
          ),
        ],
      ),
      body: async.when(
        loading: () => const Center(child: CircularProgressIndicator(color: AppColors.brandBlue)),
        error: (_, _) => _message(context, 'Could not load this live.'),
        data: (s) => s == null ? _message(context, 'This scheduled live no longer exists.') : _body(context, s),
      ),
    );
  }

  Widget _message(BuildContext context, String text) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: GoogleFonts.inter(color: context.textSecondary),
      ),
    ),
  );

  Widget _body(BuildContext context, LiveSchedule s) {
    final mine = s.hostId == FirebaseAuth.instance.currentUser?.uid;
    final (statusText, statusColor) = switch (s.status) {
      LiveScheduleStatus.upcoming => (startsLabel(s.startAt), AppColors.brandBlue),
      LiveScheduleStatus.live => ('Live now', AppColors.brandPink),
      LiveScheduleStatus.done => ('This live has ended', context.textSecondary),
      LiveScheduleStatus.missed => ('This live didn’t start', context.textSecondary),
      LiveScheduleStatus.cancelled => ('Cancelled by the host', context.textSecondary),
    };
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (s.coverUrl != null)
                  CachedNetworkImage(imageUrl: s.coverUrl!, fit: BoxFit.cover)
                else
                  Container(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        colors: [AppColors.brandBlue, AppColors.brandBlack],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: HubAvatar(url: s.hostAvatarUrl, name: s.hostName, size: 76, ring: Colors.white24),
                  ),
                Positioned(
                  left: 10,
                  bottom: 10,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(color: statusColor, borderRadius: BorderRadius.circular(AppRadius.full)),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          s.status == LiveScheduleStatus.live ? Icons.sensors_rounded : Icons.schedule_rounded,
                          size: 14,
                          color: Colors.white,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          statusText,
                          style: GoogleFonts.inter(fontSize: 12.5, fontWeight: FontWeight.w800, color: Colors.white),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        Text(
          s.title,
          style: GoogleFonts.inter(fontSize: 20, height: 1.2, fontWeight: FontWeight.w800, color: context.textPrimary),
        ),
        const SizedBox(height: 10),
        InkWell(
          onTap: () => context.push('/profile/${s.hostId}'),
          child: Row(
            children: [
              HubAvatar(url: s.hostAvatarUrl, name: s.hostName, size: 34),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  mine ? 'You' : s.hostName,
                  style: GoogleFonts.inter(fontSize: 14, fontWeight: FontWeight.w700, color: context.textPrimary),
                ),
              ),
              HubTag(icon: s.mode.icon, label: s.mode.label, color: AppColors.brandBlue),
            ],
          ),
        ),
        const SizedBox(height: 14),
        _InfoRow(
          icon: Icons.event_rounded,
          text: '${DateFormat('EEEE d MMMM').format(s.startAt)} · ${DateFormat.jm().format(s.startAt)}',
        ),
        _InfoRow(icon: Icons.local_offer_outlined, text: s.category),
        if (s.reminderCount > 0)
          _InfoRow(
            icon: Icons.notifications_active_outlined,
            text: '${compactCount(s.reminderCount)} people want a reminder',
          ),
        if (s.audienceMode == 'followers') const _InfoRow(icon: Icons.group_outlined, text: 'Followers only'),
        if (s.description.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(s.description, style: GoogleFonts.inter(fontSize: 13.5, height: 1.45, color: context.textSecondary)),
        ],
        if (s.youtubeUrl != null || (mine && s.youtubeError != null)) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: context.surface,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: context.border),
            ),
            child: Row(
              children: [
                Icon(Icons.smart_display_rounded, color: s.onYoutube ? AppColors.brandBlue : context.textMuted),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    s.onYoutube ? 'Also on YouTube' : (s.youtubeError ?? 'Not on YouTube'),
                    style: GoogleFonts.inter(fontSize: 12.5, fontWeight: FontWeight.w600, color: context.textPrimary),
                  ),
                ),
                if (s.youtubeUrl != null)
                  TextButton(
                    onPressed: () => launchUrl(Uri.parse(s.youtubeUrl!), mode: LaunchMode.externalApplication),
                    child: Text(
                      'Open',
                      style: GoogleFonts.inter(fontWeight: FontWeight.w800, color: AppColors.brandBlue),
                    ),
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 20),
        if (s.status == LiveScheduleStatus.live && s.streamId != null && !mine)
          _BigButton(
            label: 'Watch now',
            icon: Icons.play_arrow_rounded,
            color: AppColors.brandPink,
            onTap: () => context.push('/live/viewer/${s.streamId}'),
          )
        else if (mine && (s.status == LiveScheduleStatus.upcoming || s.status == LiveScheduleStatus.missed)) ...[
          _BigButton(
            label: 'Go live now',
            icon: Icons.sensors_rounded,
            color: AppColors.brandPink,
            onTap: () => context.push('/live/setup?schedule=${s.id}'),
          ),
          const SizedBox(height: 8),
          if (s.status == LiveScheduleStatus.upcoming)
            TextButton(
              onPressed: () async {
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (c) => AlertDialog(
                    title: const Text('Cancel this live?'),
                    content: const Text('People who asked for a reminder will be told.'),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep it')),
                      TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Cancel live')),
                    ],
                  ),
                );
                if (ok == true) {
                  try {
                    await ref.read(liveScheduleRepositoryProvider).cancel(s.id);
                  } catch (_) {
                    if (context.mounted) {
                      ScaffoldMessenger.maybeOf(
                        context,
                      )?.showSnackBar(const SnackBar(content: Text('Could not cancel. Try again.')));
                    }
                  }
                }
              },
              child: Text(
                'Cancel this live',
                style: GoogleFonts.inter(fontWeight: FontWeight.w700, color: context.textSecondary),
              ),
            ),
        ] else if (s.status == LiveScheduleStatus.upcoming && !mine)
          SizedBox(
            width: double.infinity,
            child: RemindButton(scheduleId: s.id),
          ),
      ],
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Row(
      children: [
        Icon(icon, size: 16, color: context.textMuted),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text, style: GoogleFonts.inter(fontSize: 13, color: context.textPrimary)),
        ),
      ],
    ),
  );
}

class _BigButton extends StatelessWidget {
  const _BigButton({required this.label, required this.icon, required this.color, required this.onTap});
  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 48,
    width: double.infinity,
    child: FilledButton.icon(
      style: FilledButton.styleFrom(
        backgroundColor: color,
        foregroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.full)),
      ),
      onPressed: onTap,
      icon: Icon(icon, size: 20),
      label: Text(label, style: GoogleFonts.inter(fontSize: 14.5, fontWeight: FontWeight.w800)),
    ),
  );
}
