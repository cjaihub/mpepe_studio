import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../backend/live/services/live_service.dart';
import '../models/shop_models.dart';

/// Reads and writes for Oneova 3D Shops. Everything here is the seller's own
/// presentation data; prices, stock and payment are re-checked by the server
/// at checkout (functions/src/commerce/stripeEscrow.ts).
class Shop3DRepository {
  Shop3DRepository({FirebaseFirestore? db, FirebaseStorage? storage, FirebaseAuth? auth})
      : _db = db ?? FirebaseFirestore.instance,
        _storage = storage ?? FirebaseStorage.instance,
        _auth = auth ?? FirebaseAuth.instance;

  final FirebaseFirestore _db;
  final FirebaseStorage _storage;
  final FirebaseAuth _auth;

  static const feedPageSize = 8;
  static const maxProductsPerShop = 100;

  String? get uid => _auth.currentUser?.uid;

  String _requireUid() {
    final u = uid;
    if (u == null) throw StateError('Sign in to manage your shop.');
    return u;
  }

  CollectionReference<Map<String, dynamic>> get _shops => _db.collection('biz_shops');
  CollectionReference<Map<String, dynamic>> get _products => _db.collection('products');

  // ── Shops ──────────────────────────────────────────────────────────────

  Stream<Shop3D?> watchShop(String shopId) =>
      _shops.doc(shopId).snapshots().map((d) => d.exists ? Shop3D.fromDoc(d) : null);

  /// One page of open shops, newest activity first. Pass the last doc of the
  /// previous page as [after] to continue.
  Future<(List<Shop3D>, DocumentSnapshot<Map<String, dynamic>>?)> shopsPage({
    DocumentSnapshot<Map<String, dynamic>>? after,
  }) async {
    Query<Map<String, dynamic>> q =
        _shops.where('status', isEqualTo: 'open').orderBy('updatedAt', descending: true).limit(feedPageSize);
    if (after != null) q = q.startAfterDocument(after);
    final snap = await q.get();
    final shops = snap.docs.map(Shop3D.fromDoc).where((s) => s.name.isNotEmpty).toList();
    return (shops, snap.docs.isEmpty ? null : snap.docs.last);
  }

  /// Fetches specific open shops (used to put live sellers first in the feed).
  Future<List<Shop3D>> shopsByIds(Iterable<String> ids) async {
    final list = ids.toSet().take(10).toList();
    if (list.isEmpty) return const [];
    final docs = await Future.wait(list.map((id) => _shops.doc(id).get()));
    return [
      for (final d in docs)
        if (d.exists) Shop3D.fromDoc(d),
    ].where((s) => s.status == ShopStatus.open && s.name.isNotEmpty).toList();
  }

