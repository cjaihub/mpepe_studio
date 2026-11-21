import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:model_viewer_plus/model_viewer_plus.dart';
import 'package:webview_flutter/webview_flutter.dart' show WebViewController;

import '../../shared/theme/app_theme.dart';
import '../models/scan_models.dart';

/// Where a pin sits on the model, in `<model-viewer>` hotspot format.
@immutable
class PinSpot {
  final String position;
  final String normal;
  const PinSpot(this.position, this.normal);
}

/// Parses a `{t:'hit', position, normal}` bridge message. Both must be three finite numbers.
PinSpot? parsePinMessage(String raw) {
  try {
    final m = jsonDecode(raw);
    if (m is! Map || m['t'] != 'hit') return null;
    final p = _vec(m['position']), n = _vec(m['normal']);
    return p == null || n == null ? null : PinSpot(p, n);
  } catch (_) {
    return null;
  }
}

String? _vec(Object? v) {
  if (v is! String) return null;
  final parts = v.trim().split(RegExp(r'\s+'));
  if (parts.length != 3) return null;
  final nums = parts.map(double.tryParse).toList();
  if (nums.any((x) => x == null || !x.isFinite)) return null;
  return nums.map((x) => x!.toStringAsFixed(4)).join(' ');
}

/// Full-screen seller view: rotate the model, tap where the defect is, save.
/// Pops with a [PinSpot], or null when the seller backs out.
class PinPlacementScreen extends StatefulWidget {
  const PinPlacementScreen({
    super.key,
    required this.glbUrl,
    required this.defect,
    this.iosUrl,
    this.otherPins = const [],
  });

  final String glbUrl;
  final String? iosUrl;
  final ProductDefect defect;

  /// Pins already placed on this part, drawn faded for context.
  final List<ProductDefect> otherPins;

  static Future<PinSpot?> open(
    BuildContext context, {
    required String glbUrl,
    String? iosUrl,
    required ProductDefect defect,
    List<ProductDefect> otherPins = const [],
  }) =>
      Navigator.of(context).push<PinSpot>(MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => PinPlacementScreen(glbUrl: glbUrl, iosUrl: iosUrl, defect: defect, otherPins: otherPins),
      ));

  @override
  State<PinPlacementScreen> createState() => _PinPlacementScreenState();
}

class _PinPlacementScreenState extends State<PinPlacementScreen> {
  WebViewController? _web;
  bool _loaded = false;
  bool _failed = false;
  PinSpot? _spot;

