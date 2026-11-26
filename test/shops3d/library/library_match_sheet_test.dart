import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:oneova/shops3d/library/library_match_sheet.dart';
import 'package:oneova/shops3d/library/library_repository.dart';
import 'package:oneova/shops3d/models/scan_models.dart';
import 'package:oneova/shops3d/models/shop_models.dart';

const _a = LibraryMatch(
  assetId: 'lib_aaaaaaaaaaaaaaaaaaaaaaaa',
  title: 'Pixel 9 128GB',
  brand: 'Google',
  model: 'Pixel 9',
  posterUrl: '',
  score: 1.0,
  parts: [ScanPartKind.exterior],
);
const _b = LibraryMatch(
  assetId: 'lib_bbbbbbbbbbbbbbbbbbbbbbbb',
  title: 'Pixel 9 Obsidian',
  posterUrl: '',
  score: 0.91,
  parts: [ScanPartKind.exterior, ScanPartKind.interior],
);

Widget _host(void Function(BuildContext) onOpen) => MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(onPressed: () => onOpen(context), child: const Text('open')),
          ),
        ),
      ),
    );

void main() {
  GoogleFonts.config.allowRuntimeFetching = false;

  testWidgets('shows matches and returns the chosen one', (tester) async {
    LibraryMatch? result;
    var closed = false;
    await tester.pumpWidget(_host((c) async {
      result = await LibraryMatchSheet.show(c, const [_a, _b]);
      closed = true;
    }));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('Already in the Oneova 3D library'), findsOneWidget);
    expect(find.text('Pixel 9 128GB'), findsOneWidget);
    expect(find.text('Google · Pixel 9'), findsOneWidget);
    expect(find.text('BARCODE MATCH'), findsOneWidget);
    expect(find.text('91% MATCH'), findsOneWidget);
    expect(find.text('INSIDE'), findsOneWidget);
    expect(find.text('Use this 3D model'), findsOneWidget);
    expect(find.text('Scan my own'), findsOneWidget);

    await tester.tap(find.text('Pixel 9 Obsidian'));
    await tester.pump();
    await tester.tap(find.text('Use this 3D model'));
    await tester.pumpAndSettle();
    expect(closed, isTrue);
    expect(result?.assetId, _b.assetId);
  });

  testWidgets('"Scan my own" returns null', (tester) async {
    LibraryMatch? result = _a;
    await tester.pumpWidget(_host((c) async => result = await LibraryMatchSheet.show(c, const [_a])));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Scan my own'));
    await tester.pumpAndSettle();
    expect(result, isNull);
  });

  testWidgets('asks before replacing an existing 3D model', (tester) async {
    LibraryMatch? result;
    await tester.pumpWidget(_host((c) async => result = await LibraryMatchSheet.show(c, const [_a], replacesExisting: true)));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Use this 3D model'));
    await tester.pumpAndSettle();
    expect(find.text('Replace your 3D model?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Already in the Oneova 3D library'), findsOneWidget);
    await tester.tap(find.text('Use this 3D model'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Replace'));
    await tester.pumpAndSettle();
    expect(result?.assetId, _a.assetId);
  });

  testWidgets('lookup hook: no sheet for used items or no matches', (tester) async {
    final calls = <Map<String, dynamic>>[];
    final repo = LibraryRepository(call: (d) async {
      calls.add(d);
      return {
        'matches': [
          {'assetId': _a.assetId, 'title': _a.title, 'posterUrl': '', 'score': 1.0, 'parts': ['exterior']},
        ],
        'usedItem': false,
      };
    });
    LibraryMatch? picked;
    const used = ShopProduct(
      id: 'p1', ownerId: 'u1', name: 'Pixel',
      condition: ProductCondition(grade: ConditionGrade.good),
    );
    const fresh = ShopProduct(id: 'p2', ownerId: 'u1', name: 'Pixel');
    late BuildContext ctx;
    await tester.pumpWidget(_host((c) => ctx = c));
    await tester.tap(find.text('open'));
    await tester.pump();

    expect(await LibraryMatchSheet.lookup(ctx, repo)(used), isNull);
    expect(calls, isEmpty); // used items never ask the library

    final pending = LibraryMatchSheet.lookup(ctx, repo)(fresh).then((m) => picked = m);
    await tester.pumpAndSettle();
    expect(calls.single, {'op': 'match', 'productId': 'p2', 'title': 'Pixel'});
    await tester.tap(find.text('Use this 3D model'));
    await tester.pumpAndSettle();
    await pending;
    expect(picked?.assetId, _a.assetId);
  });

  test('repository maps use results', () async {
    final repo = LibraryRepository(call: (d) async => {
          'assetId': d['assetId'],
          'changed': true,
          'scanParts': [
            {'id': 'main', 'kind': 'exterior', 'label': 'Outside', 'glbUrl': 'https://cdn/m.glb', 'libraryAssetId': d['assetId']},
          ],
        });
    final r = await repo.use('p2', _a.assetId);
    expect(r.parts.single.libraryAssetId, _a.assetId);
    expect(r.parts.single.hasMesh, isTrue);
  });
}
