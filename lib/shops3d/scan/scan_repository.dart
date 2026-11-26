import 'dart:io';
import 'dart:typed_data';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../models/model3d_models.dart';
import '../models/scan_models.dart';

/// `scanStart` answer (contract §3).
class ScanStartTicket {
  const ScanStartTicket({
    required this.scanId,
    required this.partId,
    required this.uploadPrefix,
    this.maxFrames = 300,
    this.minFrames = 60,
  });

  final String scanId;
  final String partId;

  /// Storage folder for frames and scan.json, ending in "/".
  final String uploadPrefix;
  final int maxFrames;
  final int minFrames;

  factory ScanStartTicket.fromMap(Map<String, dynamic> m) => ScanStartTicket(
        scanId: m['scanId'] as String,
        partId: (m['partId'] as String?) ?? ScanPart.mainId,
        uploadPrefix: (m['uploadPrefix'] as String?) ?? '',
        maxFrames: (m['maxFrames'] as num?)?.toInt() ?? 300,
        minFrames: (m['minFrames'] as num?)?.toInt() ?? 60,
      );
}

/// Live scan calls on the `model3d` callable plus the private frame uploads.
///
/// Kept apart from `ThreeDServiceRepository` (owned by the AI 3D work) so the scan screen can grow
/// on its own; job progress is still read with `threeDJobProvider`.
class ScanRepository {
  ScanRepository({FirebaseFunctions? functions, FirebaseStorage? storage, FirebaseAuth? auth})
      : _functions = functions ?? FirebaseFunctions.instance,
        _storage = storage ?? FirebaseStorage.instance,
        _auth = auth ?? FirebaseAuth.instance;

  final FirebaseFunctions _functions;
  final FirebaseStorage _storage;
  final FirebaseAuth _auth;

  String? get uid => _auth.currentUser?.uid;

  Future<Map<String, dynamic>> _call(Map<String, dynamic> data) async {
    try {
      final res = await _functions.httpsCallable('model3d').call<dynamic>(data);
      final v = res.data;
      return v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
    } on FirebaseFunctionsException catch (e) {
      final details = e.details is Map ? Map<String, dynamic>.from(e.details as Map) : <String, dynamic>{};
      throw ThreeDApiException((details['code'] as String?) ?? e.code, e.message ?? 'Something went wrong', details);
    }
  }

  Future<ScanStartTicket> scanStart({
    required String productId,
    required ScanPartKind partKind,
    String? partLabel,
    String? idempotencyKey,
    bool? isNew,
  }) async =>
      ScanStartTicket.fromMap(await _call({
        'op': 'scanStart',
        'productId': productId,
        'partKind': partKind.name,
        if (partLabel != null && partLabel.isNotEmpty) 'partLabel': partLabel,
        'idempotencyKey': idempotencyKey ?? const Uuid().v4().replaceAll('-', ''),
        // What the seller said before filming; the server may use it (library, defects).
        if (isNew != null) 'itemCondition': isNew ? 'new' : 'used',
      }));

  /// Returns the job (`kind: "scan"`). Accepts both `{job}` and the usual ticket shape.
  Future<ThreeDJob?> scanSubmit(String scanId) async {
    final m = await _call({'op': 'scanSubmit', 'scanId': scanId});
    final job = m['job'];
    if (job is Map) return ThreeDJob.fromMap(Map<String, dynamic>.from(job));
    if (m['job_id'] is String) return ThreeDJob.fromMap(m);
    return null;
  }

  Future<Map<String, dynamic>> scanStatus(String scanId) => _call({'op': 'scanStatus', 'scanId': scanId});

  /// The only folder the storage rules let this seller write scan files to.
  static String expectedPrefix(String uid, String productId, String scanId) =>
      'shops/$uid/products/$productId/scans/$scanId/';

  Future<void> uploadFrame(String storagePath, File file) async {
    await _storage.ref(storagePath).putFile(file, SettableMetadata(contentType: 'image/jpeg'));
  }

  Future<void> uploadManifest(String storagePath, Uint8List json) async {
    await _storage.ref(storagePath).putData(json, SettableMetadata(contentType: 'application/json'));
  }
}

final scanRepositoryProvider = Provider<ScanRepository>((ref) => ScanRepository());