  bool get _supported => !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);

  @override
  void initState() {
    super.initState();
    final d = widget.defect;
    if (d.pinned) _spot = PinSpot(d.position!, d.normal!);
  }

  void _onMessage(String raw) {
    if (!mounted) return;
    final spot = parsePinMessage(raw);
    if (spot != null) {
      HapticFeedback.selectionClick();
      setState(() => _spot = spot);
      _drawPins();
      return;
    }
    try {
      final m = jsonDecode(raw) as Map;
      if (m['t'] == 'load') {
        setState(() => _loaded = true);
        _drawPins();
      } else if (m['t'] == 'error') {
        setState(() => _failed = true);
      }
    } catch (_) {/* ignore malformed bridge messages */}
  }

  void _drawPins() {
    final pins = [
      for (final (i, d) in widget.otherPins.indexed)
        if (d.pinned && d.id != widget.defect.id) {'p': d.position, 'n': d.normal, 'label': '${i + 1}', 'active': false},
      if (_spot != null) {'p': _spot!.position, 'n': _spot!.normal, 'label': '', 'active': true},
    ];
    _web?.runJavaScript('window.oneovaPins && window.oneovaPins(${jsonEncode(pins)});');
  }

  // Taps (not drags) on the model report the surface point under the finger.
  static String _bridgeJs(String accent, String muted) => '''
(function(){
  var mv = document.querySelector('model-viewer');
  if (!mv) return;
  function post(o){ try { PinBridge.postMessage(JSON.stringify(o)); } catch(e) {} }
  function fmt(v){ return [v.x, v.y, v.z].map(function(n){ return n.toFixed(4); }).join(' '); }
  var down = null;
  mv.addEventListener('pointerdown', function(e){ down = {x: e.clientX, y: e.clientY, t: Date.now()}; });
  mv.addEventListener('pointerup', function(e){
    if (!down) return;
    var moved = Math.abs(e.clientX - down.x) + Math.abs(e.clientY - down.y);
    var quick = Date.now() - down.t < 450;
    down = null;
    if (moved > 10 || !quick) return;
    var rect = mv.getBoundingClientRect();
    var hit = mv.positionAndNormalFromPoint(e.clientX - rect.left, e.clientY - rect.top);
    if (hit) post({t: 'hit', position: fmt(hit.position), normal: fmt(hit.normal)});
  });
  mv.addEventListener('load', function(){ post({t: 'load'}); });
  mv.addEventListener('error', function(){ post({t: 'error'}); });
  window.oneovaPins = function(list){
    Array.prototype.slice.call(mv.querySelectorAll('[data-oneova-pin]')).forEach(function(b){ b.remove(); });
    list.forEach(function(p, i){
      var b = document.createElement('div');
      b.setAttribute('slot', 'hotspot-oneova-' + i);
      b.setAttribute('data-oneova-pin', '1');
      b.setAttribute('data-position', p.p);
      b.setAttribute('data-normal', p.n);
      var size = p.active ? 22 : 18;
      b.style.cssText = 'width:' + size + 'px;height:' + size + 'px;border-radius:50%;display:flex;align-items:center;' +
        'justify-content:center;font:600 11px system-ui;color:#fff;pointer-events:none;border:2px solid #fff;' +
        'box-shadow:0 1px 4px rgba(0,0,0,.35);background:' + (p.active ? '$accent' : '$muted') + ';' +
        (p.active ? '' : 'opacity:.75;');
      b.textContent = p.label;
      mv.appendChild(b);
    });
  };
})();
''';

  static String _css(Color c) => '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.bg,
      appBar: AppBar(
        backgroundColor: context.bg,
        surfaceTintColor: Colors.transparent,
        toolbarHeight: 50,
        leading: IconButton(
          tooltip: 'Back',
          icon: Icon(Icons.close_rounded, color: context.textPrimary),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text('Place the pin', style: AppTypography.pageTitle(context.textPrimary)),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: FilledButton(
              key: const ValueKey('pin-save'),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.brandBlue,
                foregroundColor: Colors.white,
                minimumSize: const Size(0, 36),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
              ),
              onPressed: _spot == null ? null : () => Navigator.of(context).pop(_spot),
              child: const Text('Save pin'),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Row(
              children: [
                const Icon(Icons.push_pin_outlined, size: 16, color: AppColors.brandPink),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    widget.defect.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.callout(context.textPrimary),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: !_supported || _failed
                ? _message(_failed ? "The 3D model didn't load. Try again later." : 'Pins can be placed on a phone.')
                : Stack(
                    fit: StackFit.expand,
                    children: [
                      ModelViewer(
                        id: 'pinmv',
                        src: widget.glbUrl,
                        iosSrc: widget.iosUrl,
                        alt: widget.defect.label,
                        backgroundColor: Colors.transparent,
                        loading: Loading.eager,
                        cameraControls: true,
                        disablePan: true,
                        autoRotate: false,
                        interactionPrompt: InteractionPrompt.none,
                        shadowIntensity: 0.6,
                        relatedJs: _bridgeJs(_css(AppColors.brandPink), _css(AppColors.brandBlue)),
                        javascriptChannels: {
                          JavascriptChannel('PinBridge', onMessageReceived: (m) => _onMessage(m.message)),
                        },
                        onWebViewCreated: (c) => _web = c,
                      ),
                      if (!_loaded)
                        const Center(child: CircularProgressIndicator(color: AppColors.brandBlue, strokeWidth: 2)),
                    ],
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
              child: Text(
                _spot == null
                    ? 'Turn the model, then tap the exact spot.'
                    : 'Pin placed. Tap somewhere else to move it.',
                textAlign: TextAlign.center,
                style: AppTypography.small(context.textSecondary),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _message(String text) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(text, textAlign: TextAlign.center, style: AppTypography.callout(context.textSecondary)),
        ),
      );
}
