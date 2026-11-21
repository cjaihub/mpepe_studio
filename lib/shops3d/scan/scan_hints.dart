import 'scan_coverage.dart';
import 'scan_plan.dart';
import 'scan_subject.dart';

/// A short, calm tip shown while filming. Never blocks filming.
enum ScanHint {
  tooDark('Too dark. Find more light'),
  tooBright('Too bright. Step out of direct sun'),
  glare('Shiny spots. Change your angle a little'),
  moveSlower('Move slower'),
  holdSteadier('Hold steadier'),
  pointAtItem('Point the camera at the item'),
  moveCloser('Move a little closer'),
  stepBack('Step back so it all fits'),
  keepCentered('Keep the item in the middle'),
  walkRight('Walk to your right'),
  walkLeft('Walk to your left'),
  turnLeft('Turn slowly to your left'),
  turnRight('Turn slowly to your right'),
  raiseLookDown('Raise the phone and look down on the top'),
  lowerLookLevel('Lower the phone to the middle'),
  lookUpRoof('Look up at the roof'),
  lookDownFloor('Look down at the floor'),
  goAroundBack('Go around the back'),
  keepTurning('Keep turning slowly'),
  higherUp('Now a few from higher up'),
  lookUpDown('Look up and down a little'),
  allSides('Got every angle');

  const ScanHint(this.text);
  final String text;

  bool get isGood => this == ScanHint.allSides;

  /// Directions from the scan plan ("walk right", "look up").
  bool get isGuide => _guides.contains(this);

  static const _guides = {
    walkRight, walkLeft, turnLeft, turnRight, raiseLookDown, lowerLookLevel, lookUpRoof, lookDownFloor,
  };

  static ScanHint? fromMove(ScanMove m) => switch (m) {
        ScanMove.walkRight => walkRight,
        ScanMove.walkLeft => walkLeft,
        ScanMove.turnLeft => turnLeft,
        ScanMove.turnRight => turnRight,
        ScanMove.raiseLookDown => raiseLookDown,
        ScanMove.lowerLookLevel => lowerLookLevel,
        ScanMove.lookUp => lookUpRoof,
        ScanMove.lookDown => lookDownFloor,
        ScanMove.holdHere => null,
      };
}

/// What the hint engine looks at, once per analysed frame.
class ScanSignals {
  const ScanSignals({
    required this.elapsedS,
    required this.maxS,
    required this.turnRate,
    required this.shakeRate,
    required this.exposure,
    required this.sharpness,
    required this.typicalSharpness,
    required this.coverage,
    this.subject,
    this.secondsSinceSubject = 0,
    this.plan,
    this.glare = 0,
    this.azimuthDeg = 0,
    this.elevationDeg = 0,
  });

  final double elapsedS;
  final double maxS;

  /// rad/s around "up".
  final double turnRate;

  /// rad/s of tilting / shaking.
  final double shakeRate;
  final double exposure;
  final double sharpness;

  /// Running median sharpness so far (0 when unknown).
  final double typicalSharpness;
  final ScanCoverage coverage;

  /// The item the detector is following (object mode only), and how long since it was seen.
  final SubjectBox? subject;
  final double secondsSinceSubject;

  /// When set, guidance comes from the plan: the exact next angle still missing.
  final ScanPlan? plan;

  /// Share of blown-out pixels in the frame.
  final double glare;
  final double azimuthDeg;
  final double elevationDeg;
}

/// Picks one hint at a time and keeps it steady: a hint must hold for [settleS] before it
/// shows and stays at least [minShowS], so the screen never flickers.
class ScanHintEngine {
  ScanHintEngine({this.settleS = 0.6, this.minShowS = 2.5});

  final double settleS;
  final double minShowS;

  ScanHint? _shown;
  double _shownAt = -1e9;
  ScanHint? _pending;
  double _pendingSince = 0;

  ScanHint? get current => _shown;

  void reset() {
    _shown = null;
    _shownAt = -1e9;
    _pending = null;
  }

  /// The raw hint for these signals, most important first.
  static ScanHint? rawHint(ScanSignals s) {
    if (s.exposure > 0 && s.exposure < 0.16) return ScanHint.tooDark;
    if (s.exposure > 0.93) return ScanHint.tooBright;
    if (s.glare > 0.08) return ScanHint.glare;
    final blurry = s.typicalSharpness > 0 && s.sharpness < s.typicalSharpness * 0.5;
    if (s.turnRate > 0.9 || (blurry && s.turnRate > 0.35)) return ScanHint.moveSlower;
    if (s.shakeRate > 0.8 || blurry) return ScanHint.holdSteadier;

    // Framing, from live detection (outside and detail scans only: inside, you are in it).
    if (s.coverage.mode == ScanMode.object) {
      final sub = s.subject;
      if (sub == null) {
        if (s.secondsSinceSubject > 2.5 && s.elapsedS > 2) return ScanHint.pointAtItem;
      } else {
        if (sub.edgesTouched >= 3 || sub.area > 0.85) return ScanHint.stepBack;
        if (sub.area < 0.06) return ScanHint.moveCloser;
        if (sub.offCenter > 0.28) return ScanHint.keepCentered;
      }
    }

    final cov = s.coverage;
    final plan = s.plan;
    if (plan != null) {
      if (plan.complete(cov)) return ScanHint.allSides;
      final band = ScanCoverage.band(cov.mode, s.elevationDeg);
      final target = plan.next(cov, s.azimuthDeg, band);
      return target == null ? null : ScanHint.fromMove(plan.moveTo(target, s.azimuthDeg, band));
    }
    final share = s.maxS <= 0 ? 0 : s.elapsedS / s.maxS;
    final bands = cov.bandRatios;
    if (cov.filled >= ScanCoverage.azimuthBins - 1) {
      if (cov.mode == ScanMode.object && bands[2] < 0.2 && share > 0.5) return ScanHint.higherUp;
      if (cov.mode == ScanMode.room && (bands[0] < 0.2 || bands[2] < 0.2) && share > 0.5) {
        return ScanHint.lookUpDown;
      }
      return ScanHint.allSides;
    }
    if (share > 0.4 && cov.backEmpty) {
      return cov.mode == ScanMode.object ? ScanHint.goAroundBack : ScanHint.keepTurning;
    }
    if (share > 0.7) return ScanHint.keepTurning;
    return null;
  }

  ScanHint? update(ScanSignals s) {
    final now = s.elapsedS;
    final raw = rawHint(s);
    if (raw != _pending) {
      _pending = raw;
      _pendingSince = now;
    }
    final settled = now - _pendingSince >= settleS;
    final canChange = now - _shownAt >= minShowS;
    if (settled && canChange && _pending != _shown) {
      _shown = _pending;
      _shownAt = now;
    }
    return _shown;
  }
}
