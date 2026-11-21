import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import 'scan_models.dart';

/// Oneova 3D Shops data model.
///
/// * `biz_shops/{uid}`  — one storefront per seller (doc id = seller uid).
///   Trust fields (`verified`, `followersCount`, `rating`) are server-written.
/// * `products/{id}`    — the shared Biz catalog (also used by checkout and
///   Live). 3D Shops adds `model3dUrl`, `variants`, `compareAtPrice`,
///   `imageUrls`, `sortOrder`, `active`.
/// * `users/{uid}/saved_products/{productId}` — private wishlist.

DateTime? _date(Object? v) => v is Timestamp ? v.toDate() : null;

/// How the seller dressed their stage. Values are tokens, not colours, so the
/// stage always renders with the app's own palette.
enum StageBackdrop {
  /// Follows the viewer's light/dark theme.
  studio,

  /// Always dark (night showroom).
  midnight,

  /// Always light (daylight gallery).
  daylight;

  static StageBackdrop parse(Object? v) =>
      StageBackdrop.values.firstWhere((e) => e.name == v, orElse: () => StageBackdrop.studio);

  String get label => switch (this) {
        StageBackdrop.studio => 'Studio',
        StageBackdrop.midnight => 'Midnight',
        StageBackdrop.daylight => 'Daylight',
      };

  bool isDark(BuildContext context) => switch (this) {
        StageBackdrop.studio => Theme.of(context).brightness == Brightness.dark,
        StageBackdrop.midnight => true,
        StageBackdrop.daylight => false,
      };
}

/// Accent used for the stage glow and highlights (brand palette only).
enum StageAccent {
  blue,
  pink;

  static StageAccent parse(Object? v) =>
      StageAccent.values.firstWhere((e) => e.name == v, orElse: () => StageAccent.blue);
}

/// Where the product card sits on the stage.
enum CardPlacement {
  right,
  left;

  static CardPlacement parse(Object? v) =>
      CardPlacement.values.firstWhere((e) => e.name == v, orElse: () => CardPlacement.right);
}

@immutable
class StageConfig {
  final StageBackdrop backdrop;
  final StageAccent accent;
  final CardPlacement card;
  final bool autoRotate;

  const StageConfig({
    this.backdrop = StageBackdrop.studio,
    this.accent = StageAccent.blue,
    this.card = CardPlacement.right,
    this.autoRotate = true,
  });

  factory StageConfig.fromMap(Object? raw) {
    final m = raw is Map ? raw : const {};
    return StageConfig(
      backdrop: StageBackdrop.parse(m['backdrop']),
      accent: StageAccent.parse(m['accent']),
      card: CardPlacement.parse(m['card']),
      autoRotate: m['autoRotate'] != false,
    );
  }

  Map<String, dynamic> toMap() => {
        'backdrop': backdrop.name,
        'accent': accent.name,
        'card': card.name,
        'autoRotate': autoRotate,
      };

  StageConfig copyWith({StageBackdrop? backdrop, StageAccent? accent, CardPlacement? card, bool? autoRotate}) =>
      StageConfig(
        backdrop: backdrop ?? this.backdrop,
        accent: accent ?? this.accent,
        card: card ?? this.card,
        autoRotate: autoRotate ?? this.autoRotate,
      );
}

enum ShopStatus {
  draft,
  open,
  closed;

  static ShopStatus parse(Object? v) =>
      ShopStatus.values.firstWhere((e) => e.name == v, orElse: () => ShopStatus.draft);
}

@immutable
class Shop3D {
  final String id; // = owner uid
  final String ownerId;
  final String name;
  final String tagline;
  final String bio;
  final String avatarUrl;
  final String bannerUrl;
  final List<String> categories;
  final StageConfig stage;
  final ShopStatus status;
  final String? featuredProductId;
  final double? lat;
  final double? lng;
  final bool verified;
  final int followersCount;
  final double? rating;
  final DateTime? updatedAt;
  final ShopConsents consents;

