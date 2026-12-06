import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../backend/user_service.dart';
import '../../shared/theme/app_theme.dart';

/// The three ways to use Ova on the one Ova screen.
enum OvaMode { chat, agent, voice }

/// The signed-in person's first name for message labels ("Josh", not "User").
final ovaFirstNameProvider = Provider.autoDispose<String>((ref) {
  final profile = ref.watch(currentUserProfileProvider).asData?.value;
  String pick(String? raw) {
    final s = (raw ?? '').trim();
    if (s.isEmpty || s.contains('@')) return '';
    return s.split(RegExp(r'\s+')).first;
  }

  final fromProfile = pick(profile?.fullName);
  if (fromProfile.isNotEmpty) return fromProfile;
  final fromAuth = pick(FirebaseAuth.instance.currentUser?.displayName);
  if (fromAuth.isNotEmpty) return fromAuth;
  final handle = (profile?.username ?? '').trim();
  return handle.isNotEmpty ? handle : 'You';
});

/// The signed-in person's photo, when they have one.
final ovaUserPhotoProvider = Provider.autoDispose<String?>((ref) {
  final profile = ref.watch(currentUserProfileProvider).asData?.value;
  final p = profile?.profilePhotoUrl ?? FirebaseAuth.instance.currentUser?.photoURL;
  return (p == null || p.trim().isEmpty) ? null : p;
});

TextStyle ovaText(BuildContext context, {double size = 13, FontWeight weight = FontWeight.w400, Color? color, double? height}) =>
    GoogleFonts.inter(fontSize: size, fontWeight: weight, color: color ?? context.textPrimary, height: height);

/// Ova's small round mark: blue to pink, with a sparkle.
class OvaMark extends StatelessWidget {
  final double size;
  final bool busy;
  const OvaMark({super.key, this.size = 22, this.busy = false});

  @override
  Widget build(BuildContext context) {
    final mark = Container(
      width: size,
      height: size,
      decoration: const BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppColors.brandBlue, AppColors.brandPink],
        ),
      ),
      child: Icon(Icons.auto_awesome_rounded, size: size * 0.56, color: AppColors.brandWhite),
    );
    if (!busy) return mark;
    return mark
        .animate(onPlay: (c) => c.repeat())
        .rotate(duration: 2400.ms)
        .then()
        .shimmer(duration: 900.ms, color: AppColors.brandWhite.withValues(alpha: 0.5));
  }
}

/// Small round avatar for the signed-in person.
class OvaUserAvatar extends ConsumerWidget {
  final double size;
  const OvaUserAvatar({super.key, this.size = 22});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final photo = ref.watch(ovaUserPhotoProvider);
    final name = ref.watch(ovaFirstNameProvider);
    return CircleAvatar(
      radius: size / 2,
      backgroundColor: AppColors.brandBlue.withValues(alpha: 0.14),
      backgroundImage: photo != null ? NetworkImage(photo) : null,
      child: photo == null
          ? Text(
              name.isEmpty ? '?' : name.characters.first.toUpperCase(),
              style: ovaText(context, size: size * 0.45, weight: FontWeight.w700, color: AppColors.brandBlue),
            )
          : null,
    );
  }
}

/// One short, friendly line while Ova works ("Searching your messages").
/// Never shows tool names, logs or raw output.
class OvaActivityLine extends StatelessWidget {
  final String label;
  final VoidCallback? onStop;
  const OvaActivityLine({super.key, required this.label, this.onStop});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const OvaMark(size: 18, busy: true),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ovaText(context, size: 12.5, weight: FontWeight.w500, color: context.textSecondary),
          )
              .animate(onPlay: (c) => c.repeat())
              .shimmer(duration: 1600.ms, color: AppColors.brandBlue.withValues(alpha: 0.55)),
        ),
        if (onStop != null) ...[
          const SizedBox(width: 6),
          InkWell(
            borderRadius: BorderRadius.circular(AppRadius.full),
            onTap: () {
              HapticFeedback.selectionClick();
              onStop!();
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              child: Text('Stop', style: ovaText(context, size: 11, weight: FontWeight.w600, color: AppColors.brandPink)),
            ),
          ),
        ],
      ],
    ).animate().fadeIn(duration: 180.ms);
  }
}

/// Small name label above a message ("Josh", "Ova").
class OvaSpeakerLabel extends StatelessWidget {
  final String name;
  final Widget avatar;
  final bool alignEnd;
  const OvaSpeakerLabel({super.key, required this.name, required this.avatar, this.alignEnd = false});

  @override
  Widget build(BuildContext context) {
    final label = Text(name, style: ovaText(context, size: 11, weight: FontWeight.w600, color: context.textSecondary));
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: alignEnd
            ? [label, const SizedBox(width: 6), avatar]
            : [avatar, const SizedBox(width: 6), label],
      ),
    );
  }
}

/// A quiet pill button for follow-ups and result actions.
class OvaPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? tint;
  const OvaPill({super.key, required this.icon, required this.label, required this.onTap, this.tint});

  @override
  Widget build(BuildContext context) {
    final c = tint ?? AppColors.brandBlue;
    return Material(
      color: context.surface,
      shape: StadiumBorder(side: BorderSide(color: context.border)),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13, color: c),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ovaText(context, size: 11.5, weight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Show steps" toggle: the only way to see what happened behind the scenes.
class OvaStepsToggle extends StatelessWidget {
  final int count;
  final bool open;
  final VoidCallback onTap;
  const OvaStepsToggle({super.key, required this.count, required this.open, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.sm),
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.checklist_rounded, size: 13, color: context.textMuted),
            const SizedBox(width: 4),
            Text(
              open ? 'Hide steps' : (count == 1 ? 'Show 1 step' : 'Show $count steps'),
              style: ovaText(context, size: 11, weight: FontWeight.w500, color: context.textMuted),
            ),
            Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 15, color: context.textMuted),
          ],
        ),
      ),
    );
  }
}

/// One finished or running step inside the steps list.
class OvaStepRow extends StatelessWidget {
  final String label;
  final bool done;
  final bool failed;
  final bool running;
  final String? detail;
  const OvaStepRow({super.key, required this.label, this.done = false, this.failed = false, this.running = false, this.detail});

  @override
  Widget build(BuildContext context) {
    final Widget lead = running
        ? const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.6, color: AppColors.brandBlue))
        : Icon(
            failed ? Icons.error_outline_rounded : (done ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded),
            size: 13,
            color: failed ? AppColors.brandPink : (done ? AppColors.brandBlue : context.textMuted),
          );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.only(top: 1.5), child: lead),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: ovaText(context, size: 12, weight: FontWeight.w500, color: context.textSecondary)),
                if (detail != null && detail!.trim().isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      detail!.trim(),
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: ovaText(context, size: 11, color: context.textMuted, height: 1.3),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