  /// Creates or updates the signed-in seller's storefront.
  Future<void> saveMyShop({
    required String name,
    required String tagline,
    required String bio,
    required List<String> categories,
    required StageConfig stage,
    String? avatarUrl,
    String? bannerUrl,
    double? lat,
    double? lng,
    String? featuredProductId,
    ShopStatus? status,
  }) async {
    final me = _requireUid();
    final ref = _shops.doc(me);
    final existing = await ref.get();
    final current = existing.exists ? ShopStatus.parse(existing.data()?['status']) : ShopStatus.draft;
    await ref.set({
      'ownerId': me,
      'name': name.trim(),
      'tagline': tagline.trim(),
      'bio': bio.trim(),
      'categories': categories,
      'stage': stage.toMap(),
      'status': (status ?? current).name,
      'avatarUrl': ?avatarUrl,
      'bannerUrl': ?bannerUrl,
      if (lat != null && lng != null) 'location': {'lat': lat, 'lng': lng},
      'featuredProductId': featuredProductId, // null clears the star
      if (!existing.exists) 'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  Future<void> setMyShopStatus(ShopStatus status) async {
    final me = _requireUid();
    final ref = _shops.doc(me);
    final d = (await ref.get()).data();
    if (d == null) throw StateError('Set up your shop first.');
    // Full doc is re-sent so the rules can validate the whole shape.
    await ref.set({
      ...d,
      'status': status.name,
      'updatedAt': FieldValue.serverTimestamp(),
      if (status == ShopStatus.open) 'openedAt': FieldValue.serverTimestamp(),
    });
  }

  // ── Products ───────────────────────────────────────────────────────────

  /// A seller's catalog, in the seller's chosen order. No composite index:
  /// older products without `sortOrder` still show (sorted last).
  Stream<List<ShopProduct>> watchProductsOf(String ownerId, {bool activeOnly = true}) {
    return _products.where('ownerId', isEqualTo: ownerId).limit(maxProductsPerShop).snapshots().map((s) {
      final list = s.docs.map(ShopProduct.fromDoc).where((p) => p.name.isNotEmpty);
      final filtered = activeOnly ? list.where((p) => p.active && p.price > 0) : list;
      return filtered.toList()
        ..sort((a, b) {
          final o = a.sortOrder.compareTo(b.sortOrder);
          return o != 0 ? o : a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
    });
  }

  Stream<ShopProduct?> watchProduct(String productId) =>
      _products.doc(productId).snapshots().map((d) => d.exists ? ShopProduct.fromDoc(d) : null);

  /// Reserves an id so files can be uploaded under the product before saving.
  String newProductId() => _products.doc().id;

  Future<void> saveProduct({
    required String productId,
    required bool isNew,
    required String name,
    required String description,
    required num price,
    required num? compareAtPrice,
    required String currency,
    required int? stock,
    required String category,
    required List<String> imageUrls,
    required String? model3dUrl,
    required List<ProductVariant> variants,
    required bool active,
    int? sortOrder,
  }) async {
    final me = _requireUid();
    final trackedStock = stock ?? _sumVariantStock(variants);
    await _products.doc(productId).set({
      'ownerId': me,
      'shopId': me,
      'name': name.trim(),
      'title': name.trim(), // older readers use `title`
      'description': description.trim(),
      'price': price,
      'compareAtPrice': compareAtPrice,
      'currency': currency.toLowerCase(),
      // Untracked stock removes the old count so it can't block checkout.
      'stock': trackedStock ?? (isNew ? null : FieldValue.delete()),
      'inStock': trackedStock == null || trackedStock > 0,
      'category': category.trim(),
      'imageUrl': imageUrls.isEmpty ? '' : imageUrls.first,
      'imageUrls': imageUrls,
      'model3dUrl': model3dUrl,
      'variants': [for (final v in variants) v.toMap()],
      'active': active,
      'sortOrder': ?sortOrder,
      if (isNew) 'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  static int? _sumVariantStock(List<ProductVariant> variants) {
    if (variants.isEmpty || variants.any((v) => v.stock == null)) return null;
    return variants.fold<int>(0, (a, v) => a + v.stock!);
  }

  Future<void> deleteProduct(String productId) => _products.doc(productId).delete();

  /// Persists a new order for the seller's catalog.
  Future<void> reorderProducts(List<String> orderedIds) async {
    final batch = _db.batch();
    for (var i = 0; i < orderedIds.length; i++) {
      batch.update(_products.doc(orderedIds[i]), {'sortOrder': i, 'updatedAt': FieldValue.serverTimestamp()});
    }
    await batch.commit();
  }

  // ── Uploads ────────────────────────────────────────────────────────────

  Future<String> uploadBrandImage(File file, String kind) async {
    final me = _requireUid();
    final ext = _ext(file.path, fallback: 'jpg');
    final ref = _storage.ref('shops/$me/brand/${kind}_${DateTime.now().millisecondsSinceEpoch}.$ext');
    await ref.putFile(file, SettableMetadata(contentType: _imageType(ext), cacheControl: 'public,max-age=604800'));
    return ref.getDownloadURL();
  }

  /// Uploads a product image or 3D model. [onProgress] reports 0..1.
  Future<String> uploadProductFile(String productId, File file, {void Function(double)? onProgress}) async {
    final me = _requireUid();
    final ext = _ext(file.path, fallback: 'bin');
    final contentType = switch (ext) {
      'glb' => 'model/gltf-binary',
      'gltf' => 'model/gltf+json',
      'usdz' => 'model/vnd.usdz+zip',
      _ => _imageType(ext),
    };
    final ref = _storage.ref('shops/$me/products/$productId/${DateTime.now().millisecondsSinceEpoch}.$ext');
    final task = ref.putFile(file, SettableMetadata(contentType: contentType, cacheControl: 'public,max-age=2592000'));
    if (onProgress != null) {
      task.snapshotEvents.listen((s) {
        if (s.totalBytes > 0) onProgress(s.bytesTransferred / s.totalBytes);
      });
    }
    await task;
    return ref.getDownloadURL();
  }

  static String _ext(String path, {required String fallback}) {
    final dot = path.lastIndexOf('.');
    if (dot < 0 || dot == path.length - 1) return fallback;
    return path.substring(dot + 1).toLowerCase();
  }

  static String _imageType(String ext) => switch (ext) {
        'png' => 'image/png',
        'webp' => 'image/webp',
        'heic' => 'image/heic',
        _ => 'image/jpeg',
      };

  // ── Saved products ─────────────────────────────────────────────────────

  DocumentReference<Map<String, dynamic>> _saved(String me, String productId) =>
      _db.collection('users').doc(me).collection('saved_products').doc(productId);

  Stream<bool> watchSaved(String productId) {
    final me = uid;
    if (me == null) return Stream.value(false);
    return _saved(me, productId).snapshots().map((d) => d.exists);
  }

  Future<bool> toggleSaved(ShopProduct p) async {
    final me = _requireUid();
    final ref = _saved(me, p.id);
    if ((await ref.get()).exists) {
      await ref.delete();
      return false;
    }
    await ref.set({'productId': p.id, 'shopId': p.ownerId, 'savedAt': FieldValue.serverTimestamp()});
    return true;
  }

  Stream<List<String>> watchSavedIds() {
    final me = uid;
    if (me == null) return Stream.value(const []);
    return _db
        .collection('users')
        .doc(me)
        .collection('saved_products')
        .orderBy('savedAt', descending: true)
        .limit(100)
        .snapshots()
        .map((s) => s.docs.map((d) => d.id).toList());
  }
}

// ── Providers ──────────────────────────────────────────────────────────────

final shop3dRepositoryProvider = Provider<Shop3DRepository>((ref) => Shop3DRepository());

final shopProvider = StreamProvider.autoDispose.family<Shop3D?, String>(
  (ref, shopId) => ref.watch(shop3dRepositoryProvider).watchShop(shopId),
);

final myShopProvider = StreamProvider.autoDispose<Shop3D?>((ref) {
  final repo = ref.watch(shop3dRepositoryProvider);
  final me = repo.uid;
  return me == null ? Stream.value(null) : repo.watchShop(me);
});

final shopProductsProvider = StreamProvider.autoDispose.family<List<ShopProduct>, String>(
  (ref, ownerId) => ref.watch(shop3dRepositoryProvider).watchProductsOf(ownerId),
);

/// The signed-in seller's whole catalog, drafts included.
final myCatalogProvider = StreamProvider.autoDispose<List<ShopProduct>>((ref) {
  final repo = ref.watch(shop3dRepositoryProvider);
  final me = repo.uid;
  return me == null ? Stream.value(const []) : repo.watchProductsOf(me, activeOnly: false);
});

final shopProductProvider = StreamProvider.autoDispose.family<ShopProduct?, String>(
  (ref, id) => ref.watch(shop3dRepositoryProvider).watchProduct(id),
);

final productSavedProvider = StreamProvider.autoDispose.family<bool, String>(
  (ref, id) => ref.watch(shop3dRepositoryProvider).watchSaved(id),
);

final savedProductIdsProvider = StreamProvider.autoDispose<List<String>>(
  (ref) => ref.watch(shop3dRepositoryProvider).watchSavedIds(),
);

/// Sellers who are live right now, keyed by host uid (reuses the Live feed).
final liveShopsProvider = Provider.autoDispose<Map<String, ShopLive>>((ref) {
  final streams = ref.watch(activeLiveStreamsProvider).value ?? const [];
  return {
    for (final s in streams)
      if (s.hostId.isNotEmpty)
        s.hostId: ShopLive(streamId: s.id, title: s.title, viewerCount: s.viewerCount),
  };
});
