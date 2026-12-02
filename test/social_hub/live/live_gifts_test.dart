// Live gifting: the app's gift list matches the server's prices, gift feed
// parsing (guests, thanks), goals and battles. With --dart-define=SHOTS_DIR it
// also renders the gift tray, gift moments, goal / battle bars and the gift
// summary to PNGs for design review (fixture data only; the app reads
// Firestore).
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:oneova/backend/coins/gift_catalog.dart';
import 'package:oneova/backend/live_studio/contracts/studio_contracts.dart';
import 'package:oneova/backend/live_studio/fun/studio_fun.dart';
import 'package:oneova/backend/live_studio/session/studio_session_controller.dart';
import 'package:oneova/shared/theme/app_theme.dart';
import 'package:oneova/social_hub/live/hub/live_gift_summary.dart';
import 'package:oneova/social_hub/live/studio_v2/fun/gift_host_tools.dart';
import 'package:oneova/social_hub/live/studio_v2/fun/gifts_ui.dart';

const _dir = String.fromEnvironment('SHOTS_DIR');

Future<void> _fonts() async {
  final sdk = Platform.environment['FLUTTER_ROOT'] ?? '${Platform.environment['HOME']}/develop/flutter';
  final dir = '$sdk/bin/cache/artifacts/material_fonts';
  Future<ByteData> f(String n) async => ByteData.sublistView(await File('$dir/$n').readAsBytes());
  final icons = FontLoader('MaterialIcons')..addFont(f('MaterialIcons-Regular.otf'));
  await icons.load();
  for (final fam in ['Inter_regular', 'Inter_500', 'Inter_600', 'Inter_700', 'Inter_800', 'Inter_900', 'Roboto', 'Inter']) {
    final l = FontLoader(fam);
    for (final w in ['Regular', 'Medium', 'Bold', 'Black']) {
      l.addFont(f('Roboto-$w.ttf'));
    }
    await l.load();
  }
}

Future<void> _save(WidgetTester tester, GlobalKey key, String name) async {
  await tester.runAsync(() async {
    final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final img = await boundary.toImage(pixelRatio: 2.75);
    final png = await img.toByteData(format: ui.ImageByteFormat.png);
    await File('$_dir/$name.png').writeAsBytes(png!.buffer.asUint8List());
  });
}

void _phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 2.75;
  tester.view.padding = const FakeViewPadding(top: 66, bottom: 44);
  tester.view.viewPadding = const FakeViewPadding(top: 66, bottom: 44);
  addTearDown(tester.view.reset);
}

