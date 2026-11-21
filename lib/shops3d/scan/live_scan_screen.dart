import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../shared/theme/app_theme.dart';
import '../models/scan_models.dart';
import '../models/shop_models.dart';
import 'scan_capture_controller.dart';
import 'scan_coverage.dart';
import 'scan_entry.dart';
import 'scan_upload_queue.dart';
import 'widgets/coverage_ring.dart';
import 'widgets/scan_part_picker.dart';
import 'widgets/scan_progress_card.dart';

enum _Step { pick, library, camera, picking, review, sent }

/// Guided live scan: pick a part → (library check) → film up to 60 s with a coverage ring
/// and calm hints → keep the sharpest frames → send in the background.
class LiveScanScreen extends ConsumerStatefulWidget {
  const LiveScanScreen({super.key, required this.product, this.initialPart, this.libraryLookup});

  final ShopProduct product;
  final ScanPartKind? initialPart;

  /// Overrides [scanLibraryLookupProvider] for this screen.
  final LibraryMatchLookup? libraryLookup;

  /// The server refuses fewer frames than this (contract §3 `minFrames`).
  static const minFrames = 60;

  @override
  ConsumerState<LiveScanScreen> createState() => _LiveScanScreenState();
}

class _LiveScanScreenState extends ConsumerState<LiveScanScreen> with WidgetsBindingObserver {
  _Step _step = _Step.pick;
  ScanPartKind _kind = ScanPartKind.exterior;
  String _label = '';
  ScanCaptureController? _ctrl;
  ScanCaptureResult? _result;
  LibraryMatch? _match;
  bool _libraryChecked = false;
  final _sent = <PendingScan>[];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _kind = widget.initialPart ?? ScanPartKind.exterior;
    ref.read(scanUploadQueueProvider).resume();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ctrl?.dispose();
    // A capture that was never sent is thrown away.
    final r = _result;
    if (r != null) r.folder.delete(recursive: true).catchError((_) => r.folder);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final c = _ctrl;
    if (c == null || _step != _Step.camera) return;
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      if (c.recording) {
        unawaited(_finish()); // keep what was filmed
      } else {
        unawaited(c.closeCamera().then((_) => mounted ? setState(() {}) : null));
      }
    } else if (state == AppLifecycleState.resumed && c.camera == null) {
      unawaited(c.openCamera());
    }
  }

  // ── Flow ──────────────────────────────────────────────────────────
  Future<void> _onPicked(ScanPartKind kind, String label) async {
    _kind = kind;
    _label = label;
    final cond = widget.product.condition;
    final canUseLibrary = cond == null || cond.grade == ConditionGrade.brandNew; // used items must scan
    if (!_libraryChecked && canUseLibrary) {
      _libraryChecked = true;
      setState(() => _step = _Step.library);
      LibraryMatch? m;
      try {
        final LibraryMatchLookup lookup = widget.libraryLookup ?? ref.read(scanLibraryLookupProvider);
        m = await lookup(widget.product);
      } catch (_) {
        m = null; // the library is a shortcut, never a blocker
      }
      if (!mounted) return;
      if (m != null) {
        setState(() => _match = m);
        return;
      }
    }
    await _openCamera();
  }

  Future<void> _openCamera() async {
    await _ctrl?.dispose();
    final c = ScanCaptureController(partKind: _kind, partLabel: _label);
    c.onTimeUp = () => unawaited(_finish());
    setState(() {
      _ctrl = c;
      _step = _Step.camera;
      _match = null;
    });
    await c.openCamera();
  }

  Future<void> _toggle() async {
    final c = _ctrl;
    if (c == null) return;
    if (c.recording) {
      await _finish();
    } else {
      await c.start();
    }
  }

  Future<void> _finish() async {
    final c = _ctrl;
    if (c == null || !c.recording) return;
    setState(() => _step = _Step.picking);
    final r = await c.finish();
    if (!mounted) return;
    unawaited(c.closeCamera());
    setState(() {
      _result = r;
      _step = _Step.review;
    });
  }

  Future<void> _filmAgain() async {
    final r = _result;
    _result = null;
    if (r != null) unawaited(r.folder.delete(recursive: true).catchError((_) => r.folder));
    await _openCamera();
  }

  Future<void> _send() async {
    final r = _result;
    if (r == null) return;
    _result = null; // the queue owns the files now
    final s = await ref.read(scanUploadQueueProvider).enqueue(productId: widget.product.id, capture: r);
    if (!mounted) return;
    setState(() {
      _sent.add(s);
      _step = _Step.sent;
    });
  }

  void _close() {
    if (_sent.isNotEmpty) {
      Navigator.of(context).pop(LiveScanSent(List.of(_sent)));
    } else {
      Navigator.of(context).maybePop();
    }
  }

  // ── UI ────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final dark = _step == _Step.camera || _step == _Step.picking;
    return PopScope(
      canPop: !(_ctrl?.recording ?? false),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && (_ctrl?.recording ?? false)) unawaited(_finish());
      },
      child: Scaffold(
        backgroundColor: dark ? AppColors.brandBlack : context.bg,
        appBar: dark
            ? null
            : AppBar(
                backgroundColor: context.bg,
                foregroundColor: context.textPrimary,
                elevation: 0,
                leading: IconButton(icon: const Icon(Icons.close), tooltip: 'Close', onPressed: _close),
                title: Text('Scan in 3D', style: AppTypography.sectionTitle(context.textPrimary)),
              ),
        body: TextButtonTheme(
          data: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: AppColors.brandBlue)),
          child: SafeArea(top: !dark, bottom: !dark, child: _body()),
        ),
      ),
    );
  }

  Widget _body() => switch (_step) {
        _Step.pick => ScanPartPicker(
            productName: widget.product.name,
            initial: _kind,
            onNext: _onPicked,
          ),
        _Step.library => _match == null ? _waiting('Checking the Oneova 3D library…') : _libraryOffer(_match!),
        _Step.camera => _camera(),
        _Step.picking => _waiting('Picking the sharpest frames…', onDark: true),
        _Step.review => _review(),
        _Step.sent => _sentView(),
      };

  Widget _waiting(String text, {bool onDark = false}) => Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 2.5, color: AppColors.brandBlue)),
          const SizedBox(height: 14),
          Text(text, style: AppTypography.body(onDark ? AppColors.brandWhite : context.textSecondary)),
        ]),
      );

  Widget _libraryOffer(LibraryMatch m) => ListView(padding: const EdgeInsets.all(20), children: [
        Text('This item is already in 3D', style: AppTypography.title3(context.textPrimary)),
        const SizedBox(height: 6),
        Text('Another seller scanned the same new item. You can use their 3D model for free, or film your own.',
            style: AppTypography.body(context.textSecondary)),
        const SizedBox(height: 16),
        ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          child: AspectRatio(
            aspectRatio: 4 / 3,
            child: m.posterUrl.startsWith('https://')
                ? Image.network(m.posterUrl, fit: BoxFit.cover, errorBuilder: (_, _, _) => _posterFallback())
                : _posterFallback(),
          ),
        ),
        const SizedBox(height: 10),
        Text(m.title, style: AppTypography.bodyMedium(context.textPrimary)),
        if ((m.brand ?? m.model) != null)
          Text([m.brand, m.model].whereType<String>().join(' · '), style: AppTypography.caption(context.textSecondary)),
        const SizedBox(height: 20),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.brandBlue,
            foregroundColor: AppColors.brandWhite,
            minimumSize: const Size.fromHeight(48),
          ),
          onPressed: () => Navigator.of(context).pop(LiveScanUseLibrary(m)),
          child: const Text('Use this model'),
        ),
        const SizedBox(height: 8),
        TextButton(onPressed: _openCamera, child: const Text('Film my own')),
      ]);

  Widget _posterFallback() => Container(
        color: context.surfaceMid,
        child: Icon(Icons.view_in_ar_rounded, size: 48, color: context.textMuted),
      );

  Widget _camera() {
    final c = _ctrl!;
    return ValueListenableBuilder<ScanLiveState>(
      valueListenable: c.state,
      builder: (context, s, _) {
        switch (s.camera) {
          case ScanCameraStatus.starting:
            return _waiting('Opening camera…', onDark: true);
          case ScanCameraStatus.noCamera:
          case ScanCameraStatus.failed:
            return _cameraProblem(
              Icons.no_photography_outlined,
              "Camera isn't available here",
              'Live 3D scan needs a phone camera. Open Oneova on your phone to film this item.',
            );
          case ScanCameraStatus.denied:
            return _cameraProblem(
              Icons.photo_camera_outlined,
              'Allow the camera',
              'Oneova needs the camera to film your item. Nothing is shared until you send it.',
              action: FilledButton(
                style: FilledButton.styleFrom(backgroundColor: AppColors.brandBlue, foregroundColor: AppColors.brandWhite),
                onPressed: openAppSettings,
                child: const Text('Open settings'),
              ),
            );
          case ScanCameraStatus.ready:
            break;
        }
        final cam = c.camera;
        final maxS = c.maxDuration.inSeconds;
        final left = (maxS - s.elapsedS).clamp(0, maxS).ceil();
        return Stack(fit: StackFit.expand, children: [
          if (cam != null && cam.value.isInitialized) _preview(cam) else const SizedBox.shrink(),
          // Soft shade top and bottom so white text stays readable.
          const _Shade(),
          SafeArea(
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 4, 12, 0),
                child: Row(children: [
                  IconButton(
                    icon: const Icon(Icons.close, color: AppColors.brandWhite),
                    tooltip: 'Close',
                    onPressed: s.recording
                        ? () async {
                            await c.discard();
                            if (mounted) setState(() {});
                          }
                        : _close,
                  ),
                  const Spacer(),
                  _Pill(text: _label, icon: Icons.threesixty_rounded),
                ]),
              ),
              if (!s.recording)
                Padding(
                  padding: const EdgeInsets.fromLTRB(28, 12, 28, 0),
                  child: Text(partHowTo(_kind),
                      textAlign: TextAlign.center, style: AppTypography.body(AppColors.brandWhite)),
                ),
              const Spacer(),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                child: s.hint == null
                    ? const SizedBox(height: 34)
                    : _Pill(key: ValueKey(s.hint), text: s.hint!.text, good: s.hint!.isGood),
              ),
              const SizedBox(height: 14),
              CoverageRing(
                coverage: c.coverage,
                revision: s.coverageRevision,
                timeProgress: s.elapsedS / maxS,
                azimuthDeg: s.azimuthDeg,
                showHeading: s.recording,
                child: _Shutter(recording: s.recording, onTap: _toggle),
              ),
              const SizedBox(height: 10),
              Text(
                s.recording
                    ? '${left}s left · ${c.coverage.filled} of ${ScanCoverage.azimuthBins} sides'
                    : 'Tap to start · up to $maxS seconds',
                style: AppTypography.caption(AppColors.brandWhite),
              ),
              const SizedBox(height: 20),
            ]),
          ),
        ]);
      },
    );
  }

  Widget _preview(CameraController cam) {
    // Fill the screen, cropping the edges rather than letterboxing.
    final ratio = cam.value.aspectRatio; // landscape width / height
    return ClipRect(
      child: FittedBox(
        fit: BoxFit.cover,
        child: SizedBox(width: 1000, height: 1000 * ratio, child: CameraPreview(cam)),
      ),
    );
  }

  Widget _cameraProblem(IconData icon, String title, String text, {Widget? action}) => Container(
        color: context.bg,
        child: SafeArea(
          child: Column(children: [
            Align(
              alignment: Alignment.centerLeft,
              child: IconButton(icon: Icon(Icons.close, color: context.textPrimary), tooltip: 'Close', onPressed: _close),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Icon(icon, size: 48, color: context.textMuted),
                  const SizedBox(height: 14),
                  Text(title, textAlign: TextAlign.center, style: AppTypography.title3(context.textPrimary)),
                  const SizedBox(height: 6),
                  Text(text, textAlign: TextAlign.center, style: AppTypography.body(context.textSecondary)),
                  const SizedBox(height: 18),
                  ?action,
                  TextButton(onPressed: _close, child: const Text('Go back')),
                ]),
              ),
            ),
          ]),
        ),
      );

  Widget _review() {
    final r = _result;
    final frames = r?.keyframes.length ?? 0;
    final enough = frames >= LiveScanScreen.minFrames;
    final cov = r?.coverage;
    final sides = cov?.filled ?? 0;
    final missing = cov != null && sides < ScanCoverage.azimuthBins * 0.75;
    return ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 24), children: [
      Text(enough ? 'Looks good' : 'A bit short', style: AppTypography.title3(context.textPrimary)),
      const SizedBox(height: 16),
      if (cov != null)
        Center(
          child: DecoratedBox(
            decoration: const BoxDecoration(color: AppColors.darkBackground, shape: BoxShape.circle),
            child: CoverageRing(
              coverage: cov,
              revision: 0,
              timeProgress: 0,
              azimuthDeg: 0,
              showHeading: false,
              size: 120,
              child: Text('$sides/${ScanCoverage.azimuthBins}', style: AppTypography.bodyMedium(AppColors.brandWhite)),
            ),
          ),
        ),
      const SizedBox(height: 16),
      _fact(Icons.photo_library_outlined, '$frames sharp frames kept'),
      _fact(Icons.threesixty_rounded, '$sides of ${ScanCoverage.azimuthBins} sides filmed'),
      if (r != null) _fact(Icons.timer_outlined, '${r.durationS.round()} seconds'),
      if (missing)
        _fact(Icons.info_outline, 'Some sides are missing. They will be filled in and marked as "not filmed".'),
      if (!enough)
        _fact(Icons.info_outline,
            'We need at least ${LiveScanScreen.minFrames} sharp frames. Film again a little slower, in good light.'),
      const SizedBox(height: 20),
      FilledButton(
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.brandBlue,
          foregroundColor: AppColors.brandWhite,
          minimumSize: const Size.fromHeight(48),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
        ),
        onPressed: enough ? _send : null,
        child: const Text('Send for 3D'),
      ),
      const SizedBox(height: 8),
      TextButton(onPressed: _filmAgain, child: const Text('Film again')),
    ]);
  }

  Widget _fact(IconData icon, String text) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 18, color: context.textSecondary),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: AppTypography.body(context.textPrimary))),
        ]),
      );

  Widget _sentView() {
    final queue = ref.watch(scanUploadQueueProvider);
    return ValueListenableBuilder<List<PendingScan>>(
      valueListenable: queue.scans,
      builder: (context, all, _) {
        final mine = [for (final s in all) if (_sent.any((x) => x.localId == s.localId)) s];
        return ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 24), children: [
          Text('Sent', style: AppTypography.title3(context.textPrimary)),
          const SizedBox(height: 6),
          Text("Your frames upload in the background. You can leave this screen; we'll let you know when the 3D model is ready.",
              style: AppTypography.body(context.textSecondary)),
          const SizedBox(height: 16),
          for (final s in mine) ...[ScanProgressCard(scan: s), const SizedBox(height: 8)],
          const SizedBox(height: 12),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.brandBlue,
              side: BorderSide(color: context.border),
              minimumSize: const Size.fromHeight(44),
            ),
            onPressed: () => setState(() {
              _kind = _kind == ScanPartKind.exterior ? ScanPartKind.interior : ScanPartKind.detail;
              _step = _Step.pick;
            }),
            icon: const Icon(Icons.add, size: 18),
            label: const Text('Film another part'),
          ),
          const SizedBox(height: 8),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.brandBlue,
              foregroundColor: AppColors.brandWhite,
              minimumSize: const Size.fromHeight(48),
            ),
            onPressed: _close,
            child: const Text('Done'),
          ),
        ]);
      },
    );
  }
}

