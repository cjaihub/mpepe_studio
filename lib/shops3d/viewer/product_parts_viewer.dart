import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart' show WebViewController;

import '../../shared/theme/app_theme.dart';
import '../models/scan_models.dart';
import '../models/shop_models.dart';
import '../widgets/product_3d_viewer.dart';
import '../widgets/stage_style.dart';
import 'condition_card.dart';
import 'splat_viewer.dart';
import 'viewer_logic.dart';

/// Lets the Condition card drive the viewer ("show me pin 3").
class PartsViewerController extends ChangeNotifier {
  DefectPin? _request;

  /// Switches to the pin's part in 3D and flies the camera to it.
  void flyTo(DefectPin pin) {
    _request = pin;
    notifyListeners();
  }

  DefectPin? _take() {
    final r = _request;
    _request = null;
    return r;
  }
}

/// Full buyer viewer for the product screen (contract section 6):
///
/// * Part switcher (Outside / Inside / close-ups) when there is more than one part.
/// * Per part: **Inspect** (photo-real splat; interiors look around from the
///   middle) and **3D / AR** (`<model-viewer>` with Scene Viewer / Quick Look).
/// * Confirmed defects as numbered pins; tapping one opens its real photo.
/// * Badges: where the 3D came from, and "x% not filmed".
///
/// Only one web view is alive at a time: switching part or mode replaces it.
/// Anything that fails to load falls back to the next lighter view, then photos.
class ProductPartsViewer extends StatefulWidget {
  const ProductPartsViewer({
    super.key,
    required this.product,
    required this.style,
    this.variant,
    this.autoRotate = true,
    this.controller,
    this.textures,
  });

  final ShopProduct product;
  final StageStyle style;
  final ProductVariant? variant;

  /// Material textures the buyer picked (customization); null = the product's own.
  final List<ProductTexture>? textures;
  final bool autoRotate;
  final PartsViewerController? controller;

  @override
  State<ProductPartsViewer> createState() => _ProductPartsViewerState();
}

class _ProductPartsViewerState extends State<ProductPartsViewer> {
  String? _partId;
  ViewMode? _mode;
  final Set<String> _failed = {}; // "partId/mode"
  WebViewController? _web;
  bool _loaded = false;
  DefectPin? _pendingFly;

  List<ScanPart> get _parts => viewerParts(widget.product);

  ScanPart? get _part {
    final parts = _parts;
    if (parts.isEmpty) return null;
    return parts.firstWhere((p) => p.id == _partId, orElse: () => parts.first);
  }

  List<ViewMode> _usable(ScanPart part) =>
      [for (final m in modesFor(part)) if (!_failed.contains('${part.id}/${m.name}')) m];

  ViewMode? _modeFor(ScanPart part) {
    final usable = _usable(part);
    if (usable.isEmpty) return null;
    final m = _mode ?? initialMode(part);
    return usable.contains(m) ? m : usable.first;
  }

  @override
  void initState() {
    super.initState();
    widget.controller?.addListener(_onControl);
  }

