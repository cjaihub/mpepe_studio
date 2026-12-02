import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oneova/identity/widgets/oneova_verified_badge.dart';
import 'package:oneova/shops3d/data/currencies.dart' show formatShopPrice;
import 'package:oneova/shops3d/data/shop3d_repository.dart';
import 'package:oneova/shops3d/models/scan_models.dart';
import 'package:oneova/shops3d/models/shop_models.dart';
import 'package:oneova/shops3d/widgets/shop_stage_view.dart';
import 'package:oneova/shops3d/widgets/stage_buy_card.dart';
import 'package:oneova/shops3d/widgets/stage_carousel.dart';
import 'package:oneova/shops3d/widgets/stage_chat.dart';
import 'package:oneova/shops3d/widgets/stage_chrome.dart';
import 'package:oneova/shops3d/widgets/stage_side_models.dart';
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
const _cap = ShopProduct(id: 'p3', ownerId: 'u1', name: 'Kiko Cap', price: 900, currency: 'kes');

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
  await tester.pump(const Duration(milliseconds: 400)); // entrance animations finish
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
    testWidgets('one slim top bar: shop, seller and close; the stage is full-bleed', (tester) async {
      await _pump(tester);
      expect(find.byType(StageTopBar), findsOneWidget);
      expect(find.text('Kiko Sneakers'), findsOneWidget);
      // Seller's real profile name and the shop's tier on the second line.
      expect(find.textContaining('Kevin Otieno', findRichText: true), findsOneWidget);
      // Nothing said twice: one verified tick in the bar, no tier text.
      expect(find.descendant(of: find.byType(StageTopBar), matching: find.byType(OneovaVerifiedBadge)), findsOneWidget);
      expect(find.textContaining('Verified Business', findRichText: true), findsNothing);
      expect(find.byTooltip('Close'), findsOneWidget);
      expect(find.byType(StageScrims), findsOneWidget);
      // Slim: the bar stays under 60 pt tall.
      expect(tester.getSize(find.byType(StageTopBar)).height, lessThan(60));
      expect(tester.takeException(), isNull);
      await _unmount(tester);
    });

    testWidgets('a live shows one LIVE · viewers pill in the same bar', (tester) async {
      await _pump(tester, live: const ShopLive(streamId: 's1', title: 'Friday sneaker drop', viewerCount: 24800));
      final bar = tester.getRect(find.byType(StageTopBar));
      // LIVE and viewers are one pill; no "Live seller" text repeating it.
      expect(find.byType(StageLiveStatus), findsOneWidget);
      expect(find.descendant(of: find.byType(StageLiveStatus), matching: find.text('LIVE')), findsOneWidget);
      expect(find.descendant(of: find.byType(StageLiveStatus), matching: find.text('24.8K')), findsOneWidget);
      expect(find.textContaining('Live seller', findRichText: true), findsNothing);
      expect(tester.getRect(find.byType(StageLiveStatus)).center.dy, closeTo(bar.center.dy, 4));
      expect(tester.takeException(), isNull);
      await _unmount(tester);
    });

    testWidgets('small card lower right, 360 stage centred, slim rail left, bar at the bottom', (tester) async {
      await _pump(tester);
      final card = tester.getRect(find.byType(StageMiniBuyCard));
      expect(card.right, greaterThan(390 - 16));
      expect(card.width, lessThan(390 * 0.4));
      expect(find.text('Kiko Runner'), findsOneWidget);
      expect(find.text('Buy'), findsOneWidget);
      expect(find.byTooltip('Add to cart'), findsOneWidget);
      // The centre turntable (the biggest) is centred on the screen.
      final tables = [for (final e in find.byType(StageTurntable).evaluate()) tester.getRect(find.byWidget(e.widget))]
        ..sort((a, b) => b.width.compareTo(a.width));
      final table = tables.first;
      expect(table.center.dx, closeTo(195, 2));
      // It stands on the chat area: the bar is right below, no empty band.
      final colors = tester.getRect(find.widgetWithText(StageRailButton, 'Colors'));
      expect(colors.bottom, lessThan(table.top));
      expect(find.widgetWithText(StageRailButton, 'Items'), findsOneWidget);
      expect(find.widgetWithText(StageRailButton, '3D'), findsNothing); // no model
      final bar = tester.getRect(find.byType(StageBottomBar));
      expect(bar.top, greaterThan(card.bottom));
      expect(bar.height, lessThan(44));
      expect(find.text('Ask Ova about this shop…'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _unmount(tester);
    });

    testWidgets('carousel: neighbours are small at the sides, swiping brings the next one to the centre', (tester) async {
      await _pump(
        tester,
        products: const [_sandal, _runner, _cap],
        shop: const Shop3D(id: 'u1', ownerId: 'u1', name: 'Kiko Sneakers', featuredProductId: 'p1'),
      );
      final tables = [for (final e in find.byType(StageTurntable).evaluate()) tester.getRect(find.byWidget(e.widget))]
        ..sort((a, b) => a.left.compareTo(b.left));
      expect(tables, hasLength(3));
      // Left and right are smaller than the centre one.
      expect(tables[0].width, lessThan(tables[1].width * 0.7));
      expect(tables[2].width, lessThan(tables[1].width * 0.7));
      expect(find.text('Kiko Runner'), findsOneWidget);
      // Swipe left: the next product moves to the centre and the card follows.
      await tester.drag(find.byType(StageCarousel), const Offset(-200, 0));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.text('Kiko Cap'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _unmount(tester);
    });

    testWidgets('side products are small 3D in one shared view, standing on their platforms', (tester) async {
      const left = ShopProduct(id: 'a', ownerId: 'u1', name: 'Left', price: 1, model3dUrl: 'https://x.invalid/a.glb');
      const mid = ShopProduct(id: 'b', ownerId: 'u1', name: 'Mid', price: 1, model3dUrl: 'https://x.invalid/b.glb');
      const right = ShopProduct(id: 'c', ownerId: 'u1', name: 'Right', price: 1, model3dUrl: 'https://x.invalid/c.glb');
      const noModel = ShopProduct(id: 'd', ownerId: 'u1', name: 'Photo only', price: 1);
      StageSideModels.debugWebView = false;
      addTearDown(() => StageSideModels.debugWebView = true);
      var index = 1;
      Widget carousel(List<ShopProduct> items) => MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 390,
                height: 360,
                child: StatefulBuilder(
                  builder: (context, set) => StageCarousel(
                    products: items,
                    index: index,
                    onIndex: (i) => set(() => index = i),
                    style: const StageStyle.onVideo(Colors.blue),
                    tableWidth: 220,
                    sideModels: true,
                    centre: (p) => Text('live ${p.name}'),
                    side: (p) => Text('photo ${p.name}'),
                  ),
                ),
              ),
            ),
          );
      await tester.pumpWidget(carousel(const [left, mid, right]));
      // The centre loads first; the side view follows a moment later.
      expect(find.byType(StageSideModels), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      final view = tester.widget<StageSideModels>(find.byType(StageSideModels));
      expect(view.left?.product.id, 'a');
      expect(view.right?.product.id, 'c');
      // Each small model stands over its own side platform.
      final tables = [for (final e in find.byType(StageTurntable).evaluate()) tester.getRect(find.byWidget(e.widget))]
        ..sort((a, b) => a.left.compareTo(b.left));
      final origin = tester.getTopLeft(find.byType(StageCarousel));
      expect(view.left!.rect.shift(origin).center.dx, closeTo(tables[0].center.dx, 1));
      expect(view.right!.rect.shift(origin).center.dx, closeTo(tables[2].center.dx, 1));
      expect(view.left!.rect.bottom + origin.dy, lessThan(tables[0].bottom));
      // Only the centre is live; the sides keep their photo until their model is on screen.
      expect(find.text('live Mid'), findsOneWidget);
      expect(find.text('photo Left'), findsOneWidget);
      view.onReady('https://x.invalid/a.glb');
      await tester.pump();
      expect(find.text('photo Left'), findsNothing);
      expect(find.text('photo Right'), findsOneWidget);
      // A product without a model stays a photo and gets no slot.
      index = 1;
      await tester.pumpWidget(carousel(const [noModel, mid, right]));
      await tester.pump(const Duration(seconds: 1));
      final view2 = tester.widget<StageSideModels>(find.byType(StageSideModels));
      expect(view2.left, isNull);
      expect(view2.right?.product.id, 'c');
      expect(find.text('photo Photo only'), findsOneWidget);
      expect(sideModelUrl(noModel), isNull);
      expect(sideModelUrl(mid), 'https://x.invalid/b.glb');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('tapping the small card opens the full details', (tester) async {
      await _pump(tester);
      await tester.tap(find.text('Kiko Runner'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(StageBuyCard), findsOneWidget);
      expect(find.text('Buy now'), findsOneWidget);
      expect(find.text('(12.5K reviews)'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _unmount(tester);
    });

    for (final size in const [Size(360, 640), Size(320, 568), Size(430, 932), Size(820, 1180)]) {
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
        expect(find.byType(StageDealPill), findsOneWidget);
        expect(find.text('25% off'), findsOneWidget);
        await _unmount(tester);
      });
    }

    testWidgets('a Daylight stage keeps light overlays when nobody is live', (tester) async {
      await _pump(
        tester,
        brightness: Brightness.light,
        shop: const Shop3D(id: 'u1', ownerId: 'u1', name: 'Kiko Sneakers', stage: StageConfig(backdrop: StageBackdrop.daylight)),
      );
      final style = tester.widget<StageTopBar>(find.byType(StageTopBar)).style;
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

    testWidgets('deal pill shows the offer and a mm:ss countdown', (tester) async {
      final deal = LiveDeal(title: 'Big deal', percentOff: 25, endsAt: DateTime.now().add(const Duration(minutes: 12, seconds: 30)));
      await tester.pumpWidget(_host(StageDealPill(deal: deal, onTap: () {})));
      expect(find.text('25% off'), findsOneWidget);
      expect(find.textContaining(RegExp(r'^12:[23]\d$')), findsOneWidget);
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
      expect(find.textContaining('Is size 42 left?', findRichText: true), findsOneWidget);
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
