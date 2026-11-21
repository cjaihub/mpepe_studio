import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:model_viewer_plus/model_viewer_plus.dart';
import 'package:webview_flutter/webview_flutter.dart' show WebViewController;

import '../../shared/theme/app_theme.dart';
import '../models/scan_models.dart';
import '../models/shop_models.dart';
import '../viewer/viewer_logic.dart';
import 'stage_style.dart';

/// GLB/GLTF product viewer backed by `<model-viewer>`.
///
/// * [interactive] — rotate, pinch-zoom, tap-to-focus and AR. Off in the
///   swipe feed (the web view would swallow the vertical swipe); the feed
///   opens the full product screen for that.
/// * [live] — when false only the poster image is drawn, so a feed keeps a
///   single web view alive (the visible page) on slower phones.
/// * [part] — which scanned part to show (defaults to the first part with a
///   mesh, i.e. `model3dUrl` on older listings).
/// * [pins] — numbered defect hotspots; [onPin] fires when one is tapped.
/// * Falls back to the product photos when there is no model or it fails.
class Product3DViewer extends StatefulWidget {
  const Product3DViewer({
    super.key,
    required this.product,
    required this.style,
    this.variant,
    this.interactive = false,
    this.live = true,
    this.autoRotate = true,
    this.onVariantsFound,
    this.part,
    this.pins = const [],
    this.onPin,
    this.onWebViewCreated,
    this.onLoaded,
    this.onFailed,
  });

  final ShopProduct product;
  final StageStyle style;
  final ProductVariant? variant;
  final bool interactive;
  final bool live;
  final bool autoRotate;

  /// Material variants found inside the model (for the seller's editor).
  final ValueChanged<List<String>>? onVariantsFound;

  final ScanPart? part;
  final List<DefectPin> pins;
  final ValueChanged<String>? onPin;
  final ValueChanged<WebViewController>? onWebViewCreated;
  final VoidCallback? onLoaded;
  final VoidCallback? onFailed;

  @override
  State<Product3DViewer> createState() => _Product3DViewerState();
}

enum _Load { loading, ready, failed }

class _Product3DViewerState extends State<Product3DViewer> {
  _Load _state = _Load.loading;
  double _progress = 0;
  WebViewController? _web;

  bool get _supported => !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);

  ScanPart? get _part => widget.part ?? feedPart(widget.product);

  @override
  void didUpdateWidget(Product3DViewer old) {
    super.didUpdateWidget(old);
    final oldSrc = (old.part ?? feedPart(old.product))?.glbUrl;
    if (oldSrc != _part?.glbUrl) {
      _state = _Load.loading;
      _progress = 0;
      _web = null;
    } else if (old.variant?.modelVariant != widget.variant?.modelVariant) {
      _applyVariant();
    }
  }

  void _applyVariant() {
    final name = widget.variant?.modelVariant;
    _web?.runJavaScript(
      "var mv=document.querySelector('model-viewer');if(mv){mv.variantName=${jsonEncode(name)};}",
    );
  }

  void _onMessage(String raw) {
    if (!mounted) return;
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      switch (m['t']) {
        case 'progress':
          setState(() => _progress = (m['p'] as num?)?.toDouble() ?? _progress);
        case 'load':
          setState(() => _state = _Load.ready);
          _applyVariant();
          final found = (m['variants'] as List?)?.whereType<String>().toList() ?? const <String>[];
          widget.onVariantsFound?.call(found);
          widget.onLoaded?.call();
        case 'pin':
          final id = m['id'];
          if (id is String) widget.onPin?.call(id);
        case 'error':
          setState(() => _state = _Load.failed);
          widget.onFailed?.call();
      }
    } catch (_) {/* ignore malformed bridge messages */}
  }

  static const _bridgeJs = '''
(function(){
  var mv = document.querySelector('model-viewer');
  if (!mv) return;
  function post(o){ try { Shop3D.postMessage(JSON.stringify(o)); } catch(e) {} }
  mv.addEventListener('progress', function(e){ post({t:'progress', p: e.detail.totalProgress}); });
  mv.addEventListener('load', function(){ post({t:'load', variants: mv.availableVariants || []}); });
  mv.addEventListener('error', function(){ post({t:'error'}); });
  document.querySelectorAll('.ov-pin').forEach(function(b){
    b.addEventListener('click', function(e){ e.stopPropagation(); post({t:'pin', id: b.dataset.id}); });
  });
})();
''';

  static String _hex(Color c) {
    String h(double v) => (v * 255).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
    return '#${h(c.r)}${h(c.g)}${h(c.b)}';
  }

  /// Numbered pins: brand pink dot with a white ring; dims when the spot faces away.
  static final _pinCss = '''
.ov-pin{width:24px;height:24px;border-radius:12px;border:2px solid ${_hex(AppColors.lightBackground)};
background:${_hex(AppColors.brandPink)};color:${_hex(AppColors.lightBackground)};font:800 11px/20px -apple-system,Roboto,sans-serif;
padding:0;box-shadow:0 1px 6px rgba(0,0,0,.35);transition:opacity .2s,transform .2s;transform:translateY(-2px)}
.ov-pin[data-visible]{opacity:1}.ov-pin:not([data-visible]){opacity:.25}
.ov-pin.on{transform:scale(1.25);background:${_hex(AppColors.brandBlue)}}
''';

  @override
  Widget build(BuildContext context) {
    final p = widget.product;
    final part = _part;
    final src = part?.glbUrl;
    final poster = (part?.posterUrl ?? '').startsWith('https://')
        ? part!.posterUrl
        : (p.gallery.isEmpty ? null : p.gallery.first);
    final use3d = src != null && part!.hasMesh && _supported && widget.live && _state != _Load.failed;

    if (!use3d) {
      return _Fallback(
        product: p,
        style: widget.style,
        failed: _state == _Load.failed,
        showSwipe: widget.interactive,
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        ModelViewer(
          key: ValueKey('mv_${p.id}_${part.id}_${src}_${widget.interactive}_${widget.pins.length}'),
          id: 'mv',
          src: src,
          iosSrc: (part.usdzUrl ?? '').startsWith('https://') ? part.usdzUrl : null,
          poster: poster,
          alt: p.name,
          backgroundColor: Colors.transparent,
          loading: Loading.eager,
          reveal: Reveal.auto,
          cameraControls: widget.interactive,
          disableZoom: !widget.interactive,
          disablePan: true,
          disableTap: !widget.interactive,
          autoRotate: widget.autoRotate,
          autoRotateDelay: widget.interactive ? 3000 : 0,
          rotationPerSecond: widget.interactive ? '18deg' : '24deg',
          interactionPrompt: widget.interactive ? InteractionPrompt.auto : InteractionPrompt.none,
          ar: widget.interactive,
          arModes: const ['scene-viewer', 'webxr', 'quick-look'],
          shadowIntensity: 1,
          shadowSoftness: 0.9,
          exposure: widget.style.dark ? 1.05 : 0.95,
          variantName: widget.variant?.modelVariant,
          innerModelViewerHtml: widget.pins.isEmpty ? null : hotspotsHtml(widget.pins),
          relatedCss: widget.pins.isEmpty ? null : _pinCss,
          relatedJs: _bridgeJs,
          javascriptChannels: {
            JavascriptChannel('Shop3D', onMessageReceived: (msg) => _onMessage(msg.message)),
          },
          onWebViewCreated: (c) {
            _web = c;
            widget.onWebViewCreated?.call(c);
          },
        ),
        if (_state == _Load.loading)
          IgnorePointer(
            child: Align(
              alignment: const Alignment(0, 0.85),
              child: _LoadingBar(progress: _progress, style: widget.style),
            ),
          ),
      ],
    );
  }
}

