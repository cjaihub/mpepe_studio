import 'package:flutter/material.dart';

import '../../../shared/theme/app_theme.dart';
import '../../models/scan_models.dart';

/// Default label for each part kind (what buyers see on the part switcher).
String defaultPartLabel(ScanPartKind k) => switch (k) {
      ScanPartKind.exterior => 'Outside',
      ScanPartKind.interior => 'Inside',
      ScanPartKind.detail => '',
    };

/// How to film each part, in a sentence.
String partHowTo(ScanPartKind k) => switch (k) {
      ScanPartKind.exterior => 'Walk around the item. The guide shows where to go next and stops when it has every angle.',
      ScanPartKind.interior => 'Stand in the middle and turn slowly. The guide tells you when to look up and down.',
      ScanPartKind.detail => 'Move close and circle slowly around just this part.',
    };

/// Where the pictures come from.
enum ScanSource { live, video, photos }

/// What the AI worked out about the item before filming.
@immutable
class ScanAiSummary {
  const ScanAiSummary({this.loading = false, this.title, this.category, this.suggested = const []});
  final bool loading;
  final String? title;
  final String? category;

  /// Parts to film, in order.
  final List<ScanPartKind> suggested;
}

/// "What are you filming?" — AI suggestion, Outside / Inside / Detail, a name, and how
/// to capture (film live, a video, or photos).
class ScanPartPicker extends StatefulWidget {
  const ScanPartPicker({
    super.key,
    required this.productName,
    required this.onNext,
    required this.ai,
    this.initial,
    this.done = const [],
    this.isNew,
    this.onCondition,
  });

  final String productName;
  final ScanPartKind? initial;
  final ScanAiSummary ai;

  /// Parts already sent in this session (shown ticked).
  final List<ScanPartKind> done;
  final void Function(ScanPartKind kind, String label, ScanSource source) onNext;

  /// true = brand new, false = second-hand, null = not said yet.
  final bool? isNew;
  final ValueChanged<bool>? onCondition;

  @override
  State<ScanPartPicker> createState() => _ScanPartPickerState();
}

class _ScanPartPickerState extends State<ScanPartPicker> {
  late ScanPartKind _kind = widget.initial ?? ScanPartKind.exterior;
  late final _label = TextEditingController(text: defaultPartLabel(_kind));
  bool _touched = false;

  @override
  void didUpdateWidget(ScanPartPicker old) {
    super.didUpdateWidget(old);
    // The AI answered after the screen opened: follow its first suggestion unless the
    // seller already chose.
    if (!_touched && widget.initial == null && widget.ai.suggested.isNotEmpty && old.ai.suggested != widget.ai.suggested) {
      final next = widget.ai.suggested.firstWhere((k) => !widget.done.contains(k), orElse: () => widget.ai.suggested.first);
      _pick(next, byUser: false);
    }
  }

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  void _pick(ScanPartKind k, {bool byUser = true}) {
    if (byUser) _touched = true;
    final wasDefault = _label.text.trim().isEmpty || _label.text == defaultPartLabel(_kind);
    setState(() => _kind = k);
    if (wasDefault) _label.text = defaultPartLabel(k);
  }

  String get _cleanLabel {
    final t = _label.text.trim();
    return t.isEmpty ? defaultPartLabel(_kind) : t;
  }

  bool get _ready => _cleanLabel.isNotEmpty;

