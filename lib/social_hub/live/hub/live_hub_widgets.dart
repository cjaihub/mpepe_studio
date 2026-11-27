// Small pieces shared by the Live page and the scheduled-live screen.

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';

import '../../../shared/theme/app_theme.dart';
import 'live_schedule_repository.dart';

/// "in 25 min", "in 3 h 10 min", "Tomorrow 7:30 PM", "Sat 29 Nov · 6:00 PM".
String startsLabel(DateTime at, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final d = at.difference(n);
  if (d.inMinutes <= 0) return 'Starting now';
  if (d.inMinutes < 60) return 'in ${d.inMinutes} min';
  if (d.inHours < 6) {
    final m = d.inMinutes % 60;
    return m == 0 ? 'in ${d.inHours} h' : 'in ${d.inHours} h $m min';
  }
  final today = DateTime(n.year, n.month, n.day);
  final day = DateTime(at.year, at.month, at.day);
  final time = DateFormat.jm().format(at);
  final days = day.difference(today).inDays;
  if (days == 0) return 'Today $time';
  if (days == 1) return 'Tomorrow $time';
  return '${DateFormat('EEE d MMM').format(at)} · $time';
}

/// "2 h ago", "15 min ago".
String agoLabel(DateTime at, {DateTime? now}) {
  final d = (now ?? DateTime.now()).difference(at);
  if (d.inMinutes < 1) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 24) return '${d.inHours} h ago';
  return '${d.inDays} d ago';
}

String compactCount(int n) {
  if (n < 1000) return '$n';
  if (n < 1000000) return '${(n / 1000).toStringAsFixed(n < 10000 ? 1 : 0)}K';
  return '${(n / 1000000).toStringAsFixed(1)}M';
}

class HubAvatar extends StatelessWidget {
  const HubAvatar({super.key, required this.url, required this.name, this.size = 36, this.ring});
  final String url;
  final String name;
  final double size;
  final Color? ring;

  @override
  Widget build(BuildContext context) {
    final initial = name.trim().isEmpty ? '?' : name.trim().characters.first.toUpperCase();
    final fallback = Container(
      color: AppColors.brandBlue,
      alignment: Alignment.center,
      child: Text(
        initial,
        style: GoogleFonts.inter(color: Colors.white, fontWeight: FontWeight.w800, fontSize: size * 0.42),
      ),
    );
    final img = ClipOval(
      child: SizedBox(
        width: size,
        height: size,
        child: url.isEmpty
            ? fallback
            : CachedNetworkImage(
                imageUrl: url,
                fit: BoxFit.cover,
                errorWidget: (_, _, _) => fallback,
                placeholder: (_, _) => fallback,
              ),
      ),
    );
    if (ring == null) return img;
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: ring!, width: 2),
      ),
      child: img,
    );
  }
}

class HubSection extends StatelessWidget {
  const HubSection({super.key, required this.title, this.trailing, this.icon});
  final String title;
  final Widget? trailing;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 18, 10, 8),
    child: Row(
      children: [
        if (icon != null) ...[Icon(icon, size: 16, color: context.textSecondary), const SizedBox(width: 6)],
        Expanded(
          child: Text(
            title,
            style: GoogleFonts.inter(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: context.textPrimary,
              letterSpacing: -0.2,
            ),
          ),
        ),
        ?trailing,
      ],
    ),
  );
}

/// Small tag: "YouTube", "Shop", "Followers".
class HubTag extends StatelessWidget {
  const HubTag({super.key, required this.icon, required this.label, this.color});
  final IconData icon;
  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? context.textSecondary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(color: c.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(AppRadius.full)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: c),
          const SizedBox(width: 3),
          Text(
            label,
            style: GoogleFonts.inter(fontSize: 10.5, fontWeight: FontWeight.w700, color: c),
          ),
        ],
      ),
    );
  }
}

/// "Remind me" / "Reminder on", live from the viewer's reminder doc.
class RemindButton extends ConsumerStatefulWidget {
  const RemindButton({super.key, required this.scheduleId, this.dense = false});
  final String scheduleId;
  final bool dense;

  @override
  ConsumerState<RemindButton> createState() => _RemindButtonState();
}

class _RemindButtonState extends ConsumerState<RemindButton> {
  bool? _optimistic;

  Future<void> _toggle(bool on) async {
    HapticFeedback.selectionClick();
    setState(() => _optimistic = !on);
    try {
      await ref.read(liveScheduleRepositoryProvider).setReminder(widget.scheduleId, !on);
      if (!on && mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(
            content: Text('We’ll remind you 15 minutes before, and when it starts.'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(content: Text('Could not update the reminder.'), behavior: SnackBarBehavior.floating),
        );
      }
    } finally {
      if (mounted) setState(() => _optimistic = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final on = _optimistic ?? ref.watch(liveReminderProvider(widget.scheduleId)).value ?? false;
    final h = widget.dense ? 32.0 : 42.0;
    return SizedBox(
      height: h,
      child: on
          ? OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.brandBlue,
                side: const BorderSide(color: AppColors.brandBlue),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.full)),
              ),
              onPressed: () => _toggle(true),
              icon: Icon(Icons.notifications_active_rounded, size: widget.dense ? 15 : 18),
              label: Text(
                'Reminder on',
                style: GoogleFonts.inter(fontSize: widget.dense ? 12 : 13.5, fontWeight: FontWeight.w800),
              ),
            )
          : FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.brandBlue,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.full)),
              ),
              onPressed: () => _toggle(false),
              icon: Icon(Icons.notifications_none_rounded, size: widget.dense ? 15 : 18),
              label: Text(
                'Remind me',
                style: GoogleFonts.inter(fontSize: widget.dense ? 12 : 13.5, fontWeight: FontWeight.w800),
              ),
            ),
    );
  }
}
