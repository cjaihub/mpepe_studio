import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../shared/theme/app_theme.dart';
import '../widgets/settings_kit.dart';
import 'profile_options.dart';

/// Saves profile choices to both places the app reads: `user_settings` (via
/// [settingsWrite], with undo + the save pill) and the public `users/{uid}` doc.
void _saveProfileFields(WidgetRef ref, Map<String, dynamic> profile, Map<String, dynamic> fields, String label) {
  var current = profile;
  for (final e in fields.entries) {
    settingsWrite(ref, category: 'profile', current: current, key: e.key, value: e.value, label: label);
    current = {...current, e.key: e.value};
  }
  final uid = FirebaseAuth.instance.currentUser?.uid;
  if (uid != null) {
    FirebaseFirestore.instance.collection('users').doc(uid).set(
      {...fields, 'updatedAt': FieldValue.serverTimestamp()},
      SetOptions(merge: true),
    );
  }
}

/// One search hit: a category, or a niche inside a category.
class _Hit {
  const _Hit(this.category, [this.niche]);
  final ProfileCategory category;
  final String? niche;
}

/// Search across categories and niches. Best matches first (starts-with before contains).
List<_Hit> _search(ProfileOptions o, String query, {String? preferCategoryId, bool nichesOnly = false, int limit = 8}) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return const [];
  final starts = <_Hit>[];
  final contains = <_Hit>[];
  final cats = [...o.categories]..sort((a, b) => (a.id == preferCategoryId ? 0 : 1).compareTo(b.id == preferCategoryId ? 0 : 1));
  for (final c in cats) {
    if (!nichesOnly) {
      final l = c.label.toLowerCase();
      if (l.startsWith(q)) {
        starts.add(_Hit(c));
      } else if (l.contains(q)) {
        contains.add(_Hit(c));
      }
    }
    for (final n in c.niches) {
      final l = n.toLowerCase();
      if (l.startsWith(q)) {
        starts.add(_Hit(c, n));
      } else if (l.contains(q)) {
        contains.add(_Hit(c, n));
      }
    }
  }
  return [...starts, ...contains].take(limit).toList();
}

/// "Category & niche", search-first: nothing is listed until you type, except a
/// few quick suggestions. Lists come from the server ([profileOptionsProvider]);
/// every pick saves straight away.
class CategoryNicheSection extends ConsumerWidget {
  const CategoryNicheSection({super.key, required this.profile, required this.savedCategory, required this.savedNiches});

  final Map<String, dynamic> profile;
  final String savedCategory;
  final List<String> savedNiches;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final options = ref.watch(profileOptionsProvider).value ?? ProfileOptions.builtIn;
    final category = options.categoryFor(savedCategory);
    final customCategory = category == null && savedCategory.trim().isNotEmpty;
    final hasCategory = category != null || customCategory;

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('Helps the right people find you in Discover and For You.', style: AppTypography.caption(context.textSecondary)),
      const SizedBox(height: 12),
      _CategoryField(
        icon: category?.iconData ?? (customCategory ? Icons.edit_rounded : Icons.search_rounded),
        label: category?.label ?? (customCategory ? savedCategory : null),
        onTap: () => _CategorySearchSheet.show(context, ref, profile: profile, options: options, currentId: category?.id, niches: savedNiches),
      ),
      if (hasCategory) ...[
        const SizedBox(height: 16),
        _NicheSearch(profile: profile, options: options, category: category, saved: savedNiches),
      ],
    ]);
  }
}

class _CategoryField extends StatelessWidget {
  const _CategoryField({required this.icon, required this.label, required this.onTap});
  final IconData icon;
  final String? label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final empty = label == null;
    return Material(
      color: empty ? context.surfaceMid : AppColors.brandBlue.withValues(alpha: context.isDark ? 0.18 : 0.07),
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.md),
        onTap: () {
          HapticFeedback.lightImpact();
          onTap();
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: empty ? context.border : AppColors.brandBlue.withValues(alpha: 0.5)),
          ),
          child: Row(children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(color: empty ? context.surface : AppColors.brandBlue, borderRadius: BorderRadius.circular(AppRadius.sm)),
              child: Icon(icon, color: empty ? AppColors.brandBlue : Colors.white, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Main category', style: AppTypography.caption(context.textSecondary)),
                const SizedBox(height: 2),
                Text(label ?? 'Search a category, e.g. music, fashion',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: empty ? AppTypography.callout(context.textMuted) : AppTypography.sectionTitle(context.textPrimary)),
              ]),
            ),
            Icon(empty ? Icons.search_rounded : Icons.edit_rounded, size: 18, color: AppColors.brandBlue),
          ]),
        ),
      ),
    );
  }
}

