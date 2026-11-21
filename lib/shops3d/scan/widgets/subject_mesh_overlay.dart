import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../shared/theme/app_theme.dart';
import '../scan_coverage.dart';
import '../scan_subject.dart';

/// Maps 0–1 upright-picture coordinates to the screen when the camera preview fills the
/// screen with [BoxFit.cover] (and back, for taps).
class PreviewMapping {
  const PreviewMapping(this.screen, this.pictureAspect);

  final Size screen;

  /// Upright picture width / height (portrait phones: < 1).
  final double pictureAspect;

  Rect get _shown {
    final scale = math.max(screen.width / pictureAspect, screen.height);
    final w = pictureAspect * scale, h = scale;
    return Rect.fromLTWH((screen.width - w) / 2, (screen.height - h) / 2, w, h);
  }

  Offset toScreen(Offset p) {
    final r = _shown;
    return Offset(r.left + p.dx * r.width, r.top + p.dy * r.height);
  }

  Rect rectToScreen(Rect r) => Rect.fromPoints(toScreen(r.topLeft), toScreen(r.bottomRight));

  Offset toPicture(Offset s) {
    final r = _shown;
    return Offset((s.dx - r.left) / r.width, (s.dy - r.top) / r.height);
  }
}

/// Live layer over the camera: a wireframe mesh that hugs the detected item, a scanning
/// sweep, mesh columns that light up as each side is filmed, lock-on brackets, and a ripple
/// where the seller taps to choose a different item.
class SubjectMeshOverlay extends StatefulWidget {
  const SubjectMeshOverlay({
    super.key,
    required this.subject,
    required this.coverage,
    required this.coverageRevision,
    required this.pictureAspect,
    required this.recording,
    required this.name,
    required this.onTapPicture,
  });

  final ValueNotifier<SubjectBox?> subject;
  final ScanCoverage coverage;
  final int coverageRevision;
  final double pictureAspect;
  final bool recording;

  /// What we call the item on the label ("Grey sofa").
  final String name;

  /// Tap at a 0–1 picture point. Returns true when an item was there.
  final bool Function(Offset picturePoint) onTapPicture;

  @override
  State<SubjectMeshOverlay> createState() => _SubjectMeshOverlayState();
}

class _SubjectMeshOverlayState extends State<SubjectMeshOverlay> with TickerProviderStateMixin {
  late final _loop = AnimationController(vsync: this, duration: const Duration(milliseconds: 2400))..repeat();
  late final _ripple = AnimationController(vsync: this, duration: const Duration(milliseconds: 650));
  late final _lockPulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 500));
  Rect? _shown; // smoothed, in picture units
  bool _wasLocked = false;
  double _presence = 0; // fades the mesh in/out
  Offset? _tapAt;
  bool _tapHit = false;

  @override
  void initState() {
    super.initState();
    _loop.addListener(_step);
  }

  @override
  void dispose() {
    _loop.dispose();
    _ripple.dispose();
    _lockPulse.dispose();
    super.dispose();
  }

  void _step() {
    final s = widget.subject.value;
    final target = s?.box;
    if (target != null) {
      _shown = _shown == null ? target : Rect.lerp(_shown, target, 0.22);
      _presence = math.min(1, _presence + 0.08);
    } else {
      _presence = math.max(0, _presence - 0.04);
    }
    final locked = s?.locked ?? false;
    if (locked && !_wasLocked) _lockPulse.forward(from: 0);
    _wasLocked = locked;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final map = PreviewMapping(c.biggest, widget.pictureAspect);
      return GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTapUp: (d) {
          final hit = widget.onTapPicture(map.toPicture(d.localPosition));
          setState(() {
            _tapAt = d.localPosition;
            _tapHit = hit;
          });
          _ripple.forward(from: 0);
        },
        child: AnimatedBuilder(
          animation: Listenable.merge([_loop, _ripple, _lockPulse]),
          builder: (context, _) {
            final s = widget.subject.value;
            final rect = _shown == null ? null : map.rectToScreen(_shown!);
            return Stack(fit: StackFit.expand, children: [
              CustomPaint(
                painter: _MeshPainter(
                  rect: rect,
                  presence: _presence,
                  phase: _loop.value,
                  locked: s?.locked ?? false,
                  lockPulse: _lockPulse.isAnimating ? _lockPulse.value : 1,
                  columns: _columns(),
                  recording: widget.recording,
                  tapAt: _ripple.isAnimating ? _tapAt : null,
                  tapProgress: _ripple.value,
                  tapHit: _tapHit,
                ),
              ),
              if (rect != null && _presence > 0.3)
                Positioned(
                  left: rect.left.clamp(12, c.maxWidth - 180),
                  top: (rect.top - 34).clamp(90, c.maxHeight - 300),
                  child: Opacity(opacity: _presence, child: _Label(name: widget.name, locked: s?.locked ?? false)),
                ),
            ]);
          },
        ),
      );
    });
  }

  /// 12 mesh columns, each lit when the matching two azimuth bins have frames.
  List<bool> _columns() {
    const n = 12;
    final per = ScanCoverage.azimuthBins ~/ n;
    return [
      for (var i = 0; i < n; i++)
        [for (var k = 0; k < per; k++) widget.coverage.binFilled(i * per + k)].any((f) => f),
    ];
  }
}

class _Label extends StatelessWidget {
  const _Label({required this.name, required this.locked});
  final String name;
  final bool locked;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: locked ? AppColors.brandBlue.withValues(alpha: 0.9) : AppColors.brandBlack.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(AppRadius.full),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(locked ? Icons.check_circle_rounded : Icons.center_focus_weak_rounded, size: 14, color: AppColors.brandWhite),
          const SizedBox(width: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 140),
            child: Text(
              locked ? name : 'Finding the item…',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.caption(AppColors.brandWhite),
            ),
          ),
        ]),
      );
}

