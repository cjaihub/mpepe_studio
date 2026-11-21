import 'dart:typed_data';

import 'frame_analysis.dart';
import 'scan_coverage.dart';

/// A frame saved while filming, before the final keyframe choice.
class ScanFrameCandidate {
  const ScanFrameCandidate({
    required this.id,
    required this.t,
    required this.sharpness,
    required this.exposure,
    required this.azimuthDeg,
    required this.elevationDeg,
    required this.signature,
    this.path = '',
    this.width = 0,
    this.height = 0,
  });

  final int id;

  /// Seconds since filming started.
  final double t;
  final double sharpness;
  final double exposure;
  final double azimuthDeg;
  final double elevationDeg;
  final Uint8List signature;

  /// Local JPEG file.
  final String path;
  final int width;
  final int height;
}

/// Picks the keyframes sent for reconstruction: sharp, spread evenly over the coverage
/// cells (24 azimuth bins × 3 bands), and without near-duplicates.
class KeyframeSelector {
  const KeyframeSelector({
    this.minFrames = 150,
    this.maxFrames = 250,
    this.blurRatio = 0.35,
    this.duplicateDistance = 6,
    this.duplicateWindowS = 0.6,
  });

  final int minFrames;
  final int maxFrames;

  /// Frames below `blurRatio × median sharpness` are treated as blurry.
  final double blurRatio;

  /// Signature distance (0–255) under which two frames from the same cell count as one view.
  final double duplicateDistance;

  /// Frames this close in time (same cell) are compared for duplicates.
  final double duplicateWindowS;

  List<ScanFrameCandidate> select(List<ScanFrameCandidate> all, ScanMode mode) {
    if (all.isEmpty) return const [];
    final limit = maxFrames;

    final sorted = [...all.map((c) => c.sharpness)]..sort();
    final median = sorted[sorted.length ~/ 2];
    final blurFloor = median * blurRatio;

    // Cells → candidates, sharpest first.
    final cells = <int, List<ScanFrameCandidate>>{};
    for (final c in all) {
      final key = ScanCoverage.band(mode, c.elevationDeg) * ScanCoverage.azimuthBins +
          ScanCoverage.azimuthBin(c.azimuthDeg);
      (cells[key] ??= []).add(c);
    }
    for (final list in cells.values) {
      list.sort((a, b) => b.sharpness.compareTo(a.sharpness));
    }
    final keys = cells.keys.toList()..sort();

    final picked = <ScanFrameCandidate>[];
    final pickedIds = <int>{};
    final perCell = <int, List<ScanFrameCandidate>>{};

    bool isDuplicate(int key, ScanFrameCandidate c) {
      for (final p in perCell[key] ?? const <ScanFrameCandidate>[]) {
        if ((p.t - c.t).abs() <= duplicateWindowS &&
            FrameAnalysis.signatureDistance(p.signature, c.signature) < duplicateDistance) {
          return true;
        }
      }
      return false;
    }

    // Round-robin over cells: each cell's best, then each cell's second best, …
    // so every angle gets frames before any angle gets many.
    var round = 0;
    var progressed = true;
    while (picked.length < limit && progressed) {
      progressed = false;
      for (final key in keys) {
        if (picked.length >= limit) break;
        final list = cells[key]!;
        // Walk this cell from its sharpest remaining frame; take the first usable one.
        for (var i = 0; i < list.length; i++) {
          final c = list[i];
          if (pickedIds.contains(c.id)) continue;
          if (c.sharpness < blurFloor && round > 0) continue; // a cell's only view may be soft
          if (isDuplicate(key, c)) continue;
          picked.add(c);
          pickedIds.add(c.id);
          (perCell[key] ??= []).add(c);
          progressed = true;
          break;
        }
      }
      round++;
    }

    // Not enough? Top up with the sharpest leftovers (soft frames and duplicates).
    if (picked.length < minFrames) {
      final rest = all.where((c) => !pickedIds.contains(c.id)).toList()
        ..sort((a, b) => b.sharpness.compareTo(a.sharpness));
      for (final c in rest) {
        if (picked.length >= minFrames) break;
        picked.add(c);
        pickedIds.add(c.id);
      }
    }

    picked.sort((a, b) => a.t.compareTo(b.t));
    return picked;
  }
}
