import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Offset;
import 'package:path_provider/path_provider.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../models/scan_models.dart';
import 'frame_analysis.dart';
import 'frame_encoder.dart';
import 'keyframe_selector.dart';
import 'scan_coverage.dart';
import 'scan_hints.dart';
import 'scan_manifest.dart';
import 'scan_motion.dart';
import 'scan_subject.dart';

enum ScanCameraStatus { starting, ready, noCamera, denied, failed }

/// What the live scan UI shows, updated a few times a second.
@immutable
class ScanLiveState {
  const ScanLiveState({
    this.camera = ScanCameraStatus.starting,
    this.recording = false,
    this.elapsedS = 0,
    this.savedFrames = 0,
    this.azimuthDeg = 0,
    this.hint,
    this.coverageRevision = 0,
    this.errorText,
  });

  final ScanCameraStatus camera;
  final bool recording;
  final double elapsedS;
  final int savedFrames;
  final double azimuthDeg;
  final ScanHint? hint;

  /// Bumps whenever [ScanCaptureController.coverage] changes (repaint the ring).
  final int coverageRevision;
  final String? errorText;

  ScanLiveState copyWith({
    ScanCameraStatus? camera,
    bool? recording,
    double? elapsedS,
    int? savedFrames,
    double? azimuthDeg,
    ScanHint? hint,
    bool clearHint = false,
    int? coverageRevision,
    String? errorText,
  }) =>
      ScanLiveState(
        camera: camera ?? this.camera,
        recording: recording ?? this.recording,
        elapsedS: elapsedS ?? this.elapsedS,
        savedFrames: savedFrames ?? this.savedFrames,
        azimuthDeg: azimuthDeg ?? this.azimuthDeg,
        hint: clearHint ? null : (hint ?? this.hint),
        coverageRevision: coverageRevision ?? this.coverageRevision,
        errorText: errorText ?? this.errorText,
      );
}

/// The finished capture, ready to upload.
class ScanCaptureResult {
  const ScanCaptureResult({
    required this.partKind,
    required this.partLabel,
    required this.mode,
    required this.keyframes,
    required this.durationS,
    required this.device,
    required this.coverage,
    required this.folder,
  });

  final ScanPartKind partKind;
  final String partLabel;
  final ScanMode mode;

  /// Chosen keyframes in time order; their files live in [folder].
  final List<ScanFrameCandidate> keyframes;
  final double durationS;
  final ScanDevice device;
  final ScanCoverage coverage;
  final Directory folder;
}

/// Runs the camera, motion sensors and frame picking for one guided scan.
class ScanCaptureController {
  ScanCaptureController({
    required this.partKind,
    required this.partLabel,
    this.maxDuration = const Duration(seconds: 60),
    this.selector = const KeyframeSelector(),
  })  : mode = ScanMode.forPart(partKind),
        coverage = ScanCoverage(ScanMode.forPart(partKind));

  final ScanPartKind partKind;
  final String partLabel;
  final ScanMode mode;
  final Duration maxDuration;
  final KeyframeSelector selector;
  final ScanCoverage coverage;

  /// Most frames kept on disk while filming (≈ 5 a second for a minute).
  static const maxCandidates = 320;

  /// Shortest gap between saved frames.
  static const minGapS = 0.18;

  final state = ValueNotifier(const ScanLiveState());
  final _motion = ScanMotion();
  final _hints = ScanHintEngine();
  final _encoder = FrameEncoderPool(maxBusy: 3);
  final _candidates = <ScanFrameCandidate>[];
  final _recentSharpness = <double>[];
  final _clock = Stopwatch();
  final _wall = Stopwatch()..start();

  /// The item the on-device detector is following (also before filming starts).
  final subject = ValueNotifier<SubjectBox?>(null);
  final _tracker = SubjectTracker();
  int _lastDetectMs = -1000;

  // What happened to each camera frame while filming (printed when filming stops).
  final _diag = <String, int>{};
  int _encodeMsTotal = 0;
  void _count(String k) => _diag[k] = (_diag[k] ?? 0) + 1;

  CameraController? _camera;
  CameraController? get camera => _camera;
  StreamSubscription<AccelerometerEvent>? _accelSub;
  StreamSubscription<GyroscopeEvent>? _gyroSub;
  Timer? _ticker;
  Directory? _folder;
  bool _analyzing = false;
  bool _disposed = false;
  int _nextId = 0;
  double _lastSavedT = -1;
  int _lastGyroUs = 0;
  int _sensorOrientation = 0;

