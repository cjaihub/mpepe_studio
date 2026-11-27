// "Schedule a live" — pick what, when and where; followers with live alerts
// are told once, people tap "Remind me", and YouTube gets an upcoming event
// when the host's channel is linked.

import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';

import '../../../backend/connections/google_services.dart';
import '../../../shared/theme/app_theme.dart';
import '../go_live/go_live_sheets.dart';
import '../setup/live_setup_config.dart';
import 'live_schedule_repository.dart';

/// Opens the sheet; returns the new schedule id, or null when closed.
Future<String?> showScheduleLiveSheet(BuildContext context, {LiveSetupConfig? from}) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: context.bg,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl))),
    builder: (_) => _ScheduleSheet(from: from),
  );
}

class _ScheduleSheet extends ConsumerStatefulWidget {
  const _ScheduleSheet({this.from});
  final LiveSetupConfig? from;

  @override
  ConsumerState<_ScheduleSheet> createState() => _ScheduleSheetState();
}

class _ScheduleSheetState extends ConsumerState<_ScheduleSheet> {
  late final _title = TextEditingController(text: widget.from?.title ?? '');
  final _about = TextEditingController();
  late LiveSetupMode _mode = widget.from?.mode ?? LiveSetupMode.solo;
  late String _category = widget.from?.category ?? 'Entertainment';
  late LiveAudience _audience = widget.from?.audience ?? LiveAudience.public;
  late DateTime _when = _defaultTime();
  bool _youtube = true;
  bool _busy = false;
  String? _error;

  static DateTime _defaultTime() {
    final t = DateTime.now().add(const Duration(hours: 1));
    return DateTime(t.year, t.month, t.day, t.hour, t.minute < 30 ? 30 : 0).add(Duration(hours: t.minute < 30 ? 0 : 1));
  }

