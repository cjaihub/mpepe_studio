import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../shared/theme/app_theme.dart';
import '../data/three_d_service_repository.dart';
import '../models/scan_models.dart';
import '../models/shop_models.dart';
import 'scan_capture_controller.dart';
import 'scan_coverage.dart';
import 'scan_entry.dart';
import 'scan_hints.dart';
import 'scan_import.dart';
import 'scan_subject.dart';
import 'scan_upload_queue.dart';
import 'widgets/coverage_ring.dart';
import 'widgets/scan_part_picker.dart';
import 'widgets/scan_progress_card.dart';
import 'widgets/subject_mesh_overlay.dart';

enum _Step { pick, library, camera, importing, picking, review, sent }

/// Guided 3D scan: the AI looks at the item and suggests parts → film live (the guide
/// points at each missing angle and stops when it has them all), or use a video or photos
/// → keep the sharpest frames → send in the background.
class LiveScanScreen extends ConsumerStatefulWidget {
  const LiveScanScreen({super.key, required this.product, this.initialPart, this.libraryLookup});

  final ShopProduct product;
  final ScanPartKind? initialPart;

  /// Overrides [scanLibraryLookupProvider] for this screen.
  final LibraryMatchLookup? libraryLookup;

  /// Fewest frames we send. With fewer, the 3D service fills more by itself and marks
  /// those areas as "not filmed".
  static const minFrames = 8;

  /// Under this, the review says the model will rely more on AI fill.
  static const goodFrames = 40;

  @override
  ConsumerState<LiveScanScreen> createState() => _LiveScanScreenState();
}

class _LiveScanScreenState extends ConsumerState<LiveScanScreen> with WidgetsBindingObserver, TickerProviderStateMixin {
  _Step _step = _Step.pick;
  ScanPartKind _kind = ScanPartKind.exterior;
  String _label = '';
  ScanCaptureController? _ctrl;
  ScanCaptureResult? _result;
  LibraryMatch? _match;
  bool _libraryChecked = false;
  final _sent = <PendingScan>[];
  ScanAiSummary _ai = const ScanAiSummary(loading: true);
  double _importProgress = 0;
  String _importText = '';
  int _lastFilled = 0;
  bool _celebrate = false;
  bool _showBrightness = false;
  bool _insideOfferDismissed = false;

