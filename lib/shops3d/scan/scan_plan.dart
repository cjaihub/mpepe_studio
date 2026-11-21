import '../models/scan_models.dart';
import 'scan_coverage.dart';

/// Which way to move next, in plain words.
enum ScanMove {
  walkRight('Walk to your right'),
  walkLeft('Walk to your left'),
  turnLeft('Turn slowly to your left'),
  turnRight('Turn slowly to your right'),
  raiseLookDown('Raise the phone and look down on the top'),
  lowerLookLevel('Lower the phone to the middle'),
  lookUp('Look up at the roof'),
  lookDown('Look down at the floor'),
  holdHere('Hold here a moment');

  const ScanMove(this.text);
  final String text;
}

/// One view the scan still needs: an azimuth bin in a band.
class ScanTarget {
  const ScanTarget(this.band, this.bin);
  final int band;
  final int bin;

  double get azimuthDeg => (bin + 0.5) * ScanCoverage.binDeg;
}

/// The angles a good model of this part needs, so filming ends as soon as they are in
/// (no fixed minute) and the guide can point at exactly what is missing.
///
/// * Outside: every side at normal height (22 of 24 is enough) and some from above.
/// * Detail: the front half-circle around where you started (±67°), normal height.
/// * Inside: a full turn at eye level, plus some floor and roof.
class ScanPlan {
  ScanPlan._(this.kind, this.mode, this.targets);

  final ScanPartKind kind;
  final ScanMode mode;

  /// Required views, grouped: each group is a band and the bins needed in it, with how
  /// many of them must be filled.
  final List<({int band, List<int> bins, int need})> targets;

  factory ScanPlan.forPart(ScanPartKind kind) {
    final all = [for (var i = 0; i < ScanCoverage.azimuthBins; i++) i];
    switch (kind) {
      case ScanPartKind.exterior:
        return ScanPlan._(kind, ScanMode.object, [
          (band: 1, bins: all, need: 22), // around, at normal height (bands 0+1 count, see filled())
          (band: 2, bins: all, need: 6), // a few from above
        ]);
      case ScanPartKind.detail:
        const front = [20, 21, 22, 23, 0, 1, 2, 3, 4];
        return ScanPlan._(kind, ScanMode.object, [(band: 1, bins: front, need: 8)]);
      case ScanPartKind.interior:
        return ScanPlan._(kind, ScanMode.room, [
          (band: 1, bins: all, need: 22),
          (band: 0, bins: all, need: 6),
          (band: 2, bins: all, need: 6),
        ]);
    }
  }

  /// Object scans: low and middle heights both count as "around". Rooms: exact band.
  bool _filled(ScanCoverage c, int band, int bin) {
    if (mode == ScanMode.object && band == 1) return c.count(0, bin) > 0 || c.count(1, bin) > 0;
    return c.count(band, bin) > 0;
  }

  /// 0–1: how much of what the plan needs is filmed.
  double progress(ScanCoverage c) {
    var have = 0, need = 0;
    for (final g in targets) {
      final got = g.bins.where((b) => _filled(c, g.band, b)).length;
      have += got < g.need ? got : g.need;
      need += g.need;
    }
    return need == 0 ? 1 : have / need;
  }

  bool complete(ScanCoverage c) => progress(c) >= 1;

  /// The nearest view still missing, preferring the current band's group first.
  ScanTarget? next(ScanCoverage c, double azimuthDeg, int currentBand) {
    final groups = [...targets]..sort((a, b) {
        // Unfinished groups only; the band you are in first, then the main (around) group.
        int rank(int band) => band == currentBand ? 0 : (band == 1 ? 1 : 2);
        return rank(a.band).compareTo(rank(b.band));
      });
    for (final g in groups) {
      final got = g.bins.where((b) => _filled(c, g.band, b)).length;
      if (got >= g.need) continue;
      ScanTarget? best;
      var bestD = 1e9;
      for (final b in g.bins) {
        if (_filled(c, g.band, b)) continue;
        final d = _angleDelta(azimuthDeg, (b + 0.5) * ScanCoverage.binDeg).abs();
        if (d < bestD) {
          bestD = d;
          best = ScanTarget(g.band, b);
        }
      }
      if (best != null) return best;
    }
    return null;
  }

  /// What to tell the seller to reach [t] from where they are.
  ScanMove moveTo(ScanTarget t, double azimuthDeg, int currentBand) {
    if (t.band != currentBand) {
      if (mode == ScanMode.object) {
        return t.band > currentBand ? ScanMove.raiseLookDown : ScanMove.lowerLookLevel;
      }
      return t.band > currentBand ? ScanMove.lookUp : ScanMove.lookDown;
    }
    final d = _angleDelta(azimuthDeg, t.azimuthDeg);
    if (d.abs() < ScanCoverage.binDeg / 2) return ScanMove.holdHere;
    // Heading grows counter-clockwise. Walking around an item while facing it, that is
    // moving to your right; standing still inside, it is turning left.
    if (mode == ScanMode.object) return d > 0 ? ScanMove.walkRight : ScanMove.walkLeft;
    return d > 0 ? ScanMove.turnLeft : ScanMove.turnRight;
  }

  /// Signed shortest turn from a to b in degrees (−180, 180].
  static double _angleDelta(double a, double b) {
    var d = (b - a) % 360;
    if (d > 180) d -= 360;
    if (d <= -180) d += 360;
    return d;
  }
}
