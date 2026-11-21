import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../models/model3d_models.dart';
import '../models/scan_models.dart';
import 'scan_capture_controller.dart';
import 'scan_coverage.dart';
import 'scan_manifest.dart';
import 'scan_repository.dart';

enum ScanUploadPhase {
  /// Waiting to reach the server.
  starting,
  uploading,
  submitting,

  /// Handed to the 3D service; progress is on `three_d_jobs/{jobId}`.
  submitted,

  /// No connection or the server is busy; tries again by itself.
  waiting,

  /// Can't continue without the seller (e.g. signed out, product gone).
  failed,
}

/// One scan on its way to the server. Saved to disk so it survives leaving the screen or
/// closing the app; uploads resume file by file.
class PendingScan {
  PendingScan({
    required this.localId,
    required this.productId,
    required this.partKind,
    required this.partLabel,
    required this.mode,
    required this.durationS,
    required this.device,
    required this.frames,
    required this.createdAt,
    this.ownerUid,
    this.scanId,
    this.partId,
    this.uploadPrefix,
    Set<String>? uploaded,
    this.manifestUploaded = false,
    this.jobId,
    this.phase = ScanUploadPhase.starting,
    this.message,
    this.idempotencyKey = '',
    this.isNew,
  }) : uploaded = uploaded ?? <String>{};

  final String localId;
  final String productId;
  final ScanPartKind partKind;
  final String partLabel;
  final ScanMode mode;
  final double durationS;
  final ScanDevice device;
  final List<ScanManifestFrame> frames;
  final DateTime createdAt;
  String? ownerUid;
  String? scanId;
  String? partId;
  String? uploadPrefix;
  final Set<String> uploaded;
  bool manifestUploaded;
  String? jobId;
  ScanUploadPhase phase;
  String? message;
  String idempotencyKey;

  /// Brand new (true), second-hand (false) or not said (null).
  final bool? isNew;

  int get total => frames.length;
  int get done => uploaded.length;
  double get uploadProgress => total == 0 ? 0 : done / total;
  bool get active => phase != ScanUploadPhase.submitted && phase != ScanUploadPhase.failed;

  Map<String, dynamic> scanJson() => ScanManifest.build(
        scanId: scanId!,
        productId: productId,
        partId: partId ?? ScanPart.mainId,
        partKind: partKind,
        mode: mode,
        device: device,
        durationS: durationS,
        frames: frames,
      );

  Map<String, dynamic> toJson() => {
        'localId': localId,
        'productId': productId,
        'partKind': partKind.name,
        'partLabel': partLabel,
        'mode': mode.name,
        'durationS': durationS,
        'device': device.toJson(),
        'frames': [for (final f in frames) f.toJson()],
        'createdAt': createdAt.toIso8601String(),
        'ownerUid': ownerUid,
        'scanId': scanId,
        'partId': partId,
        'uploadPrefix': uploadPrefix,
        'uploaded': uploaded.toList(),
        'manifestUploaded': manifestUploaded,
        'jobId': jobId,
        'phase': phase.name,
        'message': message,
        'idempotencyKey': idempotencyKey,
        'isNew': isNew,
      };

  factory PendingScan.fromJson(Map<String, dynamic> m) => PendingScan(
        localId: m['localId'] as String,
        productId: m['productId'] as String,
        partKind: ScanPartKind.parse(m['partKind']),
        partLabel: (m['partLabel'] as String?) ?? '',
        mode: (m['mode'] == 'room') ? ScanMode.room : ScanMode.object,
        durationS: (m['durationS'] as num?)?.toDouble() ?? 0,
        device: ScanDevice.fromJson(Map<String, dynamic>.from((m['device'] as Map?) ?? const {})),
        frames: [
          for (final f in (m['frames'] as List? ?? const []))
            ScanManifestFrame.fromJson(Map<String, dynamic>.from(f as Map)),
        ],
        createdAt: DateTime.tryParse((m['createdAt'] as String?) ?? '') ?? DateTime.now(),
        ownerUid: m['ownerUid'] as String?,
        scanId: m['scanId'] as String?,
        partId: m['partId'] as String?,
        uploadPrefix: m['uploadPrefix'] as String?,
        uploaded: {for (final u in (m['uploaded'] as List? ?? const [])) u as String},
        manifestUploaded: m['manifestUploaded'] == true,
        jobId: m['jobId'] as String?,
        phase: ScanUploadPhase.values.firstWhere((p) => p.name == m['phase'], orElse: () => ScanUploadPhase.starting),
        message: m['message'] as String?,
        idempotencyKey: (m['idempotencyKey'] as String?) ?? '',
        isNew: m['isNew'] as bool?,
      );
}

/// Sends finished scans in the background: `scanStart` → frames → `scan.json` → `scanSubmit`.
///
/// Lives for the whole app run (not tied to the scan screen) and picks up unfinished scans
/// on the next launch. Each file is retried with a growing pause; with no network it waits
/// for the connection to come back.
class ScanUploadQueue {
  ScanUploadQueue(this._repo);