  /// Brand new (true), second-hand (false), not said (null). Starts from the listing.
  bool? _isNew;
  late final _breath = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))
    ..repeat(reverse: true);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _kind = widget.initialPart ?? ScanPartKind.exterior;
    final cond = widget.product.condition;
    _isNew = cond == null ? null : cond.grade == ConditionGrade.brandNew;
    ref.read(scanUploadQueueProvider).resume();
    unawaited(_identify());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _breath.dispose();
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

  // ── AI: what is this item? ────────────────────────────────────────
  Future<void> _identify() async {
    final p = widget.product;
    // Instant guess from the listing, then the AI's look at the photos.
    var suggested = PartAdvisor.suggest(category: p.category, title: p.name);
    setState(() => _ai = ScanAiSummary(loading: true, title: p.name, category: p.category, suggested: suggested));
    final paths = <String>{
      for (final u in [p.imageUrl, ...p.imageUrls])
        if (u.isNotEmpty) ?ThreeDServiceRepository.storagePathFromUrl(u),
    }.take(6).toList();
    String? title, category;
    if (paths.isNotEmpty) {
      try {
        final r = await ref
            .read(threeDServiceRepositoryProvider)
            .listingHelp('analyze', {'productId': p.id, 'imagePaths': paths})
            .timeout(const Duration(seconds: 20));
        category = r['category'] as String?;
        title = r['suggested_title'] as String?;
        suggested = PartAdvisor.suggest(category: '${category ?? ''} ${p.category}', title: '${title ?? ''} ${p.name}');
      } catch (_) {
        // The guess from the listing is good enough to start.
      }
    }
    if (!mounted) return;
    setState(() => _ai = ScanAiSummary(
          title: (title != null && title.isNotEmpty) ? title : p.name,
          category: (category != null && category.isNotEmpty) ? category : (p.category.isEmpty ? null : p.category),
          suggested: suggested,
        ));
  }

  List<ScanPartKind> get _doneKinds => [for (final s in _sent) s.partKind];

  /// The AI's parts, plus close-ups of marks for second-hand items.
  List<ScanPartKind> get _suggested => [
        ..._ai.suggested,
        if (_isNew == false && !_ai.suggested.contains(ScanPartKind.detail)) ScanPartKind.detail,
      ];

  // ── Flow ──────────────────────────────────────────────────────────
  Future<void> _onPicked(ScanPartKind kind, String label, ScanSource source) async {
    _kind = kind;
    _label = label;
    final cond = widget.product.condition;
    // The library only holds new items; second-hand ones must be filmed as they are.
    final canUseLibrary = _isNew != false && (cond == null || cond.grade == ConditionGrade.brandNew);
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
        _pendingSource = source;
        return;
      }
    }
    await _startSource(source);
  }

  ScanSource _pendingSource = ScanSource.live;

  Future<void> _startSource(ScanSource source) async {
    switch (source) {
      case ScanSource.live:
        await _openCamera();
      case ScanSource.video:
        final v = await ScanImport.pickVideo();
        if (v == null) return _backToPick();
        await _import('Reading your video…',
            (p) => ScanImport.fromVideo(v, partKind: _kind, partLabel: _label, onProgress: p));
      case ScanSource.photos:
        final photos = await ScanImport.pickPhotos();
        if (photos.isEmpty) return _backToPick();
        await _import('Checking your photos…',
            (p) => ScanImport.fromPhotos(photos, partKind: _kind, partLabel: _label, onProgress: p));
    }
  }

  void _backToPick() {
    if (mounted) setState(() => _step = _Step.pick);
  }

  Future<void> _import(String text, Future<ScanCaptureResult?> Function(void Function(double)) run) async {
    setState(() {
      _step = _Step.importing;
      _importText = text;
      _importProgress = 0;
    });
    ScanCaptureResult? r;
    try {
      r = await run((p) {
        if (mounted) setState(() => _importProgress = p);
      });
    } catch (_) {
      r = null;
    }
    if (!mounted) return;
    if (r == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Couldn't read that. Try another video or photos.")));
      return _backToPick();
    }
    setState(() {
      _result = r;
      _step = _Step.review;
    });
  }

  Future<void> _openCamera() async {
    await _ctrl?.dispose();
    final c = ScanCaptureController(partKind: _kind, partLabel: _label);
    c.onTimeUp = () => unawaited(_finish());
    c.onComplete = _onComplete;
    c.state.addListener(_onLive);
    _lastFilled = 0;
    _insideOfferDismissed = _kind != ScanPartKind.exterior;
    setState(() {
      _ctrl = c;
      _step = _Step.camera;
      _match = null;
      _celebrate = false;
      _showBrightness = false;
    });
    await c.openCamera();
  }

  /// A small tick each time a new side fills in.
  void _onLive() {
    final c = _ctrl;
    if (c == null || !c.recording) return;
    final f = c.coverage.filled;
    if (f > _lastFilled) HapticFeedback.selectionClick();
    _lastFilled = f;
  }

  void _onComplete() {
    if (!mounted) return;
    HapticFeedback.heavyImpact();
    setState(() => _celebrate = true);
    Future<void>.delayed(const Duration(milliseconds: 1300), () {
      if (mounted && (_ctrl?.recording ?? false)) unawaited(_finish());
    });
  }

  Future<void> _toggle() async {
    final c = _ctrl;
    if (c == null) return;
    if (c.recording) {
      await _finish();
    } else {
      HapticFeedback.mediumImpact();
      _lastFilled = 0;
      await c.start();
    }
  }

  Future<void> _switchKind(ScanPartKind k) async {
    _kind = k;
    _label = defaultPartLabel(k).isEmpty ? _label : defaultPartLabel(k);
    await _openCamera();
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
      _celebrate = false;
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
    final s = await ref.read(scanUploadQueueProvider).enqueue(productId: widget.product.id, capture: r, isNew: _isNew);
    if (!mounted) return;
    HapticFeedback.lightImpact();
    setState(() {
      _sent.add(s);
      _step = _Step.sent;
    });
  }

  void _close() {
    if (_sent.isNotEmpty) {
      Navigator.of(context).pop(LiveScanSent(List.of(_sent), isNew: _isNew));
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
          child: SafeArea(
            top: !dark,
            bottom: !dark,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 280),
              child: KeyedSubtree(key: ValueKey(_step), child: _body()),
            ),
          ),
        ),
      ),
    );
  }

  Widget _body() => switch (_step) {
        _Step.pick => ScanPartPicker(
            productName: widget.product.name,
            initial: _sent.isEmpty ? widget.initialPart : _kind,
            ai: ScanAiSummary(loading: _ai.loading, title: _ai.title, category: _ai.category, suggested: _suggested),
            done: _doneKinds,
            onNext: _onPicked,
            isNew: _isNew,
            onCondition: (v) => setState(() => _isNew = v),
          ),
        _Step.library => _match == null ? _waiting('Checking the Oneova 3D library…') : _libraryOffer(_match!),
        _Step.camera => _camera(),
        _Step.importing => _importing(),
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

  Widget _importing() => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.auto_awesome, color: AppColors.brandBlue, size: 36),
            const SizedBox(height: 14),
            Text(_importText, style: AppTypography.body(context.textPrimary)),
            const SizedBox(height: 4),
            Text('Keeping the sharpest views from every side', style: AppTypography.caption(context.textSecondary)),
            const SizedBox(height: 16),
            ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.sm),
              child: LinearProgressIndicator(value: _importProgress, minHeight: 5, color: AppColors.brandBlue),
            ),
          ]),
        ),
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
        TextButton(onPressed: () => _startSource(_pendingSource), child: const Text('Film my own')),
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
              'Film on your phone, or use a video or photos you already have.',
              action: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(foregroundColor: AppColors.brandBlue),
                onPressed: () => _startSource(ScanSource.video),
                icon: const Icon(Icons.video_library_outlined, size: 18),
                label: const Text('Use a video'),
              ),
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
        final ready = cam != null && cam.value.isInitialized;
        final hint = s.hint;
        return Stack(fit: StackFit.expand, children: [
          if (ready) _preview(cam) else const SizedBox.shrink(),
          const _Shade(),
          if (ready && c.mode == ScanMode.object)
            SubjectMeshOverlay(
              subject: c.subject,
              shape: c.shape,
              coverage: c.coverage,
              coverageRevision: s.coverageRevision,
              pictureAspect: 1 / cam.value.aspectRatio,
              recording: s.recording,
              name: _ai.title ?? widget.product.name,
              onTapPicture: (p) {
                HapticFeedback.selectionClick();
                return c.pinSubjectAt(p);
              },
            ),
          SafeArea(
            child: Column(children: [
              _topBar(c, s),
              if (!s.recording)
                Padding(
                  padding: const EdgeInsets.fromLTRB(28, 6, 28, 0),
                  child: Text(
                    c.mode == ScanMode.object
                        ? 'Point at the item. Tap it if the box picks something else.'
                        : partHowTo(_kind),
                    textAlign: TextAlign.center,
                    style: AppTypography.caption(AppColors.brandWhite),
                  ),
                ),
              if (!s.recording && !_insideOfferDismissed) _insideOffer(c),
              const Spacer(),
              _hintArea(c, s, hint),
              const SizedBox(height: 14),
              Stack(alignment: Alignment.center, children: [
                CoverageRing(
                  coverage: c.coverage,
                  revision: s.coverageRevision,
                  timeProgress: s.progress,
                  azimuthDeg: s.azimuthDeg,
                  showHeading: s.recording,
                  child: ValueListenableBuilder<SubjectBox?>(
                    valueListenable: c.subject,
                    builder: (context, sub, _) => _Shutter(
                      recording: s.recording,
                      onTap: _toggle,
                      breath: (!s.recording && (c.mode == ScanMode.room || (sub?.locked ?? false))) ? _breath : null,
                    ),
                  ),
                ),
              ]),
              const SizedBox(height: 8),
              Text(
                s.recording
                    ? '${(s.progress * 100).round()}% of angles · ${s.elapsedS.round()}s'
                    : 'Tap to start. It stops by itself when every angle is in.',
                style: AppTypography.caption(AppColors.brandWhite),
              ),
              if (s.recording) ...[const SizedBox(height: 6), _QualityMeter(quality: s.quality)],
              const SizedBox(height: 18),
            ]),
          ),
          if (_showBrightness && s.maxBrightness > s.minBrightness)
            Positioned(right: 8, top: 120, bottom: 260, child: _brightnessSlider(c, s)),
          if (_celebrate) const _Celebration(),
        ]);
      },
    );
  }

  Widget _topBar(ScanCaptureController c, ScanLiveState s) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 8, 0),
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
          _Pill(text: _label, icon: Icons.threesixty_rounded),
          const Spacer(),
          if (s.hasTorch)
            _RoundButton(
              icon: s.torch ? Icons.flashlight_on_rounded : Icons.flashlight_off_rounded,
              active: s.torch,
              tooltip: s.torch ? 'Light off' : 'Light on',
              onTap: () => c.setTorch(!s.torch),
            ),
          const SizedBox(width: 8),
          _RoundButton(
            icon: Icons.wb_sunny_outlined,
            active: _showBrightness,
            tooltip: 'Brightness',
            onTap: () => setState(() => _showBrightness = !_showBrightness),
          ),
          const SizedBox(width: 8),
          _RoundButton(
            icon: c.steadyColors ? Icons.lock_rounded : Icons.lock_open_rounded,
            active: c.steadyColors,
            tooltip: c.steadyColors ? 'Steady colors on' : 'Steady colors off',
            onTap: s.recording
                ? null
                : () {
                    setState(() => c.steadyColors = !c.steadyColors);
                    ScaffoldMessenger.of(context).hideCurrentSnackBar();
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                      duration: const Duration(seconds: 2),
                      content: Text(c.steadyColors
                          ? 'Steady colors: brightness stays the same while filming'
                          : 'Brightness adjusts while filming'),
                    ));
                  },
          ),
        ]),
      );

  Widget _insideOffer(ScanCaptureController c) => ValueListenableBuilder<SubjectBox?>(
        valueListenable: c.subject,
        builder: (context, sub, _) {
          if (!PartAdvisor.looksInside(sub)) return const SizedBox.shrink();
          return Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Material(
              color: AppColors.brandBlue,
              borderRadius: BorderRadius.circular(AppRadius.full),
              child: InkWell(
                borderRadius: BorderRadius.circular(AppRadius.full),
                onTap: () => _switchKind(ScanPartKind.interior),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.weekend_outlined, size: 16, color: AppColors.brandWhite),
                    const SizedBox(width: 8),
                    Text('Looks like an inside space. Switch to Inside?', style: AppTypography.caption(AppColors.brandWhite)),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.close, size: 16, color: AppColors.brandWhite),
                      onPressed: () => setState(() => _insideOfferDismissed = true),
                    ),
                  ]),
                ),
              ),
            ),
          );
        },
      );

  Widget _hintArea(ScanCaptureController c, ScanLiveState s, ScanHint? hint) {
    Widget child;
    if (hint == null) {
      child = const SizedBox(height: 40);
    } else if (hint == ScanHint.tooDark && s.hasTorch && !s.torch) {
      child = _Pill(
        key: const ValueKey('dark'),
        text: 'Too dark',
        icon: Icons.nightlight_round,
        action: 'Turn on light',
        onAction: () => c.setTorch(true),
      );
    } else if (hint.isGuide) {
      child = _GuidePill(key: ValueKey(hint), hint: hint);
    } else {
      child = _Pill(key: ValueKey(hint), text: hint.text, good: hint.isGood, icon: hint.isGood ? Icons.check_rounded : null);
    }
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 250),
      transitionBuilder: (w, a) => FadeTransition(
        opacity: a,
        child: SlideTransition(position: Tween(begin: const Offset(0, 0.3), end: Offset.zero).animate(a), child: w),
      ),
      child: child,
    );
  }

  Widget _brightnessSlider(ScanCaptureController c, ScanLiveState s) => Container(
        width: 44,
        decoration: BoxDecoration(
          color: AppColors.brandBlack.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(AppRadius.full),
        ),
        child: Column(children: [
          const SizedBox(height: 8),
          const Icon(Icons.wb_sunny_rounded, size: 18, color: AppColors.brandWhite),
          Expanded(
            child: RotatedBox(
              quarterTurns: 3,
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  activeTrackColor: AppColors.brandWhite,
                  inactiveTrackColor: AppColors.brandWhite.withValues(alpha: 0.3),
                  thumbColor: AppColors.brandWhite,
                  trackHeight: 2,
                ),
                child: Slider(
                  min: s.minBrightness,
                  max: s.maxBrightness,
                  value: s.brightness.clamp(s.minBrightness, s.maxBrightness),
                  onChanged: (v) => c.setBrightness(v),
                ),
              ),
            ),
          ),
          const Icon(Icons.wb_sunny_outlined, size: 14, color: AppColors.brandWhite),
          const SizedBox(height: 8),
        ]),
      );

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
                  TextButton(onPressed: _backToPick, child: const Text('Go back')),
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
    final good = frames >= LiveScanScreen.goodFrames;
    final cov = r?.coverage;
    final sides = cov?.filled ?? 0;
    final missing = cov != null && sides < ScanCoverage.azimuthBins * 0.75;
    return ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 24), children: [
      Text(!enough ? 'Not enough to build yet' : (good && !missing ? 'Looks great' : 'Good to go'),
          style: AppTypography.title3(context.textPrimary)),
      const SizedBox(height: 16),
      if (cov != null)
        Center(
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0.85, end: 1),
            duration: const Duration(milliseconds: 500),
            curve: Curves.easeOutBack,
            builder: (context, v, child) => Transform.scale(scale: v, child: child),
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
        ),
      const SizedBox(height: 16),
      _fact(Icons.photo_library_outlined, '$frames sharp frames kept'),
      _fact(Icons.threesixty_rounded, '$sides of ${ScanCoverage.azimuthBins} sides'),
      if (r != null && r.durationS > 0) _fact(Icons.timer_outlined, '${r.durationS.round()} seconds'),
      if (enough && (!good || missing))
        _fact(Icons.auto_awesome, 'Oneova AI will fill what the camera did not see and mark it as "not filmed" for buyers.'),
      if (!enough)
        _fact(Icons.info_outline, 'We need at least ${LiveScanScreen.minFrames} sharp pictures. Film again, or add more photos.'),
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
    final nextKind = _suggested.firstWhere((k) => !_doneKinds.contains(k), orElse: () => ScanPartKind.detail);
    return ValueListenableBuilder<List<PendingScan>>(
      valueListenable: queue.scans,
      builder: (context, all, _) {
        final mine = [for (final s in all) if (_sent.any((x) => x.localId == s.localId)) s];
        return ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 24), children: [
          Text('Sent', style: AppTypography.title3(context.textPrimary)),
          const SizedBox(height: 6),
          Text("Your pictures upload in the background. You can leave this screen; we'll let you know when the 3D model is ready.",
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
              _kind = nextKind;
              _step = _Step.pick;
            }),
            icon: const Icon(Icons.add, size: 18),
            label: Text(switch (nextKind) {
              ScanPartKind.interior => 'Now film the inside',
              ScanPartKind.detail when _isNew == false => 'Film close-ups of any marks',
              _ => 'Film another part',
            }),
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
  const _Shutter({required this.recording, required this.onTap, this.breath});
  final bool recording;
  final VoidCallback onTap;

  /// Gently pulses when the item is locked on and it is a good moment to start.
  final Animation<double>? breath;

  @override
  Widget build(BuildContext context) {
    Widget inner = AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      width: recording ? 24 : 52,
      height: recording ? 24 : 52,
      decoration: BoxDecoration(
        color: recording ? AppColors.brandPink : AppColors.brandWhite,
        borderRadius: BorderRadius.circular(recording ? 6 : 26),
      ),
    );
    final b = breath;
    if (b != null) {
      inner = ScaleTransition(scale: Tween(begin: 0.9, end: 1.0).animate(CurvedAnimation(parent: b, curve: Curves.easeInOut)), child: inner);
    }
    return Semantics(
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
            border: Border.all(color: b != null ? AppColors.brandBlue : AppColors.brandWhite, width: 3),
          ),
          child: inner,
        ),
      ),
    );
  }
}