  @override
  void didUpdateWidget(ProductPartsViewer old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller?.removeListener(_onControl);
      widget.controller?.addListener(_onControl);
    }
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_onControl);
    super.dispose();
  }

  void _onControl() {
    final pin = widget.controller?._take();
    if (pin == null || !pin.onModel) return;
    final part = _parts.where((p) => p.id == pin.defect.partId).firstOrNull;
    if (part == null || !part.hasMesh) return;
    final switching = part.id != _part?.id || _modeFor(part) != ViewMode.model;
    if (switching) {
      setState(() {
        _partId = part.id;
        _mode = ViewMode.model;
        _loaded = false;
        _web = null;
        _pendingFly = pin;
      });
    } else if (_loaded) {
      _web?.runJavaScript(flyToJs(pin));
    } else {
      _pendingFly = pin;
    }
  }

  void _selectPart(ScanPart part) {
    if (part.id == _part?.id) return;
    HapticFeedback.selectionClick();
    setState(() {
      _partId = part.id;
      _mode = null; // each part opens in its own best mode
      _loaded = false;
      _web = null;
    });
  }

  void _selectMode(ViewMode m) {
    HapticFeedback.selectionClick();
    setState(() {
      _mode = m;
      _loaded = false;
      _web = null;
    });
  }

  void _markFailed(ScanPart part, ViewMode m) {
    if (!mounted) return;
    setState(() {
      _failed.add('${part.id}/${m.name}');
      _loaded = false;
      _web = null;
    });
  }

  void _onPin(String id) {
    final pin = numberedPins(widget.product).where((p) => p.defect.id == id).firstOrNull;
    if (pin == null) return;
    HapticFeedback.lightImpact();
    showDefectSheet(context, pin, widget.style);
  }

  @override
  Widget build(BuildContext context) {
    final parts = _parts;
    final part = _part;
    final mode = part == null ? null : _modeFor(part);
    final allPins = numberedPins(widget.product);

    Widget stage;
    if (part == null || mode == null) {
      // No 3D, or every view of this part failed: the photo fallback.
      stage = Product3DViewer(product: widget.product, style: widget.style, variant: widget.variant, textures: widget.textures, interactive: true, live: false);
    } else if (mode == ViewMode.inspect) {
      stage = SplatViewer(
        key: ValueKey('splat_${part.id}_${part.splatUrl}'),
        url: part.splatUrl!,
        style: widget.style,
        posterUrl: part.posterUrl ?? (widget.product.gallery.isEmpty ? null : widget.product.gallery.first),
        firstPerson: part.kind == ScanPartKind.interior,
        onFailed: () => _markFailed(part, ViewMode.inspect),
      );
    } else {
      stage = Product3DViewer(
        key: ValueKey('mesh_${part.id}'),
        product: widget.product,
        part: part,
        style: widget.style,
        variant: widget.variant,
        textures: widget.textures,
        interactive: true,
        autoRotate: widget.autoRotate && part.kind != ScanPartKind.interior,
        pins: pinsOnPart(allPins, part.id),
        onPin: _onPin,
        onWebViewCreated: (c) => _web = c,
        onLoaded: () {
          _loaded = true;
          final fly = _pendingFly;
          _pendingFly = null;
          if (fly != null) _web?.runJavaScript(flyToJs(fly));
        },
        onFailed: () => _markFailed(part, ViewMode.model),
      );
    }

    final source = widget.product.modelSource;
    final notFilmed = part == null ? null : notFilmedLabel(part.notFilmedRatio);
    final modes = part == null ? const <ViewMode>[] : _usable(part);
    final pinsHere = part == null ? 0 : pinsOnPart(allPins, part.id).length;

    return Stack(
      fit: StackFit.expand,
      children: [
        AnimatedSwitcher(
          duration: MediaQuery.of(context).disableAnimations ? Duration.zero : const Duration(milliseconds: 220),
          child: KeyedSubtree(key: ValueKey('${part?.id}/${mode?.name}'), child: stage),
        ),
        // Badges, top-left: quiet, never over the middle of the model.
        if (source != null || notFilmed != null)
          Positioned(
            top: 6,
            left: 10,
            right: 10,
            child: IgnorePointer(
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  if (source != null) _Badge(style: widget.style, icon: _sourceIcon(source), label: source.label),
                  if (notFilmed != null)
                    _Badge(
                      style: widget.style,
                      icon: Icons.auto_fix_high_outlined,
                      label: notFilmed,
                      tooltip: 'Parts the camera never saw were filled in by AI.',
                    ),
                ],
              ),
            ),
          ),
        // Controls, bottom: part chips, then the mode toggle.
        Positioned(
          left: 0,
          right: 0,
          bottom: 22,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (parts.length > 1) ...[
                _PartSwitcher(parts: parts, selected: part, style: widget.style, onPick: _selectPart),
                const SizedBox(height: 8),
              ],
              if (modes.length > 1 && mode != null) _ModeToggle(modes: modes, selected: mode, style: widget.style, onPick: _selectMode),
              if (mode == ViewMode.inspect && pinsHere > 0) ...[
                const SizedBox(height: 6),
                Text('Marks show in 3D view', style: AppTypography.caption(widget.style.fgMuted)),
              ],
            ],
          ),
        ),
      ],
    );
  }

  IconData _sourceIcon(ModelSource s) => switch (s) {
        ModelSource.scan => Icons.videocam_outlined,
        ModelSource.library => Icons.inventory_2_outlined,
        ModelSource.ai => Icons.auto_awesome_outlined,
        ModelSource.upload => Icons.upload_file_outlined,
      };
}

class _Badge extends StatelessWidget {
  const _Badge({required this.style, required this.icon, required this.label, this.tooltip});
  final StageStyle style;
  final IconData icon;
  final String label;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final body = GlassPanel(
      style: style,
      radius: AppRadius.full,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: style.fgSecondary),
          const SizedBox(width: 4),
          Text(label, style: AppTypography.caption(style.fgSecondary).copyWith(fontSize: 10.5)),
        ],
      ),
    );
    return Semantics(label: tooltip == null ? label : '$label. $tooltip', child: ExcludeSemantics(child: body));
  }
}

class _PartSwitcher extends StatelessWidget {
  const _PartSwitcher({required this.parts, required this.selected, required this.style, required this.onPick});
  final List<ScanPart> parts;
  final ScanPart? selected;
  final StageStyle style;
  final ValueChanged<ScanPart> onPick;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 32,
      child: Center(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final p in parts) ...[
                Semantics(
                  button: true,
                  selected: p.id == selected?.id,
                  child: GestureDetector(
                    onTap: () => onPick(p),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                        color: p.id == selected?.id ? style.accent : style.glassStrong,
                        borderRadius: BorderRadius.circular(AppRadius.full),
                        border: Border.all(color: p.id == selected?.id ? style.accent : style.hairline),
                      ),
                      child: Text(
                        partLabel(p),
                        style: AppTypography.small(p.id == selected?.id ? AppColors.lightBackground : style.fg)
                            .copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ModeToggle extends StatelessWidget {
  const _ModeToggle({required this.modes, required this.selected, required this.style, required this.onPick});
  final List<ViewMode> modes;
  final ViewMode selected;
  final StageStyle style;
  final ValueChanged<ViewMode> onPick;

  @override
  Widget build(BuildContext context) {
    return GlassPanel(
      style: style,
      radius: AppRadius.full,
      padding: const EdgeInsets.all(3),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final m in modes)
            Semantics(
              button: true,
              selected: m == selected,
              child: GestureDetector(
                onTap: m == selected ? null : () => onPick(m),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                  decoration: BoxDecoration(
                    color: m == selected ? style.accent : Colors.transparent,
                    borderRadius: BorderRadius.circular(AppRadius.full),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(m == ViewMode.inspect ? Icons.blur_on_rounded : Icons.view_in_ar_rounded,
                          size: 13, color: m == selected ? AppColors.lightBackground : style.fgSecondary),
                      const SizedBox(width: 4),
                      Text(m.label,
                          style: AppTypography.small(m == selected ? AppColors.lightBackground : style.fgSecondary)
                              .copyWith(fontWeight: FontWeight.w600)),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
