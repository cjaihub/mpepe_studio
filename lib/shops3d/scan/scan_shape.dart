import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:google_mlkit_subject_segmentation/google_mlkit_subject_segmentation.dart';

/// The item's real outline on a small grid (upright picture, 0–1 coordinates), so the scan
/// mesh can wrap the actual shape: a person in their clothes, a sofa, a bag.
@immutable
class SubjectShape {
  const SubjectShape({required this.cols, required this.rows, required this.inside, required this.depth, required this.bounds});

  static const defaultCols = 36;
  static const defaultRows = 64;

  final int cols;
  final int rows;

  /// 0–255 per cell: how surely the cell is part of the item.
  final Uint8List inside;

  /// 0–1 per cell: how far inside the outline (0 at the edge, 1 at the thickest middle).
  /// Used to bulge the mesh so it reads as a 3D shell.
  final Float32List depth;
  final Rect bounds;

  bool isIn(int c, int r) => c >= 0 && r >= 0 && c < cols && r < rows && inside[r * cols + c] >= 128;
  double depthAt(int c, int r) => (c < 0 || r < 0 || c >= cols || r >= rows) ? 0 : depth[r * cols + c];

  /// Share of the picture the item covers.
  double get area {
    var n = 0;
    for (final v in inside) {
      if (v >= 128) n++;
    }
    return n / inside.length;
  }

  /// Builds the grid from a confidence mask ([mw]×[mh], row-major, 0–1). When [crop] is
  /// given (the detected item's box, 0–1), anything outside it is ignored so only the chosen
  /// item is wrapped. Returns null when nothing is there.
  static SubjectShape? fromMask(
    List<double> mask,
    int mw,
    int mh, {
    Rect? crop,
    int cols = defaultCols,
    int rows = defaultRows,
  }) {
    if (mask.length < mw * mh || mw <= 0 || mh <= 0) return null;
    final inside = Uint8List(cols * rows);
    final keep = crop?.inflate(0.06);
    var minC = cols, minR = rows, maxC = -1, maxR = -1;
    for (var r = 0; r < rows; r++) {
      final v = (r + 0.5) / rows;
      final my = (v * mh).floor().clamp(0, mh - 1);
      for (var c = 0; c < cols; c++) {
        final u = (c + 0.5) / cols;
        if (keep != null && !keep.contains(Offset(u, v))) continue;
        final mx = (u * mw).floor().clamp(0, mw - 1);
        final conf = mask[my * mw + mx];
        final b = (conf.clamp(0.0, 1.0) * 255).round();
        inside[r * cols + c] = b;
        if (b >= 128) {
          if (c < minC) minC = c;
          if (c > maxC) maxC = c;
          if (r < minR) minR = r;
          if (r > maxR) maxR = r;
        }
      }
    }
    if (maxC < 0) return null;
    return SubjectShape(
      cols: cols,
      rows: rows,
      inside: inside,
      depth: _depth(inside, cols, rows),
      bounds: Rect.fromLTRB(minC / cols, minR / rows, (maxC + 1) / cols, (maxR + 1) / rows),
    );
  }

  /// Two-pass chamfer distance to the outline, normalised to 0–1.
  static Float32List _depth(Uint8List inside, int cols, int rows) {
    const big = 1e6;
    final d = Float32List(cols * rows);
    for (var i = 0; i < d.length; i++) {
      d[i] = inside[i] >= 128 ? big : 0;
    }
    double at(int c, int r) => (c < 0 || r < 0 || c >= cols || r >= rows) ? 0 : d[r * cols + c];
    for (var r = 0; r < rows; r++) {
      for (var c = 0; c < cols; c++) {
        final i = r * cols + c;
        if (d[i] == 0) continue;
        d[i] = math.min(d[i], math.min(at(c - 1, r), at(c, r - 1)) + 1);
      }
    }
    var maxD = 0.0;
    for (var r = rows - 1; r >= 0; r--) {
      for (var c = cols - 1; c >= 0; c--) {
        final i = r * cols + c;
        if (d[i] == 0) continue;
        d[i] = math.min(d[i], math.min(at(c + 1, r), at(c, r + 1)) + 1);
        if (d[i] > maxD) maxD = d[i];
      }
    }
    if (maxD > 0) {
      for (var i = 0; i < d.length; i++) {
        d[i] = d[i] / maxD;
      }
    }
    return d;
  }