/// Big, clear direction from the scan plan, with an arrow that nudges the way to go.
class _GuidePill extends StatefulWidget {
  const _GuidePill({super.key, required this.hint});
  final ScanHint hint;

  @override
  State<_GuidePill> createState() => _GuidePillState();
}

class _GuidePillState extends State<_GuidePill> with SingleTickerProviderStateMixin {
  late final _nudge = AnimationController(vsync: this, duration: const Duration(milliseconds: 700))..repeat(reverse: true);

  @override
  void dispose() {
    _nudge.dispose();
    super.dispose();
  }

  (IconData, Offset) get _arrow => switch (widget.hint) {
        ScanHint.walkRight || ScanHint.turnRight => (Icons.arrow_forward_rounded, const Offset(1, 0)),
        ScanHint.walkLeft || ScanHint.turnLeft => (Icons.arrow_back_rounded, const Offset(-1, 0)),
        ScanHint.raiseLookDown || ScanHint.lookUpRoof => (Icons.arrow_upward_rounded, const Offset(0, -1)),
        _ => (Icons.arrow_downward_rounded, const Offset(0, 1)),
      };

  @override
  Widget build(BuildContext context) {
    final (icon, dir) = _arrow;
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 9, 16, 9),
      decoration: BoxDecoration(
        color: AppColors.brandBlue.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(AppRadius.full),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        AnimatedBuilder(
          animation: _nudge,
          builder: (context, child) => Transform.translate(offset: dir * (4 * _nudge.value), child: child),
          child: Container(
            width: 26,
            height: 26,
            decoration: const BoxDecoration(color: AppColors.brandWhite, shape: BoxShape.circle),
            child: Icon(icon, size: 18, color: AppColors.brandBlue),
          ),
        ),
        const SizedBox(width: 10),
        Text(widget.hint.text, style: AppTypography.bodyMedium(AppColors.brandWhite)),
      ]),
    );
  }
}

