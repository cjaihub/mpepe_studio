import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oneova/shops3d/condition/condition_draft.dart';
import 'package:oneova/shops3d/condition/pin_placement_screen.dart';
import 'package:oneova/shops3d/models/scan_models.dart';

const _p0 = 'shops/u1/products/p1/a.jpg';
const _p1 = 'shops/u1/products/p1/b.jpg';
const _urls = {_p0: 'https://firebasestorage.googleapis.com/a', _p1: 'https://firebasestorage.googleapis.com/b'};

ConditionSuggestion? _parse(Map<String, dynamic> m) =>
    ConditionSuggestion.parse(m, photoUrlFor: (p) => _urls[p], random: Random(1));

Map<String, dynamic> _find(String path, List<num> box, {String kind = 'scratch', String label = 'Scratch on back'}) =>
    {'kind': kind, 'label': label, 'image_path': path, 'box': box, 'confidence': 0.7};

ProductDefect _seller(String id, {bool confirmed = true}) => ProductDefect(
      id: id,
      kind: DefectKind.dent,
      label: 'Dent',
      photoUrl: 'https://x/y.jpg',
      partId: 'main',
      source: 'seller',
      confirmed: confirmed,
    );

void main() {
  group('ConditionSuggestion.parse', () {
    test('reads grade, notes and AI finds as unconfirmed, with the sent photo', () {
      final s = _parse({
        'grade': 'good',
        'notes': ' Light marks. ',
        'confidence': 0.8,
        'defects': [_find(_p1, [0.1, 0.2, 0.3, 0.4])],
      })!;
      expect(s.grade, ConditionGrade.good);
      expect(s.notes, 'Light marks.');
      expect(s.defects, hasLength(1));
      final d = s.defects.single.defect;
      expect(d.confirmed, isFalse);
      expect(d.source, 'ai');
      expect(d.photoUrl, _urls[_p1]);
      expect(d.partId, ScanPart.mainId);
      expect(d.id, matches(RegExp(r'^d_[A-Za-z0-9_-]{12}$')));
      expect(s.defects.single.box, [0.1, 0.2, 0.3, 0.4]);
    });

    test('unknown grade makes the answer unusable', () {
      expect(_parse({'grade': 'excellent', 'defects': []}), isNull);
      expect(_parse({'defects': []}), isNull);
    });

    test('drops boxes off the photo, unknown photos and bad shapes; unknown kinds become other', () {
      final s = _parse({
        'grade': 'fair',
        'defects': [
          _find(_p0, [0.1, 0.1, 1.2, 0.5]),
          _find(_p0, [0.5, 0.5, 0.4, 0.6]),
          _find('shops/u2/x.jpg', [0.1, 0.1, 0.2, 0.2]),
          _find(_p0, [0.1, 0.1, 0.2]),
          {'kind': 'scratch', 'box': [0.1, 0.1, 0.2, 0.2]},
          'junk',
          _find(_p0, [0.1, 0.1, 0.2, 0.2], kind: 'scuff', label: ''),
        ],
      })!;
      expect(s.defects, hasLength(1));
      expect(s.defects.single.defect.kind, DefectKind.other);
      expect(s.defects.single.defect.label, 'Other');
    });

    test('keeps at most 30 finds', () {
      final s = _parse({
        'grade': 'fair',
        'defects': [for (var i = 0; i < 40; i++) _find(_p0, [0.0, 0.0, 0.1, 0.1])],
      })!;
      expect(s.defects, hasLength(ConditionDraft.maxDefects));
    });
  });

  group('ConditionDraft', () {
    test('accepting a suggestion fills the card, keeps seller marks, replaces old AI finds', () {
      final oldAi = _seller('d_oldAiFind0001', confirmed: false);
      final aiOld = ProductDefect(
          id: oldAi.id, kind: oldAi.kind, label: 'x', photoUrl: oldAi.photoUrl, partId: 'main', source: 'ai', confirmed: false);
      final aiKept = ProductDefect(
          id: 'd_confirmedAi01', kind: DefectKind.wear, label: 'Wear', photoUrl: 'https://x', partId: 'main', source: 'ai');
      final draft = ConditionDraft(notes: 'mine', defects: [_seller('d_sellerMark001'), aiOld, aiKept]);
      final s = _parse({'grade': 'like_new', 'notes': '', 'defects': [_find(_p0, [0.1, 0.1, 0.2, 0.2])]})!;

      final out = draft.acceptSuggestion(s);
      expect(out.grade, ConditionGrade.likeNew);
      expect(out.aiChecked, isTrue);
      expect(out.notes, 'mine'); // empty AI notes don't wipe the seller's
      expect(out.defects.map((d) => d.id), ['d_sellerMark001', 'd_confirmedAi01', s.defects.single.defect.id]);
      expect(out.unconfirmedCount, 1);
    });

    test('confirm, edit, pin and remove', () {
      final ai = _parse({'grade': 'good', 'defects': [_find(_p0, [0.1, 0.1, 0.2, 0.2])]})!;
      var d = const ConditionDraft().acceptSuggestion(ai);
      final id = d.defects.single.id;

      d = d.confirm(id);
      expect(d.defects.single.confirmed, isTrue);
      d = d.upsert(d.defects.single.copyWith(label: 'Deep scratch'));
      expect(d.defects.single.label, 'Deep scratch');
      d = d.pin(id, position: '0.1000 0.2000 0.3000', normal: '0.0000 0.0000 1.0000');
      expect(d.defects.single.pinned, isTrue);
      d = d.upsert(_seller('d_sellerMark001'));
      expect(d.defects, hasLength(2));
      d = d.remove(id);
      expect(d.defects.map((x) => x.id), ['d_sellerMark001']);
    });

    test('no more than 30 marks can be added', () {
      var d = ConditionDraft(defects: [for (var i = 0; i < 30; i++) _seller('d_${'$i'.padLeft(12, '0')}')]);
      expect(d.canAddDefect, isFalse);
      d = d.upsert(_seller('d_onetoomany01'));
      expect(d.defects, hasLength(30));
    });

    test('picking a grade by hand clears the AI mark unless it is the same grade', () {
      const d = ConditionDraft(grade: ConditionGrade.good, aiChecked: true);
      expect(d.withGrade(ConditionGrade.good).aiChecked, isTrue);
      expect(d.withGrade(ConditionGrade.fair).aiChecked, isFalse);
      expect(d.withGrade(null).grade, isNull);
    });

    test('toFirestore writes the contract shape', () {
      final d = ConditionDraft(
        grade: ConditionGrade.forParts,
        notes: '  ${'n' * 1200}',
        aiChecked: true,
        defects: [
          ProductDefect(
            id: 'd_abcdefghijkl',
            kind: DefectKind.missingPart,
            label: '  ',
            note: 'x' * 400,
            photoUrl: 'https://p',
            partId: 'main',
            position: '0.1 0.2 0.3',
            normal: '0 0 1',
            source: 'ai',
            confirmed: false,
          ),
        ],
      );
      final m = d.toFirestore();
      final c = m['condition'] as Map<String, dynamic>;
      expect(c['grade'], 'for_parts');
      expect((c['notes'] as String).length, 1000);
      expect(c['aiChecked'], isTrue);
      expect(c['updatedAt'], isA<FieldValue>());
      final defect = (m['defects'] as List).single as Map<String, dynamic>;
      expect(defect, {
        'id': 'd_abcdefghijkl',
        'kind': 'missing_part',
        'label': 'Missing part',
        'note': 'x' * 300,
        'photoUrl': 'https://p',
        'partId': 'main',
        'position': '0.1 0.2 0.3',
        'normal': '0 0 1',
        'source': 'ai',
        'confirmed': false,
      });
    });

    test('an empty card deletes condition and writes no defects', () {
      final m = const ConditionDraft().toFirestore();
      expect(m['condition'], isA<FieldValue>());
      expect(m['defects'], isEmpty);
    });

    test('round-trips through the product model', () {
      final defect = _seller('d_sellerMark001');
      final back = ConditionDraft.fromProduct(
        ProductCondition.fromMap({'grade': 'good', 'notes': 'ok', 'aiChecked': true}),
        [ProductDefect.fromMap(defect.toMap())!],
      );
      expect(back.grade, ConditionGrade.good);
      expect(back.notes, 'ok');
      expect(back.defects.single.toMap(), defect.toMap());
    });
  });

  test('newDefectId is d_ + 12 url-safe characters', () {
    for (var i = 0; i < 50; i++) {
      expect(newDefectId(), matches(RegExp(r'^d_[A-Za-z0-9_-]{12}$')));
    }
  });

  group('parsePinMessage', () {
    test('reads a hit into hotspot strings', () {
      final s = parsePinMessage('{"t":"hit","position":"0.12 0.4 -0.03","normal":"0 0 -1"}')!;
      expect(s.position, '0.1200 0.4000 -0.0300');
      expect(s.normal, '0.0000 0.0000 -1.0000');
    });

    test('rejects anything else', () {
      expect(parsePinMessage('{"t":"load"}'), isNull);
      expect(parsePinMessage('{"t":"hit","position":"1 2","normal":"0 0 1"}'), isNull);
      expect(parsePinMessage('{"t":"hit","position":"1 2 NaN","normal":"0 0 1"}'), isNull);
      expect(parsePinMessage('nope'), isNull);
    });
  });
}
