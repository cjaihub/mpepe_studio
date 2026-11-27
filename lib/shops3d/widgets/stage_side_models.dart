import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:model_viewer_plus/model_viewer_plus.dart';
import 'package:webview_flutter/webview_flutter.dart' show WebViewController;

import '../models/shop_models.dart';
import '../viewer/viewer_logic.dart';
import 'stage_style.dart';

/// Where one side product stands inside the carousel box (logical pixels).
@immutable
class SideModelSlot {
  const SideModelSlot({required this.product, required this.rect});

  final ShopProduct product;
  final Rect rect;

  String? get src => sideModelUrl(product);

  Map<String, Object?> toJson() => {
        'src': src,
        'x': rect.left.roundToDouble(),
        'y': rect.top.roundToDouble(),
        'w': rect.width.roundToDouble(),
        'h': rect.height.roundToDouble(),
      };
}

/// The light model file a side product shows (never the HD one), or null.
String? sideModelUrl(ShopProduct p) {
  final part = feedPart(p);
  final src = part?.glbUrl;
  return part != null && part.hasMesh && (src ?? '').startsWith('https://') ? src : null;
}

/// Whether small side models can be drawn here (a real phone web view).
bool get sideModelsSupported =>
    !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);

/// The two small products either side of the stage, drawn as real 3D in
/// ONE shared web view (one page, one renderer) so the phone never runs a web
/// view per product. They spin slowly and take no touches: only the centre
/// product is interactive. [onReady] / [onFailed] report per model file so the
/// carousel shows each product's photo until its model is on screen.
class StageSideModels extends StatefulWidget {
  const StageSideModels({
    super.key,
    required this.left,
    required this.right,
    required this.style,
    required this.onReady,
    required this.onFailed,
  });

  final SideModelSlot? left;
  final SideModelSlot? right;
  final StageStyle style;
  final ValueChanged<String> onReady;
  final ValueChanged<String> onFailed;

  /// Tests have no web view; they turn it off and check the layout.
  @visibleForTesting
  static bool debugWebView = true;

  @override
  State<StageSideModels> createState() => _StageSideModelsState();
}

class _StageSideModelsState extends State<StageSideModels> {
  WebViewController? _web;

  // The page is built once; later changes go in through JavaScript.
  late final String _firstSrc = (widget.left?.src ?? widget.right?.src)!;
  late final String _js = _pageJs(_config(widget));

  static Map<String, Object?> _config(StageSideModels w) => {'L': w.left?.toJson(), 'R': w.right?.toJson()};

  @override
  void didUpdateWidget(StageSideModels old) {
    super.didUpdateWidget(old);
    final now = jsonEncode(_config(widget));
    if (now != jsonEncode(_config(old))) _web?.runJavaScript('window.ovSide&&window.ovSide($now);');
  }

  void _onMessage(String raw) {
    if (!mounted) return;
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      final src = m['src'];
      if (src is! String) return;
      if (m['t'] == 'load') widget.onReady(src);
      if (m['t'] == 'error') widget.onFailed(src);
    } catch (_) {/* ignore malformed bridge messages */}
  }

  static String _pageJs(Map<String, Object?> init) => '''
(function(){
  var a = document.querySelector('model-viewer');
  if (!a) return;
  var b = a.cloneNode(false);
  a.id = 'L'; b.id = 'R';
  a.parentNode.appendChild(b);
  function post(o){ try { Side3D.postMessage(JSON.stringify(o)); } catch(e) {} }
  [a, b].forEach(function(m){
    m.addEventListener('load', function(){ post({t:'load', src: m.getAttribute('src')}); });
    m.addEventListener('error', function(){ post({t:'error', src: m.getAttribute('src')}); });
  });
  window.ovSide = function(c){
    ['L','R'].forEach(function(k){
      var m = document.getElementById(k), s = c[k];
      if (!m) return;
      if (!s || !s.src) { m.style.display = 'none'; return; }
      m.style.display = 'block';
      m.style.left = s.x + 'px'; m.style.top = s.y + 'px';
      m.style.width = s.w + 'px'; m.style.height = s.h + 'px';
      if (m.getAttribute('src') !== s.src) m.setAttribute('src', s.src);
    });
  };
  window.ovSide(${jsonEncode(init)});
})();
''';

  static const _css = '''
html,body{background:transparent;overflow:hidden;position:relative}
#L,#R{position:absolute;margin:0}
''';

  @override
  Widget build(BuildContext context) {
    if (!StageSideModels.debugWebView) return const SizedBox.expand();
    return IgnorePointer(
      child: ModelViewer(
        id: 'mv',
        src: _firstSrc,
        backgroundColor: Colors.transparent,
        loading: Loading.eager,
        reveal: Reveal.auto,
        cameraControls: false,
        disableZoom: true,
        disablePan: true,
        disableTap: true,
        autoRotate: true,
        autoRotateDelay: 0,
        rotationPerSecond: '20deg',
        interactionPrompt: InteractionPrompt.none,
        ar: false,
        shadowIntensity: 0.8,
        shadowSoftness: 1,
        exposure: widget.style.dark ? 1.0 : 0.92,
        relatedCss: _css,
        relatedJs: _js,
        javascriptChannels: {
          JavascriptChannel('Side3D', onMessageReceived: (msg) => _onMessage(msg.message)),
        },
        onWebViewCreated: (c) => _web = c,
      ),
    );
  }
}

/// Holds the side view back until the stage has settled for a moment, so the
/// centre product's own 3D loads first.
class DelayedGate extends StatefulWidget {
  const DelayedGate({super.key, required this.delay, required this.child});

  final Duration delay;
  final Widget child;

  @override
  State<DelayedGate> createState() => _DelayedGateState();
}

class _DelayedGateState extends State<DelayedGate> {
  Timer? _t;
  bool _open = false;

  @override
  void initState() {
    super.initState();
    _t = Timer(widget.delay, () {
      if (mounted) setState(() => _open = true);
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _open ? widget.child : const SizedBox.shrink();
}
