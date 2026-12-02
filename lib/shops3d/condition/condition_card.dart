import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../shared/theme/app_theme.dart';
import '../models/scan_models.dart';
import 'condition_draft.dart';
import 'condition_repository.dart';
import 'defect_sheet.dart';
import 'pin_placement_screen.dart';

/// Seller's optional condition card inside the product editor: grade, notes, the AI check
/// and the list of marks. Edits stay in [draft] until the product is saved.
class ConditionCard extends StatefulWidget {
  const ConditionCard({
    super.key,
    required this.productId,
    required this.saved,
    required this.photoUrls,
    required this.draft,
    required this.onChanged,
    required this.repo,
    this.glbUrl,
    this.iosUrl,
  });

  final String productId;

  /// The AI check needs the product to exist on the server.
  final bool saved;
  final List<String> photoUrls;
  final ConditionDraft draft;
  final ValueChanged<ConditionDraft> onChanged;
  final ConditionRepository repo;

  /// Model to pin marks on (part `main`); null hides pinning.
  final String? glbUrl;
  final String? iosUrl;

  @override
  State<ConditionCard> createState() => _ConditionCardState();
}

class _ConditionCardState extends State<ConditionCard> {
  late final _notes = TextEditingController(text: widget.draft.notes);
  bool _checking = false;
  ConditionSuggestion? _suggestion;
  final Set<String> _busy = {};

  /// AI finds keep their box until confirmed, so the close-up can be cut from the photo.
  final Map<String, AiDefectFind> _finds = {};

  ConditionDraft get _draft => widget.draft;

  @override
  void didUpdateWidget(ConditionCard old) {
    super.didUpdateWidget(old);
    if (widget.draft.notes != _notes.text) _notes.text = widget.draft.notes;
  }

  @override
  void dispose() {
    _notes.dispose();
    super.dispose();
  }

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  void _emit(ConditionDraft d) => widget.onChanged(d);

