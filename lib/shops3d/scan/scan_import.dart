import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_compress/video_compress.dart';

import '../models/scan_models.dart';
import 'frame_analysis.dart';
import 'keyframe_selector.dart';
import 'scan_capture_controller.dart';
import 'scan_coverage.dart';

/// Turns a video from the gallery, or a handful of photos, into the same keyframes a live
/// scan produces. No motion sensors here, so each frame's angle is estimated from its place
/// in the sequence (a walk-around video goes once around); the server works out the real
/// camera path from the pictures.
class ScanImport {
  ScanImport._();

  static const maxVideo = Duration(minutes: 3);
  static const maxPhotos = 150;

  static Future<XFile?> pickVideo() =>
      ImagePicker().pickVideo(source: ImageSource.gallery, maxDuration: maxVideo);

  static Future<List<XFile>> pickPhotos() => ImagePicker().pickMultiImage(limit: maxPhotos, imageQuality: 95);

  /// Pulls frames out of [video]: about 2.5 a second on Android, 1 a second on iOS (the
  /// frame grabber there only takes whole seconds).
  static Future<ScanCaptureResult?> fromVideo(
    XFile video, {
    required ScanPartKind partKind,
    required String partLabel,
    void Function(double progress)? onProgress,
    KeyframeSelector selector = const KeyframeSelector(),
  }) async {
    final info = await VideoCompress.getMediaInfo(video.path);
    final durationMs = (info.duration ?? 0).round();
    if (durationMs <= 0) return null;
    final stepMs = Platform.isIOS ? 1000 : 400;
    final count = (durationMs / stepMs).floor().clamp(1, 300);
    final folder = await _newFolder();
    final mode = ScanMode.forPart(partKind);
    final out = <ScanFrameCandidate>[];
    for (var i = 0; i < count; i++) {
      final ms = i * stepMs;
      // video_compress passes "position" straight through: microseconds on Android
      // (MediaMetadataRetriever), seconds on iOS (CMTimeMakeWithSeconds).
      final position = Platform.isIOS ? ms ~/ 1000 : ms * 1000;
      final bytes = await VideoCompress.getByteThumbnail(video.path, quality: 92, position: position);
      onProgress?.call((i + 1) / count);
      if (bytes == null || bytes.isEmpty) continue;
      final c = await _toCandidate(bytes, '${folder.path}/c_$i.jpg', id: i, t: ms / 1000, index: i, total: count, mode: mode);
      if (c != null) out.add(c);
    }
    return _finish(out, folder, partKind, partLabel, mode, durationMs / 1000, selector);
  }

  static Future<ScanCaptureResult?> fromPhotos(
    List<XFile> photos, {
    required ScanPartKind partKind,
    required String partLabel,
    void Function(double progress)? onProgress,
    KeyframeSelector selector = const KeyframeSelector(),
  }) async {
    if (photos.isEmpty) return null;
    final folder = await _newFolder();
    final mode = ScanMode.forPart(partKind);
    final out = <ScanFrameCandidate>[];
    for (var i = 0; i < photos.length; i++) {
      final bytes = await photos[i].readAsBytes();
      final c = await _toCandidate(bytes, '${folder.path}/c_$i.jpg',
          id: i, t: i.toDouble(), index: i, total: photos.length, mode: mode);
      if (c != null) out.add(c);
      onProgress?.call((i + 1) / photos.length);
    }
    return _finish(out, folder, partKind, partLabel, mode, 0, selector);
  }

  static Future<ScanCaptureResult?> _finish(
    List<ScanFrameCandidate> all,
    Directory folder,
    ScanPartKind partKind,
    String partLabel,
    ScanMode mode,
    double durationS,
    KeyframeSelector selector,
  ) async {
    if (all.isEmpty) {
      await folder.delete(recursive: true).catchError((_) => folder);
      return null;
    }
    // A handful of photos: keep them all (minFrames = how many there are).
    final chosen = KeyframeSelector(
      minFrames: all.length < selector.minFrames ? all.length : selector.minFrames,
      maxFrames: selector.maxFrames,
    ).select(all, mode);
    final keep = {for (final c in chosen) c.id};
    for (final c in all) {
      if (!keep.contains(c.id)) File(c.path).deleteSync();
    }
    final cov = ScanCoverage(mode);
    for (final c in chosen) {
      cov.add(c.azimuthDeg, c.elevationDeg);
    }
    return ScanCaptureResult(
      partKind: partKind,
      partLabel: partLabel,
      mode: mode,
      keyframes: chosen,
      durationS: durationS,
      device: await ScanCaptureController.describeDevice(),
      coverage: cov,
      folder: folder,
    );
  }

  static Future<ScanFrameCandidate?> _toCandidate(
    Uint8List bytes,
    String outPath, {
    required int id,
    required double t,
    required int index,
    required int total,
    required ScanMode mode,
  }) async {
    final r = await Isolate.run(() => prepareImported(bytes, outPath));
    if (r == null) return null;
    return ScanFrameCandidate(
      id: id,
      t: t,
      sharpness: r.sharpness,
      exposure: r.exposure,
      azimuthDeg: index / total * 360,
      elevationDeg: mode == ScanMode.object ? 20 : 0,
      signature: r.signature,
      path: outPath,
      width: r.width,
      height: r.height,
    );
  }

  static Future<Directory> _newFolder() async {
    final base = await getTemporaryDirectory();
    return Directory('${base.path}/oneova_scan/i_${DateTime.now().microsecondsSinceEpoch}').create(recursive: true);
  }
}

class ImportedFrame {
  const ImportedFrame(this.sharpness, this.exposure, this.signature, this.width, this.height);
  final double sharpness;
  final double exposure;
  final Uint8List signature;
  final int width;
  final int height;
}

/// Runs in an isolate: upright, long edge ≤ 2560, JPEG, plus the same sharpness numbers the
/// live camera uses. Public for tests.
ImportedFrame? prepareImported(Uint8List bytes, String outPath) {
  var image = img.decodeImage(bytes);
  if (image == null) return null;
  image = img.bakeOrientation(image);
  final long = image.width > image.height ? image.width : image.height;
  var encoded = bytes;
  if (long > 2560 || !_isJpeg(bytes) || image.exif.imageIfd.hasOrientation) {
    if (long > 2560) {
      image = image.width >= image.height
          ? img.copyResize(image, width: 2560, interpolation: img.Interpolation.average)
          : img.copyResize(image, height: 2560, interpolation: img.Interpolation.average);
    }
    encoded = img.encodeJpg(image, quality: 92);
  }
  File(outPath).writeAsBytesSync(encoded, flush: true);

  // Measure on a ~320 px wide grey copy, as the live camera does.
  final small = img.copyResize(image, width: 320, interpolation: img.Interpolation.nearest);
  final grey = Uint8List(small.width * small.height);
  var i = 0;
  for (final p in small) {
    grey[i++] = (p.r * 77 + p.g * 150 + p.b * 29).toInt() >> 8;
  }
  return ImportedFrame(
    FrameAnalysis.laplacianVariance(grey, small.width, small.height),
    FrameAnalysis.meanBrightness(grey),
    FrameAnalysis.signature(grey, small.width, small.height),
    image.width,
    image.height,
  );
}

bool _isJpeg(Uint8List b) => b.length > 3 && b[0] == 0xFF && b[1] == 0xD8;
