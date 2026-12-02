import 'dart:math' as math;

import 'scan_coverage.dart';

/// Phone heading and tilt from the motion sensors (no AR plugin in the project).
///
/// * Tilt comes from gravity (accelerometer, smoothed).
/// * Heading is the gyroscope's turn rate around "up", added over time. It drifts a few
///   degrees a minute, which is fine for a one-minute coverage guide; the server works out
///   the real camera path from the frames.
///
/// Device axes (Android and iOS): x right, y up the screen, z out of the screen.
/// The back camera looks along -z.
class ScanMotion {
  double _gx = 0, _gy = 1, _gz = 0; // smoothed "up", unit length
  double _yawRad = 0;
  double _yawRate = 0; // smoothed |turn rate around up|, rad/s
  double _tiltRate = 0; // smoothed turn rate not around up (shake, tilting), rad/s
  bool _hasGravity = false;

  /// Smoothing for gravity (0–1, lower = smoother).
  static const _gravityAlpha = 0.15;
  static const _rateAlpha = 0.12;

  void reset() {
    _yawRad = 0;
    _yawRate = 0;
    _tiltRate = 0;
  }

  /// Accelerometer including gravity (m/s²). At rest it points "up" in device axes.
  void onAccelerometer(double x, double y, double z) {
    final n = math.sqrt(x * x + y * y + z * z);
    if (n < 1e-3) return;
    final ux = x / n, uy = y / n, uz = z / n;
    if (!_hasGravity) {
      _gx = ux;
      _gy = uy;
      _gz = uz;
      _hasGravity = true;
      return;
    }
    _gx += (ux - _gx) * _gravityAlpha;
    _gy += (uy - _gy) * _gravityAlpha;
    _gz += (uz - _gz) * _gravityAlpha;
    final m = math.sqrt(_gx * _gx + _gy * _gy + _gz * _gz);
    _gx /= m;
    _gy /= m;
    _gz /= m;
  }

  /// Gyroscope rate (rad/s) over [dtS] seconds.
  void onGyroscope(double x, double y, double z, double dtS) {
    if (dtS <= 0 || dtS > 0.5) return; // skip gaps (app paused)
    final aroundUp = x * _gx + y * _gy + z * _gz;
    final total = math.sqrt(x * x + y * y + z * z);
    final other = math.sqrt(math.max(0, total * total - aroundUp * aroundUp));
    _yawRad += aroundUp * dtS;
    _yawRate += (aroundUp.abs() - _yawRate) * _rateAlpha;
    _tiltRate += (other - _tiltRate) * _rateAlpha;
  }

  /// Heading since filming started, 0–360. Turning left (counter-clockwise from above) grows it.
  double get azimuthDeg => ScanCoverage.normalizeAzimuth(_yawRad * 180 / math.pi);

  /// Camera tilt: + looking up, − looking down, 0 level.
  double get pitchDeg {
    // Camera looks along -z; its elevation = asin(dir · up) = asin(-gz).
    return math.asin((-_gz).clamp(-1.0, 1.0)) * 180 / math.pi;
  }

  /// [ScanCoverage] elevation for [mode] (object: height above the item; room: looking up).
  double elevationDeg(ScanMode mode) => mode == ScanMode.object ? -pitchDeg : pitchDeg;

  /// Smoothed turn speed around "up", rad/s.
  double get turnRate => _yawRate;

  /// Smoothed shake / tilt speed, rad/s.
  double get shakeRate => _tiltRate;
}
