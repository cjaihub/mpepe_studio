// Renders the live shop stage to PNGs at 1080×2400 for design review.
// Run: flutter test test/shops3d/stage_render_shots_test.dart --dart-define=SHOTS_DIR=/abs/dir
// Not a regression test: it is skipped unless SHOTS_DIR is set.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:oneova/backend/live_studio/contracts/studio_contracts.dart' show StudioEvent;
import 'package:oneova/backend/live_studio/contracts/studio_ports.dart';
import 'package:oneova/backend/live_studio/session/studio_session_controller.dart';
import 'package:oneova/backend/live_studio/social/studio_social_ports.dart';
import 'package:oneova/shops3d/data/shop3d_repository.dart';
import 'package:oneova/shops3d/data/stage_show.dart';
import 'package:oneova/shops3d/models/shop_models.dart';
import 'package:oneova/shops3d/widgets/shop_stage_view.dart';

const _dir = String.fromEnvironment('SHOTS_DIR');

class _NoAuth extends Fake implements FirebaseAuth {
  @override
  User? get currentUser => null;
}

class _NoStorage extends Fake implements FirebaseStorage {}

/// No LiveKit here: the room has no camera yet ("Joining the seller live…").
class _Room implements StudioRoomPort {
  @override
  StudioVideoHandle? cameraOf(String uid) => null;
  @override
  Stream<StudioEvent> get events => const Stream.empty();
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

Future<void> _fonts() async {
  final sdk = Platform.environment['FLUTTER_ROOT'] ?? '${Platform.environment['HOME']}/develop/flutter';
  final dir = '$sdk/bin/cache/artifacts/material_fonts';
  Future<ByteData> f(String n) async => ByteData.sublistView(await File('$dir/$n').readAsBytes());
  final icons = FontLoader('MaterialIcons')..addFont(f('MaterialIcons-Regular.otf'));
  await icons.load();
  // Inter is fetched at runtime in the app; Roboto stands in for it here.
  for (final fam in ['Inter_regular', 'Inter_500', 'Inter_600', 'Inter_700', 'Inter_800', 'Inter_900', 'Roboto']) {
    final l = FontLoader(fam);
    for (final w in ['Regular', 'Medium', 'Bold', 'Black']) {
      l.addFont(f('Roboto-$w.ttf'));
    }
    await l.load();
  }
}

Future<void> _shot(WidgetTester tester, String name, Widget child, {bool keyboard = false}) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 2.75;
  tester.view.padding = const FakeViewPadding(top: 66, bottom: 44);
  tester.view.viewPadding = const FakeViewPadding(top: 66, bottom: 44);
  tester.view.viewInsets = keyboard ? const FakeViewPadding(bottom: 800) : FakeViewPadding.zero;
  addTearDown(tester.view.reset);
  final key = GlobalKey();
  await tester.pumpWidget(RepaintBoundary(key: key, child: child));
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.runAsync(() async {
    final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final img = await boundary.toImage(pixelRatio: 2.75);
    final png = await img.toByteData(format: ui.ImageByteFormat.png);
    await File('$_dir/$name.png').writeAsBytes(png!.buffer.asUint8List());
  });
  tester.takeException();
}