class _MeshPainter extends CustomPainter {
  _MeshPainter({
    required this.rect,
    required this.presence,
    required this.phase,
    required this.locked,
    required this.lockPulse,
    required this.columns,
    required this.recording,
    required this.tapAt,
    required this.tapProgress,
    required this.tapHit,
  });

  final Rect? rect;
  final double presence;
  final double phase;
  final bool locked;
  final double lockPulse;
  final List<bool> columns;
  final bool recording;
  final Offset? tapAt;
  final double tapProgress;
  final bool tapHit;

  static const _rows = 7;

  @override
  void paint(Canvas canvas, Size size) {
    final r = rect;
    if (r != null && presence > 0) _mesh(canvas, r);
    if (tapAt != null) {
      final p = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = (tapHit ? AppColors.brandBlue : AppColors.brandWhite).withValues(alpha: (1 - tapProgress) * 0.9);
      canvas.drawCircle(tapAt!, 10 + 34 * Curves.easeOut.transform(tapProgress), p);
    }
  }

  /// A curved lattice: rows bow downward and columns bow outward, so the flat box reads as
  /// a 3D shell around the item. Column j's cells fill when that side is filmed.
  void _mesh(Canvas canvas, Rect r) {
    final a = presence;
    final cols = columns.length;
    final bulgeX = r.width * 0.10;
    final bulgeY = r.height * 0.05;

    Offset point(double u, double v) {
      // u, v in 0–1. Outward bulge strongest at mid-height (columns) and mid-width (rows).
      final x = r.left + u * r.width + (u - 0.5) * 2 * bulgeX * math.sin(math.pi * v);
      final y = r.top + v * r.height + bulgeY * math.sin(math.pi * u);
      return Offset(x, y);
    }

    // Filled cells (filmed sides).
    final fill = Paint()..color = AppColors.brandBlue.withValues(alpha: 0.22 * a);
    for (var j = 0; j < cols; j++) {
      if (!columns[j]) continue;
      final u0 = j / cols, u1 = (j + 1) / cols;
      final path = Path()..moveTo(point(u0, 0).dx, point(u0, 0).dy);
      for (var k = 0; k <= 10; k++) {
        final p = point(u1, k / 10);
        path.lineTo(p.dx, p.dy);
      }
      for (var k = 10; k >= 0; k--) {
        final p = point(u0, k / 10);
        path.lineTo(p.dx, p.dy);
      }
      canvas.drawPath(path..close(), fill);
    }

    // Sweep band position (top → bottom, loops).
    final sweepV = Curves.easeInOut.transform(phase);
    double glow(double v) => math.max(0, 1 - (v - sweepV).abs() * 5);

    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    // Rows.
    for (var i = 0; i <= _rows; i++) {
      final v = i / _rows;
      final path = Path();
      for (var k = 0; k <= 16; k++) {
        final p = point(k / 16, v);
        k == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
      }
      line.color = AppColors.brandWhite.withValues(alpha: a * (0.22 + 0.6 * glow(v)));
      canvas.drawPath(path, line);
    }
    // Columns.
    for (var j = 0; j <= cols; j++) {
      final u = j / cols;
      final path = Path();
      for (var k = 0; k <= 16; k++) {
        final p = point(u, k / 16);
        k == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
      }
      final lit = (j < cols && columns[j]) || (j > 0 && columns[j - 1]);
      line.color = (lit ? AppColors.brandBlue : AppColors.brandWhite).withValues(alpha: a * (lit ? 0.75 : 0.22));
      canvas.drawPath(path, line);
    }
    // Vertices sparkle as the sweep passes.
    final dot = Paint();
    for (var i = 0; i <= _rows; i++) {
      final v = i / _rows;
      final g = glow(v);
      if (g <= 0.05) continue;
      for (var j = 0; j <= cols; j++) {
        dot.color = AppColors.brandWhite.withValues(alpha: a * g);
        canvas.drawCircle(point(j / cols, v), 1.2 + 1.6 * g, dot);
      }
    }
    // Sweep band.
    final y = r.top + sweepV * r.height;
    final band = Rect.fromLTRB(r.left - bulgeX, y - 18, r.right + bulgeX, y + 18);
    canvas.drawRect(
      band,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            AppColors.brandBlue.withValues(alpha: 0),
            AppColors.brandBlue.withValues(alpha: 0.35 * a),
            AppColors.brandBlue.withValues(alpha: 0),
          ],
        ).createShader(band),
    );

    // Lock-on corner brackets (pulse once when the item locks).
    final grow = locked ? (1 - lockPulse) * 10 : 0.0;
    final br = r.inflate(6 + grow);
    final len = math.min(br.width, br.height) * 0.16;
    final corner = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = locked ? 3 : 2
      ..strokeCap = StrokeCap.round
      ..color = (locked ? AppColors.brandWhite : AppColors.brandWhite.withValues(alpha: 0.55)).withValues(alpha: a);
    for (final (c, dx, dy) in [
      (br.topLeft, 1.0, 1.0),
      (br.topRight, -1.0, 1.0),
      (br.bottomLeft, 1.0, -1.0),
      (br.bottomRight, -1.0, -1.0),
    ]) {
      canvas.drawLine(c, c + Offset(len * dx, 0), corner);
      canvas.drawLine(c, c + Offset(0, len * dy), corner);
    }
  }

  @override
  bool shouldRepaint(_MeshPainter old) => true; // driven by the animation loop
}
