import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:oneova/shops3d/models/scan_models.dart';
import 'package:oneova/shops3d/scan/scan_coverage.dart';
import 'package:oneova/shops3d/scan/scan_hints.dart';
import 'package:oneova/shops3d/scan/scan_import.dart';
import 'package:oneova/shops3d/scan/scan_plan.dart';
import 'package:oneova/shops3d/scan/scan_shape.dart';
import 'package:oneova/shops3d/scan/scan_subject.dart';

void main() {
  group('scan plan (no fixed minute)', () {
    test('outside needs every side and some from above', () {
      final plan = ScanPlan.forPart(ScanPartKind.exterior);
      final c = ScanCoverage(ScanMode.object);
      expect(plan.progress(c), 0);
      for (var a = 0.0; a < 360; a += 15) {
        c.add(a + 1, 20);
      }
      expect(plan.complete(c), isFalse, reason: 'no top views yet');
      final next = plan.next(c, 0, 1)!;
      expect(next.band, 2);
      expect(plan.moveTo(next, 0, 1), ScanMove.raiseLookDown);
      for (var a = 0.0; a < 90; a += 15) {
        c.add(a + 1, 60);
      }
      expect(plan.complete(c), isTrue);
    });

    test('low and middle heights both count as "around" for objects', () {
      final plan = ScanPlan.forPart(ScanPartKind.exterior);
      final c = ScanCoverage(ScanMode.object);
      for (var a = 0.0; a < 360; a += 15) {
        c.add(a + 1, 5); // low band
      }
      for (var a = 0.0; a < 90; a += 15) {
        c.add(a + 1, 60);
      }
      expect(plan.complete(c), isTrue);
    });

    test('detail is done after the front half-circle', () {
      final plan = ScanPlan.forPart(ScanPartKind.detail);
      final c = ScanCoverage(ScanMode.object);
      for (var a = -60.0; a <= 60; a += 15) {
        c.add(a, 20);
      }
      expect(plan.complete(c), isTrue);
    });

    test('points the shortest way to the next missing side', () {
      final plan = ScanPlan.forPart(ScanPartKind.exterior);
      final c = ScanCoverage(ScanMode.object)..add(1, 20);
      final t = plan.next(c, 1, 1)!;
      expect(t.band, 1);
      final move = plan.moveTo(t, 1, 1);
      expect(move, anyOf(ScanMove.walkRight, ScanMove.walkLeft));
      // Neighbour bin 1 (15–30°) is ahead (+): walking around while facing it = right.
      expect(plan.moveTo(const ScanTarget(1, 1), 1, 1), ScanMove.walkRight);
      expect(plan.moveTo(const ScanTarget(1, 23), 1, 1), ScanMove.walkLeft);
      // Inside, the same heading change is a turn to the left.
      final room = ScanPlan.forPart(ScanPartKind.interior);
      expect(room.moveTo(const ScanTarget(1, 1), 1, 1), ScanMove.turnLeft);
      expect(room.moveTo(const ScanTarget(2, 1), 1, 1), ScanMove.lookUp);
    });

    test('hints follow the plan and say when every angle is in', () {
      final plan = ScanPlan.forPart(ScanPartKind.detail);
      final c = ScanCoverage(ScanMode.object);
      ScanSignals sig(double az) => ScanSignals(
            elapsedS: 5,
            maxS: 120,
            turnRate: 0.1,
            shakeRate: 0.1,
            exposure: 0.5,
            sharpness: 100,
            typicalSharpness: 100,
            coverage: c,
            plan: plan,
            azimuthDeg: az,
            elevationDeg: 20,
            subject: const SubjectBox(box: Rect.fromLTWH(0.3, 0.3, 0.4, 0.4)),
          );
      c.add(5, 20);
      expect(ScanHintEngine.rawHint(sig(5))!.isGuide, isTrue);
      for (var a = -60.0; a <= 60; a += 15) {
        c.add(a, 20);
      }
      expect(ScanHintEngine.rawHint(sig(5)), ScanHint.allSides);
    });
  });

  group('subject', () {
    test('framing hints from the detected item', () {
      final c = ScanCoverage(ScanMode.object);
      ScanHint? h(SubjectBox? s, {double since = 0}) => ScanHintEngine.rawHint(ScanSignals(
            elapsedS: 5,
            maxS: 120,
            turnRate: 0.1,
            shakeRate: 0.1,
            exposure: 0.5,
            sharpness: 100,
            typicalSharpness: 100,
            coverage: c,
            subject: s,
            secondsSinceSubject: since,
          ));
      expect(h(null, since: 5), ScanHint.pointAtItem);
      expect(h(const SubjectBox(box: Rect.fromLTWH(0.45, 0.45, 0.1, 0.1))), ScanHint.moveCloser);
      expect(h(const SubjectBox(box: Rect.fromLTWH(0, 0, 1, 0.95))), ScanHint.stepBack);
      expect(h(const SubjectBox(box: Rect.fromLTWH(0.0, 0.05, 0.35, 0.35))), ScanHint.keepCentered);
    });

    test('chooses the big central item, or the one the seller tapped', () {
      const items = [
        DetectedItem(Rect.fromLTWH(0.3, 0.3, 0.4, 0.4), trackingId: 1),
        DetectedItem(Rect.fromLTWH(0.0, 0.0, 0.15, 0.15), trackingId: 2),
        DetectedItem(Rect.fromLTWH(0.9, 0.9, 0.05, 0.05), trackingId: 3), // too small
      ];
      expect(SubjectChooser.choose(items)!.trackingId, 1);
      expect(SubjectChooser.choose(items, pinnedId: 2)!.trackingId, 2);
      expect(SubjectChooser.at(items, const Offset(0.05, 0.05))!.trackingId, 2);
      expect(SubjectChooser.at(items, const Offset(0.5, 0.95)), isNull);
    });

    test('part advice: vehicles outside + inside, spaces inside, else outside', () {
      expect(PartAdvisor.suggest(category: 'Vehicles', title: 'Toyota Corolla car'),
          [ScanPartKind.exterior, ScanPartKind.interior]);
      expect(PartAdvisor.suggest(title: 'Studio apartment'), [ScanPartKind.interior]);
      expect(PartAdvisor.suggest(category: 'Furniture', title: 'Grey sofa'), [ScanPartKind.exterior]);
      expect(PartAdvisor.suggest(title: 'Scarf'), [ScanPartKind.exterior], reason: '"car" inside a word does not count');
      expect(PartAdvisor.looksInside(const SubjectBox(box: Rect.fromLTWH(0, 0, 1, 0.9), label: 'Place')), isTrue);
    });
  });

  group('outline', () {
    test('mask → grid, cropped to the chosen item, with depth peaking in the middle', () {
      const w = 40, h = 40;
      final mask = List<double>.filled(w * h, 0);
      void blob(int x0, int y0, int x1, int y1) {
        for (var y = y0; y < y1; y++) {
          for (var x = x0; x < x1; x++) {
            mask[y * w + x] = 1;
          }
        }
      }

      blob(10, 10, 30, 30); // the item
      blob(0, 0, 4, 4); // something else in the corner
      final s = SubjectShape.fromMask(mask, w, h, crop: const Rect.fromLTWH(0.25, 0.25, 0.5, 0.5), cols: 20, rows: 20)!;
      expect(s.bounds.left, closeTo(0.25, 0.06));
      expect(s.bounds.right, closeTo(0.75, 0.06));
      expect(s.isIn(0, 0), isFalse, reason: 'outside the chosen box');
      expect(s.isIn(10, 10), isTrue);
      expect(s.depthAt(10, 10), greaterThan(s.depthAt(5, 10)));
      expect(s.depthAt(10, 10), closeTo(1, 0.15));
      expect(s.area, closeTo(0.25, 0.05));
    });

    test('empty mask gives no shape; blending moves halfway', () {
      expect(SubjectShape.fromMask(List.filled(100, 0.0), 10, 10), isNull);
      final a = SubjectShape.fromMask([for (var i = 0; i < 100; i++) i < 50 ? 1.0 : 0.0], 10, 10, cols: 10, rows: 10)!;
      final b = SubjectShape.fromMask([for (var i = 0; i < 100; i++) i >= 50 ? 1.0 : 0.0], 10, 10, cols: 10, rows: 10)!;
      final m = a.blend(b, 0.5);
      expect(m.inside[0], closeTo(128, 1));
      expect(m.bounds.top, closeTo(0.25, 0.01));
    });

    test('NV21 shrink keeps both planes in step', () {
      const w = 16, h = 8;
      final src = Uint8List(w * h * 3 ~/ 2);
      for (var i = 0; i < w * h; i++) {
        src[i] = i % w; // brightness = x
      }
      src.fillRange(w * h, src.length, 128);
      final s = ShapeSegmenter.shrinkNv21(src, w, h, w, 2);
      expect([s.w, s.h], [8, 4]);
      expect(s.bytes.length, 8 * 4 * 3 ~/ 2);
      expect(s.bytes[3], 6, reason: 'pixel 3 came from source x = 6');
      expect(s.bytes[8 * 4], 128);
    });
  });

  test('imported photo: upright, measured, long edge capped', () {
    final big = img.Image(width: 3000, height: 1000);
    for (var y = 0; y < 1000; y++) {
      for (var x = 0; x < 3000; x++) {
        final v = ((x ~/ 50) + (y ~/ 50)).isEven ? 220 : 30;
        big.setPixelRgb(x, y, v, v, v);
      }
    }
    final dir = Directory.systemTemp.createTempSync('scan_imp');
    final r = prepareImported(Uint8List.fromList(img.encodePng(big)), '${dir.path}/a.jpg')!;
    expect(r.width, 2560);
    expect(r.sharpness, greaterThan(10));
    expect(r.exposure, closeTo(0.49, 0.05));
    expect(img.decodeJpg(File('${dir.path}/a.jpg').readAsBytesSync())!.width, 2560);
    dir.deleteSync(recursive: true);
  });
}