  /// Fires when filming reaches [maxDuration]; the screen then calls [finish].
  VoidCallback? onTimeUp;

  bool get recording => state.value.recording;
  double get elapsedS => _clock.elapsedMicroseconds / 1e6;

  // ── Camera ────────────────────────────────────────────────────────
  Future<void> openCamera() async {
    _set(state.value.copyWith(camera: ScanCameraStatus.starting));
    try {
      final cams = await availableCameras();
      if (cams.isEmpty) return _set(state.value.copyWith(camera: ScanCameraStatus.noCamera));
      final back = cams.firstWhere((c) => c.lensDirection == CameraLensDirection.back, orElse: () => cams.first);
      _sensorOrientation = back.sensorOrientation;
      final c = CameraController(
        back,
        ResolutionPreset.veryHigh,
        enableAudio: false,
        imageFormatGroup: Platform.isIOS ? ImageFormatGroup.bgra8888 : ImageFormatGroup.nv21,
      );
      await c.initialize();
      if (_disposed) {
        await c.dispose();
        return;
      }
      try {
        await c.setFocusMode(FocusMode.auto);
        await c.setExposureMode(ExposureMode.auto);
      } catch (_) {}
      _camera = c;
      _set(state.value.copyWith(camera: ScanCameraStatus.ready));
      await _ensureStream();
    } on CameraException catch (e) {
      final denied = e.code.contains('Denied') || e.code.contains('denied') || e.code.contains('Restricted');
      _set(state.value.copyWith(
        camera: denied ? ScanCameraStatus.denied : ScanCameraStatus.failed,
        errorText: e.description,
      ));
    } catch (e) {
      // Simulators and some emulators have no camera plugin backend at all.
      _set(state.value.copyWith(camera: ScanCameraStatus.noCamera, errorText: '$e'));
    }
  }

  /// Releases the camera (app going to the background). Filming stops; frames so far stay.
  Future<void> closeCamera() async {
    final c = _camera;
    _camera = null;
    if (c == null) return;
    try {
      if (c.value.isStreamingImages) await c.stopImageStream();
    } catch (_) {}
    await c.dispose();
  }

  /// Frames flow from the moment the camera opens, so the item is found and locked on
  /// before the seller presses start.
  Future<void> _ensureStream() async {
    final c = _camera;
    if (c == null || c.value.isStreamingImages || _disposed) return;
    try {
      await c.startImageStream(_onFrame);
    } catch (e) {
      debugPrint('scan stream: $e');
    }
  }

  /// The seller tapped the preview at [point] (0–1, upright picture): follow that item.
  bool pinSubjectAt(Offset point) => _tracker.pinAt(point);

  // ── Filming ───────────────────────────────────────────────────────
  Future<void> start() async {
    final c = _camera;
    if (c == null || recording) return;
    await _clearFolder();
    _folder = await _newFolder();
    _candidates.clear();
    _recentSharpness.clear();
    coverage.clear();
    _motion.reset();
    _hints.reset();
    _lastSavedT = -1;
    _clock
      ..reset()
      ..start();
    _lastGyroUs = 0;
    _diag.clear();
    _encodeMsTotal = 0;
    _accelSub = accelerometerEventStream(samplingPeriod: SensorInterval.gameInterval)
        .listen((e) => _motion.onAccelerometer(e.x, e.y, e.z), onError: (_) {});
    _gyroSub = gyroscopeEventStream(samplingPeriod: SensorInterval.gameInterval).listen((e) {
      final now = _clock.elapsedMicroseconds;
      if (_lastGyroUs != 0) _motion.onGyroscope(e.x, e.y, e.z, (now - _lastGyroUs) / 1e6);
      _lastGyroUs = now;
    }, onError: (_) {});
    _ticker = Timer.periodic(const Duration(milliseconds: 200), (_) => _tick());
    unawaited(WakelockPlus.enable().catchError((_) {}));
    _set(state.value.copyWith(
      recording: true,
      elapsedS: 0,
      savedFrames: 0,
      clearHint: true,
      coverageRevision: state.value.coverageRevision + 1,
    ));
    await _ensureStream();
  }

