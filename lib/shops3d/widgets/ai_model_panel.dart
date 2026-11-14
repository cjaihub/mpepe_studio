import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../shared/theme/app_theme.dart';
import '../data/model3d_repository.dart';
import '../models/model3d_models.dart';

/// "Make a 3D model from your photos" inside the product editor's 3D section.
///
/// Runs in the background: the seller can keep editing or leave; progress comes live from
/// Firestore and a notification arrives when the model is ready. Publishing from the
/// studio sets the product's `model3dUrl`, then [onModelChanged] lets the editor refresh.
class AiModelPanel extends ConsumerStatefulWidget {
  const AiModelPanel({
    super.key,
    required this.productId,
    required this.saved,
    required this.photoCount,
    required this.onModelChanged,
    this.allowGenerate = true,
  });

  final String productId;
  final bool saved;
  final int photoCount;
  final VoidCallback onModelChanged;

  /// False when the seller already has their own GLB: only an existing AI model is shown.
  final bool allowGenerate;

  static const minPhotos = 5;

  @override
  ConsumerState<AiModelPanel> createState() => _AiModelPanelState();
}

class _AiModelPanelState extends ConsumerState<AiModelPanel> {
  String? _jobId;
  bool _busy = false;

  Model3dRepository get _repo => ref.read(model3dRepositoryProvider);

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _run(Future<ThreeDTicket> Function() action) async {
    setState(() => _busy = true);
    try {
      final t = await action();
      if (!mounted) return;
      if (t.job != null) {
        setState(() => _jobId = t.job!.jobId);
      } else if (t.versionId != null) {
        _toast(t.reason);
      }
    } on ThreeDApiException catch (e) {
      if (mounted) _toast(e.notAvailable ? '3D from photos is not available yet.' : e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openStudio() async {
    await context.push('/shops/product/model?id=${widget.productId}');
    widget.onModelChanged();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.saved) {
      if (!widget.allowGenerate) return const SizedBox.shrink();
      return _hint(Icons.auto_awesome_outlined, 'Save the product, then make a 3D model from its photos with AI.');
    }
    final record = ref.watch(model3dRecordProvider(widget.productId)).value;
    final jobId = (record?['active_job_id'] as String?) ?? _jobId;
    final job = jobId == null ? null : ref.watch(model3dJobProvider(jobId)).value;

    if (job != null && job.isActive) {
      return _box(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(job.stageLabel, style: AppTypography.body(context.textPrimary))),
          Text('${job.progress}%', style: AppTypography.caption(context.textSecondary)),
          IconButton(
            tooltip: 'Cancel',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.close, size: 18),
            onPressed: () => _repo.cancel(job.jobId),
          ),
        ]),
        ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.sm),
          child: LinearProgressIndicator(value: job.progress / 100, minHeight: 4, color: AppColors.brandBlue),
        ),
        const SizedBox(height: 6),
        Text("You can keep working. We'll notify you when it's ready.",
            style: AppTypography.caption(context.textSecondary)),
      ]));
    }

    if (job != null && job.status == ThreeDJobStatus.failed && _jobId == job.jobId) {
      return _box(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(job.errorMessage ?? "Couldn't make the 3D model.", style: AppTypography.body(context.textPrimary)),
        for (final tip in job.tips.take(3)) Text('• $tip', style: AppTypography.caption(context.textSecondary)),
        Align(
          alignment: Alignment.centerRight,
          child: job.needsNewPhotos
              ? Text('Try sharper photos from more sides', style: AppTypography.caption(context.textSecondary))
              : TextButton(onPressed: _busy ? null : () => _run(() => _repo.retry(job.jobId)), child: const Text('Retry')),
        ),
      ]));
    }

    final hasModel = record != null && (record['draft_version_id'] ?? record['published_version_id']) != null;
    if (hasModel) {
      final live = record['published_version_id'] != null;
      return _box(Row(children: [
        const Icon(Icons.view_in_ar_rounded, size: 18, color: AppColors.brandBlue),
        const SizedBox(width: 8),
        Expanded(
          child: Text(live ? 'AI 3D model is live' : 'AI 3D model ready to review',
              style: AppTypography.body(context.textPrimary)),
        ),
        TextButton(onPressed: _openStudio, child: Text(live ? 'Edit' : 'Review')),
      ]));
    }

    if (!widget.allowGenerate) return const SizedBox.shrink();
    if (widget.photoCount < AiModelPanel.minPhotos) {
      return _hint(Icons.photo_library_outlined,
          'Add at least ${AiModelPanel.minPhotos} sharp photos from different sides to make a 3D model with AI.');
    }
    return OutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        foregroundColor: AppColors.brandBlue,
        side: BorderSide(color: context.border),
        minimumSize: const Size(double.infinity, 40),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
      ),
      onPressed: _busy ? null : () => _run(() => _repo.generate(widget.productId)),
      icon: const Icon(Icons.auto_awesome, size: 18),
      label: const Text('Make 3D model from photos'),
    );
  }

  Widget _box(Widget child) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          border: Border.all(color: context.border),
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        child: child,
      );

  Widget _hint(IconData icon, String text) => Row(children: [
        Icon(icon, size: 16, color: context.textSecondary),
        const SizedBox(width: 8),
        Expanded(child: Text(text, style: AppTypography.caption(context.textSecondary))),
      ]);
}
