import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

/// Live scan, condition and 3D library data shared by the scan screen, the seller
/// editor, the buyer viewer and the 3D service. The wire format is specified in
/// `docs/shops3d/live-scan/contract.md`; keep both in step.

DateTime? _date(Object? v) => v is Timestamp ? v.toDate() : null;

/// Condition grade. Optional on every product: new goods may leave it unset or `brandNew`.
enum ConditionGrade {
  brandNew('new', 'New'),
  likeNew('like_new', 'Like new'),
  good('good', 'Good'),
  fair('fair', 'Fair'),
  forParts('for_parts', 'For parts');

  const ConditionGrade(this.wire, this.label);
  final String wire;
  final String label;

  static ConditionGrade? parse(Object? v) {
    for (final g in values) {
      if (g.wire == v) return g;
    }
    return null;
  }
}

@immutable
class ProductCondition {
  final ConditionGrade grade;
  final String notes;

  /// True when the grade came from (or was checked by) the AI condition check.
  final bool aiChecked;
  final DateTime? updatedAt;

  const ProductCondition({required this.grade, this.notes = '', this.aiChecked = false, this.updatedAt});

  bool get isUsed => grade != ConditionGrade.brandNew;

  static ProductCondition? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final grade = ConditionGrade.parse(raw['grade']);
    if (grade == null) return null;
    return ProductCondition(
      grade: grade,
      notes: (raw['notes'] as String?) ?? '',
      aiChecked: raw['aiChecked'] == true,
      updatedAt: _date(raw['updatedAt']),
    );
  }

  Map<String, dynamic> toMap() => {
        'grade': grade.wire,
        'notes': notes,
        'aiChecked': aiChecked,
        'updatedAt': FieldValue.serverTimestamp(),
      };
}

enum DefectKind {
  scratch,
  dent,
  stain,
  tear,
  crack,
  missingPart('missing_part'),
  wear,
  other;

  const DefectKind([this._wire]);
  final String? _wire;
  String get wire => _wire ?? name;

  static DefectKind parse(Object? v) {
    for (final k in values) {
      if (k.wire == v) return k;
    }
    return DefectKind.other;
  }
}

/// A defect or detail pinned on a scanned part. `position`/`normal` are model-space
/// strings in `<model-viewer>` hotspot format ("x y z", metres, glTF axes).
@immutable
class ProductDefect {
  final String id;
  final DefectKind kind;
  final String label;
  final String note;

  /// Real close-up photo (a crop of a scan frame or a seller photo). Required for buyers.
  final String photoUrl;
  final String partId;
  final String? position;
  final String? normal;

  /// `ai` = found by the defect step; `seller` = added by hand.
  final String source;

  /// Buyers only see confirmed defects; AI finds start unconfirmed until the seller accepts them.
  final bool confirmed;

  const ProductDefect({
    required this.id,
    required this.kind,
    required this.label,
    required this.photoUrl,
    required this.partId,
    this.note = '',
    this.position,
    this.normal,
    this.source = 'seller',
    this.confirmed = true,
  });

  bool get pinned => position != null && normal != null;

  static ProductDefect? fromMap(Object? raw) {
    if (raw is! Map || raw['id'] is! String) return null;
    return ProductDefect(
      id: raw['id'] as String,
      kind: DefectKind.parse(raw['kind']),
      label: (raw['label'] as String?) ?? '',
      note: (raw['note'] as String?) ?? '',
      photoUrl: (raw['photoUrl'] as String?) ?? '',
      partId: (raw['partId'] as String?) ?? ScanPart.mainId,
      position: raw['position'] as String?,
      normal: raw['normal'] as String?,
      source: (raw['source'] as String?) ?? 'seller',
      confirmed: raw['confirmed'] != false,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'kind': kind.wire,
        'label': label,
        'note': note,
        'photoUrl': photoUrl,
        'partId': partId,
        if (position != null) 'position': position,
        if (normal != null) 'normal': normal,
        'source': source,
        'confirmed': confirmed,
      };

  ProductDefect copyWith({bool? confirmed, String? label, String? note, String? position, String? normal}) =>
      ProductDefect(
        id: id,
        kind: kind,
        label: label ?? this.label,
        note: note ?? this.note,
        photoUrl: photoUrl,
        partId: partId,
        position: position ?? this.position,
        normal: normal ?? this.normal,
        source: source,
        confirmed: confirmed ?? this.confirmed,
      );
}

/// What a scan covers. A car may have `exterior` + `interior` + `detail` parts.
enum ScanPartKind {
  exterior,
  interior,
  detail;

