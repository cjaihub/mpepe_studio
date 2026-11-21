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
      ScanPartKind.exterior => 'Walk slowly all the way around. Keep the item in the middle of the screen.',
      ScanPartKind.interior => 'Sit or stand in the middle. Turn slowly in a full circle, then look up and down.',
      ScanPartKind.detail => 'Move close and circle slowly around just this part.',
    };

/// "What are you filming?" — Outside / Inside / Detail, plus an optional name.
class ScanPartPicker extends StatefulWidget {
  const ScanPartPicker({super.key, required this.productName, required this.onNext, this.initial});

  final String productName;
  final ScanPartKind? initial;
  final void Function(ScanPartKind kind, String label) onNext;

  @override
  State<ScanPartPicker> createState() => _ScanPartPickerState();
}

class _ScanPartPickerState extends State<ScanPartPicker> {
  late ScanPartKind _kind = widget.initial ?? ScanPartKind.exterior;
  late final _label = TextEditingController(text: defaultPartLabel(_kind));

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  void _pick(ScanPartKind k) {
    final wasDefault = _label.text.trim().isEmpty || _label.text == defaultPartLabel(_kind);
    setState(() => _kind = k);
    if (wasDefault) _label.text = defaultPartLabel(k);
  }

  String get _cleanLabel {
    final t = _label.text.trim();
    return t.isEmpty ? defaultPartLabel(_kind) : t;
  }

  bool get _ready => _cleanLabel.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
      children: [
        Text('What are you filming?', style: AppTypography.title3(context.textPrimary)),
        const SizedBox(height: 4),
        Text(widget.productName, style: AppTypography.caption(context.textSecondary), maxLines: 1, overflow: TextOverflow.ellipsis),
        const SizedBox(height: 16),
        _option(ScanPartKind.exterior, Icons.threesixty_rounded, 'Outside', 'Walk around the item'),
        _option(ScanPartKind.interior, Icons.weekend_outlined, 'Inside', 'For car interiors and rooms'),
        _option(ScanPartKind.detail, Icons.center_focus_strong_outlined, 'Detail', 'A close part, like an engine bay'),
        const SizedBox(height: 12),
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
        const SizedBox(height: 8),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.info_outline, size: 16, color: context.textSecondary),
          const SizedBox(width: 8),
          Expanded(child: Text(partHowTo(_kind), style: AppTypography.caption(context.textSecondary))),
        ]),
        const SizedBox(height: 20),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.brandBlue,
            foregroundColor: AppColors.brandWhite,
            minimumSize: const Size.fromHeight(48),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
          ),
          onPressed: _ready ? () => widget.onNext(_kind, _cleanLabel) : null,
          child: const Text('Open camera'),
        ),
      ],
    );
  }

  Widget _option(ScanPartKind k, IconData icon, String title, String sub) {
    final on = _kind == k;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: on ? AppColors.brandBlue.withValues(alpha: 0.08) : context.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
          side: BorderSide(color: on ? AppColors.brandBlue : context.border, width: on ? 1.5 : 1),
        ),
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
                  Text(title, style: AppTypography.bodyMedium(context.textPrimary)),
                  Text(sub, style: AppTypography.caption(context.textSecondary)),
                ]),
              ),
              if (on) const Icon(Icons.check_circle_rounded, color: AppColors.brandBlue, size: 20),
            ]),
          ),
        ),
      ),
    );
  }
}
