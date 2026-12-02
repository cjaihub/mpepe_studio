import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../models/scan_models.dart';

/// The seller's unsaved condition and defect list for one product.
///
/// Pure data and rules (no Firebase calls) so the editor, the AI check and the tests share
/// one source of truth. Wire format: `docs/shops3d/live-scan/contract.md` §1 and §4.
@immutable
class ConditionDraft {
  static const maxDefects = 30;
  static const maxNotes = 1000;
  static const maxLabel = 80;
  static const maxNote = 300;

  /// Null = no condition given (fine for new goods).
  final ConditionGrade? grade;
  final String notes;
  final bool aiChecked;
  final List<ProductDefect> defects;

  const ConditionDraft({this.grade, this.notes = '', this.aiChecked = false, this.defects = const []});

  factory ConditionDraft.fromProduct(ProductCondition? condition, List<ProductDefect> defects) => ConditionDraft(
        grade: condition?.grade,
        notes: condition?.notes ?? '',
        aiChecked: condition?.aiChecked ?? false,
        defects: defects,
      );

  bool get isEmpty => grade == null && notes.trim().isEmpty && defects.isEmpty;
  int get unconfirmedCount => defects.where((d) => !d.confirmed).length;
  bool get canAddDefect => defects.length < maxDefects;

  ConditionDraft copyWith({
    ConditionGrade? grade,
    bool clearGrade = false,
    String? notes,
    bool? aiChecked,
    List<ProductDefect>? defects,
  }) =>
      ConditionDraft(
        grade: clearGrade ? null : (grade ?? this.grade),
        notes: notes ?? this.notes,
        aiChecked: aiChecked ?? this.aiChecked,
        defects: defects ?? this.defects,
      );

  /// Picking a grade by hand drops the "checked by AI" mark unless it matches what AI said.
  ConditionDraft withGrade(ConditionGrade? g) =>
      g == null ? copyWith(clearGrade: true, aiChecked: false) : copyWith(grade: g, aiChecked: aiChecked && g == grade);

  ConditionDraft confirm(String id) => _map(id, (d) => d.copyWith(confirmed: true));

  ConditionDraft remove(String id) => copyWith(defects: [for (final d in defects) if (d.id != id) d]);

  /// Replaces a defect (same id) or adds it at the end when it is new. Ignores adds past 30.
  ConditionDraft upsert(ProductDefect defect) {
    final i = defects.indexWhere((d) => d.id == defect.id);
    if (i < 0) return canAddDefect ? copyWith(defects: [...defects, defect]) : this;
    return copyWith(defects: [...defects]..[i] = defect);
  }

  ConditionDraft pin(String id, {required String position, required String normal}) =>
      _map(id, (d) => d.copyWith(position: position, normal: normal));

  ConditionDraft _map(String id, ProductDefect Function(ProductDefect) f) =>
      copyWith(defects: [for (final d in defects) d.id == id ? f(d) : d]);

  /// Merges an accepted AI suggestion: grade and notes are replaced, AI finds join the list
  /// unconfirmed. Earlier unconfirmed AI finds are dropped so a second check doesn't double up;
  /// anything the seller confirmed or added stays.
  ConditionDraft acceptSuggestion(ConditionSuggestion s) {
    final kept = [for (final d in defects) if (d.source != 'ai' || d.confirmed) d];
    final room = maxDefects - kept.length;
    return ConditionDraft(
      grade: s.grade,
      notes: s.notes.isEmpty ? notes : _clip(s.notes, maxNotes),
      aiChecked: true,
      defects: [...kept, ...s.defects.take(room < 0 ? 0 : room).map((f) => f.defect)],
    );
  }

  /// Fields to merge into `products/{id}`. An empty card clears `condition`.
  Map<String, dynamic> toFirestore() => {
        'condition': grade == null
            ? FieldValue.delete()
            : ProductCondition(grade: grade!, notes: _clip(notes.trim(), maxNotes), aiChecked: aiChecked).toMap(),
        'defects': [for (final d in defects.take(maxDefects)) _clean(d).toMap()],
      };

