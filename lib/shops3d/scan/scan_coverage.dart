import 'dart:math' as math;

import '../models/scan_models.dart';

/// How the seller moves while filming (`scan.json` → `mode`).
enum ScanMode {
  /// Walk around the item; the camera looks in at it.
  object,

  /// Stand in the middle (inside a car, a room); the camera looks out.
  room;

  static ScanMode forPart(ScanPartKind kind) => kind == ScanPartKind.interior ? ScanMode.room : ScanMode.object;
}

/// Angle coverage while filming: 24 azimuth bins × 3 elevation bands.
///
/// Angles are what the coverage ring shows and what `scan.json` reports per frame:
/// * `azimuthDeg` 0–360, measured from where filming started (the heading of the phone).
///   Walking around an item turns the phone a full circle too, so the same value works for
///   both modes.
/// * `elevationDeg` is the camera's tilt, written so that "up" means the useful direction:
///   in [ScanMode.object] it is how far above the item you are (looking down = positive);
///   in [ScanMode.room] it is how far up you are looking.
///
/// Bands (index 0, 1, 2 = `coverage.elevationBands` in `scan.json`):
/// * object: low (< 15°), middle (15–45°), high (≥ 45°, looking down on the top)
/// * room: down (< -20°, floor/seats), level (-20–20°), up (≥ 20°, roof/ceiling)
class ScanCoverage {
  ScanCoverage(this.mode)
      : _cells = List.generate(bands, (_) => List<int>.filled(azimuthBins, 0));

  static const azimuthBins = 24;
  static const bands = 3;
  static const binDeg = 360 / azimuthBins;

  final ScanMode mode;
  final List<List<int>> _cells;

  static double normalizeAzimuth(double deg) {
    final a = deg % 360;
    return a < 0 ? a + 360 : a;
  }

  static int azimuthBin(double azimuthDeg) =>
      (normalizeAzimuth(azimuthDeg) / binDeg).floor().clamp(0, azimuthBins - 1);

  static int band(ScanMode mode, double elevationDeg) {
    switch (mode) {
      case ScanMode.object:
        if (elevationDeg < 15) return 0;
        if (elevationDeg < 45) return 1;
        return 2;
      case ScanMode.room:
        if (elevationDeg < -20) return 0;
        if (elevationDeg < 20) return 1;
        return 2;
    }
  }

  void add(double azimuthDeg, double elevationDeg) {
    _cells[band(mode, elevationDeg)][azimuthBin(azimuthDeg)]++;
  }

  void clear() {
    for (final b in _cells) {
      b.fillRange(0, azimuthBins, 0);
    }
  }

  int count(int band, int bin) => _cells[band][bin];

  /// An azimuth bin counts as filled when any band has a frame in it.
  bool binFilled(int bin) => _cells.any((b) => b[bin] > 0);

  int get filled => [for (var i = 0; i < azimuthBins; i++) binFilled(i)].where((f) => f).length;

  double get filledRatio => filled / azimuthBins;

  /// Share of azimuth bins with at least one frame, per band.
  List<double> get bandRatios => [for (final b in _cells) b.where((c) => c > 0).length / azimuthBins];

  /// Bins nobody filmed yet, nearest first, starting from [fromAzimuthDeg].
  List<int> emptyBinsFrom(double fromAzimuthDeg) {
    final start = azimuthBin(fromAzimuthDeg);
    final out = <int>[];
    for (var d = 0; d <= azimuthBins ~/ 2; d++) {
      for (final i in {(start + d) % azimuthBins, (start - d + azimuthBins) % azimuthBins}) {
        if (!binFilled(i)) out.add(i);
      }
    }
    return out;
  }

  /// True when the side opposite where filming started (±45°) has no frames yet.
  bool get backEmpty {
    final mid = azimuthBins ~/ 2;
    const span = 3; // 3 bins = 45°
    for (var i = mid - span; i <= mid + span; i++) {
      if (binFilled(i)) return false;
    }
    return true;
  }

  Map<String, dynamic> toJson() => {
        'azimuthBins': azimuthBins,
        'filled': filled,
        'elevationBands': [for (final r in bandRatios) _round(r, 2)],
      };

  static double _round(double v, int places) {
    final p = math.pow(10, places);
    return (v * p).round() / p;
  }
}