/// Selected niches as chips + a search box; suggestions appear only while typing.
class _NicheSearch extends ConsumerStatefulWidget {
  const _NicheSearch({required this.profile, required this.options, required this.category, required this.saved});
  final Map<String, dynamic> profile;
  final ProfileOptions options;
  final ProfileCategory? category;
  final List<String> saved;

  @override
  ConsumerState<_NicheSearch> createState() => _NicheSearchState();
}

class _NicheSearchState extends ConsumerState<_NicheSearch> {
  final _ctrl = TextEditingController();
  final _focus = FocusNode();
  String _q = '';

  @override
  void dispose() {
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  bool get _full => widget.saved.length >= widget.options.maxNiches;

  void _save(List<String> next) => _saveProfileFields(ref, widget.profile, {'niches': next}, 'Niches');

  void _add(String niche) {
    final n = niche.trim();
    if (n.isEmpty) return;
    if (widget.saved.any((s) => s.toLowerCase() == n.toLowerCase())) {
      _clear();
      return;
    }
    if (_full) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('You can pick up to ${widget.options.maxNiches}. Remove one first.')));
      return;
    }
    HapticFeedback.selectionClick();
    _save([...widget.saved, n]);
    _clear();
  }

  void _clear() {
    _ctrl.clear();
    setState(() => _q = '');
  }

  @override
  Widget build(BuildContext context) {
    final o = widget.options;
    final hits = _search(o, _q, preferCategoryId: widget.category?.id, nichesOnly: true, limit: 6)
        .where((h) => !widget.saved.contains(h.niche))
        .toList();
    final exact = hits.any((h) => h.niche!.toLowerCase() == _q.trim().toLowerCase());
    final quick = (widget.category?.niches ?? const <String>[]).where((n) => !widget.saved.contains(n)).take(3).toList();

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(child: Text('Your niches', style: AppTypography.callout(context.textPrimary).copyWith(fontWeight: FontWeight.w700))),
        _Counter(count: widget.saved.length, max: o.maxNiches),
      ]),
      if (widget.saved.isNotEmpty) ...[
        const SizedBox(height: 8),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final n in widget.saved)
            InputChip(
              label: Text(n),
              onDeleted: () {
                HapticFeedback.selectionClick();
                _save([...widget.saved]..remove(n));
              },
              deleteIcon: const Icon(Icons.close_rounded, size: 15, color: Colors.white),
              backgroundColor: AppColors.brandBlue,
              labelStyle: AppTypography.caption(Colors.white).copyWith(fontWeight: FontWeight.w600),
              side: BorderSide.none,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.full)),
            ),
        ]),
      ],
      if (!_full) ...[
        const SizedBox(height: 10),
        TextField(
          controller: _ctrl,
          focusNode: _focus,
          textInputAction: TextInputAction.done,
          onChanged: (v) => setState(() => _q = v),
          onSubmitted: (v) => o.allowCustom ? _add(v) : null,
          decoration: InputDecoration(
            hintText: 'Search a niche, e.g. amapiano, skincare',
            prefixIcon: const Icon(Icons.search_rounded, color: AppColors.brandBlue, size: 20),
            suffixIcon: _q.isEmpty ? null : IconButton(icon: const Icon(Icons.close_rounded, size: 18), onPressed: _clear),
            isDense: true,
            filled: true,
            fillColor: context.surfaceMid,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.md), borderSide: BorderSide(color: context.border)),
            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.md), borderSide: BorderSide(color: context.border)),
            focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.md), borderSide: const BorderSide(color: AppColors.brandBlue, width: 1.5)),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: _q.trim().isEmpty
              ? (quick.isEmpty
                  ? const SizedBox(width: double.infinity)
                  : Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                        Text('Try:', style: AppTypography.caption(context.textMuted)),
                        for (final n in quick)
                          ActionChip(
                            label: Text(n),
                            visualDensity: VisualDensity.compact,
                            labelStyle: AppTypography.caption(AppColors.brandBlue).copyWith(fontWeight: FontWeight.w600),
                            backgroundColor: AppColors.brandBlue.withValues(alpha: 0.08),
                            side: BorderSide.none,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.full)),
                            onPressed: () => _add(n),
                          ),
                      ]),
                    ))
              : Container(
                  margin: const EdgeInsets.only(top: 6),
                  decoration: BoxDecoration(
                    color: context.surface,
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    border: Border.all(color: context.border),
                  ),
                  child: Column(children: [
                    for (final h in hits)
                      _ResultRow(
                        icon: h.category.iconData,
                        title: h.niche!,
                        subtitle: h.category.id == widget.category?.id ? null : 'in ${h.category.label}',
                        query: _q,
                        onTap: () => _add(h.niche!),
                      ),
                    if (o.allowCustom && !exact)
                      _ResultRow(
                        icon: Icons.add_rounded,
                        title: 'Add "${_q.trim()}"',
                        subtitle: 'Your own niche',
                        accent: true,
                        onTap: () => _add(_q),
                      ),
                    if (hits.isEmpty && !o.allowCustom)
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text('No niche matches that.', style: AppTypography.caption(context.textSecondary)),
                      ),
                  ]),
                ),
        ),
      ],
    ]);
  }
}