  void _tick() {
    if (!recording) return;
    final t = elapsedS;
    _set(state.value.copyWith(elapsedS: t, azimuthDeg: _motion.azimuthDeg));
    if (t >= maxDuration.inMicroseconds / 1e6) onTimeUp?.call();
  }

  void _onFrame(CameraImage image) {
    if (image.planes.isEmpty || _disposed) return;
    final now = _wall.elapsedMilliseconds;
    if (now - _lastDetectMs >= 90) {
      _lastDetectMs = now;
      unawaited(_tracker.process(image, _sensorOrientation, now).then((s) {
        if (!_disposed && (s != null || _tracker.subject == null)) subject.value = _tracker.subject;
      }));
    }
    if (!recording) return;
    _count('frames');
    if (_analyzing) return _count('skipBusyAnalyze');
    _analyzing = true;
    try {
      _analyze(image);
    } catch (e) {
      debugPrint('scan frame: $e');
    } finally {
      _analyzing = false;
    }
  }

  void _analyze(CameraImage image) {
    final t = elapsedS;
    final plane = image.planes.first;
    final isBgra = image.format.group == ImageFormatGroup.bgra8888;
    final luma = LumaView(
      bytes: plane.bytes,
      width: image.width,
      height: image.height,
      rowStride: plane.bytesPerRow,
      pixelStride: isBgra ? 4 : 1,
      offset: isBgra ? 1 : 0,
    );
    final stats = FrameAnalysis.analyze(luma);
    final typical = _typicalSharpness();
    _recentSharpness.add(stats.sharpness);
    if (_recentSharpness.length > 90) _recentSharpness.removeAt(0);

    final az = _motion.azimuthDeg;
    final el = _motion.elevationDeg(mode);
    final hint = _hints.update(ScanSignals(
      elapsedS: t,
      maxS: maxDuration.inMicroseconds / 1e6,
      turnRate: _motion.turnRate,
      shakeRate: _motion.shakeRate,
      exposure: stats.exposure,
      sharpness: stats.sharpness,
      typicalSharpness: typical,
      coverage: coverage,
      subject: _tracker.subject,
      secondsSinceSubject: _tracker.secondsSinceSeen(_wall.elapsedMilliseconds),
    ));
    if (hint != state.value.hint) _set(state.value.copyWith(hint: hint, clearHint: hint == null));

    // Save this frame? Sharp enough, not too soon after the last one, room on disk and
    // a free encoder. A frame from an empty cell is always welcome even if a bit soft.
    if (_candidates.length >= maxCandidates) return _count('skipFull');
    if (t - _lastSavedT < minGapS) return _count('skipGap');
    if (!_encoder.hasRoom) return _count('skipEncoderBusy');
    final band = ScanCoverage.band(mode, el);
    final bin = ScanCoverage.azimuthBin(az);
    final newCell = coverage.count(band, bin) == 0;
    // When few frames are getting through (dim light, slow phone), relax the bar.
    final starving = t > 3 && _nextId / t < 3;
    final bar = newCell ? 0.4 : (starving ? 0.6 : 0.8);
    final sharpEnough = typical <= 0 || stats.sharpness >= typical * bar;
    if (!sharpEnough) return _count('skipSoft');
    if (stats.exposure < 0.04) return _count('skipDark');

    final folder = _folder;
    if (folder == null) return;
    final id = _nextId++;
    _lastSavedT = t;
    final req = FrameEncodeRequest(
      // iOS reuses the buffer after this callback; Android hands us a fresh one.
      bytes: isBgra ? Uint8List.fromList(plane.bytes) : plane.bytes,
      format: isBgra ? RawFrameFormat.bgra8888 : RawFrameFormat.nv21,
      width: image.width,
      height: image.height,
      rowStride: plane.bytesPerRow,
      rotationDeg: Platform.isAndroid ? _sensorOrientation : 0,
      outPath: '${folder.path}/c_$id.jpg',
    );
    final started = _wall.elapsedMilliseconds;
    _count('encodeStarted');
    unawaited(_encoder.encode(req).then((out) {
      _encodeMsTotal += _wall.elapsedMilliseconds - started;
      if (out == null || _disposed) return;
      _candidates.add(ScanFrameCandidate(
        id: id,
        t: t,
        sharpness: stats.sharpness,
        exposure: stats.exposure,
        azimuthDeg: az,
        elevationDeg: el,
        signature: stats.signature,
        path: out.path,
        width: out.width,
        height: out.height,
      ));
      coverage.add(az, el);
      _set(state.value.copyWith(
        savedFrames: _candidates.length,
        coverageRevision: state.value.coverageRevision + 1,
      ));
    }));
  }