  Future<void> _check() async {
    if (_checking) return;
    setState(() {
      _checking = true;
      _suggestion = null;
    });
    try {
      final s = await widget.repo.checkWithAi(widget.productId, widget.photoUrls, notes: _notes.text);
      if (!mounted) return;
      if (s == null) return _toast("AI couldn't judge these photos. Try clearer ones.");
      setState(() => _suggestion = s);
    } catch (_) {
      if (mounted) _toast("Couldn't check right now. Try again in a moment.");
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  void _acceptSuggestion() {
    final s = _suggestion;
    if (s == null) return;
    HapticFeedback.lightImpact();
    for (final f in s.defects) {
      _finds[f.defect.id] = f;
    }
    setState(() => _suggestion = null);
    _emit(_draft.acceptSuggestion(s));
  }

  Future<void> _confirm(ProductDefect d) async {
    if (_busy.contains(d.id)) return;
    final find = _finds[d.id];
    var photo = d.photoUrl;
    if (find != null) {
      setState(() => _busy.add(d.id));
      photo = await widget.repo.cropAndUpload(widget.productId, d.photoUrl, find.box);
      if (!mounted) return;
      setState(() => _busy.remove(d.id));
    }
    HapticFeedback.selectionClick();
    _finds.remove(d.id);
    // Read the latest draft: the seller may have changed other rows while the crop uploaded.
    final current = _draft.defects.where((x) => x.id == d.id).firstOrNull;
    if (current == null) return;
    _emit(_draft.upsert(_withPhoto(current, photo).copyWith(confirmed: true)));
  }

  static ProductDefect _withPhoto(ProductDefect d, String url) => ProductDefect(
        id: d.id,
        kind: d.kind,
        label: d.label,
        note: d.note,
        photoUrl: url,
        partId: d.partId,
        position: d.position,
        normal: d.normal,
        source: d.source,
        confirmed: d.confirmed,
      );

  Future<void> _edit([ProductDefect? d]) async {
    if (d == null && !_draft.canAddDefect) return _toast('Up to ${ConditionDraft.maxDefects} marks per product.');
    final out = await DefectSheet.show(
      context,
      initial: d,
      uploadPhoto: (f) => widget.repo.uploadDefectPhoto(widget.productId, f),
    );
    if (out == null || !mounted) return;
    if (d != null && out.photoUrl != d.photoUrl) _finds.remove(d.id); // seller's own photo replaces the AI crop
    _emit(_draft.upsert(out));
  }

  Future<void> _pin(ProductDefect d) async {
    final glb = widget.glbUrl;
    if (glb == null) return;
    final spot = await PinPlacementScreen.open(
      context,
      glbUrl: glb,
      iosUrl: widget.iosUrl,
      defect: d,
      otherPins: [for (final x in _draft.defects) if (x.partId == d.partId) x],
    );
    if (spot == null || !mounted) return;
    _emit(_draft.pin(d.id, position: spot.position, normal: spot.normal));
  }

  void _remove(ProductDefect d) {
    _finds.remove(d.id);
    _emit(_draft.remove(d.id));
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _grades(),
        if (_draft.aiChecked && _draft.grade != null) ...[
          const SizedBox(height: 6),
          Row(children: [
            const Icon(Icons.auto_awesome_rounded, size: 13, color: AppColors.brandBlue),
            const SizedBox(width: 4),
            Text('Checked with AI', style: AppTypography.caption(context.textSecondary)),
          ]),
        ],
        const SizedBox(height: 10),
        TextField(
          key: const ValueKey('condition-notes'),
          controller: _notes,
          maxLength: ConditionDraft.maxNotes,
          minLines: 1,
          maxLines: 4,
          textCapitalization: TextCapitalization.sentences,
          onChanged: (v) => _emit(_draft.copyWith(notes: v)),
          decoration: InputDecoration(
            labelText: 'Condition notes (optional)',
            hintText: 'e.g. Battery holds a full day. Small mark on the back.',
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(AppRadius.sm),
              borderSide: BorderSide(color: context.border),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(AppRadius.sm),
              borderSide: const BorderSide(color: AppColors.brandBlue),
            ),
          ),
        ),
        _aiButton(),
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          alignment: Alignment.topCenter,
          child: _suggestion == null ? const SizedBox(width: double.infinity) : _suggestionPanel(_suggestion!),
        ),
        const SizedBox(height: 12),
        _defectHeader(),
        for (final (i, d) in _draft.defects.indexed) _defectRow(i, d),
      ],
    );
  }

  Widget _grades() => Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final g in ConditionGrade.values)
            ChoiceChip(
              key: ValueKey('grade-${g.wire}'),
              label: Text(g.label),
              selected: _draft.grade == g,
              showCheckmark: false,
              selectedColor: AppColors.brandBlue,
              labelStyle: AppTypography.small(_draft.grade == g ? Colors.white : context.textPrimary),
              side: BorderSide(color: _draft.grade == g ? AppColors.brandBlue : context.border),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
              visualDensity: VisualDensity.compact,
              // Tapping the chosen grade again clears it (condition is optional).
              onSelected: (_) {
                HapticFeedback.selectionClick();
                _emit(_draft.withGrade(_draft.grade == g ? null : g));
              },
            ),
        ],
      );

  Widget _aiButton() {
    final hasPhotos = widget.photoUrls.isNotEmpty;
    final enabled = widget.saved && hasPhotos && !_checking;
    final hint = !hasPhotos
        ? 'Add photos to check the condition with AI.'
        : !widget.saved
            ? 'Save the product once to check its condition with AI.'
            : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        OutlinedButton.icon(
          key: const ValueKey('condition-ai'),
          style: OutlinedButton.styleFrom(
            foregroundColor: AppColors.brandBlue,
            side: BorderSide(color: context.border),
            minimumSize: const Size(double.infinity, 40),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
          ),
          onPressed: enabled ? _check : null,
          icon: _checking
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.brandBlue))
              : const Icon(Icons.auto_awesome_rounded, size: 18),
          label: Text(_checking ? 'Looking at your photos…' : 'Check condition with AI'),
        ),
        if (hint != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(hint, style: AppTypography.caption(context.textMuted)),
          ),
      ],
    );
  }

  Widget _suggestionPanel(ConditionSuggestion s) {
    final marks = s.defects.length;
    return Container(
      key: const ValueKey('condition-suggestion'),
      width: double.infinity,
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
      decoration: BoxDecoration(
        color: AppColors.brandBlue.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: AppColors.brandBlue.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'AI suggests: ${s.grade.label}'
            '${marks == 0 ? ' · no marks found' : ' · $marks ${marks == 1 ? 'mark' : 'marks'} found'}',
            style: AppTypography.callout(context.textPrimary),
          ),
          if (s.notes.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(s.notes, style: AppTypography.small(context.textSecondary)),
          ],
          const SizedBox(height: 4),
          Text('You check each mark before buyers see it.', style: AppTypography.caption(context.textMuted)),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => setState(() => _suggestion = null),
                child: Text('Not now', style: TextStyle(color: context.textSecondary)),
              ),
              TextButton(key: const ValueKey('condition-accept'), onPressed: _acceptSuggestion, child: const Text('Use this')),
            ],
          ),
        ],
      ),
    );
  }

  Widget _defectHeader() {
    final n = _draft.unconfirmedCount;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Marks & details', style: AppTypography.callout(context.textPrimary)),
              Text(
                n > 0
                    ? '$n to check — buyers only see the ones you confirm'
                    : 'Scratches, dents, wear. Each has a real photo.',
                style: AppTypography.caption(n > 0 ? AppColors.brandPink : context.textSecondary),
              ),
            ],
          ),
        ),
        TextButton.icon(
          key: const ValueKey('defect-add'),
          onPressed: _draft.canAddDefect ? () => _edit() : null,
          icon: const Icon(Icons.add_rounded, size: 18),
          label: const Text('Add'),
        ),
      ],
    );
  }

  Widget _defectRow(int index, ProductDefect d) {
    final busy = _busy.contains(d.id);
    return Container(
      key: ValueKey('defect-${d.id}'),
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: d.confirmed ? context.border : AppColors.brandPink.withValues(alpha: 0.5)),
      ),
      child: Row(
        children: [
          InkWell(
            onTap: () => _edit(d),
            borderRadius: BorderRadius.circular(AppRadius.sm),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.sm),
              child: SizedBox(
                width: 52,
                height: 52,
                child: d.photoUrl.startsWith('https://')
                    ? Image.network(d.photoUrl, fit: BoxFit.cover, cacheWidth: 160,
                        errorBuilder: (_, _, _) => ColoredBox(color: context.surfaceMid))
                    : ColoredBox(color: context.surfaceMid, child: Icon(Icons.image_outlined, color: context.textMuted)),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: InkWell(
              onTap: () => _edit(d),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${index + 1}. ${d.label}',
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: AppTypography.callout(context.textPrimary)),
                  const SizedBox(height: 2),
                  Text(
                    [
                      defectKindLabel(d.kind),
                      if (!d.confirmed) 'Found by AI — check it',
                      if (d.confirmed) d.pinned ? 'Pinned on 3D' : (widget.glbUrl == null ? 'Shown in list' : 'No pin yet'),
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.caption(d.confirmed ? context.textSecondary : AppColors.brandPink),
                  ),
                ],
              ),
            ),
          ),
          if (busy)
            const Padding(
              padding: EdgeInsets.all(10),
              child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.brandBlue)),
            )
          else if (!d.confirmed)
            IconButton(
              key: ValueKey('defect-confirm-${d.id}'),
              tooltip: 'Confirm',
              icon: const Icon(Icons.check_circle_outline_rounded, color: AppColors.brandBlue),
              onPressed: () => _confirm(d),
            ),
          PopupMenuButton<String>(
            key: ValueKey('defect-menu-${d.id}'),
            tooltip: 'More',
            icon: Icon(Icons.more_vert_rounded, color: context.textSecondary, size: 20),
            onSelected: (v) => switch (v) {
              'edit' => _edit(d),
              'pin' => _pin(d),
              'remove' => _remove(d),
              _ => null,
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'edit', child: Text('Edit')),
              if (widget.glbUrl != null)
                PopupMenuItem(value: 'pin', child: Text(d.pinned ? 'Move pin' : 'Place pin on 3D')),
              const PopupMenuItem(value: 'remove', child: Text('Remove')),
            ],
          ),
        ],
      ),
    );
  }
}
