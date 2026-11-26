import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/theme/app_theme.dart';
import '../../data/three_d_service_repository.dart';
import '../../models/model3d_models.dart';
import '../scan_upload_queue.dart';

/// Plain words for each step of a scan job (`JobKind.SCAN` plan, contract §3).
String scanStageLabel(ThreeDJob job) => switch (job.stage) {
      'scan_ingest' => 'Checking your video frames',
      'scan_masks' => 'Separating the item from the background',
      'scan_poses' => 'Working out where the camera was',
      'scan_splat' => 'Building the photo-real view',
      'scan_mesh' => 'Building the 3D shape',
      'scan_texture' => 'Adding the real colors',
      'scan_defects' => 'Looking for marks and wear',
      'scan_fill' => 'Filling small gaps',
      'optimize' => 'Making it fast to load',
      'validate' => 'Quality check',
      'export' => 'Preparing AR files',
      'finalize' => 'Almost done',
      _ => job.status == ThreeDJobStatus.succeeded ? 'Your 3D scan is ready' : 'Waiting to start',
    };

/// Upload, then build progress for one scan. Calm and small; works after leaving the screen.
class ScanProgressCard extends ConsumerWidget {
  const ScanProgressCard({super.key, required this.scan});

  final PendingScan scan;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final queue = ref.read(scanUploadQueueProvider);
    final s = scan;
    final label = s.partLabel.isEmpty ? '3D scan' : s.partLabel;

    if (s.jobId != null && s.phase == ScanUploadPhase.submitted) {
      final job = ref.watch(threeDJobProvider(s.jobId!)).value;
      if (job == null) return _box(context, label, 'Sent. Waiting to start', null);
      if (job.status == ThreeDJobStatus.failed) {
        return _box(
          context,
          label,
          job.errorMessage ?? "Couldn't build the 3D scan.",
          null,
          tips: job.tips,
          action: job.needsNewPhotos
              ? null
              : TextButton(onPressed: () => ref.read(threeDServiceRepositoryProvider).retry(job.jobId), child: const Text('Retry')),
        );
      }
      if (job.status == ThreeDJobStatus.cancelled) return _box(context, label, 'Stopped', null);
      if (job.status == ThreeDJobStatus.succeeded) return _box(context, label, scanStageLabel(job), 1, done: true);
      return _box(context, label, scanStageLabel(job), job.progress / 100,
          footer: "You can leave. We'll let you know when it's ready.");
    }

    return switch (s.phase) {
      ScanUploadPhase.starting => _box(context, label, 'Getting ready to upload', null),
      ScanUploadPhase.uploading => _box(context, label, 'Uploading ${s.done} of ${s.total} frames', s.uploadProgress,
          footer: 'You can leave this screen. Uploading continues.'),
      ScanUploadPhase.submitting => _box(context, label, 'Starting your 3D build', 1),
      ScanUploadPhase.waiting => _box(context, label, s.message ?? 'Waiting to upload', s.uploadProgress,
          action: TextButton(onPressed: queue.retryWaiting, child: const Text('Try now'))),
      ScanUploadPhase.failed => _box(context, label, s.message ?? "Couldn't send this scan.", null,
          action: TextButton(onPressed: queue.retryWaiting, child: const Text('Try again'))),
      ScanUploadPhase.submitted => _box(context, label, 'Sent', 1),
    };
  }

  Widget _box(
    BuildContext context,
    String title,
    String status,
    double? progress, {
    String? footer,
    Widget? action,
    List<String> tips = const [],
    bool done = false,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: context.surface,
        border: Border.all(color: context.border),
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Icon(done ? Icons.check_circle_rounded : Icons.threesixty_rounded, size: 18, color: AppColors.brandBlue),
          const SizedBox(width: 8),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: AppTypography.caption(context.textSecondary)),
              Text(status, style: AppTypography.body(context.textPrimary)),
            ]),
          ),
          if (action != null)
            TextButtonTheme(
              data: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: AppColors.brandBlue)),
              child: action,
            ),
        ]),
        if (!done) ...[
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.sm),
              child: LinearProgressIndicator(value: progress, minHeight: 4, color: AppColors.brandBlue),
            ),
          ),
        ],
        for (final tip in tips.take(3)) Text('• $tip', style: AppTypography.caption(context.textSecondary)),
        if (footer != null) ...[
          const SizedBox(height: 6),
          Text(footer, style: AppTypography.caption(context.textSecondary)),
        ],
      ]),
    );
  }
}