  const Shop3D({
    required this.id,
    required this.ownerId,
    required this.name,
    this.tagline = '',
    this.bio = '',
    this.avatarUrl = '',
    this.bannerUrl = '',
    this.categories = const [],
    this.stage = const StageConfig(),
    this.status = ShopStatus.draft,
    this.featuredProductId,
    this.lat,
    this.lng,
    this.verified = false,
    this.followersCount = 0,
    this.rating,
    this.updatedAt,
    this.consents = const ShopConsents(),
  });

  bool get hasPickup => lat != null && lng != null;

  factory Shop3D.fromDoc(DocumentSnapshot<Map<String, dynamic>> doc) {
    final d = doc.data() ?? const <String, dynamic>{};
    final loc = d['location'];
    return Shop3D(
      id: doc.id,
      ownerId: (d['ownerId'] as String?) ?? doc.id,
      name: (d['name'] as String?) ?? '',
      tagline: (d['tagline'] as String?) ?? '',
      bio: (d['bio'] as String?) ?? '',
      avatarUrl: (d['avatarUrl'] as String?) ?? '',
      bannerUrl: (d['bannerUrl'] as String?) ?? '',
      categories: List<String>.from((d['categories'] as List?)?.whereType<String>() ?? const []),
      stage: StageConfig.fromMap(d['stage']),
      status: ShopStatus.parse(d['status']),
      featuredProductId: d['featuredProductId'] as String?,
      lat: loc is Map ? (loc['lat'] as num?)?.toDouble() : null,
      lng: loc is Map ? (loc['lng'] as num?)?.toDouble() : null,
      verified: d['verified'] == true,
      followersCount: (d['followersCount'] as num?)?.toInt() ?? 0,
      rating: (d['rating'] as num?)?.toDouble(),
      updatedAt: _date(d['updatedAt']),
      consents: ShopConsents.fromMap(d['consents']),
    );
  }
}

@immutable
class ProductVariant {
  final String id;
  final String name;

  /// `#RRGGBB` swatch colour, if the option is a colour.
  final String? colorHex;

  /// Stock for this option; null = not tracked per option.
  final int? stock;

  /// Name of the matching material variant inside the GLB (KHR_materials_variants).
  final String? modelVariant;

  const ProductVariant({required this.id, required this.name, this.colorHex, this.stock, this.modelVariant});

  bool get soldOut => stock != null && stock! <= 0;

  Color? get swatch {
    final h = colorHex?.replaceFirst('#', '');
    if (h == null || h.length != 6) return null;
    final v = int.tryParse(h, radix: 16);
    return v == null ? null : Color(0xFF000000 | v);
  }

  factory ProductVariant.fromMap(Map m) => ProductVariant(
        id: (m['id'] ?? '').toString(),
        name: (m['name'] ?? m['id'] ?? '').toString(),
        colorHex: m['colorHex'] as String?,
        stock: (m['stock'] as num?)?.toInt(),
        modelVariant: m['modelVariant'] as String?,
      );

  Map<String, dynamic> toMap() => {
        'id': id,
        'name': name,
        if (colorHex != null) 'colorHex': colorHex,
        if (stock != null) 'stock': stock,
        if (modelVariant != null && modelVariant!.isNotEmpty) 'modelVariant': modelVariant,
      };
}

@immutable
class ShopProduct {
  final String id;
  final String ownerId;
  final String name;
  final String description;
  final num price;
  final num? compareAtPrice;
  final String currency;
  final int? stock;
  final bool inStock;
  final String imageUrl;
  final List<String> imageUrls;
  final String? model3dUrl;
  final String? model3dIosUrl;
  final List<ProductVariant> variants;
  final String category;
  final bool active;
  final int sortOrder;

  /// Optional for every product (new goods may leave it unset).
  final ProductCondition? condition;

