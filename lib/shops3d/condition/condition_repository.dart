import 'dart:io';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;

import '../data/three_d_service_repository.dart';
import '../models/scan_models.dart';
import 'condition_draft.dart';

typedef AiTaskCall = Future<Map<String, dynamic>> Function(String task, Map<String, dynamic> input);

/// Saves condition, defects and shop consents, and runs the AI condition check.
///
/// Writes only the fields this workstream owns (`condition`, `defects` on `products/{id}`,
/// `consents` on `biz_shops/{uid}`), merged so the rest of the doc is untouched.
class ConditionRepository {
  ConditionRepository({FirebaseFirestore? db, FirebaseStorage? storage, FirebaseAuth? auth, AiTaskCall? ai})
      : _db = db ?? FirebaseFirestore.instance,
        _storageOverride = storage,
        _authOverride = auth,
        _aiOverride = ai;

  final FirebaseFirestore _db;
  final FirebaseStorage? _storageOverride;
  final FirebaseAuth? _authOverride;
  final AiTaskCall? _aiOverride;

  Future<Map<String, dynamic>> _ai(String task, Map<String, dynamic> input) =>
      (_aiOverride ?? ThreeDServiceRepository().listingHelp)(task, input);

  FirebaseStorage get _storage => _storageOverride ?? FirebaseStorage.instance;
  String? get uid => (_authOverride ?? FirebaseAuth.instance).currentUser?.uid;

  String _requireUid() {
    final u = uid;
    if (u == null) throw StateError('Sign in to manage your shop.');
    return u;
  }

  /// Merges `condition` and `defects` into an existing product doc.
  Future<void> save(String productId, ConditionDraft draft) =>
      _db.collection('products').doc(productId).set(draft.toFirestore(), SetOptions(merge: true));

  /// Asks the AI to grade the item from the product photos. Nothing is written.
  /// Only Firebase Storage photos can be checked (the service reads them by path).
  Future<ConditionSuggestion?> checkWithAi(String productId, List<String> photoUrls, {String? notes}) async {
    final byPath = <String, String>{};
    for (final url in photoUrls) {
      final path = ThreeDServiceRepository.storagePathFromUrl(url);
      if (path != null && byPath.length < 10) byPath[path] = url;
    }
    if (byPath.isEmpty) throw StateError('Add a photo first.');
    final result = await _ai('condition', {
      'productId': productId,
      'imagePaths': byPath.keys.toList(),
      if (notes != null && notes.trim().isNotEmpty) 'description': notes.trim(),
    });
    return ConditionSuggestion.parse(result, photoUrlFor: (p) => byPath[p]);
  }

  /// Uploads a seller's own close-up photo for a defect.
  Future<String> uploadDefectPhoto(String productId, File file) async {
    final bytes = await file.readAsBytes();
    return _putJpeg(productId, bytes);
  }

  /// Cuts the AI box (0–1, with a little margin) out of [photoUrl] and uploads it as the
  /// defect's close-up. Falls back to [photoUrl] if the photo can't be read.
  Future<String> cropAndUpload(String productId, String photoUrl, List<double> box) async {
    try {
      final res = await http.get(Uri.parse(photoUrl));
      if (res.statusCode != 200) return photoUrl;
      final crop = cropBox(res.bodyBytes, box);
      if (crop == null) return photoUrl;
      return await _putJpeg(productId, crop);
    } catch (_) {
      return photoUrl;
    }
  }

  Future<String> _putJpeg(String productId, Uint8List bytes) async {
    final me = _requireUid();
    final ref = _storage.ref('shops/$me/products/$productId/defect_${DateTime.now().millisecondsSinceEpoch}.jpg');
    await ref.putData(bytes, SettableMetadata(contentType: 'image/jpeg', cacheControl: 'public,max-age=2592000'));
    return ref.getDownloadURL();
  }

  /// Saves the seller's two permissions on their shop doc.
  Future<void> saveConsents(ShopConsents consents) {
    final me = _requireUid();
    return _db.collection('biz_shops').doc(me).set({'consents': consents.toMap()}, SetOptions(merge: true));
  }
}

/// JPEG crop of [box] (0–1) from [bytes], padded by 35 % so the buyer sees where the mark
/// sits, and at least 320 px on the long edge when the photo allows. Null if undecodable.
Uint8List? cropBox(Uint8List bytes, List<double> box) {
  img.Image? src;
  try {
    src = img.decodeImage(bytes);
  } catch (_) {
    return null; // some decoders throw on short or corrupt data instead of returning null
  }
  if (src == null || box.length != 4) return null;
  final w = src.width, h = src.height;
  var x0 = box[0] * w, y0 = box[1] * h, x1 = box[2] * w, y1 = box[3] * h;
  final padX = (x1 - x0) * 0.35 + 8, padY = (y1 - y0) * 0.35 + 8;
  x0 -= padX;
  x1 += padX;
  y0 -= padY;
  y1 += padY;
  // Grow tiny boxes to a useful close-up.
  const minSide = 320.0;
  if (x1 - x0 < minSide) {
    final c = (x0 + x1) / 2;
    x0 = c - minSide / 2;
    x1 = c + minSide / 2;
  }
  if (y1 - y0 < minSide) {
    final c = (y0 + y1) / 2;
    y0 = c - minSide / 2;
    y1 = c + minSide / 2;
  }
  final left = x0.clamp(0, w - 1).round(), top = y0.clamp(0, h - 1).round();
  final right = x1.clamp(left + 1, w).round(), bottom = y1.clamp(top + 1, h).round();
  final out = img.copyCrop(src, x: left, y: top, width: right - left, height: bottom - top);
  return img.encodeJpg(out, quality: 88);
}

final conditionRepositoryProvider = Provider<ConditionRepository>((ref) => ConditionRepository());
