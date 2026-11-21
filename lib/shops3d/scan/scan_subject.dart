import 'dart:io';
import 'dart:ui' show Offset, Rect, Size;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:google_mlkit_object_detection/google_mlkit_object_detection.dart';

import '../models/scan_models.dart';

/// The item being filmed, as found by on-device object detection.
/// [box] is in upright-picture coordinates, 0–1 on both axes.
@immutable
class SubjectBox {
  const SubjectBox({required this.box, this.trackingId, this.label, this.confidence = 0, this.locked = false});

  final Rect box;
  final int? trackingId;

  /// Coarse on-device class ("Home good", "Fashion good", "Place", …) when known.
  final String? label;
  final double confidence;

  /// Same item held steadily for a moment.
  final bool locked;

  double get area => box.width * box.height;
  Offset get center => box.center;

  /// How far the centre is from the middle of the picture (0 = centred, ~0.7 = corner).
  double get offCenter => (center - const Offset(0.5, 0.5)).distance;

  /// Number of picture edges the box touches (the item is cut off).
  int get edgesTouched {
    const m = 0.02;
    var n = 0;
    if (box.left <= m) n++;
    if (box.top <= m) n++;
    if (box.right >= 1 - m) n++;
    if (box.bottom >= 1 - m) n++;
    return n;
  }

  SubjectBox copyWith({bool? locked}) =>
      SubjectBox(box: box, trackingId: trackingId, label: label, confidence: confidence, locked: locked ?? this.locked);
}

/// One raw detection, normalised (pure data so the choice logic can be tested).
@immutable
class DetectedItem {
  const DetectedItem(this.box, {this.trackingId, this.label, this.confidence = 0});
  final Rect box;
  final int? trackingId;
  final String? label;
  final double confidence;
}

class SubjectChooser {
  SubjectChooser._();

  /// Picks the item to scan: the one the seller tapped ([pinnedId]) if still seen, else the
  /// biggest item near the middle. Tiny boxes (< 1.5 % of the picture) are ignored.
  static DetectedItem? choose(List<DetectedItem> items, {int? pinnedId}) {
    if (items.isEmpty) return null;
    if (pinnedId != null) {
      for (final i in items) {
        if (i.trackingId == pinnedId) return i;
      }
    }
    DetectedItem? best;
    var bestScore = -1.0;
    for (final i in items) {
      final area = i.box.width * i.box.height;
      if (area < 0.015) continue;
      final off = (i.box.center - const Offset(0.5, 0.5)).distance;
      final score = area * (1.2 - off);
      if (score > bestScore) {
        bestScore = score;
        best = i;
      }
    }
    return best;
  }

  /// The item under a tap (0–1 coordinates), smallest first so a cup on a table wins.
  static DetectedItem? at(List<DetectedItem> items, Offset point) {
    final hits = items.where((i) => i.box.inflate(0.03).contains(point)).toList()
      ..sort((a, b) => (a.box.width * a.box.height).compareTo(b.box.width * b.box.height));
    return hits.isEmpty ? null : hits.first;
  }
}

/// Which parts to film, from what the AI knows about the product.
class PartAdvisor {
  PartAdvisor._();

  static const _vehicles = [
    'car', 'vehicle', 'truck', 'van', 'bus', 'suv', 'pickup', 'motorhome', 'caravan', 'camper',
    'boat', 'yacht', 'tractor', 'minibus', 'sedan', 'hatchback', 'automotive',
  ];
  static const _spaces = ['room', 'apartment', 'house', 'office', 'studio', 'interior', 'shop space', 'property'];

  static bool _has(String text, List<String> words) {
    final t = ' ${text.toLowerCase()} ';
    return words.any((w) => RegExp('[^a-z]$w(s)?[^a-z]').hasMatch(t));
  }

  /// Parts in filming order. Vehicles: outside then inside. Spaces: inside. Else: outside.
  static List<ScanPartKind> suggest({String? category, String? title}) {
    final text = '${category ?? ''} ${title ?? ''}';
    if (_has(text, _vehicles)) return const [ScanPartKind.exterior, ScanPartKind.interior];
    if (_has(text, _spaces)) return const [ScanPartKind.interior];
    return const [ScanPartKind.exterior];
  }

