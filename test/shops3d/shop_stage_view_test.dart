import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oneova/shops3d/data/currencies.dart' show formatShopPrice;
import 'package:oneova/shops3d/data/shop3d_repository.dart';
import 'package:oneova/shops3d/models/scan_models.dart';
import 'package:oneova/shops3d/models/shop_models.dart';
import 'package:oneova/shops3d/widgets/shop_stage_view.dart';
import 'package:oneova/shops3d/widgets/stage_buy_card.dart';
import 'package:oneova/shops3d/widgets/stage_chat.dart';
import 'package:oneova/shops3d/widgets/stage_chrome.dart';
import 'package:oneova/shops3d/widgets/stage_style.dart';

class _NoAuth extends Fake implements FirebaseAuth {
  @override
  User? get currentUser => null;
}

class _NoStorage extends Fake implements FirebaseStorage {}

const _shop = Shop3D(
  id: 'u1',
  ownerId: 'u1',
  name: 'Kiko Sneakers',
  tagline: 'Handmade in Nairobi',
  categories: ['Fashion', 'Shoes'],
  verified: true,
  verifiedLevel: 2,
  rating: 4.6,
);

const _runner = ShopProduct(
  id: 'p1',
  ownerId: 'u1',
  name: 'Kiko Runner',
  price: 7999,
  compareAtPrice: 9999,
  currency: 'kes',
  rating: 4.8,
  reviewCount: 12500,
  variants: [
    ProductVariant(id: 'blue', name: 'Blue', colorHex: '#1E5BD8'),
    ProductVariant(id: 'white', name: 'White', colorHex: '#FFFFFF'),
    ProductVariant(id: 'black', name: 'Black', colorHex: '#111111'),
  ],
);

const _sandal = ShopProduct(id: 'p2', ownerId: 'u1', name: 'Kiko Sandal', price: 2500, currency: 'kes');

Future<FakeFirebaseFirestore> _pump(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  Brightness brightness = Brightness.dark,
  ShopLive? live,
  Shop3D shop = _shop,
  List<ShopProduct> products = const [_runner, _sandal],
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final db = FakeFirebaseFirestore();
  await db.collection('users').doc('u1').set({'fullName': 'Kevin Otieno', 'identityLevel': 2});
  await tester.pumpWidget(ProviderScope(
    overrides: [
      shop3dRepositoryProvider.overrideWithValue(Shop3DRepository(db: db, storage: _NoStorage(), auth: _NoAuth())),
    ],
    child: MaterialApp(
      theme: ThemeData(brightness: brightness),
      home: Scaffold(
        body: ShopStageView(shop: shop, live: live, active: false, preview: true, productsOverride: products, onClose: () {}),
      ),
    ),
  ));
  await tester.pump(const Duration(milliseconds: 600));
  return db;
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}

Widget _host(Widget child, {Size size = const Size(390, 844)}) => MaterialApp(
      home: Scaffold(
        backgroundColor: const Color(0xFF000000),
        body: Center(child: SizedBox(width: size.width, child: child)),
      ),
    );

const _dark = StageStyle.onVideo(Color(0xFF0C4FA8));