class _LoadingBar extends StatelessWidget {
  const _LoadingBar({required this.progress, required this.style});
  final double progress;
  final StageStyle style;

  @override
  Widget build(BuildContext context) {
    return GlassPanel(
      style: style,
      radius: AppRadius.full,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 70,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.full),
              child: LinearProgressIndicator(
                value: progress > 0 ? progress : null,
                minHeight: 3,
                color: style.accent,
                backgroundColor: style.hairline,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text('Loading 3D', style: AppTypography.caption(style.fgSecondary)),
        ],
      ),
    );
  }
}

/// Photo presentation when there is no model (or it could not load): the
/// product floats gently above the platform; swipe through photos when
/// [showSwipe] is on.
class _Fallback extends StatefulWidget {
  const _Fallback({required this.product, required this.style, required this.failed, required this.showSwipe});
  final ShopProduct product;
  final StageStyle style;
  final bool failed;
  final bool showSwipe;

  @override
  State<_Fallback> createState() => _FallbackState();
}

class _FallbackState extends State<_Fallback> {
  int _page = 0;

  @override
  Widget build(BuildContext context) {
    final images = widget.product.gallery;
    final still = MediaQuery.of(context).disableAnimations;
    Widget frame(String url) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 36, vertical: 12),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.lg),
            child: StageImage(url: url, style: widget.style, fit: BoxFit.contain, cacheWidth: 900),
          ),
        );

    Widget body;
    if (images.isEmpty) {
      body = Center(child: Icon(Icons.view_in_ar_outlined, size: 56, color: widget.style.fgMuted));
    } else if (!widget.showSwipe || images.length == 1) {
      body = frame(images.first);
    } else {
      body = PageView.builder(
        itemCount: images.length,
        onPageChanged: (i) => setState(() => _page = i),
        itemBuilder: (_, i) => frame(images[i]),
      );
    }

    if (!still) {
      body = body
          .animate(onPlay: (c) => c.repeat(reverse: true))
          .moveY(begin: 4, end: -4, duration: 2600.ms, curve: Curves.easeInOut);
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        body,
        if (widget.showSwipe && images.length > 1)
          Align(
            alignment: const Alignment(0, 0.96),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < images.length; i++)
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    margin: const EdgeInsets.symmetric(horizontal: 2.5),
                    width: i == _page ? 14 : 5,
                    height: 5,
                    decoration: BoxDecoration(
                      color: i == _page ? widget.style.accent : widget.style.hairline,
                      borderRadius: BorderRadius.circular(AppRadius.full),
                    ),
                  ),
              ],
            ),
          ),
        if (widget.failed)
          Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('3D view unavailable — showing photos', style: AppTypography.caption(widget.style.fgMuted)),
            ),
          ),
      ],
    );
  }
}
