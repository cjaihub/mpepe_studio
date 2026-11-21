import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:oneova/shops3d/models/scan_models.dart';
import 'package:oneova/shops3d/scan/frame_analysis.dart';
import 'package:oneova/shops3d/scan/frame_encoder.dart';
import 'package:oneova/shops3d/scan/keyframe_selector.dart';
import 'package:oneova/shops3d/scan/scan_coverage.dart';
import 'package:oneova/shops3d/scan/scan_hints.dart';
import 'package:oneova/shops3d/scan/scan_manifest.dart';
import 'package:oneova/shops3d/scan/scan_motion.dart';

Uint8List _sig(int v) => Uint8List.fromList(List.filled(64, v));

ScanFrameCandidate _c(int id, {double t = 0, double sharp = 100, double az = 0, double el = 20, int sig = 0}) =>
    ScanFrameCandidate(id: id, t: t, sharpness: sharp, exposure: 0.5, azimuthDeg: az, elevationDeg: el, signature: _sig(sig));

void main() {
  group('coverage binning', () {
    test('azimuth bins are 15° wide and wrap', () {
      expect(ScanCoverage.azimuthBin(0), 0);
      expect(ScanCoverage.azimuthBin(14.9), 0);
      expect(ScanCoverage.azimuthBin(15), 1);
      expect(ScanCoverage.azimuthBin(359.9), 23);
      expect(ScanCoverage.azimuthBin(360), 0);
      expect(ScanCoverage.azimuthBin(-10), 23);
      expect(ScanCoverage.azimuthBin(725), 0);
    });

    test('elevation bands per mode', () {
      expect(ScanCoverage.band(ScanMode.object, 0), 0);
      expect(ScanCoverage.band(ScanMode.object, 20), 1);
      expect(ScanCoverage.band(ScanMode.object, 60), 2);
      expect(ScanCoverage.band(ScanMode.room, -40), 0);
      expect(ScanCoverage.band(ScanMode.room, 0), 1);
      expect(ScanCoverage.band(ScanMode.room, 35), 2);
    });

    test('inside = room mode, others = object', () {
      expect(ScanMode.forPart(ScanPartKind.interior), ScanMode.room);
      expect(ScanMode.forPart(ScanPartKind.exterior), ScanMode.object);
      expect(ScanMode.forPart(ScanPartKind.detail), ScanMode.object);
    });

    test('filled counts azimuth bins in any band; band ratios and back side', () {
      final c = ScanCoverage(ScanMode.object);
      expect(c.backEmpty, isTrue);
      c.add(5, 20); // bin 0, band 1
      c.add(7, 70); // bin 0, band 2
      c.add(185, 0); // bin 12, band 0
      expect(c.filled, 2);
      expect(c.bandRatios, [1 / 24, 1 / 24, 1 / 24]);
      expect(c.backEmpty, isFalse);
      expect(c.emptyBinsFrom(0).first, isNot(0));
      final json = c.toJson();
      expect(json['azimuthBins'], 24);
      expect(json['filled'], 2);
      expect(json['elevationBands'], [0.04, 0.04, 0.04]);
    });

    test('a full circle fills every bin', () {
      final c = ScanCoverage(ScanMode.object);
      for (var a = 0.0; a < 360; a += 5) {
        c.add(a, 20);
      }
      expect(c.filled, 24);
      expect(c.filledRatio, 1);
      expect(c.emptyBinsFrom(90), isEmpty);
    });
  });

  group('frame analysis', () {
    Uint8List checker(int w, int h, int cell) {
      final g = Uint8List(w * h);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          g[y * w + x] = ((x ~/ cell) + (y ~/ cell)).isEven ? 230 : 20;
        }
      }
      return g;
    }

    Uint8List blur(Uint8List g, int w, int h) {
      final out = Uint8List(w * h);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          var s = 0, n = 0;
          for (var dy = -3; dy <= 3; dy++) {
            for (var dx = -3; dx <= 3; dx++) {
              final xx = x + dx, yy = y + dy;
              if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
              s += g[yy * w + xx];
              n++;
            }
          }
          out[y * w + x] = s ~/ n;
        }
      }
      return out;
    }

    test('sharp image scores higher than its blurred copy', () {
      const w = 160, h = 120;
      final sharp = checker(w, h, 8);
      final soft = blur(sharp, w, h);
      final a = FrameAnalysis.analyze(LumaView(bytes: sharp, width: w, height: h, rowStride: w), targetWidth: 160);
      final b = FrameAnalysis.analyze(LumaView(bytes: soft, width: w, height: h, rowStride: w), targetWidth: 160);
      expect(a.sharpness, greaterThan(b.sharpness * 3));
      expect(a.exposure, closeTo(0.49, 0.02));
    });

    test('flat image has zero sharpness and reads BGRA green channel', () {
      const w = 40, h = 30;
      final bgra = Uint8List(w * h * 4);
      for (var i = 0; i < w * h; i++) {
        bgra[i * 4 + 1] = 255;
      }
      final s = FrameAnalysis.analyze(
          LumaView(bytes: bgra, width: w, height: h, rowStride: w * 4, pixelStride: 4, offset: 1));
      expect(s.sharpness, 0);
      expect(s.exposure, 1);
      expect(s.signature.length, 64);
    });

    test('signature distance spots the same view', () {
      expect(FrameAnalysis.signatureDistance(_sig(100), _sig(102)), 2);
      expect(FrameAnalysis.signatureDistance(_sig(0), _sig(200)), 200);
    });
  });

  group('keyframe selection', () {
    test('spreads frames evenly across cells before taking seconds', () {
      // Cell A (bin 0) has 10 very sharp frames, cell B (bin 12) has 2 softer ones.
      final all = [
        for (var i = 0; i < 10; i++) _c(i, t: i.toDouble(), sharp: 500, az: 2, sig: i * 20),
        _c(100, t: 20, sharp: 200, az: 182, sig: 1),
        _c(101, t: 22, sharp: 190, az: 183, sig: 60),
      ];
      const sel = KeyframeSelector(minFrames: 1, maxFrames: 4);
      final picked = sel.select(all, ScanMode.object);
      expect(picked.length, 4);
      expect(picked.where((c) => c.azimuthDeg > 180).length, 2, reason: 'the thin cell is not starved');
      // Result is in time order.
      expect([for (final c in picked) c.t], orderedEquals([...picked.map((c) => c.t)]..sort()));
    });

    test('keeps the sharpest in each cell and drops near-duplicates', () {
      final all = [
        _c(1, t: 1.0, sharp: 300, sig: 50),
        _c(2, t: 1.2, sharp: 290, sig: 51), // same view a moment later
        _c(3, t: 5.0, sharp: 150, sig: 120), // softer but a different view
      ];
      final picked = const KeyframeSelector(minFrames: 1, maxFrames: 10).select(all, ScanMode.object);
      expect(picked.map((c) => c.id), [1, 3]);
    });

    test('drops blurry frames in later rounds', () {
      final all = [
        for (var i = 0; i < 9; i++) _c(i, t: i * 2.0, sharp: 300, sig: i * 25),
        _c(50, t: 30, sharp: 20, sig: 240), // far below median
      ];
      final picked = const KeyframeSelector(minFrames: 1, maxFrames: 20).select(all, ScanMode.object);
      expect(picked.map((c) => c.id), isNot(contains(50)));
    });

    test('tops up to the minimum when the filter leaves too few', () {
      final all = [for (var i = 0; i < 5; i++) _c(i, t: i * 0.1, sharp: 100.0 + i, sig: 10)];
      final picked = const KeyframeSelector(minFrames: 4, maxFrames: 10).select(all, ScanMode.object);
      expect(picked.length, 4);
    });

    test('caps at maxFrames for a realistic one-minute capture', () {
      final rnd = math.Random(7);
      final all = [
        for (var i = 0; i < 320; i++)
          _c(i, t: i * 0.19, sharp: 80 + rnd.nextDouble() * 200, az: i * 360 / 320 * 1.1, el: 5 + rnd.nextDouble() * 60, sig: rnd.nextInt(255)),
      ];
      final picked = const KeyframeSelector().select(all, ScanMode.object);
      expect(picked.length, inInclusiveRange(150, 250));
      final cov = ScanCoverage(ScanMode.object);
      for (final c in picked) {
        cov.add(c.azimuthDeg, c.elevationDeg);
      }
      expect(cov.filled, 24);
      expect(picked.map((c) => c.id).toSet().length, picked.length);
    });

    test('empty input', () {
      expect(const KeyframeSelector().select(const [], ScanMode.room), isEmpty);
    });
  });

  group('scan.json', () {
    test('matches contract section 2', () {
      final frames = ScanManifest.framesFor([
        _c(9, t: 2.345, sharp: 182.44, az: -10, el: 12),
        _c(3, t: 0.12, sharp: 150.06, az: 35, el: 12),
      ]);
      expect(frames.map((f) => f.file), ['f_0000.jpg', 'f_0001.jpg']);
      final json = ScanManifest.build(
        scanId: 's_abc',
        productId: 'p1',
        partId: 'main',
        partKind: ScanPartKind.exterior,
        mode: ScanMode.object,
        device: const ScanDevice(model: 'Pixel 9', os: 'android 15'),
        durationS: 58.24,
        frames: frames,
      );
      // Round-trips through JSON text unchanged.
      final decoded = jsonDecode(ScanManifest.encode(json)) as Map<String, dynamic>;
      expect(decoded['version'], 1);
      expect(decoded['scanId'], 's_abc');
      expect(decoded['productId'], 'p1');
      expect(decoded['partId'], 'main');
      expect(decoded['partKind'], 'exterior');
      expect(decoded['mode'], 'object');
      expect(decoded['device'], {'model': 'Pixel 9', 'os': 'android 15', 'hasDepth': false});
      expect(decoded['durationS'], 58.2);
      final f0 = (decoded['frames'] as List).first as Map;
      expect(f0.keys.toSet(), {'file', 't', 'sharpness', 'exposure', 'intrinsics', 'pose', 'coverage'});
      expect(f0['file'], 'f_0000.jpg');
      expect(f0['t'], 0.12);
      expect(f0['sharpness'], 150.1);
      expect(f0['intrinsics'], isNull);
      expect(f0['pose'], isNull);
      expect(f0['coverage'], {'azimuthDeg': 35.0, 'elevationDeg': 12.0});
      final f1 = (decoded['frames'] as List)[1] as Map;
      expect((f1['coverage'] as Map)['azimuthDeg'], 350.0, reason: 'azimuth normalised to 0–360');
      expect(decoded['coverage'], {'azimuthBins': 24, 'filled': 2, 'elevationBands': [0.08, 0.0, 0.0]});
    });

    test('interior uses room mode', () {
      final json = ScanManifest.build(
        scanId: 's',
        productId: 'p',
        partId: 'inside',
        partKind: ScanPartKind.interior,
        mode: ScanMode.forPart(ScanPartKind.interior),
        device: const ScanDevice(model: 'iPhone16,1', os: 'ios 18.2'),
        durationS: 10,
        frames: const [],
      );
      expect(json['mode'], 'room');
      expect(json['partKind'], 'interior');
      expect(json['frames'], isEmpty);
    });

    test('frame JSON round-trips (upload queue state)', () {
      const f = ScanManifestFrame(file: 'f_0007.jpg', t: 1.5, sharpness: 10, exposure: 0.4, azimuthDeg: 90, elevationDeg: -5);
      final back = ScanManifestFrame.fromJson(jsonDecode(jsonEncode(f.toJson())) as Map<String, dynamic>);
      expect(back.file, f.file);
      expect(back.azimuthDeg, 90);
      expect(back.pose, isNull);
    });
  });

  group('motion and hints', () {
    test('upright phone is level; heading follows turn around up', () {
      final m = ScanMotion()..onAccelerometer(0, 9.81, 0);
      expect(m.pitchDeg, closeTo(0, 0.01));
      for (var i = 0; i < 100; i++) {
        m.onGyroscope(0, math.pi / 2, 0, 0.01); // 90°/s around device y (= up) for 1 s
      }
      expect(m.azimuthDeg, closeTo(90, 0.5));
      expect(m.turnRate, greaterThan(1));
    });

    test('tilting the camera down raises object elevation', () {
      // Phone tipped back 30°: camera looks down.
      final a = 30 * math.pi / 180;
      final m = ScanMotion()..onAccelerometer(0, 9.81 * math.cos(a), 9.81 * math.sin(a));
      expect(m.pitchDeg, closeTo(-30, 0.5));
      expect(m.elevationDeg(ScanMode.object), closeTo(30, 0.5));
      expect(m.elevationDeg(ScanMode.room), closeTo(-30, 0.5));
    });

    ScanSignals sig({double t = 10, double turn = 0.2, double shake = 0.1, double exp = 0.5, double sharp = 100, ScanCoverage? cov}) =>
        ScanSignals(
          elapsedS: t,
          maxS: 60,
          turnRate: turn,
          shakeRate: shake,
          exposure: exp,
          sharpness: sharp,
          typicalSharpness: 100,
          coverage: cov ?? ScanCoverage(ScanMode.object),
        );

    test('raw hints in plain words, most important first', () {
      expect(ScanHintEngine.rawHint(sig(exp: 0.08)), ScanHint.tooDark);
      expect(ScanHintEngine.rawHint(sig(turn: 1.4)), ScanHint.moveSlower);
      expect(ScanHintEngine.rawHint(sig(sharp: 30, turn: 0.1)), ScanHint.holdSteadier);
      expect(ScanHintEngine.rawHint(sig()), isNull);
      expect(ScanHintEngine.rawHint(sig(t: 30)), ScanHint.goAroundBack);
      expect(ScanHint.goAroundBack.text, 'Go around the back');
    });

    test('engine waits before showing and keeps a hint on screen', () {
      final e = ScanHintEngine(settleS: 0.5, minShowS: 2);
      expect(e.update(sig(t: 1, turn: 1.4)), isNull);
      expect(e.update(sig(t: 1.6, turn: 1.4)), ScanHint.moveSlower);
      expect(e.update(sig(t: 2.5)), ScanHint.moveSlower, reason: 'stays at least 2 s');
      expect(e.update(sig(t: 3.0)), ScanHint.moveSlower);
      expect(e.update(sig(t: 4.0)), isNull);
    });
  });

  test('encodes an NV21 frame to an upright JPEG capped at the long edge', () {
    const w = 64, h = 48;
    final nv21 = Uint8List(w * h * 3 ~/ 2)..fillRange(0, w * h, 120)..fillRange(w * h, w * h * 3 ~/ 2, 128);
    final dir = Directory.systemTemp.createTempSync('scan_enc');
    final out = encodeFrame(FrameEncodeRequest(
      bytes: nv21,
      format: RawFrameFormat.nv21,
      width: w,
      height: h,
      rowStride: w,
      rotationDeg: 90,
      outPath: '${dir.path}/f.jpg',
      maxLongEdge: 32,
    ));
    expect(out.width, 24);
    expect(out.height, 32);
    expect(File(out.path).lengthSync(), greaterThan(100));
    dir.deleteSync(recursive: true);
  });

  test('NV21 rotation puts the top-left corner top-right after a quarter turn', () {
    const w = 8, h = 4;
    final nv21 = Uint8List(w * h * 3 ~/ 2)..fillRange(w * h, w * h * 3 ~/ 2, 128);
    nv21[0] = 235; // bright top-left pixel, rest black
    final dir = Directory.systemTemp.createTempSync('scan_rot');
    final out = encodeFrame(FrameEncodeRequest(
      bytes: nv21,
      format: RawFrameFormat.nv21,
      width: w,
      height: h,
      rowStride: w,
      rotationDeg: 90,
      outPath: '${dir.path}/f.jpg',
      quality: 100,
    ));
    expect([out.width, out.height], [4, 8]);
    final decoded = img.decodeJpg(File(out.path).readAsBytesSync())!;
    expect(decoded.getPixel(3, 0).r, greaterThan(decoded.getPixel(0, 0).r + 40));
    dir.deleteSync(recursive: true);
  });
}