void main() {
  group('stage layout', () {
    testWidgets('full-bleed: shop and seller cards top left, close top right, no frame', (tester) async {
      await _pump(tester);
      expect(find.byType(StageShopChip), findsOneWidget);
      expect(find.text('Kiko Sneakers'), findsOneWidget);
      expect(find.text('Verified Business'), findsOneWidget);
      // Seller's real profile name, with "Seller" when nobody is live.
      expect(find.text('Kevin Otieno'), findsOneWidget);
      expect(find.text('Seller'), findsOneWidget);
      expect(find.text('Fashion · Shoes'), findsOneWidget);
      expect(find.byTooltip('Close'), findsOneWidget);
      expect(find.byType(StageScrims), findsOneWidget);
      // Shop chip sits above the seller card, both on the left; close is on the right.
      final chip = tester.getRect(find.byType(StageShopChip));
      final seller = tester.getRect(find.byType(StageSellerCard));
      final close = tester.getRect(find.byTooltip('Close'));
      expect(chip.bottom, lessThanOrEqualTo(seller.top));
      expect(close.left, greaterThan(chip.right));
      expect(tester.takeException(), isNull);
      await _unmount(tester);
    });

    testWidgets('a live shows LIVE, viewers, the live seller and the live title', (tester) async {
      await _pump(tester, live: const ShopLive(streamId: 's1', title: 'Friday sneaker drop', viewerCount: 24800));
      expect(find.byType(StageLivePill), findsOneWidget);
      expect(find.text('LIVE'), findsOneWidget);
      expect(find.text('24.8K'), findsOneWidget);
      expect(find.text('Live seller'), findsOneWidget);
      expect(find.text('Friday sneaker drop'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _unmount(tester);
    });

    testWidgets('product card on the right, rail on the left, bottom bar at the bottom', (tester) async {
      await _pump(tester);
      final card = tester.getRect(find.byType(StageBuyCard));
      expect(card.right, greaterThan(390 - 20));
      expect(find.text('Kiko Runner'), findsOneWidget);
      expect(find.text('Buy now'), findsOneWidget);
      expect(find.text('Add to cart'), findsOneWidget);
      // Colours rail button from the real variants; Items because the shop has two.
      final colors = tester.getRect(find.widgetWithText(StageRailButton, 'Colors'));
      expect(colors.left, lessThan(card.left));
      expect(find.widgetWithText(StageRailButton, 'Items'), findsOneWidget);
      // No 3D button without a model.
      expect(find.widgetWithText(StageRailButton, '3D'), findsNothing);
      final bar = tester.getRect(find.byType(StageBottomBar));
      expect(bar.top, greaterThan(card.bottom));
      expect(find.text('Ask Ova about this shop…'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _unmount(tester);
    });

    for (final size in const [Size(360, 640), Size(320, 568), Size(430, 932)]) {
      testWidgets('fits without overflow on ${size.width.toInt()}×${size.height.toInt()}', (tester) async {
        await _pump(
          tester,
          size: size,
          live: const ShopLive(streamId: 's1', title: 'A very long live title that should never push anything off screen', viewerCount: 3),
          shop: Shop3D(
            id: 'u1',
            ownerId: 'u1',
            name: 'A shop with a really very long name for a small phone',
            verified: true,
            liveDeal: LiveDeal(title: 'Weekend deal', percentOff: 25, endsAt: DateTime.now().add(const Duration(minutes: 12))),
          ),
        );
        expect(tester.takeException(), isNull);
        expect(find.byType(StageDealBanner), findsOneWidget);
        await _unmount(tester);
      });
    }

    testWidgets('a Daylight stage keeps light overlays when nobody is live', (tester) async {
      await _pump(
        tester,
        brightness: Brightness.light,
        shop: const Shop3D(id: 'u1', ownerId: 'u1', name: 'Kiko Sneakers', stage: StageConfig(backdrop: StageBackdrop.daylight)),
      );
      final style = tester.widget<StageShopChip>(find.byType(StageShopChip)).style;
      expect(style.dark, isFalse);
      expect(tester.takeException(), isNull);
      await _unmount(tester);
    });
  });

  group('buy card', () {
    testWidgets('rating, price, compare-at, discount and swatches from the product', (tester) async {
      ProductVariant? picked;
      await tester.pumpWidget(_host(SizedBox(
        width: 190,
        child: StageBuyCard(
          product: _runner,
          style: _dark,
          variant: _runner.variants.first,
          onVariant: (v) => picked = v,
          onBuy: () {},
          onAddToCart: () {},
        ),
      )));
      expect(find.text('4.8'), findsOneWidget);
      expect(find.text('(12.5K reviews)'), findsOneWidget);
      expect(find.text('-20%'), findsOneWidget);
      expect(find.text('KSh 7,999'), findsOneWidget);
      expect(find.text('KSh 9,999'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('White'));
      expect(picked?.id, 'white');
      expect(tester.takeException(), isNull);
    });

    testWidgets('a running live deal prices the product and shows its discount', (tester) async {
      await tester.pumpWidget(_host(SizedBox(
        width: 190,
        child: StageBuyCard(
          product: const ShopProduct(id: 'p9', ownerId: 'u1', name: 'Cap', price: 1000, currency: 'kes'),
          style: _dark,
          variant: null,
          onVariant: (_) {},
          onBuy: () {},
          deal: LiveDeal(title: 'Live deal', percentOff: 25, endsAt: DateTime.now().add(const Duration(hours: 1))),
        ),
      )));
      expect(find.text('-25%'), findsOneWidget);
      expect(find.text('KSh 750'), findsOneWidget);
      expect(find.text('KSh 1,000'), findsOneWidget);
    });

    testWidgets('condition and "Scanned by seller" show when the product has them', (tester) async {
      await tester.pumpWidget(_host(SizedBox(
        width: 190,
        child: StageBuyCard(
          product: const ShopProduct(
            id: 'p3',
            ownerId: 'u1',
            name: 'Used jacket',
            price: 40,
            condition: ProductCondition(grade: ConditionGrade.good),
            modelSource: ModelSource.scan,
          ),
          style: _dark,
          variant: null,
          onVariant: (_) {},
          onBuy: () {},
        ),
      )));
      expect(find.text('Used · Good'), findsOneWidget);
      expect(find.text('Scanned by seller'), findsOneWidget);
    });

    testWidgets("the seller sees their own product, not a buy button", (tester) async {
      var bought = false;
      await tester.pumpWidget(_host(SizedBox(
        width: 190,
        child: StageBuyCard(
          product: _runner,
          style: _dark,
          variant: null,
          onVariant: (_) {},
          onBuy: () => bought = true,
          onAddToCart: () {},
          isOwner: true,
        ),
      )));
      expect(find.text('Your product'), findsOneWidget);
      expect(find.text('Add to cart'), findsNothing);
      await tester.tap(find.text('Your product'));
      expect(bought, isFalse);
    });

    testWidgets('sold out disables buying', (tester) async {
      var bought = false;
      await tester.pumpWidget(_host(SizedBox(
        width: 190,
        child: StageBuyCard(
          product: const ShopProduct(id: 'p4', ownerId: 'u1', name: 'Gone', price: 10, inStock: false),
          style: _dark,
          variant: null,
          onVariant: (_) {},
          onBuy: () => bought = true,
        ),
      )));
      expect(find.text('Sold out'), findsWidgets);
      await tester.tap(find.text('Sold out').last);
      expect(bought, isFalse);
    });
  });

  group('chrome', () {
    testWidgets('deal banner counts down and disappears when the deal ends', (tester) async {
      final deal = LiveDeal(title: 'Big deal', percentOff: 25, endsAt: DateTime.now().add(const Duration(seconds: 2, milliseconds: 500)));
      await tester.pumpWidget(_host(StageDealBanner(deal: deal, style: _dark, onTap: () {})));
      expect(find.text('Big deal'), findsOneWidget);
      expect(find.text('Get 25% off today'), findsOneWidget);
      expect(find.text('00'), findsNWidgets(2));
      await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 3)));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Big deal'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets("chat rows: the seller's messages carry the Host tag", (tester) async {
      await tester.pumpWidget(_host(const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          StageChatRow(name: 'Mercy', text: 'Is size 42 left?', style: _dark),
          StageChatRow(name: 'Kevin', text: 'Yes, we deliver nationwide', style: _dark, host: true),
        ],
      )));
      expect(find.text('Host'), findsOneWidget);
      expect(find.text('Is size 42 left?'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('turntable shows the 360° hint only for 3D products and respects reduced motion', (tester) async {
      await tester.pumpWidget(MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: _host(const Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            StageTurntable(style: _dark, width: 260),
            StageTurntable(style: _dark, width: 260, showTurnHint: false),
          ],
        )),
      ));
      expect(find.text('360°'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('shop prices: separators, no cents from 100 up', () {
      expect(formatShopPrice(7999, 'kes'), 'KSh 7,999');
      expect(formatShopPrice(5999.25, 'kes'), 'KSh 5,999');
      expect(formatShopPrice(12.5, 'usd'), r'$12.50');
      expect(formatShopPrice(1500000, 'ugx'), 'USh 1,500,000');
    });

    test('compact counts', () {
      expect(compactCount(980), '980');
      expect(compactCount(1250), '1.3K');
      expect(compactCount(125000), '125K');
      expect(compactCount(2100000), '2.1M');
      expect(compactCount(2000), '2K');
      expect(compactCount(24800), '24.8K');
    });

    test('shop tier line uses real shop data', () {
      expect(shopTierLine(const Shop3D(id: 'a', ownerId: 'a', name: 'A', verified: true, verifiedLevel: 2)), 'Verified Business');
      expect(shopTierLine(const Shop3D(id: 'a', ownerId: 'a', name: 'A', categories: ['Beauty'])), 'Beauty');
      expect(shopTierLine(const Shop3D(id: 'a', ownerId: 'a', name: 'A')), '3D shop');
    });

    test('seller profile reads the same fields as the profile screen', () {
      final p = StagePerson.fromMap('u', {'displayName': 'Amina', 'photoUrl': 'https://x/y.jpg', 'identityLevel': 2});
      expect(p.name, 'Amina');
      expect(p.photoUrl, 'https://x/y.jpg');
      expect(p.verified, isTrue);
      expect(StagePerson.fromMap('u', {'username': 'amina'}).verified, isFalse);
    });
  });
}
