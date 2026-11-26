import 'dart:typed_data';

/// A read-only view of a frame's brightness: Y plane (NV21/YUV) or one channel of BGRA.
class LumaView {
  const LumaView({
    required this.bytes,
    required this.width,
    required this.height,
    required this.rowStride,
    this.pixelStride = 1,
    this.offset = 0,
  });

  final Uint8List bytes;
  final int width;
  final int height;
  final int rowStride;
  final int pixelStride;

  /// Byte offset of the channel inside a pixel (1 = green in BGRA, a good stand-in for luma).
  final int offset;

  int at(int x, int y) => bytes[y * rowStride + x * pixelStride + offset];
}

/// Quick per-frame numbers used for live hints and keyframe choice.
class FrameStats {
  const FrameStats({required this.sharpness, required this.exposure, required this.signature, this.glare = 0});

  /// Variance of the Laplacian on a small copy of the frame. Higher = sharper.
  final double sharpness;

  /// Mean brightness 0–1.
  final double exposure;

  /// 8×8 brightness thumbnail (64 bytes) for spotting near-duplicate frames.
  final Uint8List signature;

  /// Share of blown-out pixels (reflections, shiny spots), 0–1.
  final double glare;
}

class FrameAnalysis {
  FrameAnalysis._();

  static const signatureSide = 8;

  /// Point-samples [v] down to about [targetWidth] px wide (keeps fine detail, so blur still
  /// shows), then measures sharpness, brightness and an 8×8 signature.
  static FrameStats analyze(LumaView v, {int targetWidth = 320}) {
    final step = (v.width / targetWidth).floor().clamp(1, 1 << 16);
    final w = v.width ~/ step;
    final h = v.height ~/ step;
    final small = Uint8List(w * h);
    for (var y = 0; y < h; y++) {
      final sy = y * step;
      for (var x = 0; x < w; x++) {
        small[y * w + x] = v.at(x * step, sy);
      }
    }
    return FrameStats(
      sharpness: laplacianVariance(small, w, h),
      exposure: meanBrightness(small),
      signature: signature(small, w, h),
      glare: glareRatio(small),
    );
  }

  /// Variance of the 4-neighbour Laplacian over the inner pixels of a w×h grey image.
  static double laplacianVariance(Uint8List g, int w, int h) {
    if (w < 3 || h < 3) return 0;
    var sum = 0.0;
    var sumSq = 0.0;
    var n = 0;
    for (var y = 1; y < h - 1; y++) {
      final row = y * w;
      for (var x = 1; x < w - 1; x++) {
        final i = row + x;
        final lap = g[i - 1] + g[i + 1] + g[i - w] + g[i + w] - 4 * g[i];
        sum += lap;
        sumSq += lap * lap;
        n++;
      }
    }
    final mean = sum / n;
    return sumSq / n - mean * mean;
  }

  static double meanBrightness(Uint8List g) {
    if (g.isEmpty) return 0;
    var s = 0;
    for (final b in g) {
      s += b;
    }
    return s / g.length / 255;
  }

  /// Share of pixels at or above 250 (lost detail from reflections or sun).
  static double glareRatio(Uint8List g) {
    if (g.isEmpty) return 0;
    var n = 0;
    for (final b in g) {
      if (b >= 250) n++;
    }
    return n / g.length;
  }

  static Uint8List signature(Uint8List g, int w, int h) {
    const n = signatureSide;
    final out = Uint8List(n * n);
    if (w < n || h < n) return out;
    for (var by = 0; by < n; by++) {
      final y0 = by * h ~/ n, y1 = (by + 1) * h ~/ n;
      for (var bx = 0; bx < n; bx++) {
        final x0 = bx * w ~/ n, x1 = (bx + 1) * w ~/ n;
        var s = 0, c = 0;
        for (var y = y0; y < y1; y++) {
          for (var x = x0; x < x1; x++) {
            s += g[y * w + x];
            c++;
          }
        }
        out[by * n + bx] = c == 0 ? 0 : s ~/ c;
      }
    }
    return out;
  }

  /// Mean absolute difference of two signatures, 0–255. Under ~6 looks like the same view.
  static double signatureDistance(Uint8List a, Uint8List b) {
    if (a.length != b.length || a.isEmpty) return 255;
    var s = 0;
    for (var i = 0; i < a.length; i++) {
      s += (a[i] - b[i]).abs();
    }
    return s / a.length;
  }
}
