import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../shared/theme/app_theme.dart';
import '../widgets/stage_style.dart';
import 'splat_page.dart';

/// Photo-real Inspect view: one Gaussian splat rendered in a web view.
///
/// Shows [posterUrl] with a thin progress bar until the first frames are in,
/// and calls [onFailed] when the renderer or the file can't load so the parent
/// can fall back to the 3D model or the photos.
class SplatViewer extends StatefulWidget {
  const SplatViewer({
    super.key,
    required this.url,
    required this.style,
    this.posterUrl,
    this.firstPerson = false,
    this.onFailed,
  });

  final String url;
  final StageStyle style;
  final String? posterUrl;
  final bool firstPerson;
  final VoidCallback? onFailed;

  static bool get supported =>
      !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);

  @override
  State<SplatViewer> createState() => _SplatViewerState();
}

class _SplatViewerState extends State<SplatViewer> {
  WebViewController? _web;
  double _progress = 0;
  bool _ready = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    if (SplatViewer.supported) _start();
  }

  @override
  void didUpdateWidget(SplatViewer old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url || old.firstPerson != widget.firstPerson || old.style.dark != widget.style.dark) {
      _ready = false;
      _failed = false;
      _progress = 0;
      _start();
    }
  }

  String get _bg {
    final c = widget.style.base;
    String h(double v) => (v * 255).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
    return '#${h(c.r)}${h(c.g)}${h(c.b)}';
  }

  void _start() {
    final c = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(widget.style.base)
      ..addJavaScriptChannel('Splat', onMessageReceived: (m) => _onMessage(m.message))
      ..setNavigationDelegate(NavigationDelegate(
        onNavigationRequest: (r) =>
            r.url.startsWith(kSplatPageBase) || r.url == 'about:blank' ? NavigationDecision.navigate : NavigationDecision.prevent,
        onWebResourceError: (e) {
          if (e.isForMainFrame ?? false) _fail();
        },
      ));
    c.loadHtmlString(
      splatPageHtml(url: widget.url, firstPerson: widget.firstPerson, background: _bg),
      baseUrl: kSplatPageBase,
    );
    _web = c;
  }

  void _onMessage(String raw) {
    if (!mounted) return;
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      switch (m['t']) {
        case 'progress':
          final p = (m['p'] as num?)?.toDouble() ?? 0;
          setState(() {
            _progress = p;
            // Progressive load: show the splat once a fair share is in.
            if (p >= 0.35) _ready = true;
          });
        case 'load':
          setState(() => _ready = true);
        case 'error':
          debugPrint('SplatViewer: ${m['m']}');
          _fail();
      }
    } catch (_) {/* ignore malformed bridge messages */}
  }

  void _fail() {
    if (_failed || !mounted) return;
    setState(() => _failed = true);
    widget.onFailed?.call();
  }

  @override
  Widget build(BuildContext context) {
    final web = _web;
    final still = MediaQuery.of(context).disableAnimations;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (web != null && !_failed) WebViewWidget(key: ObjectKey(web), controller: web),
        IgnorePointer(
          ignoring: _ready,
          child: AnimatedOpacity(
            opacity: _ready ? 0 : 1,
            duration: still ? Duration.zero : const Duration(milliseconds: 350),
            child: _Poster(url: widget.posterUrl, style: widget.style),
          ),
        ),
        if (web != null && !_ready && !_failed)
          IgnorePointer(
            child: Align(
              alignment: const Alignment(0, 0.85),
              child: GlassPanel(
                style: widget.style,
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
                          value: _progress > 0 ? _progress : null,
                          minHeight: 3,
                          color: widget.style.accent,
                          backgroundColor: widget.style.hairline,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text('Loading real view', style: AppTypography.caption(widget.style.fgSecondary)),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _Poster extends StatelessWidget {
  const _Poster({required this.url, required this.style});
  final String? url;
  final StageStyle style;

  @override
  Widget build(BuildContext context) {
    final u = url ?? '';
    return ColoredBox(
      color: style.base,
      child: u.startsWith('https://')
          ? Padding(
              padding: const EdgeInsets.all(24),
              child: StageImage(url: u, style: style, fit: BoxFit.contain, cacheWidth: 900),
            )
          : Center(child: Icon(Icons.blur_on_rounded, size: 44, color: style.fgMuted)),
    );
  }
}