Future<void> _settle(WidgetTester tester, [int frames = 14]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Map<String, dynamic> _gift(String id, String giftId, {int qty = 1, String name = 'Amina', String? toName}) => {
      'id': id,
      'uid': 'u_$name',
      'name': name,
      'avatarUrl': '',
      'giftId': giftId,
      'qty': qty,
      'coins': 0,
      'atMs': 1,
      if (toName != null) ...{'toUid': 'g1', 'toName': toName},
    };

void main() {
  test('every gift in the app exists on the server at the same price', () {
    final src = File('functions/src/liveStudio/gift_logic.ts').readAsStringSync();
    final server = {
      for (final m in RegExp(r"(\w+): \{ label: '[^']+', coins: (\d+) \}").allMatches(src)) m.group(1)!: int.parse(m.group(2)!),
    };
    expect(server.length, giftCatalog.length);
    for (final g in giftCatalog) {
      expect(server[g.id], g.coins, reason: g.id);
    }
  });

  test('gift feed: unknown gifts are skipped, guests and thanks are read', () {
    final f = parseGiftFeed({
      'recent': [
        _gift('a', 'galaxy', qty: 2),
        _gift('b', 'not_a_gift'),
        _gift('c', 'rose', toName: 'Kofi'),
      ],
      'thanks': [
        {'id': 't1', 'uid': 'u_Amina', 'name': 'Amina', 'avatarUrl': '', 'atMs': 5},
      ],
    });
    expect(f.recent.map((g) => g.id), ['a', 'c']);
    expect(f.recent.first.coins, 10000);
    expect(f.recent.last.toName, 'Kofi');
    expect(f.thanks.single.name, 'Amina');
    expect(parseGiftFeed(null).recent, isEmpty);
  });

  test('goal and deal parsing', () {
    final g = StudioGiftGoal.fromJson({'title': 'Sing', 'target': 1000, 'progress': 640})!;
    expect(g.fraction, closeTo(0.64, 1e-9));
    expect(g.reached, isFalse);
    expect(StudioGiftGoal.fromJson({'title': 'x', 'target': 0}), isNull);
    final d = StudioGiftDeal.fromJson({'giftId': 'crown', 'percentOff': 10, 'validDays': 7})!;
    expect(d.gift.label, 'Crown');
    expect(StudioGiftDeal.fromJson({'giftId': 'crown'}), isNull);
  });

  test('battle: my side first', () {
    final b = StudioBattle.fromDoc('b1', {
      'a': {'uid': 'x', 'streamId': 's1', 'name': 'X', 'score': 10},
      'b': {'uid': 'y', 'streamId': 's2', 'name': 'Y', 'score': 30},
      'status': 'on',
      'endsAtMs': 99,
    });
    expect(b.sidesFor('s2').$1.name, 'Y');
    expect(b.sidesFor('s1').$1.name, 'X');
    expect(b.status, StudioBattleStatus.on);
  });

  test('gift tiers drive the size of the moment', () {
    expect(giftById('rose').tier, 0);
    expect(giftById('fire').tier, 1);
    expect(giftById('rocket').tier, 2);
    expect(giftById('galaxy').tier, 3);
  });

  group('render shots', skip: _dir.isEmpty ? 'set SHOTS_DIR to render' : null, () {
    setUpAll(() async {
      GoogleFonts.config.allowRuntimeFetching = false;
      await _fonts();
    });

    final members = [
      StageMember.fromJson({'uid': 'host', 'displayName': 'Zawadi', 'role': 'host', 'joinedAtMs': 1}),
      StageMember.fromJson({'uid': 'g1', 'displayName': 'Kofi', 'role': 'guest', 'joinedAtMs': 2}),
      StageMember.fromJson({'uid': 'g2', 'displayName': 'Lina', 'role': 'coHost', 'joinedAtMs': 3}),
    ];
    final top = <StudioGifter>[
      (uid: 'a', name: 'Amina', avatarUrl: '', coins: 5200),
      (uid: 'b', name: 'Brian', avatarUrl: '', coins: 1300),
      (uid: 'c', name: 'Chen', avatarUrl: '', coins: 640),
      (uid: 'd', name: 'Dee', avatarUrl: '', coins: 120),
    ];
    final StudioGiftExtras extras = (
      goal: const StudioGiftGoal(title: 'I’ll sing your request', target: 1000, progress: 640),
      deal: StudioGiftDeal(gift: giftById('crown'), percentOff: 10, validDays: 7),
      battleId: 'b1',
      hostId: 'host',
      isShop: true,
    );
    final now = DateTime.now().millisecondsSinceEpoch;
    final battle = StudioBattle.fromDoc('b1', {
      'a': {'uid': 'host', 'streamId': 's1', 'name': 'Zawadi', 'score': 2400},
      'b': {'uid': 'o', 'streamId': 's2', 'name': 'Tunde', 'score': 1700},
      'status': 'on',
      'endsAtMs': now + 154000,
    });

    List<Override> base(Stream<StudioGiftFeed> feed) => [
          studioMyUidProvider.overrideWithValue('me'),
          studioMyCoinsProvider.overrideWith((ref) => Stream.value(2480)),
          studioMembersProvider('s1').overrideWith((ref) => Stream.value(members)),
          studioGiftExtrasProvider('s1').overrideWith((ref) => Stream.value(extras)),
          studioBattleProvider('s1').overrideWith((ref) => Stream.value(battle)),
          studioTopGiftersProvider('s1').overrideWith((ref) => Stream.value(top)),
          studioGiftTotalsProvider('s1').overrideWith((ref) => Stream.value((coins: 7260, count: 83))),
          studioGiftDocProvider('s1').overrideWith((ref) => feed),
          liveStreamDocProvider('s1').overrideWith((ref) => Stream.value({
                'title': 'Friday night requests',
                'giftGoal': {'title': 'I’ll sing your request', 'target': 1000, 'progress': 1180, 'reachedAtMs': 5},
              })),
        ];

    Widget stage(List<Override> o, Widget child) => ProviderScope(
          overrides: o,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.darkTheme,
            home: Scaffold(
              backgroundColor: const Color(0xFF1B2433),
              body: Stack(fit: StackFit.expand, children: [
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(colors: [Color(0xFF2A3550), Color(0xFF101522)], begin: Alignment.topCenter, end: Alignment.bottomCenter),
                  ),
                ),
                child,
              ]),
            ),
          ),
        );

    testWidgets('gift tray', (tester) async {
      _phone(tester);
      final key = GlobalKey();
      await tester.pumpWidget(RepaintBoundary(
        key: key,
        child: stage(base(Stream.value(const StudioGiftFeed())), Builder(builder: (c) {
          WidgetsBinding.instance.addPostFrameCallback((_) => showGiftSheet(c, 's1'));
          return const SizedBox.expand();
        })),
      ));
      await _settle(tester);
      await _save(tester, key, 'gift_1_tray');
      tester.takeException();
    });

    testWidgets('bars and moments', (tester) async {
      _phone(tester);
      final ctrl = StreamController<StudioGiftFeed>();
      addTearDown(ctrl.close);
      final key = GlobalKey();
      await tester.pumpWidget(RepaintBoundary(
        key: key,
        child: stage(
          base(ctrl.stream),
          SafeArea(
            child: Stack(children: [
              Positioned.fill(child: StudioGiftOverlay(streamId: 's1', phone: true)),
              Positioned(
                top: 56,
                left: 0,
                right: 56,
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const StudioBattleBar(streamId: 's1'),
                  const Padding(padding: EdgeInsets.only(left: 12, top: 6), child: StudioGiftGoalBar(streamId: 's1')),
                ]),
              ),
            ]),
          ),
        ),
      ));
      ctrl.add(const StudioGiftFeed());
      await _settle(tester, 4);
      ctrl.add(parseGiftFeed({
        'recent': [_gift('r2', 'rocket', name: 'Brian'), _gift('r1', 'rose', qty: 10, toName: 'Kofi')],
      }));
      await _settle(tester, 8);
      await _save(tester, key, 'gift_2_float_up_battle_goal');
      await _settle(tester, 30);
      ctrl.add(parseGiftFeed({
        'recent': [_gift('r3', 'galaxy', name: 'Amina'), _gift('r2', 'rocket', name: 'Brian'), _gift('r1', 'rose', qty: 10, toName: 'Kofi')],
        'thanks': [
          {'id': 't1', 'uid': 'u_Brian', 'name': 'Brian', 'avatarUrl': '', 'atMs': 9},
        ],
      }));
      await _settle(tester, 12);
      await _save(tester, key, 'gift_3_legendary_thanks');
      await _settle(tester, 60);
      tester.takeException();
    });

    testWidgets('host tools', (tester) async {
      _phone(tester);
      final key = GlobalKey();
      final noBattle = [
        ...base(Stream.value(const StudioGiftFeed())).where((o) => true),
      ];
      await tester.pumpWidget(RepaintBoundary(
        key: key,
        child: ProviderScope(
          overrides: [
            ...noBattle,
            studioBattleOpponentsProvider('s1').overrideWith((ref) => Stream.value([
                  (streamId: 's2', name: 'Tunde', avatarUrl: '', viewers: 312),
                  (streamId: 's3', name: 'Maya', avatarUrl: '', viewers: 88),
                ])),
          ],
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.darkTheme,
            home: Scaffold(
              backgroundColor: const Color(0xFF111115),
              body: SafeArea(
                child: ListView(padding: const EdgeInsets.all(16), children: const [
                  StudioTopGifters(streamId: 's1', canThank: true),
                  SizedBox(height: 16),
                  StudioGiftGoalEditor(streamId: 's1'),
                  SizedBox(height: 16),
                  StudioGiftDealEditor(streamId: 's1'),
                ]),
              ),
            ),
          ),
        ),
      ));
      await _settle(tester);
      await _save(tester, key, 'gift_4_host_tools');
      tester.takeException();
    });

    testWidgets('gift summary', (tester) async {
      _phone(tester);
      final key = GlobalKey();
      await tester.pumpWidget(RepaintBoundary(
        key: key,
        child: ProviderScope(
          overrides: base(Stream.value(const StudioGiftFeed())),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.lightTheme,
            home: const LiveGiftSummaryScreen(streamId: 's1'),
          ),
        ),
      ));
      await _settle(tester);
      await _save(tester, key, 'gift_5_summary');
      tester.takeException();
    });
  });
}