  final ScanRepository _repo;
  final scans = ValueNotifier<List<PendingScan>>(const []);
  final _running = <String>{};
  StreamSubscription<List<ConnectivityResult>>? _netSub;
  Directory? _root;
  bool _loaded = false;

  static const _parallel = 3;
  static const _keepSubmitted = Duration(days: 3);

  Future<Directory> _rootDir() async {
    if (_root != null) return _root!;
    final base = await getApplicationSupportDirectory();
    return _root = await Directory('${base.path}/oneova_scan_uploads').create(recursive: true);
  }

  Directory _dirFor(String localId) => Directory('${_root!.path}/$localId');

  /// Loads saved scans and continues any that were cut off. Safe to call many times.
  Future<void> resume() async {
    if (!_loaded) {
      _loaded = true;
      final root = await _rootDir();
      final list = <PendingScan>[];
      await for (final e in root.list()) {
        if (e is! Directory) continue;
        final f = File('${e.path}/state.json');
        if (!f.existsSync()) continue;
        try {
          final s = PendingScan.fromJson(Map<String, dynamic>.from(jsonDecode(await f.readAsString()) as Map));
          if (!s.active && DateTime.now().difference(s.createdAt) > _keepSubmitted) {
            await e.delete(recursive: true);
            continue;
          }
          list.add(s);
        } catch (_) {
          // A half-written state file; nothing to resume.
        }
      }
      list.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      scans.value = list;
      _netSub ??= Connectivity().onConnectivityChanged.listen((r) {
        if (!r.contains(ConnectivityResult.none)) retryWaiting();
      }, onError: (_) {});
    }
    for (final s in scans.value) {
      if (s.active) unawaited(_process(s));
    }
  }

  /// Moves the capture's keyframes into the queue's own folder (renamed f_0000.jpg…)
  /// and starts sending. Returns at once.
  Future<PendingScan> enqueue({required String productId, required ScanCaptureResult capture, bool? isNew}) async {
    await resume();
    final root = await _rootDir();
    final localId = 'l_${DateTime.now().millisecondsSinceEpoch}';
    final dir = await Directory('${root.path}/$localId').create(recursive: true);
    final frames = ScanManifest.framesFor(capture.keyframes);
    final ordered = [...capture.keyframes]..sort((a, b) => a.t.compareTo(b.t));
    for (var i = 0; i < ordered.length; i++) {
      final src = File(ordered[i].path);
      final dest = '${dir.path}/${frames[i].file}';
      try {
        await src.rename(dest);
      } on FileSystemException {
        await src.copy(dest); // temp and support dirs can be on different volumes
        await src.delete();
      }
    }
    try {
      await capture.folder.delete(recursive: true);
    } catch (_) {}
    final s = PendingScan(
      localId: localId,
      productId: productId,
      partKind: capture.partKind,
      partLabel: capture.partLabel,
      mode: capture.mode,
      durationS: capture.durationS,
      device: capture.device,
      frames: frames,
      createdAt: DateTime.now(),
      ownerUid: _repo.uid,
      idempotencyKey: const Uuid().v4().replaceAll('-', ''),
      isNew: isNew,
    );
    await _save(s);
    scans.value = [s, ...scans.value];
    unawaited(_process(s));
    return s;
  }

  PendingScan? latestFor(String productId) {
    for (final s in scans.value) {
      if (s.productId == productId) return s;
    }
    return null;
  }

  /// Tries every waiting scan again now (network back, or the seller tapped "Try again").
  void retryWaiting() {
    for (final s in scans.value) {
      if (s.phase == ScanUploadPhase.waiting || s.phase == ScanUploadPhase.failed) {
        s.phase = ScanUploadPhase.starting;
        s.message = null;
        unawaited(_process(s));
      }
    }
    _notify();
  }

  /// Stops sending a scan and deletes its local frames.
  Future<void> remove(String localId) async {
    scans.value = [for (final s in scans.value) if (s.localId != localId) s];
    try {
      await _dirFor(localId).delete(recursive: true);
    } catch (_) {}
  }

  Future<void> _process(PendingScan s) async {
    if (!_running.add(s.localId)) return;
    try {
      await _run(s);
    } finally {
      _running.remove(s.localId);
    }
  }