class _Counter extends StatelessWidget {
  const _Counter({required this.count, required this.max});
  final int count;
  final int max;

  @override
  Widget build(BuildContext context) {
    final done = count >= max;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: done ? AppColors.brandPink : context.surfaceMid, borderRadius: BorderRadius.circular(AppRadius.full)),
      child: Text('$count of $max', style: AppTypography.caption(done ? Colors.white : context.textSecondary).copyWith(fontWeight: FontWeight.w700)),
    );
  }
}

/// A search result row with the matched part in bold.
class _ResultRow extends StatelessWidget {
  const _ResultRow({required this.icon, required this.title, required this.onTap, this.subtitle, this.query = '', this.accent = false, this.selected = false});
  final IconData icon;
  final String title;
  final String? subtitle;
  final String query;
  final bool accent;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = accent ? AppColors.brandPink : AppColors.brandBlue;
    final base = AppTypography.callout(accent ? AppColors.brandPink : context.textPrimary);
    final q = query.trim().toLowerCase();
    final i = q.isEmpty ? -1 : title.toLowerCase().indexOf(q);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(children: [
          Icon(icon, size: 20, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text.rich(
                i < 0
                    ? TextSpan(text: title, style: base.copyWith(fontWeight: accent ? FontWeight.w700 : FontWeight.w500))
                    : TextSpan(style: base, children: [
                        TextSpan(text: title.substring(0, i)),
                        TextSpan(text: title.substring(i, i + q.length), style: const TextStyle(fontWeight: FontWeight.w800)),
                        TextSpan(text: title.substring(i + q.length)),
                      ]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (subtitle != null) Text(subtitle!, style: AppTypography.caption(context.textMuted)),
            ]),
          ),
          if (selected) const Icon(Icons.check_circle_rounded, color: AppColors.brandBlue, size: 18),
        ]),
      ),
    );
  }
}

/// Search sheet for the main category. Empty search shows only a few suggestions;
/// typing searches categories and niches (picking a niche also adds it).
class _CategorySearchSheet extends StatefulWidget {
  const _CategorySearchSheet({required this.options, required this.currentId, required this.onPick});
  final ProfileOptions options;
  final String? currentId;
  final void Function(String label, String id, String? niche) onPick;

  static void show(BuildContext context, WidgetRef ref,
      {required Map<String, dynamic> profile, required ProfileOptions options, String? currentId, required List<String> niches}) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: context.bg,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl))),
      builder: (_) => _CategorySearchSheet(
        options: options,
        currentId: currentId,
        onPick: (label, id, niche) {
          // New category: drop the old category's suggested niches, keep your own.
          final old = options.categoryFor(currentId ?? '');
          var keep = id == currentId ? [...niches] : niches.where((n) => !(old?.niches.contains(n) ?? false)).toList();
          if (niche != null && !keep.contains(niche) && keep.length < options.maxNiches) keep = [...keep, niche];
          _saveProfileFields(ref, profile, {'category': label, 'categoryId': id, 'niches': keep}, 'Category');
        },
      ),
    );
  }

  @override
  State<_CategorySearchSheet> createState() => _CategorySearchSheetState();
}

class _CategorySearchSheetState extends State<_CategorySearchSheet> {
  String _q = '';

