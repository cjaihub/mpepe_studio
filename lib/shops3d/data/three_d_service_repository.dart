import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../models/model3d_models.dart';

/// The self-hosted 3D service (scan jobs, scanned models, condition check).
///
/// Not the seller's model library: uploads, photo → 3D and "put on a product" live in
/// `model3d_repository.dart` (`Model3DRepository`, functions/src/models3d). This one is
/// used by the live scan and condition code. Everything goes through the `model3d` / `productAi` callables (functions/src/shops3d),
/// which check the account and forward to the self-hosted 3D service. Job progress is read
/// live from Firestore (`three_d_jobs`), so nothing here polls.
class ThreeDServiceRepository {
  ThreeDServiceRepository({FirebaseFunctions? functions, FirebaseFirestore? db})
      : _functions = functions ?? FirebaseFunctions.instance,
        _db = db ?? FirebaseFirestore.instance;

  final FirebaseFunctions _functions;
  final FirebaseFirestore _db;

  Future<Map<String, dynamic>> _call(String name, Map<String, dynamic> data) async {
    try {
      final res = await _functions.httpsCallable(name).call<dynamic>(data);
      final v = res.data;
      return v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
    } on FirebaseFunctionsException catch (e) {
      final details = e.details is Map ? Map<String, dynamic>.from(e.details as Map) : <String, dynamic>{};
      throw ThreeDApiException((details['code'] as String?) ?? e.code, e.message ?? 'Something went wrong', details);
    }
  }

  Future<Map<String, dynamic>> _op(String op, String productId, [Map<String, dynamic> extra = const {}]) =>
      _call('model3d', {'op': op, 'productId': productId, ...extra});

  // ── Generation ────────────────────────────────────────────────────
  /// Starts generation from the product's saved photos (or [mediaPaths] in its storage folder).
  Future<ThreeDTicket> generate(String productId, {List<String> mediaPaths = const []}) async =>
      ThreeDTicket.fromMap(await _op('generate', productId, {
        'mediaPaths': mediaPaths,
        'idempotencyKey': const Uuid().v4().replaceAll('-', ''),
      }));

  Future<void> cancel(String jobId) => _call('model3d', {'op': 'cancel', 'jobId': jobId});
  Future<ThreeDTicket> retry(String jobId) async =>
      ThreeDTicket.fromMap(await _call('model3d', {'op': 'retry', 'jobId': jobId}));

  Stream<ThreeDJob?> watchJob(String jobId) => _db.collection('three_d_jobs').doc(jobId).snapshots().map(
        (s) => s.exists ? ThreeDJob.fromMap(s.data()!) : null,
      );

  /// The product's AI model record (status, active job, draft/published pointers). Owner only.
  Stream<Map<String, dynamic>?> watchModel(String productId) =>
      _db.collection('three_d_models').doc(productId).snapshots().map((s) => s.data());

  // ── Studio (edit, preview, publish) ───────────────────────────────
  Future<ThreeDEditorState> openEditor(String productId) async =>
      ThreeDEditorState.fromMap(await _op('editor', productId));

  Future<int> _rev(String op, String productId, int revision, Map<String, dynamic> body) async =>
      ((await _op(op, productId, {'revision': revision, ...body}))['revision'] as num).toInt();

  Future<int> saveLighting(String productId, int revision, ThreeDLighting l) =>
      _rev('lighting', productId, revision, {'lighting': l.toMap()});

  Future<int> saveCamera(String productId, int revision, ThreeDCamera c) =>
      _rev('camera', productId, revision, {'camera': c.toMap()});

  Future<int> saveMaterial(String productId, int revision,
          {required int index, List<double>? rgba, double? metallic, double? roughness}) =>
      _rev('materials', productId, revision, {
        'materials': [
          {
            'index': index,
            if (rgba != null) 'base_color': {'r': rgba[0], 'g': rgba[1], 'b': rgba[2], 'a': rgba[3]},
            'metallic': ?metallic,
            'roughness': ?roughness,
          }
        ],
      });

  /// [storagePath] is a texture already uploaded with [Shop3DRepository.uploadProductFile].
  Future<int> useTexture(String productId, int revision, int materialIndex, String storagePath) =>
      _rev('texture', productId, revision, {'materialIndex': materialIndex, 'storagePath': storagePath});

  Future<ThreeDManifest> preview(String productId) async => ThreeDManifest.fromMap(await _op('preview', productId));

  /// Publishing also sets the product's `model3dUrl`, so the shop, feed and AR show it.
  Future<ThreeDManifest> publish(String productId, int revision, {String? versionId}) async =>
      ThreeDManifest.fromMap(await _op('publish', productId, {'revision': revision, 'versionId': ?versionId}));

  Future<void> revert(String productId, int revision, {String? versionId, bool publish = false}) =>
      _op('revert', productId, {'revision': revision, 'versionId': ?versionId, 'publish': publish});

  Future<List<ThreeDVersion>> versions(String productId) async {
    final res = await _op('versions', productId);
    return ((res['versions'] as List?) ?? const [])
        .map((e) => ThreeDVersion.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<void> deleteVersion(String productId, String versionId) =>
      _op('deleteVersion', productId, {'versionId': versionId});

  Future<ThreeDTicket> improve(String productId) async => ThreeDTicket.fromMap(await _op('improve', productId));
  Future<ThreeDTicket> regenerate(String productId) async => ThreeDTicket.fromMap(await _op('regenerate', productId));
  Future<ThreeDTicket> compress(String productId) async => ThreeDTicket.fromMap(await _op('compress', productId));

  /// Deletes the AI model and its versions. The product photos and any GLB you uploaded yourself stay.
  Future<void> deleteModel(String productId) => _op('delete', productId);

  /// Firebase download URL → storage path (what the 3D service accepts for textures/photos).
  static String? storagePathFromUrl(String url) {
    final u = Uri.tryParse(url);
    if (u == null || u.host != 'firebasestorage.googleapis.com') return null;
    final i = u.pathSegments.indexOf('o');
    if (i < 0 || i + 1 >= u.pathSegments.length) return null;
    return u.pathSegments[i + 1]; // already decoded by Uri
  }

  // ── Listing help ──────────────────────────────────────────────────
  /// task: analyze | description | category | tags | translate | moderate
  Future<Map<String, dynamic>> listingHelp(String task, Map<String, dynamic> input) async {
    final res = await _call('productAi', {'task': task, ...input});
    return Map<String, dynamic>.from((res['result'] as Map?) ?? const {});
  }
}

final threeDServiceRepositoryProvider = Provider<ThreeDServiceRepository>((ref) => ThreeDServiceRepository());

final threeDJobProvider = StreamProvider.autoDispose.family<ThreeDJob?, String>(
  (ref, jobId) => ref.watch(threeDServiceRepositoryProvider).watchJob(jobId),
);

final threeDModelRecordProvider = StreamProvider.autoDispose.family<Map<String, dynamic>?, String>(
  (ref, productId) => ref.watch(threeDServiceRepositoryProvider).watchModel(productId),
);