  Future<void> _run(PendingScan s) async {
    final uid = _repo.uid;
    if (uid == null || (s.ownerUid != null && s.ownerUid != uid)) {
      return _set(s, ScanUploadPhase.failed, 'Sign in with the account you filmed with to send this scan.');
    }
    s.ownerUid ??= uid;

    // 1. Ask the server for a scan id and folder.
    if (s.scanId == null) {
      _set(s, ScanUploadPhase.starting, null);
      final t = await _retry(s, () => _repo.scanStart(
            productId: s.productId,
            partKind: s.partKind,
            partLabel: s.partLabel,
            idempotencyKey: s.idempotencyKey.isEmpty ? null : s.idempotencyKey,
            isNew: s.isNew,
          ));
      if (t == null) return;
      final expected = ScanRepository.expectedPrefix(uid, s.productId, t.scanId);
      s.scanId = t.scanId;
      s.partId = t.partId;
      s.uploadPrefix = t.uploadPrefix == expected ? t.uploadPrefix : expected;
      await _save(s);
    }

    // 2. Frames, a few at a time; each finished file is remembered.
    _set(s, ScanUploadPhase.uploading, null);
    final dir = _dirFor(s.localId);
    final todo = [for (final f in s.frames) if (!s.uploaded.contains(f.file)) f.file];
    var i = 0;
    var ok = true;
    Future<void> worker() async {
      while (ok && i < todo.length) {
        if (!scans.value.contains(s)) {
          ok = false; // removed by the seller
          return;
        }
        final name = todo[i++];
        final file = File('${dir.path}/$name');
        if (!file.existsSync()) {
          s.uploaded.add(name); // lost locally; scan.json still lists it, the server skips it
          continue;
        }
        final r = await _retry(s, () => _repo.uploadFrame('${s.uploadPrefix}$name', file).then((_) => true));
        if (r == null) {
          ok = false;
          return;
        }
        s.uploaded.add(name);
        _notify();
        if (s.uploaded.length % 10 == 0) await _save(s);
      }
    }

    await Future.wait([for (var w = 0; w < _parallel; w++) worker()]);
    await _save(s);
    if (!ok) return;

    // 3. scan.json last, so the server never sees a manifest with missing frames.
    if (!s.manifestUploaded) {
      final bytes = Uint8List.fromList(utf8.encode(ScanManifest.encode(s.scanJson())));
      final r = await _retry(s, () => _repo.uploadManifest('${s.uploadPrefix}scan.json', bytes).then((_) => true));
      if (r == null) return;
      s.manifestUploaded = true;
      await _save(s);
    }

    // 4. Start the 3D job.
    if (s.jobId == null) {
      _set(s, ScanUploadPhase.submitting, null);
      final job = await _retry(s, () => _repo.scanSubmit(s.scanId!));
      if (job == null) return;
      s.jobId = job.jobId;
    }
    _set(s, ScanUploadPhase.submitted, null);
    await _save(s);
    // Frames are on the server now; free the phone's space but keep the small record.
    for (final f in s.frames) {
      try {
        File('${dir.path}/${f.file}').deleteSync();
      } catch (_) {}
    }
  }

  /// Runs [op] until it works. Returns null when it should stop for now (waiting for the
  /// network, or an error retrying can't fix); the scan's phase says which.
  Future<T?> _retry<T>(PendingScan s, Future<T?> Function() op) async {
    for (var attempt = 0; attempt < 6; attempt++) {
      try {
        final r = await op();
        if (r != null) return r;
        throw ThreeDApiException('empty', 'No answer from the server');
      } on ThreeDApiException catch (e) {
        if (_permanent(e.code)) {
          _set(s, ScanUploadPhase.failed, _friendly(e));
          await _save(s);
          return null;
        }
      } catch (e) {
        final text = '$e';
        if (text.contains('unauthorized') || text.contains('permission-denied')) {
          _set(s, ScanUploadPhase.failed, "This account can't upload to this product.");
          await _save(s);
          return null;
        }
      }
      final wait = Duration(milliseconds: (1500 * math.pow(2, attempt)).toInt().clamp(1500, 45000));
      if (attempt >= 1) _set(s, ScanUploadPhase.waiting, _waitingText);
      await Future<void>.delayed(wait);
      if (!scans.value.contains(s)) return null; // removed meanwhile
    }
    _set(s, ScanUploadPhase.waiting, _waitingText);
    await _save(s);
    return null;
  }

  static const _waitingText = "Waiting to upload. We'll keep trying.";

  static bool _permanent(String code) => const {
        'invalid-argument',
        'invalid_input',
        'not-found',
        'permission-denied',
        'unauthenticated',
        'failed-precondition',
        'entitlement_required',
        'unsafe_content',
      }.contains(code);

  static String _friendly(ThreeDApiException e) => switch (e.code) {
        'entitlement_required' || 'resource-exhausted' => "You've used all your 3D scans for now.",
        'unauthenticated' => 'Sign in again to send this scan.',
        'not-found' => 'This product was deleted.',
        'unavailable' => 'Live 3D scan is not available yet.',
        _ => e.message,
      };

  void _set(PendingScan s, ScanUploadPhase phase, String? message) {
    s.phase = phase;
    s.message = message;
    _notify();
  }

  void _notify() => scans.value = [...scans.value];

  Future<void> _save(PendingScan s) async {
    await _rootDir();
    final dir = _dirFor(s.localId);
    if (!dir.existsSync()) return;
    final tmp = File('${dir.path}/state.json.tmp');
    await tmp.writeAsString(jsonEncode(s.toJson()), flush: true);
    await tmp.rename('${dir.path}/state.json');
  }

  void dispose() {
    _netSub?.cancel();
    scans.dispose();
  }
}

/// App-wide (not auto-disposed): uploads keep going after the scan screen closes.
final scanUploadQueueProvider = Provider<ScanUploadQueue>((ref) {
  final q = ScanUploadQueue(ref.watch(scanRepositoryProvider));
  ref.onDispose(q.dispose);
  return q;
});
