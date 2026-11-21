import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../shared/theme/app_theme.dart';
import '../models/scan_models.dart';
import '../models/shop_models.dart';
import '../widgets/stage_style.dart';
import 'viewer_logic.dart';

/// Buyer-facing "Condition" card: grade, the seller's notes and every marked
/// defect. Collapsed it is one quiet line; open it lists the marks, and tapping
/// a row shows that spot on the model ([onShowPin]).
class ConditionCard extends StatefulWidget {
  const ConditionCard({
    super.key,
    required this.product,
    required this.style,
    this.onShowPin,
    this.initiallyOpen = false,
  });

  final ShopProduct product;
  final StageStyle style;
  final ValueChanged<DefectPin>? onShowPin;
  final bool initiallyOpen;

  /// Whether the card has anything to say for [p].
  static bool showsFor(ShopProduct p) => p.condition != null || p.publicDefects.isNotEmpty;

  @override
  State<ConditionCard> createState() => _ConditionCardState();
}

class _ConditionCardState extends State<ConditionCard> {
  late bool _open = widget.initiallyOpen;

  @override
  Widget build(BuildContext context) {
    final p = widget.product;
    final s = widget.style;
    final c = p.condition;
    final pins = numberedPins(p);
    final marks = switch (pins.length) {
      0 => c?.isUsed == true ? 'No marks shown' : null,
      1 => '1 mark shown',
      final n => '$n marks shown',
    };

    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: _open,
          child: InkWell(
            borderRadius: BorderRadius.circular(AppRadius.md),
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 9, 10, 9),
              child: Row(
                children: [
                  Icon(Icons.fact_check_outlined, size: 16, color: s.fgSecondary),
                  const SizedBox(width: 8),
                  Text('Condition', style: AppTypography.small(s.fgSecondary)),
                  const SizedBox(width: 8),
                  if (c != null) _GradePill(grade: c.grade, style: s),
                  if (marks != null) ...[
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        marks,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.caption(s.fgMuted),
                      ),
                    ),
                  ] else
                    const Spacer(),
                  if (marks != null) const Spacer(),
                  if (c?.aiChecked == true)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Tooltip(
                        message: 'Checked by AI from the photos',
                        child: Icon(Icons.auto_awesome_outlined, size: 13, color: s.fgMuted),
                      ),
                    ),
                  Icon(_open ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18, color: s.fgMuted),
                ],
              ),
            ),
          ),
        ),
        if (_open) ...[
          if ((c?.notes ?? '').trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Text(c!.notes.trim(), style: AppTypography.body(s.fgSecondary)),
            ),
          if (pins.isNotEmpty)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 200),
              child: ListView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.only(bottom: 6),
                itemCount: pins.length,
                itemBuilder: (_, i) => _PinRow(
                  pin: pins[i],
                  style: s,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    if (pins[i].onModel && widget.onShowPin != null) {
                      widget.onShowPin!(pins[i]);
                    } else {
                      showDefectSheet(context, pins[i], s);
                    }
                  },
                  onPhoto: () => showDefectSheet(context, pins[i], s),
                ),
              ),
            ),
        ],
      ],
    );

    return GlassPanel(
      style: s,
      radius: AppRadius.md,
      padding: EdgeInsets.zero,
      child: MediaQuery.of(context).disableAnimations
          ? body
          : AnimatedSize(duration: const Duration(milliseconds: 200), alignment: Alignment.topCenter, child: body),
    );
  }
}

class _GradePill extends StatelessWidget {
  const _GradePill({required this.grade, required this.style});
  final ConditionGrade grade;
  final StageStyle style;

  @override
  Widget build(BuildContext context) {
    final fresh = grade == ConditionGrade.brandNew || grade == ConditionGrade.likeNew;
    final color = fresh ? AppColors.brandBlue : style.fg;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppRadius.full),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(grade.label, style: AppTypography.caption(color).copyWith(fontWeight: FontWeight.w700)),
    );
  }
}

class _PinNumber extends StatelessWidget {
  const _PinNumber(this.n, {this.size = 20});
  final int n;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: const BoxDecoration(color: AppColors.brandPink, shape: BoxShape.circle),
    child: Text('$n', style: AppTypography.micro(AppColors.lightBackground).copyWith(fontSize: size * 0.5)),
  );
}

class _PinRow extends StatelessWidget {
  const _PinRow({required this.pin, required this.style, required this.onTap, required this.onPhoto});
  final DefectPin pin;
  final StageStyle style;
  final VoidCallback onTap;
  final VoidCallback onPhoto;

  @override
  Widget build(BuildContext context) {
    final d = pin.defect;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        child: Row(
          children: [
            _PinNumber(pin.number),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    d.label.isEmpty ? _kindLabel(d.kind) : d.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.small(style.fg),
                  ),
                  if (d.note.isNotEmpty)
                    Text(
                      d.note,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.caption(style.fgMuted),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Semantics(
              button: true,
              label: 'Photo of mark ${pin.number}',
              child: GestureDetector(
                onTap: onPhoto,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  child: SizedBox(
                    width: 36,
                    height: 36,
                    child: StageImage(url: d.photoUrl, style: style, cacheWidth: 120),
                  ),
                ),
              ),
            ),
            if (pin.onModel) ...[
              const SizedBox(width: 6),
              Icon(Icons.my_location_rounded, size: 15, color: style.fgMuted),
            ],
          ],
        ),
      ),
    );
  }
}

String _kindLabel(DefectKind k) => switch (k) {
  DefectKind.scratch => 'Scratch',
  DefectKind.dent => 'Dent',
  DefectKind.stain => 'Stain',
  DefectKind.tear => 'Tear',
  DefectKind.crack => 'Crack',
  DefectKind.missingPart => 'Missing part',
  DefectKind.wear => 'Wear',
  DefectKind.other => 'Mark',
};

/// Bottom sheet with the real photo of a mark, its label and note.
Future<void> showDefectSheet(BuildContext context, DefectPin pin, StageStyle style) {
  final d = pin.defect;
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: context.surface,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.lg))),
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(color: ctx.border, borderRadius: BorderRadius.circular(AppRadius.full)),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                _PinNumber(pin.number, size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    d.label.isEmpty ? _kindLabel(d.kind) : d.label,
                    style: AppTypography.sectionTitle(ctx.textPrimary),
                  ),
                ),
                Text(_kindLabel(d.kind), style: AppTypography.caption(ctx.textMuted)),
              ],
            ),
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.md),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.5),
                child: AspectRatio(
                  aspectRatio: 4 / 3,
                  child: InteractiveViewer(
                    maxScale: 4,
                    child: StageImage(url: d.photoUrl, style: style, fit: BoxFit.contain, cacheWidth: 1400),
                  ),
                ),
              ),
            ),
            if (d.note.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(d.note, style: AppTypography.body(ctx.textSecondary)),
            ],
            const SizedBox(height: 8),
            Text(
              d.source == 'ai'
                  ? 'Found in the scan, confirmed by the seller · real photo'
                  : 'Added by the seller · real photo',
              style: AppTypography.caption(ctx.textMuted),
            ),
          ],
        ),
      ),
    ),
  );
}
