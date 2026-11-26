import 'dart:io';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:oneova/shops3d/condition/condition_card.dart';
import 'package:oneova/shops3d/condition/condition_draft.dart';
import 'package:oneova/shops3d/condition/condition_repository.dart';
import 'package:oneova/shops3d/condition/shop_consents_card.dart';
import 'package:oneova/shops3d/models/scan_models.dart';

const _path = 'shops/seller1/products/p1/a.jpg';
const _photo = 'https://firebasestorage.googleapis.com/v0/b/x/o/shops%2Fseller1%2Fproducts%2Fp1%2Fa.jpg';

class _FakeRepo extends ConditionRepository {
  _FakeRepo() : super(db: FakeFirebaseFirestore(), ai: (_, _) async => {});

  final crops = <List<double>>[];
  int checks = 0;

  @override
  Future<ConditionSuggestion?> checkWithAi(String productId, List<String> photoUrls, {String? notes}) async {
    checks++;
    return ConditionSuggestion.parse({
      'grade': 'good',
      'notes': 'Light marks on the back.',
      'defects': [
        {'kind': 'scratch', 'label': 'Scratch on back', 'image_path': _path, 'box': [0.1, 0.2, 0.3, 0.4]},
        {'kind': 'dent', 'label': 'Dent on corner', 'image_path': _path, 'box': [0.6, 0.6, 0.7, 0.7]},
      ],
    }, photoUrlFor: (p) => p == _path ? _photo : null);
  }

  @override
  Future<String> cropAndUpload(String productId, String photoUrl, List<double> box) async {
    crops.add(box);
    return 'https://crop/${crops.length}.jpg';
  }

  @override
  Future<String> uploadDefectPhoto(String productId, File file) async => 'https://seller/photo.jpg';
}

/// Holds the draft the way the product editor does.
class _Host extends StatefulWidget {
  const _Host({required this.repo, required this.onDraft, this.saved = true});
  final ConditionRepository repo;
  final ValueChanged<ConditionDraft> onDraft;
  final bool saved;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  ConditionDraft draft = const ConditionDraft();

  @override
  Widget build(BuildContext context) => MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ConditionCard(
              productId: 'p1',
              saved: widget.saved,
              photoUrls: const [_photo],
              draft: draft,
              repo: widget.repo,
              glbUrl: 'https://m/model.glb',
              onChanged: (d) {
                setState(() => draft = d);
                widget.onDraft(d);
              },
            ),
          ),
        ),
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  testWidgets('AI finds arrive unconfirmed; nothing changes until "Use this"; seller confirms and removes',
      (tester) async {
    final repo = _FakeRepo();
    ConditionDraft? last;
    await tester.pumpWidget(_Host(repo: repo, onDraft: (d) => last = d));

    await tester.tap(find.byKey(const ValueKey('condition-ai')));
    await tester.pumpAndSettle();
    expect(repo.checks, 1);
    expect(find.text('AI suggests: Good · 2 marks found'), findsOneWidget);
    expect(last, isNull, reason: 'a suggestion is not applied until accepted');

    await tester.tap(find.byKey(const ValueKey('condition-accept')));
    await tester.pumpAndSettle();
    expect(last!.grade, ConditionGrade.good);
    expect(last!.aiChecked, isTrue);
    expect(last!.notes, 'Light marks on the back.');
    expect(last!.defects.map((d) => d.confirmed), [false, false]);
    expect(find.textContaining('2 to check'), findsOneWidget);

    // Confirm the first: a close-up is cut from the AI box, then it is confirmed.
    final first = last!.defects.first;
    await tester.tap(find.byKey(ValueKey('defect-confirm-${first.id}')));
    await tester.pumpAndSettle();
    expect(repo.crops, [
      [0.1, 0.2, 0.3, 0.4],
    ]);
    final confirmed = last!.defects.firstWhere((d) => d.id == first.id);
    expect(confirmed.confirmed, isTrue);
    expect(confirmed.photoUrl, 'https://crop/1.jpg');
    expect(find.textContaining('1 to check'), findsOneWidget);

    // Remove the second.
    final second = last!.defects.last;
    await tester.tap(find.byKey(ValueKey('defect-menu-${second.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(last!.defects.map((d) => d.id), [first.id]);
    expect(find.textContaining('to check'), findsNothing);
  });

  testWidgets('"Not now" drops the suggestion without changing the card', (tester) async {
    final repo = _FakeRepo();
    ConditionDraft? last;
    await tester.pumpWidget(_Host(repo: repo, onDraft: (d) => last = d));
    await tester.tap(find.byKey(const ValueKey('condition-ai')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('condition-suggestion')), findsNothing);
    expect(last, isNull);
  });

  testWidgets('grade chips set and clear the grade; AI check waits for the first save', (tester) async {
    final repo = _FakeRepo();
    ConditionDraft? last;
    await tester.pumpWidget(_Host(repo: repo, saved: false, onDraft: (d) => last = d));

    await tester.tap(find.byKey(const ValueKey('grade-like_new')));
    await tester.pump();
    expect(last!.grade, ConditionGrade.likeNew);
    await tester.tap(find.byKey(const ValueKey('grade-like_new')));
    await tester.pump();
    expect(last!.grade, isNull);

    expect(find.text('Save the product once to check its condition with AI.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('condition-ai')));
    await tester.pump();
    expect(repo.checks, 0);
  });

  testWidgets('consent switches start off and change one at a time', (tester) async {
    var value = const ShopConsents();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => ShopConsentsCard(value: value, onChanged: (v) => setState(() => value = v)),
        ),
      ),
    ));
    expect(value.trainModels, isFalse);
    expect(value.shareScans, isFalse);
    await tester.tap(find.byKey(const ValueKey('consent-share')));
    await tester.pump();
    expect(value.shareScans, isTrue);
    expect(value.trainModels, isFalse);
    await tester.tap(find.byKey(const ValueKey('consent-train')));
    await tester.pump();
    expect(value.trainModels, isTrue);
    expect(value.shareScans, isTrue);
  });
}
