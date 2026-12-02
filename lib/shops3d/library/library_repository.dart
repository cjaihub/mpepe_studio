import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/model3d_models.dart';
import '../models/scan_models.dart';
import '../models/shop_models.dart';

/// Same shape as the scan screen's injectable hook (`Future<LibraryMatch?> Function(ShopProduct)`):
/// returns the library model to reuse, or null to film a new scan.
typedef LibraryLookup = Future<LibraryMatch?> Function(ShopProduct product);

/// Result of `library3d.match`.
@immutable
class LibraryMatchResult {
  const LibraryMatchResult({this.matches = const [], this.usedItem = false});

  /// Best first: barcode (GTIN) matches, then photo matches. At most 5.
  final List<LibraryMatch> matches;

  /// The product is marked used: library models are only for new items, so it must be scanned.
  final bool usedItem;

  factory LibraryMatchResult.fromMap(Map<String, dynamic> m) => LibraryMatchResult(
        matches: [
          for (final x in (m['matches'] as List? ?? const []))
            if (x is Map && x['assetId'] is String) LibraryMatch.fromMap(Map<String, dynamic>.from(x)),
        ],
        usedItem: m['usedItem'] == true,
      );
}

/// Result of `library3d.use`. The product's `scanParts` / `modelSource` update server-side and
/// reach the app through the usual product stream.
@immutable
class LibraryUseResult {
  const LibraryUseResult({required this.assetId, required this.parts, this.changed = true});

  final String assetId;
  final List<ScanPart> parts;

  /// False when the product already used this model (nothing changed).
  final bool changed;

  factory LibraryUseResult.fromMap(Map<String, dynamic> m) => LibraryUseResult(
        assetId: (m['assetId'] as String?) ?? '',
        parts: [for (final x in (m['scanParts'] as List? ?? const [])) ?ScanPart.fromMap(x)],
        changed: m['changed'] != false,
      );
}

/// The Oneova 3D library: models other sellers already scanned of new items, offered for reuse
/// so a seller doesn't have to film the same item again. Goes through the `library3d` callable
/// (functions/src/shops3d/library3d.ts), which checks the account and forwards to the 3D service.
class LibraryRepository {
  /// [call] replaces the callable (tests).
  LibraryRepository({FirebaseFunctions? functions, Future<Map<String, dynamic>> Function(Map<String, dynamic>)? call})
      : _functions = functions, // ignore: prefer_initializing_formals
        _callOverride = call;

  final FirebaseFunctions? _functions;
  final Future<Map<String, dynamic>> Function(Map<String, dynamic>)? _callOverride;

  Future<Map<String, dynamic>> _call(Map<String, dynamic> data) async {
    if (_callOverride != null) return _callOverride(data);
    try {
      final res = await (_functions ?? FirebaseFunctions.instance).httpsCallable('library3d').call<dynamic>(data);
      final v = res.data;
      return v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
    } on FirebaseFunctionsException catch (e) {
      final details = e.details is Map ? Map<String, dynamic>.from(e.details as Map) : <String, dynamic>{};
      throw ThreeDApiException((details['code'] as String?) ?? e.code, e.message ?? 'Something went wrong', details);
    }
  }

  /// Library models that match the item. Pass [productId] (its photos are used), or photos
  /// you just uploaded ([imagePaths], `shops/{uid}/…`), and/or a barcode ([gtin]).
  Future<LibraryMatchResult> match({
    String? productId,
    List<String> imagePaths = const [],
    String? title,
    String? brand,
    String? model,
    String? gtin,
    ScanPartKind? partKind,
  }) async =>
      LibraryMatchResult.fromMap(await _call({
        'op': 'match',
        if (productId != null && productId.isNotEmpty) 'productId': productId,
        if (imagePaths.isNotEmpty) 'imagePaths': imagePaths,
        if (title != null && title.trim().isNotEmpty) 'title': title.trim(),
        if (brand != null && brand.trim().isNotEmpty) 'brand': brand.trim(),
        if (model != null && model.trim().isNotEmpty) 'model': model.trim(),
        if (gtin != null && gtin.trim().isNotEmpty) 'gtin': gtin.trim(),
        if (partKind != null) 'partKind': partKind.name,
      }));

  /// Reuse [assetId] as this product's 3D model (no build cost). Refused for used items.
  Future<LibraryUseResult> use(String productId, String assetId) async =>
      LibraryUseResult.fromMap(await _call({'op': 'use', 'productId': productId, 'assetId': assetId}));

  /// Matches for [product], or none when it is used or the lookup fails (filming still works).
  Future<List<LibraryMatch>> matchesFor(ShopProduct product, {ScanPartKind? partKind}) async {
    if (product.id.isEmpty || (product.condition?.isUsed ?? false)) return const [];
    try {
      final r = await match(productId: product.id, title: product.name, partKind: partKind);
      return r.usedItem ? const [] : r.matches;
    } catch (e) {
      debugPrint('[library3d] match failed: $e');
      return const [];
    }
  }

  /// Hook without UI: the single best match (for screens that show their own offer).
  Future<LibraryMatch?> bestMatch(ShopProduct product) async {
    final m = await matchesFor(product);
    return m.isEmpty ? null : m.first;
  }
}

final libraryRepositoryProvider = Provider<LibraryRepository>((ref) => LibraryRepository());

/// The no-UI hook: `scanLibraryLookupProvider.overrideWith((ref) => ref.watch(libraryBestMatchLookupProvider))`.
final libraryBestMatchLookupProvider = Provider<LibraryLookup>((ref) => ref.watch(libraryRepositoryProvider).bestMatch);