class _Shutter extends StatelessWidget {
  const _Shutter({required this.recording, required this.onTap});
  final bool recording;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: recording ? 'Stop filming' : 'Start filming',
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            width: 66,
            height: 66,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: AppColors.brandWhite, width: 3),
            ),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              width: recording ? 24 : 52,
              height: recording ? 24 : 52,
              decoration: BoxDecoration(
                color: recording ? AppColors.brandPink : AppColors.brandWhite,
                borderRadius: BorderRadius.circular(recording ? 6 : 26),
              ),
            ),
          ),
        ),
      );
}

class _Pill extends StatelessWidget {
  const _Pill({super.key, required this.text, this.icon, this.good = false});
  final String text;
  final IconData? icon;
  final bool good;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: good ? AppColors.brandBlue.withValues(alpha: 0.85) : AppColors.brandBlack.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(AppRadius.full),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 14, color: AppColors.brandWhite), const SizedBox(width: 6)],
          Text(text, style: AppTypography.caption(AppColors.brandWhite)),
        ]),
      );
}

class _Shade extends StatelessWidget {
  const _Shade();

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                AppColors.brandBlack.withValues(alpha: 0.45),
                AppColors.brandBlack.withValues(alpha: 0),
                AppColors.brandBlack.withValues(alpha: 0),
                AppColors.brandBlack.withValues(alpha: 0.55),
              ],
              stops: const [0, 0.2, 0.65, 1],
            ),
          ),
        ),
      );
}