  void _pick(String label, String id, [String? niche]) {
    HapticFeedback.mediumImpact();
    widget.onPick(label, id, niche);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final o = widget.options;
    final q = _q.trim();
    final hits = _search(o, q, limit: 12);
    final exact = o.categories.any((c) => c.label.toLowerCase() == q.toLowerCase());
    final suggested = o.categories.take(6).toList();

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(height: 8),
          Container(width: 40, height: 4, decoration: BoxDecoration(color: context.border, borderRadius: BorderRadius.circular(2))),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: TextField(
              autofocus: true,
              onChanged: (v) => setState(() => _q = v),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Search: music, makeup, football, farming…',
                prefixIcon: const Icon(Icons.search_rounded, color: AppColors.brandBlue),
                isDense: true,
                filled: true,
                fillColor: context.surface,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.full), borderSide: BorderSide(color: context.border)),
                enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.full), borderSide: BorderSide(color: context.border)),
                focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.full), borderSide: const BorderSide(color: AppColors.brandBlue, width: 1.5)),
              ),
            ),
          ),
          Flexible(
            child: ListView(shrinkWrap: true, padding: const EdgeInsets.only(bottom: 16), children: [
              if (q.isEmpty) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                  child: Text('Popular', style: AppTypography.caption(context.textMuted).copyWith(fontWeight: FontWeight.w700)),
                ),
                for (final c in suggested)
                  _ResultRow(icon: c.iconData, title: c.label, selected: c.id == widget.currentId, onTap: () => _pick(c.label, c.id)),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Text('Type to find more. You can also search a niche, like "amapiano".',
                      style: AppTypography.caption(context.textMuted)),
                ),
              ] else ...[
                for (final h in hits)
                  _ResultRow(
                    icon: h.category.iconData,
                    title: h.niche ?? h.category.label,
                    subtitle: h.niche == null ? null : '${h.category.label} · adds this niche',
                    query: q,
                    selected: h.niche == null && h.category.id == widget.currentId,
                    onTap: () => _pick(h.category.label, h.category.id, h.niche),
                  ),
                if (o.allowCustom && !exact)
                  _ResultRow(
                    icon: Icons.add_rounded,
                    title: 'Use "$q" as my category',
                    subtitle: 'Not in the list? Add your own',
                    accent: true,
                    onTap: () => _pick(q, 'custom'),
                  ),
                if (hits.isEmpty && !o.allowCustom)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Center(child: Text('Nothing matches. Try another word.', style: AppTypography.callout(context.textSecondary))),
                  ),
              ],
            ]),
          ),
        ]),
      ),
    );
  }
}

/// Pronouns from the server list, plus your own.
class PronounPicker extends ConsumerWidget {
  const PronounPicker({super.key, required this.profile, required this.selected});
  final Map<String, dynamic> profile;
  final String selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final options = ref.watch(profileOptionsProvider).value ?? ProfileOptions.builtIn;
    final own = selected.isNotEmpty && !options.pronouns.contains(selected);

    void save(String v) {
      HapticFeedback.selectionClick();
      _saveProfileFields(ref, profile, {'pronouns': v}, 'Pronouns');
    }

    ChoiceChip chip(String label, bool on, VoidCallback tap) => ChoiceChip(
          label: Text(label),
          selected: on,
          showCheckmark: false,
          onSelected: (_) => tap(),
          selectedColor: AppColors.brandBlue,
          backgroundColor: context.surfaceMid,
          labelStyle: AppTypography.caption(on ? Colors.white : context.textPrimary).copyWith(fontWeight: FontWeight.w600),
          side: BorderSide(color: on ? AppColors.brandBlue : context.border),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.full)),
        );

    return Wrap(spacing: 8, runSpacing: 8, children: [
      for (final p in options.pronouns) chip(p, selected == p, () => save(selected == p ? '' : p)),
      if (own) chip('$selected  ✕', true, () => save('')),
      if (options.allowCustom && !own)
        ActionChip(
          avatar: const Icon(Icons.edit_rounded, size: 15, color: AppColors.brandBlue),
          label: const Text('Write your own'),
          labelStyle: AppTypography.caption(AppColors.brandBlue).copyWith(fontWeight: FontWeight.w600),
          backgroundColor: context.surfaceMid,
          side: BorderSide(color: context.border),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.full)),
          onPressed: () async {
            final t = await _askText(context, title: 'Your pronouns', hint: 'e.g. ze/zir', maxLength: 20);
            if (t != null && t.isNotEmpty) save(t);
          },
        ),
    ]);
  }
}

Future<String?> _askText(BuildContext context, {required String title, required String hint, required int maxLength}) {
  final c = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: ctx.surface,
      title: Text(title),
      content: TextField(
        controller: c,
        autofocus: true,
        maxLength: maxLength,
        decoration: InputDecoration(hintText: hint),
        onSubmitted: (v) => Navigator.of(ctx).pop(v.trim()),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: AppColors.brandBlue),
          onPressed: () => Navigator.of(ctx).pop(c.text.trim()),
          child: const Text('Add'),
        ),
      ],
    ),
  );
}
