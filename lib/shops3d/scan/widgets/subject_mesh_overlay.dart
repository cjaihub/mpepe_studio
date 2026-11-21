import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../shared/theme/app_theme.dart';
import '../scan_coverage.dart';
import '../scan_shape.dart';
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
    this.shape,
    required this.coverage,
    required this.coverageRevision,
    required this.pictureAspect,
    required this.recording,
    required this.name,
    required this.onTapPicture,
  });

  final ValueNotifier<SubjectBox?> subject;

  /// The item's real outline, when the device can find it. The mesh then wraps that shape.
  final ValueNotifier<SubjectShape?>? shape;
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
  SubjectShape? _shape; // smoothed
  double _shapePresence = 0;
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
    final targetShape = widget.shape?.value;
    if (targetShape != null) {
      _shape = _shape == null ? targetShape : _shape!.blend(targetShape, 0.25);
      _shapePresence = math.min(1, _shapePresence + 0.08);
    } else {
      _shapePresence = math.max(0, _shapePresence - 0.05);
      if (_shapePresence == 0) _shape = null;
    }
    // An outline found with no detection box (e.g. a person) still counts as found.
    final locked = (s?.locked ?? false) || (s == null && _shapePresence > 0.6);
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
            final useShape = _shape != null && _shapePresence > 0.05;
            final rect = useShape
                ? map.rectToScreen(_shape!.bounds)
                : (_shown == null ? null : map.rectToScreen(_shown!));
            final locked = (s?.locked ?? false) || (useShape && _shapePresence > 0.6);
            final presence = useShape ? _shapePresence : _presence;
            return Stack(fit: StackFit.expand, children: [
              if (useShape)
                CustomPaint(
                  painter: _ShapeMeshPainter(
                    shape: _shape!,
                    map: map,
                    presence: _shapePresence,
                    phase: _loop.value,
                    columns: _columns(),
                  ),
                ),
              CustomPaint(
                painter: _MeshPainter(
                  rect: rect,
                  presence: presence,
                  phase: _loop.value,
                  locked: locked,
                  meshInside: !useShape,
                  lockPulse: _lockPulse.isAnimating ? _lockPulse.value : 1,
                  columns: _columns(),
                  recording: widget.recording,
                  tapAt: _ripple.isAnimating ? _tapAt : null,
                  tapProgress: _ripple.value,
                  tapHit: _tapHit,
                ),
              ),
              if (rect != null && presence > 0.3)
                Positioned(
                  left: rect.left.clamp(12, c.maxWidth - 180),
                  top: (rect.top - 34).clamp(90, c.maxHeight - 300),
                  child: Opacity(opacity: presence, child: _Label(name: widget.name, locked: locked)),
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
    this.meshInside = true,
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

  /// False when the shape painter draws the mesh: only brackets are drawn here.
  final bool meshInside;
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
    if (r != null && presence > 0) {
      if (meshInside) {
        _mesh(canvas, r);
      } else {
        _brackets(canvas, r, presence);
      }
    }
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

    _brackets(canvas, r, a);
  }

  /// Lock-on corner brackets (pulse once when the item locks).
  void _brackets(Canvas canvas, Rect r, double a) {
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

/// Mesh in the item's own shape: a lattice drawn only inside the outline, bulged by how
/// deep each point is inside it so it reads as a 3D shell, with a glowing silhouette edge.
/// Columns light up as each side is filmed, and a sweep runs top to bottom.
class _ShapeMeshPainter extends CustomPainter {
  _ShapeMeshPainter({required this.shape, required this.map, required this.presence, required this.phase, required this.columns});

  final SubjectShape shape;
  final PreviewMapping map;
  final double presence;
  final double phase;
  final List<bool> columns;

  static const _step = 3; // lattice every 3 cells

  @override
  void paint(Canvas canvas, Size size) {
    final a = presence;
    final b = shape.bounds;
    final cx = b.center.dx, cy = b.center.dy;
    final sweepV = b.top + Curves.easeInOut.transform(phase) * b.height;
    double glow(double v) => math.max(0, 1 - (v - sweepV).abs() / (b.height * 0.18 + 1e-6));
    int col(double u) => (((u - b.left) / (b.width + 1e-6)) * columns.length).floor().clamp(0, columns.length - 1);

    Offset vertex(int c, int r) {
      final u = (c + 0.5) / shape.cols, v = (r + 0.5) / shape.rows;
      final d = shape.depthAt(c, r);
      // Push outward from the middle and lift a little with depth: a rounded shell.
      final pu = u + (u - cx) * 0.18 * d;
      final pv = v + (v - cy) * 0.06 * d - 0.012 * d;
      return map.toScreen(Offset(pu, pv));
    }

    // Filmed sides: soft fill of the cells in lit columns.
    final fillPath = Path();
    final cw = map.rectToScreen(Rect.fromLTWH(0, 0, 1 / shape.cols, 1 / shape.rows)).size;
    for (var r = 0; r < shape.rows; r++) {
      for (var c = 0; c < shape.cols; c++) {
        if (!shape.isIn(c, r)) continue;
        if (!columns[col((c + 0.5) / shape.cols)]) continue;
        final p = vertex(c, r);
        fillPath.addRect(Rect.fromCenter(center: p, width: cw.width + 0.6, height: cw.height + 0.6));
      }
    }
    canvas.drawPath(fillPath, Paint()..color = AppColors.brandBlue.withValues(alpha: 0.28 * a));

    // Lattice.
    final dim = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final lit = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    final dots = Paint();
    for (var r = 0; r < shape.rows; r += _step) {
      for (var c = 0; c < shape.cols; c += _step) {
        if (!shape.isIn(c, r)) continue;
        final p = vertex(c, r);
        final v = (r + 0.5) / shape.rows;
        final g = glow(v);
        final on = columns[col((c + 0.5) / shape.cols)];
        final paint = on ? lit : dim;
        paint.color = (on ? AppColors.brandBlue : AppColors.brandWhite).withValues(alpha: a * (on ? 0.8 : 0.28 + 0.55 * g));
        if (shape.isIn(c + _step, r)) canvas.drawLine(p, vertex(c + _step, r), paint);
        if (shape.isIn(c, r + _step)) canvas.drawLine(p, vertex(c, r + _step), paint);
        if (g > 0.05) {
          dots.color = AppColors.brandWhite.withValues(alpha: a * g);
          canvas.drawCircle(p, 1.2 + 1.8 * g, dots);
        }
      }
    }

    // Silhouette edge.
    final edge = Path();
    for (var r = 0; r < shape.rows; r++) {
      for (var c = 0; c < shape.cols; c++) {
        if (!shape.isIn(c, r)) continue;
        final border = !shape.isIn(c - 1, r) || !shape.isIn(c + 1, r) || !shape.isIn(c, r - 1) || !shape.isIn(c, r + 1);
        if (border) edge.addOval(Rect.fromCircle(center: vertex(c, r), radius: 1.6));
      }
    }
    canvas.drawPath(
      edge,
      Paint()
        ..color = AppColors.brandWhite.withValues(alpha: 0.35 * a)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
    );
    canvas.drawPath(edge, Paint()..color = AppColors.brandWhite.withValues(alpha: 0.85 * a));
  }

  @override
  bool shouldRepaint(_ShapeMeshPainter old) => true;
}
