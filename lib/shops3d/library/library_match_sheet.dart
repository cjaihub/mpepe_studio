import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../shared/theme/app_theme.dart';
import '../models/scan_models.dart';
import '../models/shop_models.dart';
import 'library_repository.dart';

/// Offers 3D models already in the Oneova 3D library for a new item: the seller picks one and
/// taps "Use this 3D model", or "Scan my own" to film it. Pops with the chosen [LibraryMatch],
/// or null for "Scan my own" / dismiss.
class LibraryMatchSheet extends StatefulWidget {
  const LibraryMatchSheet({super.key, required this.matches, this.replacesExisting = false});

  final List<LibraryMatch> matches;

  /// The product already has a 3D model; choosing a library model asks first.
  final bool replacesExisting;

  static Future<LibraryMatch?> show(BuildContext context, List<LibraryMatch> matches,
      {bool replacesExisting = false}) {
    HapticFeedback.lightImpact();
    return showModalBottomSheet<LibraryMatch>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: context.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl))),
      builder: (_) => LibraryMatchSheet(matches: matches, replacesExisting: replacesExisting),
    );
  }

  /// Hook with UI, same shape as the scan screen's lookup: finds matches and shows this sheet.
  /// Returns the match the seller chose (call [LibraryRepository.use] next), or null to film.
  static LibraryLookup lookup(BuildContext context, LibraryRepository repo) => (ShopProduct product) async {
        final matches = await repo.matchesFor(product);
        if (matches.isEmpty || !context.mounted) return null;
        return show(context, matches, replacesExisting: product.has3d);
      };

  @override
  State<LibraryMatchSheet> createState() => _LibraryMatchSheetState();
}

class _LibraryMatchSheetState extends State<LibraryMatchSheet> {
  int _selected = 0;

  Future<void> _use() async {
    final match = widget.matches[_selected];
    if (widget.replacesExisting) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          backgroundColor: c.surface,
          title: Text('Replace your 3D model?', style: AppTypography.sectionTitle(c.textPrimary)),
          content: Text('This product already has a 3D model. The library model will be shown instead.',
              style: AppTypography.body(c.textSecondary)),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            TextButton(
              onPressed: () => Navigator.pop(c, true),
              style: TextButton.styleFrom(foregroundColor: AppColors.brandBlue),
              child: const Text('Replace'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    HapticFeedback.lightImpact();
    if (mounted) Navigator.of(context).pop(match);
  }

  @override
  Widget build(BuildContext context) {
    final matches = widget.matches;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(color: context.border, borderRadius: BorderRadius.circular(AppRadius.full)),
            ),
          ),
          const SizedBox(height: 14),
          Row(children: [
            const Icon(Icons.view_in_ar_rounded, color: AppColors.brandBlue, size: 20),
            const SizedBox(width: 8),
            Expanded(child: Text('Already in the Oneova 3D library', style: AppTypography.sectionTitle(context.textPrimary))),
          ]),
          const SizedBox(height: 4),
          Text(
            'This item was scanned before. Use that 3D model for free, or film your own.',
            style: AppTypography.body(context.textSecondary),
          ),
          const SizedBox(height: 12),
          Flexible(
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: matches.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (_, i) => _MatchTile(
                match: matches[i],
                selected: i == _selected,
                onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() => _selected = i);
                },
              ),
            ),
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            height: 42,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.brandBlue,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
              ),
              onPressed: _use,
              icon: const Icon(Icons.check_rounded, size: 18),
              label: const Text('Use this 3D model'),
            ),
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
              onPressed: () => Navigator.of(context).pop(),
              icon: const Icon(Icons.threesixty_rounded, size: 18),
              label: const Text('Scan my own'),
            ),
          ),
        ],
      ),
    );
  }
}

class _MatchTile extends StatelessWidget {
  const _MatchTile({required this.match, required this.selected, required this.onTap});

  final LibraryMatch match;
  final bool selected;
  final VoidCallback onTap;

  static const _partLabels = {
    ScanPartKind.exterior: 'Outside',
    ScanPartKind.interior: 'Inside',
    ScanPartKind.detail: 'Details',
  };

  @override
  Widget build(BuildContext context) {
    final subtitle = [match.brand, match.model].whereType<String>().where((s) => s.isNotEmpty).join(' · ');
    final barcode = match.score >= 1.0;
    return Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.md),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: selected ? AppColors.brandBlue.withValues(alpha: 0.08) : context.surfaceMid,
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: selected ? AppColors.brandBlue : context.border, width: 1),
          ),
          child: Row(children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.sm),
              child: SizedBox(width: 64, height: 64, child: _Poster(url: match.posterUrl)),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(match.title.isEmpty ? '3D model' : match.title,
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: AppTypography.callout(context.textPrimary)),
                if (subtitle.isNotEmpty)
                  Text(subtitle,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: AppTypography.caption(context.textSecondary)),
                const SizedBox(height: 4),
                Wrap(spacing: 4, runSpacing: 4, children: [
                  _Pill(
                    text: barcode ? 'BARCODE MATCH' : '${(match.score * 100).round()}% MATCH',
                    color: barcode ? AppColors.brandPink : AppColors.brandBlue,
                  ),
                  for (final p in match.parts.toSet()) _Pill(text: _partLabels[p]!.toUpperCase(), color: context.textMuted),
                ]),
              ]),
            ),
            Icon(
              selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
              color: selected ? AppColors.brandBlue : context.textMuted,
              size: 20,
            ),
          ]),
        ),
      ),
    );
  }
}

class _Poster extends StatelessWidget {
  const _Poster({required this.url});
  final String url;

  @override
  Widget build(BuildContext context) {
    final placeholder = ColoredBox(
      color: context.surface,
      child: Icon(Icons.view_in_ar_rounded, color: context.textMuted, size: 26),
    );
    if (!url.startsWith('https://')) return placeholder;
    return Image.network(url, fit: BoxFit.cover, errorBuilder: (_, _, _) => placeholder);
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.text, required this.color});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(AppRadius.xs),
        ),
        child: Text(text, style: AppTypography.micro(color)),
      );
}