  double _typicalSharpness() {
    if (_recentSharpness.length < 8) return 0;
    final s = [..._recentSharpness]..sort();
    return s[s.length ~/ 2];
  }

  Future<void> _stopStreams() async {
    _ticker?.cancel();
    _ticker = null;
    await _accelSub?.cancel();
    await _gyroSub?.cancel();
    _accelSub = null;
    _gyroSub = null;
    _clock.stop();
    final c = _camera;
    try {
      if (c != null && c.value.isStreamingImages) await c.stopImageStream();
    } catch (_) {}
    unawaited(WakelockPlus.disable().catchError((_) {}));
  }

  /// Stops filming, picks the keyframes and deletes the rest. Returns null when nothing usable
  /// was saved.
  Future<ScanCaptureResult?> finish() async {
    if (!recording) return null;
    final duration = elapsedS;
    _set(state.value.copyWith(recording: false, elapsedS: duration));
    await _stopStreams();
    await _encoder.drain();
    final folder = _folder;
    final enc = _diag['encodeStarted'] ?? 0;
    debugPrint('scan capture: ${duration.toStringAsFixed(1)}s, saved ${_candidates.length}, '
        'avg save ${enc == 0 ? 0 : _encodeMsTotal ~/ enc} ms, $_diag');
    if (folder == null || _candidates.isEmpty) return null;

    final chosen = selector.select(_candidates, mode);
    final keep = {for (final c in chosen) c.id};
    for (final c in _candidates) {
      if (!keep.contains(c.id)) {
        try {
          File(c.path).deleteSync();
        } catch (_) {}
      }
    }
    final chosenCoverage = ScanCoverage(mode);
    for (final c in chosen) {
      chosenCoverage.add(c.azimuthDeg, c.elevationDeg);
    }
    _folder = null; // the upload queue owns it now
    return ScanCaptureResult(
      partKind: partKind,
      partLabel: partLabel,
      mode: mode,
      keyframes: chosen,
      durationS: duration,
      device: await describeDevice(),
      coverage: chosenCoverage,
      folder: folder,
    );
  }

  /// Stops filming and throws the frames away.
  Future<void> discard() async {
    if (recording) {
      _set(state.value.copyWith(recording: false));
      await _stopStreams();
      await _encoder.drain();
    }
    await _clearFolder();
    _candidates.clear();
    coverage.clear();
    _set(state.value.copyWith(elapsedS: 0, savedFrames: 0, clearHint: true, coverageRevision: state.value.coverageRevision + 1));
    await _ensureStream();
  }


  Future<void> dispose() async {
    _disposed = true;
    if (recording) await _stopStreams();
    await closeCamera();
    await _tracker.close();
    await _clearFolder();
    state.dispose();
    subject.dispose();
  }

  // ── Helpers ───────────────────────────────────────────────────────
  void _set(ScanLiveState s) {
    if (!_disposed) state.value = s;
  }

  Future<Directory> _newFolder() async {
    final base = await getTemporaryDirectory();
    final d = Directory('${base.path}/oneova_scan/${DateTime.now().microsecondsSinceEpoch}');
    return d.create(recursive: true);
  }

  Future<void> _clearFolder() async {
    final d = _folder;
    _folder = null;
    if (d == null) return;
    try {
      await d.delete(recursive: true);
    } catch (_) {}
  }

  static Future<ScanDevice> describeDevice() async {
    try {
      final info = DeviceInfoPlugin();
      if (Platform.isAndroid) {
        final a = await info.androidInfo;
        return ScanDevice(model: '${a.manufacturer} ${a.model}', os: 'android ${a.version.release}');
      }
      if (Platform.isIOS) {
        final i = await info.iosInfo;
        return ScanDevice(model: i.utsname.machine, os: 'ios ${i.systemVersion}');
      }
    } catch (_) {}
    return ScanDevice(model: 'unknown', os: Platform.operatingSystem);
  }
}