class _QualityMeter extends StatelessWidget {
  const _QualityMeter({required this.quality});
  final double quality;

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Text('Sharp', style: AppTypography.micro(AppColors.brandWhite.withValues(alpha: 0.8))),
        const SizedBox(width: 6),
        SizedBox(
          width: 70,
          height: 4,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: quality),
              duration: const Duration(milliseconds: 200),
              builder: (context, v, _) => LinearProgressIndicator(
                value: v,
                backgroundColor: AppColors.brandWhite.withValues(alpha: 0.2),
                color: v < 0.5 ? AppColors.brandPink : AppColors.brandWhite,
              ),
            ),
          ),
        ),
      ]);
}

class _Celebration extends StatelessWidget {
  const _Celebration();

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: Center(
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: const Duration(milliseconds: 600),
            curve: Curves.easeOutBack,
            builder: (context, v, child) => Opacity(opacity: v.clamp(0, 1), child: Transform.scale(scale: 0.6 + 0.4 * v, child: child)),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
              decoration: BoxDecoration(
                color: AppColors.brandBlue.withValues(alpha: 0.92),
                borderRadius: BorderRadius.circular(AppRadius.xl),
              ),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.check_circle_rounded, color: AppColors.brandWhite, size: 44),
                const SizedBox(height: 8),
                Text('Got every angle', style: AppTypography.sectionTitle(AppColors.brandWhite)),
              ]),
            ),
          ),
        ),
      );
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({required this.icon, required this.tooltip, required this.onTap, this.active = false});
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool active;

  @override
  Widget build(BuildContext context) => Tooltip(
        message: tooltip,
        child: Material(
          color: active ? AppColors.brandWhite : AppColors.brandBlack.withValues(alpha: 0.45),
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox.square(
              dimension: 38,
              child: Icon(icon, size: 19, color: active ? AppColors.brandBlue : AppColors.brandWhite),
            ),
          ),
        ),
      );
}

class _Pill extends StatelessWidget {
  const _Pill({super.key, required this.text, this.icon, this.good = false, this.action, this.onAction});
  final String text;
  final IconData? icon;
  final bool good;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Container(
        padding: EdgeInsets.fromLTRB(12, 7, action == null ? 12 : 4, 7),
        decoration: BoxDecoration(
          color: good ? AppColors.brandBlue.withValues(alpha: 0.85) : AppColors.brandBlack.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(AppRadius.full),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 14, color: AppColors.brandWhite), const SizedBox(width: 6)],
          Text(text, style: AppTypography.caption(AppColors.brandWhite)),
          if (action != null) ...[
            const SizedBox(width: 8),
            Material(
              color: AppColors.brandWhite,
              borderRadius: BorderRadius.circular(AppRadius.full),
              child: InkWell(
                borderRadius: BorderRadius.circular(AppRadius.full),
                onTap: onAction,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  child: Text(action!, style: AppTypography.caption(AppColors.brandBlue)),
                ),
              ),
            ),
          ],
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