  static ScanPartKind parse(Object? v) =>
      values.firstWhere((k) => k.name == v, orElse: () => ScanPartKind.exterior);
}

/// One published 3D part of a product (server-written; sellers never write these fields).
@immutable
class ScanPart {
  static const mainId = 'main';

  final String id;
  final ScanPartKind kind;
  final String label;
  final String? glbUrl;
  final String? usdzUrl;

  /// Compressed Gaussian splat (`.spz`/`.ksplat`) for the photo-real inspect view.
  final String? splatUrl;
  final String? posterUrl;

  /// Share of the visible surface filled by AI because the camera never saw it (0–1).
  final double notFilmedRatio;
  final String? libraryAssetId;

  const ScanPart({
    required this.id,
    required this.kind,
    required this.label,
    this.glbUrl,
    this.usdzUrl,
    this.splatUrl,
    this.posterUrl,
    this.notFilmedRatio = 0,
    this.libraryAssetId,
  });

  bool get hasMesh => (glbUrl ?? '').startsWith('https://');
  bool get hasSplat => (splatUrl ?? '').startsWith('https://');

  static ScanPart? fromMap(Object? raw) {
    if (raw is! Map || raw['id'] is! String) return null;
    return ScanPart(
      id: raw['id'] as String,
      kind: ScanPartKind.parse(raw['kind']),
      label: (raw['label'] as String?) ?? '',
      glbUrl: raw['glbUrl'] as String?,
      usdzUrl: raw['usdzUrl'] as String?,
      splatUrl: raw['splatUrl'] as String?,
      posterUrl: raw['posterUrl'] as String?,
      notFilmedRatio: (raw['notFilmedRatio'] as num?)?.toDouble() ?? 0,
      libraryAssetId: raw['libraryAssetId'] as String?,
    );
  }
}

/// Where a product's 3D came from. Shown to buyers as a badge.
enum ModelSource {
  scan('Scanned by seller'),
  library('Oneova 3D library'),
  ai('Made by AI from photos'),
  upload('Uploaded by seller');

  const ModelSource(this.label);
  final String label;

  static ModelSource? parse(Object? v) {
    for (final s in values) {
      if (s.name == v) return s;
    }
    return null;
  }
}

/// One-time permissions given during shop setup (`biz_shops/{uid}.consents`).
@immutable
class ShopConsents {
  /// Use this shop's listings and scans to improve Oneova's own 3D models.
  final bool trainModels;

  /// Share this shop's scans of new, unused items in the Oneova 3D library.
  final bool shareScans;
  final DateTime? at;

  const ShopConsents({this.trainModels = false, this.shareScans = false, this.at});

  static ShopConsents fromMap(Object? raw) {
    if (raw is! Map) return const ShopConsents();
    return ShopConsents(
      trainModels: raw['trainModels'] == true,
      shareScans: raw['shareScans'] == true,
      at: _date(raw['at']),
    );
  }

  Map<String, dynamic> toMap() => {
        'trainModels': trainModels,
        'shareScans': shareScans,
        'at': FieldValue.serverTimestamp(),
      };
}

/// A library match offered to a seller before they scan (from the `library3dMatch` callable).
@immutable
class LibraryMatch {
  final String assetId;
  final String title;
  final String? brand;
  final String? model;
  final String posterUrl;
  final double score;
  final List<ScanPartKind> parts;

  const LibraryMatch({
    required this.assetId,
    required this.title,
    required this.posterUrl,
    required this.score,
    this.brand,
    this.model,
    this.parts = const [],
  });

  factory LibraryMatch.fromMap(Map<String, dynamic> m) => LibraryMatch(
        assetId: m['assetId'] as String,
        title: (m['title'] as String?) ?? '',
        brand: m['brand'] as String?,
        model: m['model'] as String?,
        posterUrl: (m['posterUrl'] as String?) ?? '',
        score: (m['score'] as num?)?.toDouble() ?? 0,
        parts: [for (final p in (m['parts'] as List? ?? const [])) ScanPartKind.parse(p)],
      );
}