  static ProductDefect _clean(ProductDefect d) => ProductDefect(
        id: d.id,
        kind: d.kind,
        label: _clip(d.label.trim().isEmpty ? defectKindLabel(d.kind) : d.label.trim(), maxLabel),
        note: _clip(d.note.trim(), maxNote),
        photoUrl: d.photoUrl,
        partId: d.partId,
        position: d.position,
        normal: d.normal,
        source: d.source,
        confirmed: d.confirmed,
      );

  static String _clip(String s, int max) => s.length <= max ? s : s.substring(0, max);
}

/// `d_` + 12 url-safe characters (contract §1).
String newDefectId([Random? random]) {
  const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
  final r = random ?? Random.secure();
  return 'd_${List.generate(12, (_) => chars[r.nextInt(chars.length)]).join()}';
}

String defectKindLabel(DefectKind k) => switch (k) {
      DefectKind.scratch => 'Scratch',
      DefectKind.dent => 'Dent',
      DefectKind.stain => 'Stain',
      DefectKind.tear => 'Tear',
      DefectKind.crack => 'Crack',
      DefectKind.missingPart => 'Missing part',
      DefectKind.wear => 'Wear',
      DefectKind.other => 'Other',
    };

/// One AI find, before the seller decides. [box] is 0–1 on the photo at [imagePath].
@immutable
class AiDefectFind {
  final ProductDefect defect;
  final String imagePath;
  final List<double> box;
  final double confidence;

  const AiDefectFind({required this.defect, required this.imagePath, required this.box, required this.confidence});
}

/// The `productAi` `condition` answer (contract §4), checked again on the phone.
@immutable
class ConditionSuggestion {
  final ConditionGrade grade;
  final String notes;
  final double confidence;
  final List<AiDefectFind> defects;

  const ConditionSuggestion({required this.grade, required this.notes, required this.confidence, required this.defects});

  /// [photoUrlFor] maps an image path the app sent back to its download URL. Returns null
  /// when the answer is unusable (no valid grade).
  static ConditionSuggestion? parse(
    Map<String, dynamic> result, {
    required String? Function(String imagePath) photoUrlFor,
    Random? random,
  }) {
    final grade = ConditionGrade.parse(result['grade']);
    if (grade == null) return null;
    final finds = <AiDefectFind>[];
    for (final raw in (result['defects'] as List? ?? const [])) {
      if (raw is! Map || finds.length >= ConditionDraft.maxDefects) continue;
      final path = raw['image_path'];
      final box = raw['box'];
      if (path is! String || box is! List || box.length != 4 || box.any((v) => v is! num)) continue;
      final b = [for (final v in box) (v as num).toDouble()];
      if (b.any((v) => v < 0 || v > 1) || b[2] <= b[0] || b[3] <= b[1]) continue;
      final url = photoUrlFor(path);
      if (url == null) continue;
      final kind = DefectKind.parse(raw['kind']);
      final label = (raw['label'] as String?)?.trim() ?? '';
      finds.add(AiDefectFind(
        imagePath: path,
        box: b,
        confidence: (raw['confidence'] as num?)?.toDouble().clamp(0.0, 1.0) ?? 0.5,
        defect: ProductDefect(
          id: newDefectId(random),
          kind: kind,
          label: ConditionDraft._clip(label.isEmpty ? defectKindLabel(kind) : label, ConditionDraft.maxLabel),
          photoUrl: url,
          partId: ScanPart.mainId,
          source: 'ai',
          confirmed: false,
        ),
      ));
    }
    return ConditionSuggestion(
      grade: grade,
      notes: ((result['notes'] as String?) ?? '').trim(),
      confidence: (result['confidence'] as num?)?.toDouble().clamp(0.0, 1.0) ?? 0.5,
      defects: finds,
    );
  }
}