  void _go(ScanSource s) {
    if (_ready) widget.onNext(_kind, _cleanLabel, s);
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
      children: [
        _AiCard(ai: widget.ai, productName: widget.productName),
        const SizedBox(height: 16),
        Text('Is it brand new or second-hand?', style: AppTypography.sectionTitle(context.textPrimary)),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: _conditionChip(true, Icons.new_releases_outlined, 'Brand new')),
          const SizedBox(width: 10),
          Expanded(child: _conditionChip(false, Icons.recycling_rounded, 'Second-hand')),
        ]),
        if (widget.isNew == false)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('We will also ask for close-ups of any marks, so buyers see the real condition.',
                style: AppTypography.caption(context.textSecondary)),
          ),
        const SizedBox(height: 18),
        Text('What are you filming?', style: AppTypography.sectionTitle(context.textPrimary)),
        const SizedBox(height: 10),
        _option(ScanPartKind.exterior, Icons.threesixty_rounded, 'Outside', 'Walk around the item'),
        _option(ScanPartKind.interior, Icons.weekend_outlined, 'Inside', 'For car interiors and rooms'),
        _option(ScanPartKind.detail, Icons.center_focus_strong_outlined, 'Detail', 'A close part, like an engine bay'),
        const SizedBox(height: 8),
        TextField(
          controller: _label,
          maxLength: 40,
          textCapitalization: TextCapitalization.sentences,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: 'Name for buyers',
            hintText: _kind == ScanPartKind.detail ? 'e.g. Engine bay' : defaultPartLabel(_kind),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
          ),
        ),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 200),
          child: Row(key: ValueKey(_kind), crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(Icons.info_outline, size: 16, color: context.textSecondary),
            const SizedBox(width: 8),
            Expanded(child: Text(partHowTo(_kind), style: AppTypography.caption(context.textSecondary))),
          ]),
        ),
        const SizedBox(height: 20),
        FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.brandBlue,
            foregroundColor: AppColors.brandWhite,
            minimumSize: const Size.fromHeight(50),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
          ),
          onPressed: _ready ? () => _go(ScanSource.live) : null,
          icon: const Icon(Icons.videocam_rounded),
          label: const Text('Film live with the guide'),
        ),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: _secondary(Icons.video_library_outlined, 'Use a video', () => _go(ScanSource.video))),
          const SizedBox(width: 10),
          Expanded(child: _secondary(Icons.photo_library_outlined, 'Use photos', () => _go(ScanSource.photos))),
        ]),
      ],
    );
  }

  Widget _conditionChip(bool value, IconData icon, String text) {
    final on = widget.isNew == value;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      decoration: BoxDecoration(
        color: on ? AppColors.brandBlue : context.surface,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: on ? AppColors.brandBlue : context.border),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.md),
          onTap: () => widget.onCondition?.call(value),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(icon, size: 18, color: on ? AppColors.brandWhite : context.textSecondary),
              const SizedBox(width: 8),
              Text(text, style: AppTypography.bodyMedium(on ? AppColors.brandWhite : context.textPrimary)),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _secondary(IconData icon, String text, VoidCallback onTap) => OutlinedButton.icon(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.brandBlue,
          side: BorderSide(color: context.border),
          minimumSize: const Size.fromHeight(46),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
        ),
        onPressed: _ready ? onTap : null,
        icon: Icon(icon, size: 18),
        label: Text(text),
      );

  Widget _option(ScanPartKind k, IconData icon, String title, String sub) {
    final on = _kind == k;
    final suggested = widget.ai.suggested.contains(k);
    final done = widget.done.contains(k);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        decoration: BoxDecoration(
          color: on ? AppColors.brandBlue.withValues(alpha: 0.08) : context.surface,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: on ? AppColors.brandBlue : context.border, width: on ? 1.5 : 1),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(AppRadius.md),
            onTap: () => _pick(k),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(children: [
                Icon(icon, color: on ? AppColors.brandBlue : context.textSecondary),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Text(title, style: AppTypography.bodyMedium(context.textPrimary)),
                      if (done) ...[
                        const SizedBox(width: 8),
                        _badge('Sent', AppColors.brandBlue),
                      ] else if (suggested) ...[
                        const SizedBox(width: 8),
                        _badge('Suggested', AppColors.brandPink),
                      ],
                    ]),
                    Text(sub, style: AppTypography.caption(context.textSecondary)),
                  ]),
                ),
                if (on) const Icon(Icons.check_circle_rounded, color: AppColors.brandBlue, size: 20),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _badge(String text, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(AppRadius.full),
        ),
        child: Text(text, style: AppTypography.micro(color)),
      );
}

class _AiCard extends StatelessWidget {
  const _AiCard({required this.ai, required this.productName});
  final ScanAiSummary ai;
  final String productName;

  @override
  Widget build(BuildContext context) {
    final title = ai.title ?? productName;
    final parts = ai.suggested.map((k) => switch (k) {
          ScanPartKind.exterior => 'outside',
          ScanPartKind.interior => 'inside',
          ScanPartKind.detail => 'details',
        });
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [AppColors.brandBlue.withValues(alpha: 0.10), AppColors.brandPink.withValues(alpha: 0.06)],
        ),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: AppColors.brandBlue.withValues(alpha: 0.25)),
      ),
      child: Row(children: [
        Container(
          width: 40,
          height: 40,
          decoration: const BoxDecoration(color: AppColors.brandBlue, shape: BoxShape.circle),
          child: ai.loading
              ? const Padding(
                  padding: EdgeInsets.all(11),
                  child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.brandWhite),
                )
              : const Icon(Icons.auto_awesome, color: AppColors.brandWhite, size: 20),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 300),
            child: Column(
              key: ValueKey('${ai.loading}$title'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(ai.loading ? 'Oneova AI is looking at your item…' : title,
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: AppTypography.bodyMedium(context.textPrimary)),
                const SizedBox(height: 2),
                Text(
                  ai.loading
                      ? 'It will suggest what to film'
                      : [
                          if (ai.category != null && ai.category!.isNotEmpty) ai.category!,
                          if (parts.isNotEmpty) 'Film the ${parts.join(' and ')}',
                        ].join(' · '),
                  maxLines: 2,
                  style: AppTypography.caption(context.textSecondary),
                ),
              ],
            ),
          ),
        ),
      ]),
    );
  }
}
