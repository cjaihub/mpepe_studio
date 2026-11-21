import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:oneova/shared/theme/app_theme.dart';
import 'package:oneova/shops3d/models/shop_models.dart';
import 'package:oneova/shops3d/viewer/condition_card.dart';
import 'package:oneova/shops3d/viewer/product_parts_viewer.dart';
import 'viewer_fixture.dart';
import 'package:oneova/shops3d/viewer/viewer_logic.dart';
import 'package:oneova/shops3d/widgets/stage_style.dart';

/// Web views can't run in widget tests, so the platform is set to Linux: the
/// viewer then draws its posters and photo fallbacks, and every control around
/// them (parts, modes, badges, Condition card) is exercised for real.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  final linux = TargetPlatformVariant.only(TargetPlatform.linux);

  Widget host(Widget Function(StageStyle) child) => MaterialApp(
    theme: AppTheme.lightTheme,
    // Still mode: the photo fallback's gentle float would never settle.
    builder: (c, w) => MediaQuery(data: MediaQuery.of(c).copyWith(disableAnimations: true), child: w!),
    home: Builder(builder: (context) => Scaffold(body: child(StageStyle.of(context, const StageConfig())))),
  );

  testWidgets('parts switcher, modes and badges for a multi-part scan', (tester) async {
    final p = ViewerFixtures.multiPart();
    await tester.pumpWidget(
      host(
        (s) => SizedBox(
          height: 600,
          child: ProductPartsViewer(product: p, style: s),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Outside'), findsOneWidget);
    expect(find.text('Inside'), findsOneWidget);
    expect(find.text('Close-up'), findsOneWidget);
    expect(find.text('Scanned by seller'), findsOneWidget);
    expect(find.text('7% not filmed'), findsOneWidget);
    expect(find.text('Inspect'), findsOneWidget);
    expect(find.text('3D / AR'), findsOneWidget);

    // Inside has only a splat: no mode toggle, no not-filmed badge.
    await tester.tap(find.text('Inside'));
    await tester.pumpAndSettle();
    expect(find.text('3D / AR'), findsNothing);
    expect(find.text('7% not filmed'), findsNothing);
    expect(find.text('Loading real view'), findsNothing, reason: 'no web view on this platform');

    // Exterior in Inspect tells buyers where the marks are.
    await tester.tap(find.text('Outside'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Inspect'));
    await tester.pumpAndSettle();
    expect(find.text('Marks show in 3D view'), findsOneWidget);
  }, variant: linux);

  testWidgets('older listing shows no switcher or mode toggle', (tester) async {
    final p = ViewerFixtures.legacy();
    await tester.pumpWidget(
      host(
        (s) => SizedBox(
          height: 600,
          child: ProductPartsViewer(product: p, style: s),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Outside'), findsNothing);
    expect(find.text('Inspect'), findsNothing);
    expect(find.text('3D / AR'), findsNothing);
    expect(ConditionCard.showsFor(p), isFalse);
  }, variant: linux);

  testWidgets('Condition card lists confirmed marks and flies to pinned ones', (tester) async {
    final p = ViewerFixtures.multiPart();
    final flown = <DefectPin>[];
    await tester.pumpWidget(
      host(
        (s) => Padding(
          padding: const EdgeInsets.all(12),
          child: ConditionCard(product: p, style: s, onShowPin: flown.add),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Good'), findsOneWidget);
    expect(find.text('3 marks shown'), findsOneWidget);
    expect(find.text('Scratch on the visor'), findsNothing, reason: 'collapsed');

    await tester.tap(find.text('Condition'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Light marks from normal use'), findsOneWidget);
    expect(find.text('Scratch on the visor'), findsOneWidget);
    expect(find.text('Worn edge on the backpack'), findsOneWidget);
    expect(find.text('Not confirmed yet'), findsNothing);

    await tester.tap(find.text('Scratch on the visor'));
    await tester.pump();
    expect(flown.single.number, 1);

    // A mark with no spot on the model opens its photo instead.
    await tester.tap(find.text('Small stain on the box'));
    await tester.pumpAndSettle();
    expect(flown, hasLength(1));
    expect(find.text('Box only, the item is clean.'), findsNWidgets(2));
    expect(find.text('Added by the seller · real photo'), findsOneWidget);
  }, variant: linux);

  testWidgets('controller switches to the pin part in 3D', (tester) async {
    final p = ViewerFixtures.multiPart();
    final control = PartsViewerController();
    addTearDown(control.dispose);
    await tester.pumpWidget(
      host(
        (s) => SizedBox(
          height: 600,
          child: ProductPartsViewer(product: p, style: s, controller: control),
        ),
      ),
    );
    await tester.tap(find.text('Inside'));
    await tester.pumpAndSettle();
    expect(find.text('3D / AR'), findsNothing);

    control.flyTo(numberedPins(p).first);
    await tester.pumpAndSettle();
    expect(find.text('3D / AR'), findsOneWidget, reason: 'back on Outside with both modes');
  }, variant: linux);
}