void main() {
  const shop0 = Shop3D(
    id: 'seller1',
    ownerId: 'seller1',
    name: 'Amina Kicks',
    tagline: 'Sneakers, hand-checked in Nairobi',
    categories: ['Fashion', 'Sneakers'],
    status: ShopStatus.open,
    verified: true,
    verifiedLevel: 2,
    rating: 4.7,
    stage: StageConfig(backdrop: StageBackdrop.midnight),
  );
  final shop = Shop3D(
    id: shop0.id,
    ownerId: shop0.ownerId,
    name: shop0.name,
    tagline: shop0.tagline,
    categories: shop0.categories,
    status: shop0.status,
    verified: true,
    verifiedLevel: 2,
    rating: 4.7,
    stage: shop0.stage,
    featuredProductId: 'runner',
    liveDeal: LiveDeal(title: 'Big deal', percentOff: 25, endsAt: DateTime.now().add(const Duration(minutes: 12, seconds: 45))),
  );
  const runner = ShopProduct(
    id: 'runner',
    ownerId: 'seller1',
    name: 'Court Runner Low',
    price: 7999,
    compareAtPrice: 9999,
    currency: 'kes',
    stock: 14,
    rating: 4.8,
    reviewCount: 12500,
    model3dUrl: 'https://example.invalid/shoe.glb',
    variants: [
      ProductVariant(id: 'beach', name: 'Beach', colorHex: '#2F6FE0'),
      ProductVariant(id: 'street', name: 'Street', colorHex: '#F2F2F2'),
      ProductVariant(id: 'midnight', name: 'Midnight', colorHex: '#1A1A1A'),
    ],
  );
  const cap = ShopProduct(id: 'cap', ownerId: 'seller1', name: 'Canvas Cap', price: 1500, currency: 'kes');
  const boot = ShopProduct(id: 'boot', ownerId: 'seller1', name: 'Trail Boot', price: 9500, currency: 'kes', sortOrder: 2);

  Future<Widget> app({ShopLive? live}) async {
    final db = FakeFirebaseFirestore();
    await db.collection('users').doc('seller1').set({'fullName': 'Amina Wanjiru', 'identityLevel': 2});
    await db.collection('users').doc('v1').set({'fullName': 'Brian Otieno', 'identityLevel': 2});
    final now = DateTime.now().millisecondsSinceEpoch;
    final lines = [
      ('v1', 'Brian Otieno', 'This shoe is fire 🔥'),
      ('v2', 'Mercy Achieng', 'How much for delivery?'),
      ('v3', 'Wanjiku', 'Can I get this in size 42?'),
      ('seller1', 'Amina Wanjiru', 'Yes! We deliver nationwide 🚚'),
    ];
    for (var i = 0; i < lines.length; i++) {
      await db.collection('live_streams/s1/studio_comments').doc('c$i').set({
        'id': 'c$i',
        'uid': lines[i].$1,
        'name': lines[i].$2,
        'text': lines[i].$3,
        'ts': now - (lines.length - i) * 20000,
      });
    }
    return ProviderScope(
      overrides: [
        shop3dRepositoryProvider.overrideWithValue(Shop3DRepository(db: db, storage: _NoStorage(), auth: _NoAuth())),
        stageShowRepositoryProvider.overrideWithValue(StageShowRepository(db: db, auth: _NoAuth())),
        studioFirestoreProvider.overrideWithValue(db),
        studioCommentHistorySourceProvider.overrideWithValue(FirestoreCommentHistorySource(db)),
        studioMyUidProvider.overrideWithValue('viewer9'),
        studioRoomProvider.overrideWith((ref, id) => _Room()),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(brightness: Brightness.dark, fontFamily: 'Roboto'),
        home: Scaffold(
          body: ShopStageView(shop: shop, live: live, productsOverride: const [cap, runner, boot], onClose: () {}),
        ),
      ),
    );
  }

  testWidgets('render stage shots', (tester) async {
    if (_dir.isEmpty) return;
    GoogleFonts.config.allowRuntimeFetching = false;
    await tester.runAsync(_fonts);
    const live = ShopLive(streamId: 's1', title: 'Friday sneaker drop', viewerCount: 24800);
    await _shot(tester, '1_live_stage', await tester.runAsync(() => app(live: live)) as Widget);
    await _shot(tester, '2_live_stage_keyboard_up', await tester.runAsync(() => app(live: live)) as Widget, keyboard: true);
    await _shot(tester, '3_shop_stage_not_live', await tester.runAsync(() => app()) as Widget);
    await _shot(tester, '4_shop_stage_not_live_keyboard_up', await tester.runAsync(() => app()) as Widget, keyboard: true);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  }, skip: _dir.isEmpty);
}