  /// Eases this shape toward [next] (smooth motion between the few updates a second).
  SubjectShape blend(SubjectShape next, double t) {
    if (next.cols != cols || next.rows != rows) return next;
    final ins = Uint8List(inside.length);
    final dep = Float32List(depth.length);
    for (var i = 0; i < ins.length; i++) {
      ins[i] = (inside[i] + (next.inside[i] - inside[i]) * t).round();
      dep[i] = depth[i] + (next.depth[i] - depth[i]) * t;
    }
    return SubjectShape(cols: cols, rows: rows, inside: ins, depth: dep, bounds: Rect.lerp(bounds, next.bounds, t)!);
  }
}

/// Runs ML Kit subject segmentation on a small copy of the camera frame a few times a
/// second (Android only; iOS has no on-device subject segmenter in ML Kit, so the mesh
/// follows the detection box there).
class ShapeSegmenter {
  ShapeSegmenter();

  static bool get supported => Platform.isAndroid;

  SubjectSegmenter? _seg;
  bool _busy = false;
  bool _closed = false;

  /// Shrinks the NV21 frame by [step] (keeps the work and the mask small).
  static ({Uint8List bytes, int w, int h}) shrinkNv21(Uint8List src, int width, int height, int stride, int step) {
    var w = width ~/ step, h = height ~/ step;
    w -= w % 2;
    h -= h % 2;
    final out = Uint8List(w * h * 3 ~/ 2);
    for (var y = 0; y < h; y++) {
      final sy = y * step * stride;
      for (var x = 0; x < w; x++) {
        out[y * w + x] = src[sy + x * step];
      }
    }
    final uvSrc = stride * height;
    final uvDst = w * h;
    for (var y = 0; y < h ~/ 2; y++) {
      final sy = uvSrc + (y * step) * stride;
      for (var x = 0; x < w ~/ 2; x++) {
        final si = sy + (x * step) * 2;
        final di = uvDst + y * w + x * 2;
        if (si + 1 < src.length) {
          out[di] = src[si];
          out[di + 1] = src[si + 1];
        } else {
          out[di] = 128;
          out[di + 1] = 128;
        }
      }
    }
    return (bytes: out, w: w, h: h);
  }

  Future<SubjectShape?> process(CameraImage image, int sensorOrientation, {Rect? crop}) async {
    if (!supported || _busy || _closed || image.planes.length != 1) return null;
    _busy = true;
    try {
      final step = math.max(1, image.width ~/ 320);
      final small = shrinkNv21(image.planes.first.bytes, image.width, image.height, image.planes.first.bytesPerRow, step);
      final rotation = InputImageRotationValue.fromRawValue(sensorOrientation) ?? InputImageRotation.rotation0deg;
      final input = InputImage.fromBytes(
        bytes: small.bytes,
        metadata: InputImageMetadata(
          size: Size(small.w.toDouble(), small.h.toDouble()),
          rotation: rotation,
          format: InputImageFormat.nv21,
          bytesPerRow: small.w,
        ),
      );
      _seg ??= SubjectSegmenter(
        options: SubjectSegmenterOptions(
          enableForegroundBitmap: false,
          enableForegroundConfidenceMask: true,
          enableMultipleSubjects: SubjectResultOptions(enableConfidenceMask: false, enableSubjectBitmap: false),
        ),
      );
      final res = await _seg!.processImage(input);
      if (_closed) return null;
      final mask = res.foregroundConfidenceMask;
      if (mask == null) return null;
      // The mask follows the upright picture.
      final turned = rotation == InputImageRotation.rotation90deg || rotation == InputImageRotation.rotation270deg;
      final mw = turned ? small.h : small.w;
      final mh = turned ? small.w : small.h;
      return SubjectShape.fromMask(mask, mw, mh, crop: crop);
    } catch (e) {
      debugPrint('scan shape: $e');
      return null;
    } finally {
      _busy = false;
    }
  }

  Future<void> close() async {
    _closed = true;
    await _seg?.close();
  }
}
