import 'dart:convert';

import '../models/scan_models.dart';
import 'keyframe_selector.dart';
import 'scan_coverage.dart';

/// Phone details written to `scan.json` → `device`.
class ScanDevice {
  const ScanDevice({required this.model, required this.os, this.hasDepth = false});
  final String model;

  /// e.g. "android 15", "ios 18.2".
  final String os;
  final bool hasDepth;

  Map<String, dynamic> toJson() => {'model': model, 'os': os, 'hasDepth': hasDepth};

  factory ScanDevice.fromJson(Map<String, dynamic> m) => ScanDevice(
        model: (m['model'] as String?) ?? 'unknown',
        os: (m['os'] as String?) ?? 'unknown',
        hasDepth: m['hasDepth'] == true,
      );
}

/// One keyframe as written to `scan.json` → `frames[]`.
class ScanManifestFrame {
  const ScanManifestFrame({
    required this.file,
    required this.t,
    required this.sharpness,
    required this.exposure,
    required this.azimuthDeg,
    required this.elevationDeg,
    this.intrinsics,
    this.pose,
  });

  final String file;
  final double t;
  final double sharpness;
  final double exposure;
  final double azimuthDeg;
  final double elevationDeg;

  /// [fx, fy, cx, cy] in pixels, when the camera API exposes them.
  final List<double>? intrinsics;

  /// 16 floats, column-major world_from_camera, when ARCore/ARKit gives one.
  final List<double>? pose;

  static String fileName(int index) => 'f_${index.toString().padLeft(4, '0')}.jpg';

  Map<String, dynamic> toJson() => {
        'file': file,
        't': _r(t, 2),
        'sharpness': _r(sharpness, 1),
        'exposure': _r(exposure, 2),
        'intrinsics': intrinsics,
        'pose': pose,
        'coverage': {'azimuthDeg': _r(azimuthDeg, 1), 'elevationDeg': _r(elevationDeg, 1)},
      };

  factory ScanManifestFrame.fromJson(Map<String, dynamic> m) {
    final cov = Map<String, dynamic>.from(m['coverage'] as Map);
    List<double>? nums(Object? v) => v is List ? [for (final x in v) (x as num).toDouble()] : null;
    return ScanManifestFrame(
      file: m['file'] as String,
      t: (m['t'] as num).toDouble(),
      sharpness: (m['sharpness'] as num).toDouble(),
      exposure: (m['exposure'] as num).toDouble(),
      azimuthDeg: (cov['azimuthDeg'] as num).toDouble(),
      elevationDeg: (cov['elevationDeg'] as num).toDouble(),
      intrinsics: nums(m['intrinsics']),
      pose: nums(m['pose']),
    );
  }

  static double _r(double v, int places) => double.parse(v.toStringAsFixed(places));
}

/// Builds `scan.json` (contract §2). Frames are renumbered f_0000… in time order.
class ScanManifest {
  ScanManifest._();

  static const version = 1;

  /// Frames named in upload order: index i → `f_000i.jpg`.
  static List<ScanManifestFrame> framesFor(List<ScanFrameCandidate> keyframes) {
    final ordered = [...keyframes]..sort((a, b) => a.t.compareTo(b.t));
    return [
      for (var i = 0; i < ordered.length; i++)
        ScanManifestFrame(
          file: ScanManifestFrame.fileName(i),
          t: ordered[i].t,
          sharpness: ordered[i].sharpness,
          exposure: ordered[i].exposure,
          azimuthDeg: ScanCoverage.normalizeAzimuth(ordered[i].azimuthDeg),
          elevationDeg: ordered[i].elevationDeg,
        ),
    ];
  }

  static Map<String, dynamic> build({
    required String scanId,
    required String productId,
    required String partId,
    required ScanPartKind partKind,
    required ScanMode mode,
    required ScanDevice device,
    required double durationS,
    required List<ScanManifestFrame> frames,
  }) {
    final coverage = ScanCoverage(mode);
    for (final f in frames) {
      coverage.add(f.azimuthDeg, f.elevationDeg);
    }
    return {
      'version': version,
      'scanId': scanId,
      'productId': productId,
      'partId': partId,
      'partKind': partKind.name,
      'mode': mode.name,
      'device': device.toJson(),
      'durationS': double.parse(durationS.toStringAsFixed(1)),
      'frames': [for (final f in frames) f.toJson()],
      'coverage': coverage.toJson(),
    };
  }

  static String encode(Map<String, dynamic> json) => jsonEncode(json);
}