  /// Defects and details pinned on the 3D parts. Buyers see confirmed ones only.
  final List<ProductDefect> defects;

  /// Published 3D parts (server-written). `main` mirrors [model3dUrl] for older readers.
  final List<ScanPart> scanParts;
  final ModelSource? modelSource;

  const ShopProduct({
    required this.id,
    required this.ownerId,
    required this.name,
    this.description = '',
    this.price = 0,
    this.compareAtPrice,
    this.currency = 'usd',
    this.stock,
    this.inStock = true,
    this.imageUrl = '',
    this.imageUrls = const [],
    this.model3dUrl,
    this.model3dIosUrl,
    this.variants = const [],
    this.category = '',
    this.active = true,
    this.sortOrder = 0,
    this.condition,
    this.defects = const [],
    this.scanParts = const [],
    this.modelSource,
  });

  bool get has3d => (model3dUrl ?? '').startsWith('https://') || scanParts.any((p) => p.hasMesh || p.hasSplat);

  /// Defects a buyer may see.
  List<ProductDefect> get publicDefects => [for (final d in defects) if (d.confirmed && d.photoUrl.startsWith('https://')) d];

  bool get soldOut => !inStock || (stock != null && stock! <= 0);

  /// Whole-number discount vs. the compare-at price, or null.
  int? get discountPercent {
    final c = compareAtPrice;
    if (c == null || c <= price || c <= 0) return null;
    final pct = ((c - price) / c * 100).round();
    return pct > 0 ? pct : null;
  }

  /// All images, cover first, http(s) only.
  List<String> get gallery {
    final all = <String>[if (imageUrl.isNotEmpty) imageUrl, ...imageUrls];
    final seen = <String>{};
    return [for (final u in all) if (u.startsWith('http') && seen.add(u)) u];
  }

  bool get sellable => active && price > 0 && !soldOut;

  factory ShopProduct.fromDoc(DocumentSnapshot<Map<String, dynamic>> doc) {
    final d = doc.data() ?? const <String, dynamic>{};
    final rawVariants = d['variants'] as List? ?? const [];
    return ShopProduct(
      id: doc.id,
      ownerId: (d['ownerId'] ?? d['userId'] ?? d['uid'] ?? '').toString(),
      name: (d['name'] ?? d['title'] ?? '').toString(),
      description: (d['description'] as String?) ?? '',
      price: (d['price'] as num?) ?? 0,
      compareAtPrice: d['compareAtPrice'] as num?,
      currency: ((d['currency'] as String?) ?? 'usd').toLowerCase(),
      stock: (d['stock'] as num?)?.toInt(),
      inStock: d['inStock'] != false,
      imageUrl: (d['imageUrl'] as String?) ?? '',
      imageUrls: List<String>.from((d['imageUrls'] as List?)?.whereType<String>() ?? const []),
      model3dUrl: d['model3dUrl'] as String?,
      model3dIosUrl: d['model3dIosUrl'] as String?,
      variants: [for (final v in rawVariants) if (v is Map && v['id'] != null) ProductVariant.fromMap(v)],
      category: (d['category'] as String?) ?? '',
      active: d['active'] != false,
      sortOrder: (d['sortOrder'] as num?)?.toInt() ?? 0,
      condition: ProductCondition.fromMap(d['condition']),
      defects: [for (final x in (d['defects'] as List? ?? const [])) ?ProductDefect.fromMap(x)],
      scanParts: [for (final x in (d['scanParts'] as List? ?? const [])) ?ScanPart.fromMap(x)],
      modelSource: ModelSource.parse(d['modelSource']),
    );
  }
}

/// A live session the shop owner is running right now (from `live_streams`).
@immutable
class ShopLive {
  final String streamId;
  final String title;
  final int viewerCount;
  final String? featuredProductId;

  const ShopLive({required this.streamId, required this.title, this.viewerCount = 0, this.featuredProductId});
}
