import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Raw camera bytes in one of the two formats the scan camera asks for.
enum RawFrameFormat { nv21, bgra8888 }

/// Everything needed to turn one raw camera frame into a keyframe JPEG off the UI thread.
class FrameEncodeRequest {
  FrameEncodeRequest({
    required this.bytes,
    required this.format,
    required this.width,
    required this.height,
    required this.rowStride,
    required this.rotationDeg,
    required this.outPath,
    this.maxLongEdge = 2560,
    this.quality = 90,
  });

  /// NV21: Y plane then interleaved VU. BGRA: one plane.
  final Uint8List bytes;
  final RawFrameFormat format;
  final int width;
  final int height;
  final int rowStride;

  /// Clockwise turn so the saved photo is upright (Android sensors are usually 90°).
  final int rotationDeg;
  final String outPath;
  final int maxLongEdge;
  final int quality;
}

class EncodedFrame {
  const EncodedFrame(this.path, this.width, this.height);
  final String path;
  final int width;
  final int height;
}

/// Encodes frames in background isolates, at most [maxBusy] at a time. When all are busy
/// a frame is skipped (the next sharp one is a few milliseconds away anyway).
class FrameEncoderPool {
  FrameEncoderPool({this.maxBusy = 2});

  final int maxBusy;
  int _busy = 0;

  bool get hasRoom => _busy < maxBusy;
  bool get idle => _busy == 0;

  Future<EncodedFrame?> encode(FrameEncodeRequest req) async {
    if (!hasRoom) return null;
    _busy++;
    try {
      return await Isolate.run(() => encodeFrame(req));
    } catch (_) {
      return null;
    } finally {
      _busy--;
    }
  }

  /// Waits until every running encode has finished.
  Future<void> drain() async {
    while (_busy > 0) {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
  }
}

/// Runs inside an isolate. Public for tests.
EncodedFrame encodeFrame(FrameEncodeRequest r) {
  var image = switch (r.format) {
    RawFrameFormat.bgra8888 => _fromBgra(r),
    RawFrameFormat.nv21 => _fromNv21(r),
  };
  if (r.rotationDeg % 360 != 0) image = img.copyRotate(image, angle: r.rotationDeg);
  final long = image.width > image.height ? image.width : image.height;
  if (long > r.maxLongEdge) {
    image = image.width >= image.height
        ? img.copyResize(image, width: r.maxLongEdge, interpolation: img.Interpolation.average)
        : img.copyResize(image, height: r.maxLongEdge, interpolation: img.Interpolation.average);
  }
  File(r.outPath).writeAsBytesSync(img.encodeJpg(image, quality: r.quality), flush: true);
  return EncodedFrame(r.outPath, image.width, image.height);
}

img.Image _fromBgra(FrameEncodeRequest r) {
  if (r.rowStride == r.width * 4) {
    return img.Image.fromBytes(
      width: r.width,
      height: r.height,
      bytes: r.bytes.buffer,
      bytesOffset: r.bytes.offsetInBytes,
      numChannels: 4,
      order: img.ChannelOrder.bgra,
    );
  }
  final out = img.Image(width: r.width, height: r.height);
  for (var y = 0; y < r.height; y++) {
    var i = y * r.rowStride;
    for (var x = 0; x < r.width; x++, i += 4) {
      out.setPixelRgb(x, y, r.bytes[i + 2], r.bytes[i + 1], r.bytes[i]);
    }
  }
  return out;
}

img.Image _fromNv21(FrameEncodeRequest r) {
  final w = r.width, h = r.height, stride = r.rowStride;
  final b = r.bytes;
  final uvStart = stride * h;
  final out = img.Image(width: w, height: h);
  for (var y = 0; y < h; y++) {
    final yRow = y * stride;
    final uvRow = uvStart + (y >> 1) * stride;
    for (var x = 0; x < w; x++) {
      final yy = b[yRow + x] - 16;
      final uvi = uvRow + (x & ~1);
      final v = (uvi < b.length ? b[uvi] : 128) - 128;
      final u = (uvi + 1 < b.length ? b[uvi + 1] : 128) - 128;
      final c = 298 * (yy < 0 ? 0 : yy);
      out.setPixelRgb(
        x,
        y,
        ((c + 409 * v + 128) >> 8).clamp(0, 255),
        ((c - 100 * u - 208 * v + 128) >> 8).clamp(0, 255),
        ((c + 516 * u + 128) >> 8).clamp(0, 255),
      );
    }
  }
  return out;
}