  @override
  void dispose() {
    _title.dispose();
    _about.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: _when,
      firstDate: now,
      lastDate: now.add(const Duration(days: 30)),
    );
    if (d != null) setState(() => _when = DateTime(d.year, d.month, d.day, _when.hour, _when.minute));
  }

  Future<void> _pickTime() async {
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_when));
    if (t != null) setState(() => _when = DateTime(_when.year, _when.month, _when.day, t.hour, t.minute));
  }

  Future<void> _save(bool youtubeLinked) async {
    final title = _title.text.trim();
    if (title.isEmpty) {
      setState(() => _error = 'Add a title so people know what to expect.');
      return;
    }
    if (_when.isBefore(DateTime.now().add(const Duration(minutes: 5)))) {
      setState(() => _error = 'Pick a time at least 5 minutes from now.');
      return;
    }
    HapticFeedback.mediumImpact();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await ref
          .read(liveScheduleRepositoryProvider)
          .create(
            title: title,
            description: _about.text.trim(),
            category: _mode == LiveSetupMode.game ? 'Gaming' : (_mode == LiveSetupMode.shop ? 'Biz & Shop' : _category),
            mode: _mode,
            startAt: _when,
            coverUrl: widget.from?.coverUrl,
            audienceMode: _audience.wire,
            youtube: youtubeLinked && _youtube && _audience == LiveAudience.public,
          );
      if (!mounted) return;
      final msg = switch (r.youtubeStatus) {
        'scheduled' => 'Scheduled on Oneova and YouTube.',
        'failed' || 'notLinked' => 'Scheduled on Oneova. ${r.youtubeError ?? ''}'.trim(),
        _ => 'Scheduled. Followers with live alerts have been told.',
      };
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating));
      context.pop(r.id);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e is FirebaseFunctionsException && (e.message ?? '').isNotEmpty
            ? e.message
            : 'Could not schedule your live. Check your connection and try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final youtubeLinked = (ref.watch(googleAccountsProvider).value ?? const []).any(
      (a) => a.isOn(GoogleService.youtube),
    );
    final day = DateFormat('EEE d MMM').format(_when);
    final time = DateFormat.jm().format(_when);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
        children: [
          Center(
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(color: context.border, borderRadius: BorderRadius.circular(AppRadius.full)),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              const Icon(Icons.event_rounded, color: AppColors.brandBlue, size: 20),
              const SizedBox(width: 8),
              Text(
                'Schedule a live',
                style: GoogleFonts.inter(fontSize: 17, fontWeight: FontWeight.w800, color: context.textPrimary),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Followers with live alerts get told now. Anyone can tap “Remind me”.',
            style: GoogleFonts.inter(fontSize: 12, color: context.textSecondary),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _title,
            maxLength: 120,
            textCapitalization: TextCapitalization.sentences,
            style: GoogleFonts.inter(fontSize: 14, fontWeight: FontWeight.w600, color: context.textPrimary),
            decoration: _input(context, 'What’s the live about?', Icons.title_rounded).copyWith(counterText: ''),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _about,
            maxLength: 500,
            minLines: 1,
            maxLines: 3,
            style: GoogleFonts.inter(fontSize: 13, color: context.textPrimary),
            decoration: _input(context, 'Details (optional)', Icons.notes_rounded).copyWith(counterText: ''),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _PickTile(icon: Icons.calendar_today_rounded, label: day, onTap: _busy ? null : _pickDate),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _PickTile(icon: Icons.schedule_rounded, label: time, onTap: _busy ? null : _pickTime),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _label(context, 'Type of live'),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final m in LiveSetupMode.values)
                _Chip(icon: m.icon, label: m.label, selected: _mode == m, onTap: () => setState(() => _mode = m)),
            ],
          ),
          if (_mode == LiveSetupMode.solo || _mode == LiveSetupMode.studio) ...[
            const SizedBox(height: 12),
            _label(context, 'Category'),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final (name, icon) in GoLiveSheets.categories)
                  if (name != 'Gaming' && name != 'Biz & Shop')
                    _Chip(
                      icon: icon,
                      label: name,
                      selected: _category == name,
                      onTap: () => setState(() => _category = name),
                    ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          _label(context, 'Who can watch'),
          Row(
            children: [
              for (final (i, a) in LiveAudience.values.indexed) ...[
                if (i > 0) const SizedBox(width: 6),
                Expanded(
                  child: _Chip(
                    icon: a.icon,
                    label: a.label,
                    selected: _audience == a,
                    onTap: () => setState(() => _audience = a),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          _label(context, 'Also announce on'),
          _PlatformRow(
            icon: Icons.smart_display_rounded,
            title: 'YouTube',
            subtitle: !youtubeLinked
                ? 'Connect YouTube in Profile → Google services to add an upcoming event.'
                : _audience != LiveAudience.public
                ? 'Only for lives everyone can watch.'
                : 'Shows as upcoming on your channel and goes live with you.',
            value: youtubeLinked && _youtube && _audience == LiveAudience.public,
            onChanged: youtubeLinked && _audience == LiveAudience.public ? (v) => setState(() => _youtube = v) : null,
          ),
          Padding(
            padding: const EdgeInsets.only(top: 6, left: 2),
            child: Row(
              children: [
                Icon(Icons.cell_tower_rounded, size: 14, color: context.textMuted),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Facebook, TikTok, Twitch, Instagram and Kick get your live the moment you start, from Live destinations.',
                    style: GoogleFonts.inter(fontSize: 11.5, color: context.textSecondary),
                  ),
                ),
              ],
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(
              _error!,
              style: GoogleFonts.inter(fontSize: 12.5, fontWeight: FontWeight.w600, color: AppColors.brandPink),
            ),
          ],
          const SizedBox(height: 16),
          SizedBox(
            height: 48,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.brandBlue,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
              ),
              onPressed: _busy ? null : () => _save(youtubeLinked),
              icon: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.event_available_rounded, size: 20),
              label: Text(
                _busy ? 'Scheduling…' : 'Schedule for $day · $time',
                style: GoogleFonts.inter(fontSize: 14, fontWeight: FontWeight.w800),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

Widget _label(BuildContext context, String text) => Padding(
  padding: const EdgeInsets.only(bottom: 6),
  child: Text(
    text.toUpperCase(),
    style: GoogleFonts.inter(fontSize: 10.5, fontWeight: FontWeight.w800, letterSpacing: 0.6, color: context.textMuted),
  ),
);

InputDecoration _input(BuildContext context, String hint, IconData icon) => InputDecoration(
  isDense: true,
  hintText: hint,
  hintStyle: GoogleFonts.inter(fontSize: 13, color: context.textMuted),
  prefixIcon: Icon(icon, size: 18, color: AppColors.brandBlue),
  filled: true,
  fillColor: context.surface,
  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
  border: OutlineInputBorder(
    borderRadius: BorderRadius.circular(AppRadius.sm),
    borderSide: BorderSide(color: context.border),
  ),
  enabledBorder: OutlineInputBorder(
    borderRadius: BorderRadius.circular(AppRadius.sm),
    borderSide: BorderSide(color: context.border),
  ),
  focusedBorder: OutlineInputBorder(
    borderRadius: BorderRadius.circular(AppRadius.sm),
    borderSide: const BorderSide(color: AppColors.brandBlue, width: 1.5),
  ),
);

class _PickTile extends StatelessWidget {
  const _PickTile({required this.icon, required this.label, required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    borderRadius: BorderRadius.circular(AppRadius.md),
    onTap: onTap,
    child: Container(
      height: 46,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.border),
      ),
      child: Row(
        children: [
          Icon(icon, size: 17, color: AppColors.brandBlue),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.inter(fontSize: 13.5, fontWeight: FontWeight.w700, color: context.textPrimary),
            ),
          ),
          Icon(Icons.expand_more_rounded, size: 18, color: context.textMuted),
        ],
      ),
    ),
  );
}

class _Chip extends StatelessWidget {
  const _Chip({required this.icon, required this.label, required this.selected, required this.onTap});
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    borderRadius: BorderRadius.circular(AppRadius.full),
    onTap: () {
      HapticFeedback.selectionClick();
      onTap();
    },
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
      decoration: BoxDecoration(
        color: selected ? AppColors.brandBlue.withValues(alpha: 0.12) : context.surface,
        borderRadius: BorderRadius.circular(AppRadius.full),
        border: Border.all(color: selected ? AppColors.brandBlue : context.border, width: selected ? 1.4 : 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 15, color: selected ? AppColors.brandBlue : context.textSecondary),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.inter(
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                color: selected ? AppColors.brandBlue : context.textPrimary,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _PlatformRow extends StatelessWidget {
  const _PlatformRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });
  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
    decoration: BoxDecoration(
      color: context.surface,
      borderRadius: BorderRadius.circular(AppRadius.md),
      border: Border.all(color: context.border),
    ),
    child: Row(
      children: [
        Icon(icon, color: onChanged == null ? context.textMuted : AppColors.brandBlue, size: 22),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: GoogleFonts.inter(fontSize: 13.5, fontWeight: FontWeight.w800, color: context.textPrimary),
              ),
              const SizedBox(height: 2),
              Text(subtitle, style: GoogleFonts.inter(fontSize: 11.5, color: context.textSecondary)),
            ],
          ),
        ),
        Switch.adaptive(value: value, activeTrackColor: AppColors.brandBlue, onChanged: onChanged),
      ],
    ),
  );
}