  /// The live detector sees a "Place" filling most of the picture: probably inside a space.
  static bool looksInside(SubjectBox? s) => s != null && s.label == 'Place' && s.area > 0.55;
}

/// Runs ML Kit object detection on camera frames (stream mode, with tracking) and keeps the
/// chosen subject steady. At most one detection runs at a time; extra frames are skipped.
class SubjectTracker {
  SubjectTracker();

  final _detector = ObjectDetector(
    options: ObjectDetectorOptions(mode: DetectionMode.stream, classifyObjects: true, multipleObjects: true),
  );

  bool _busy = false;
  bool _closed = false;
  int? _pinnedId;
  int? _lastId;
  int _sameSinceMs = 0;
  int _lastSeenMs = 0;
  List<DetectedItem> _items = const [];
  SubjectBox? _subject;

  SubjectBox? get subject => _subject;
  List<DetectedItem> get items => _items;

  /// Seconds since a subject was last seen (large when never).
  double secondsSinceSeen(int nowMs) => _lastSeenMs == 0 ? 1e9 : (nowMs - _lastSeenMs) / 1000;

  /// The seller tapped the preview at [point] (0–1). Returns true when an item was there.
  bool pinAt(Offset point) {
    final hit = SubjectChooser.at(_items, point);
    if (hit == null) return false;
    _pinnedId = hit.trackingId;
    return true;
  }

  void clearPin() => _pinnedId = null;

  /// Feeds a frame; returns the new subject when a detection finished, else null.
  Future<SubjectBox?> process(CameraImage image, int sensorOrientation, int nowMs) async {
    if (_busy || _closed || image.planes.length != 1) return null;
    final rotation = InputImageRotationValue.fromRawValue(sensorOrientation) ??
        InputImageRotation.rotation0deg;
    final plane = image.planes.first;
    final input = InputImage.fromBytes(
      // iOS reuses the camera buffer once the frame callback returns.
      bytes: Platform.isIOS ? Uint8List.fromList(plane.bytes) : plane.bytes,
      metadata: InputImageMetadata(
        size: Size(image.width.toDouble(), image.height.toDouble()),
        rotation: rotation,
        format: Platform.isAndroid ? InputImageFormat.nv21 : InputImageFormat.bgra8888,
        bytesPerRow: plane.bytesPerRow,
      ),
    );
    // Results come back in upright-picture pixels.
    final turned = rotation == InputImageRotation.rotation90deg || rotation == InputImageRotation.rotation270deg;
    final w = (turned ? image.height : image.width).toDouble();
    final h = (turned ? image.width : image.height).toDouble();
    _busy = true;
    try {
      final found = await _detector.processImage(input);
      if (_closed) return null;
      _items = [
        for (final o in found)
          DetectedItem(
            Rect.fromLTRB(o.boundingBox.left / w, o.boundingBox.top / h, o.boundingBox.right / w, o.boundingBox.bottom / h)
                .intersect(const Rect.fromLTWH(0, 0, 1, 1)),
            trackingId: o.trackingId,
            label: o.labels.isEmpty ? null : (o.labels.toList()..sort((a, b) => b.confidence.compareTo(a.confidence))).first.text,
            confidence: o.labels.isEmpty ? 0 : o.labels.map((l) => l.confidence).reduce((a, b) => a > b ? a : b),
          ),
      ];
      final pick = SubjectChooser.choose(_items, pinnedId: _pinnedId);
      if (pick == null) {
        _subject = null;
        _lastId = null;
        return null;
      }
      _lastSeenMs = nowMs;
      if (pick.trackingId != _lastId) {
        _lastId = pick.trackingId;
        _sameSinceMs = nowMs;
      }
      _subject = SubjectBox(
        box: pick.box,
        trackingId: pick.trackingId,
        label: pick.label,
        confidence: pick.confidence,
        locked: nowMs - _sameSinceMs > 700,
      );
      return _subject;
    } catch (e) {
      debugPrint('scan subject: $e');
      return null;
    } finally {
      _busy = false;
    }
  }

  Future<void> close() async {
    _closed = true;
    await _detector.close();
  }
}
