import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../shared/theme/app_theme.dart';
import '../models/scan_models.dart';
import 'condition_draft.dart';

/// Bottom sheet to add a mark or edit one (kind, short label, note, close-up photo).
/// Pops with the edited [ProductDefect]; a seller's own marks need a photo.
class DefectSheet extends StatefulWidget {
  const DefectSheet({super.key, this.initial, required this.uploadPhoto});

  final ProductDefect? initial;

  /// Uploads a picked photo and returns its download URL.
  final Future<String> Function(File file) uploadPhoto;

  static Future<ProductDefect?> show(
    BuildContext context, {
    ProductDefect? initial,
    required Future<String> Function(File file) uploadPhoto,
  }) =>
      showModalBottomSheet<ProductDefect>(
        context: context,
        isScrollControlled: true,
        backgroundColor: context.surface,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl))),
        builder: (_) => DefectSheet(initial: initial, uploadPhoto: uploadPhoto),
      );

  @override
  State<DefectSheet> createState() => _DefectSheetState();
}

class _DefectSheetState extends State<DefectSheet> {
  late DefectKind _kind = widget.initial?.kind ?? DefectKind.scratch;
  late final _label = TextEditingController(text: widget.initial?.label ?? '');
  late final _note = TextEditingController(text: widget.initial?.note ?? '');
  late String _photo = widget.initial?.photoUrl ?? '';
  bool _uploading = false;

  bool get _isNew => widget.initial == null;
  bool get _canSave => !_uploading && _photo.startsWith('https://');

  @override
  void dispose() {
    _label.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _pick(ImageSource source) async {
    final x = await ImagePicker().pickImage(source: source, imageQuality: 88, maxWidth: 2000);
    if (x == null) return;
    setState(() => _uploading = true);
    try {
      final url = await widget.uploadPhoto(File(x.path));
      if (mounted) setState(() => _photo = url);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text("The photo didn't upload. Check your connection.")));
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  void _save() {
    final i = widget.initial;
    final label = _label.text.trim();
    Navigator.of(context).pop(ProductDefect(
      id: i?.id ?? newDefectId(),
      kind: _kind,
      label: label.isEmpty ? defectKindLabel(_kind) : label,
      note: _note.text.trim(),
      photoUrl: _photo,
      partId: i?.partId ?? ScanPart.mainId,
      position: i?.position,
      normal: i?.normal,
      source: i?.source ?? 'seller',
      confirmed: i?.confirmed ?? true,
    ));
  }

  InputDecoration _dec(String label, {String? hint}) => InputDecoration(
        labelText: label,
        hintText: hint,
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
      );

  @override
  Widget build(BuildContext context) {
    final unconfirmed = widget.initial != null && !widget.initial!.confirmed;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_isNew ? 'Add a mark' : 'Edit mark', style: AppTypography.sectionTitle(context.textPrimary)),
              const SizedBox(height: 2),
              Text('Buyers see this with its photo, pinned on the 3D model.',
                  style: AppTypography.caption(context.textSecondary)),
              const SizedBox(height: 12),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final k in DefectKind.values)
                    ChoiceChip(
                      label: Text(defectKindLabel(k)),
                      selected: _kind == k,
                      showCheckmark: false,
                      selectedColor: AppColors.brandBlue,
                      labelStyle: AppTypography.small(_kind == k ? Colors.white : context.textPrimary),
                      side: BorderSide(color: _kind == k ? AppColors.brandBlue : context.border),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => setState(() => _kind = k),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('defect-label'),
                controller: _label,
                maxLength: ConditionDraft.maxLabel,
                textCapitalization: TextCapitalization.sentences,
                decoration: _dec('Short label', hint: 'e.g. Scratch on left side'),
              ),
              TextField(
                controller: _note,
                maxLength: ConditionDraft.maxNote,
                minLines: 1,
                maxLines: 3,
                textCapitalization: TextCapitalization.sentences,
                decoration: _dec('Note (optional)', hint: 'Size, how visible, does it affect use?'),
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    child: Container(
                      width: 72,
                      height: 72,
                      color: context.surfaceMid,
                      child: _uploading
                          ? const Center(
                              child: SizedBox(
                                  width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.brandBlue)))
                          : _photo.startsWith('https://')
                              ? Image.network(_photo, fit: BoxFit.cover, cacheWidth: 220)
                              : Icon(Icons.photo_camera_outlined, color: context.textMuted),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Close-up photo', style: AppTypography.callout(context.textPrimary)),
                        Row(
                          children: [
                            TextButton(
                              onPressed: _uploading ? null : () => _pick(ImageSource.camera),
                              child: const Text('Camera'),
                            ),
                            TextButton(
                              onPressed: _uploading ? null : () => _pick(ImageSource.gallery),
                              child: const Text('Gallery'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                height: 42,
                child: FilledButton(
                  key: const ValueKey('defect-save'),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.brandBlue,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
                  ),
                  onPressed: _canSave ? _save : null,
                  child: Text(_canSave
                      ? (unconfirmed ? 'Save' : (_isNew ? 'Add mark' : 'Save'))
                      : 'Add a photo first'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
