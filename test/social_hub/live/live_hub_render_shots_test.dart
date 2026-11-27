// Renders the Live page to PNGs at 1080×2400 for design review.
// Run: flutter test test/social_hub/live/live_hub_render_shots_test.dart --dart-define=SHOTS_DIR=/abs/dir
// Not a regression test: it is skipped unless SHOTS_DIR is set. Data below is
// a test fixture only (the app reads Firestore).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:oneova/auth/auth_repository.dart';
import 'package:oneova/backend/live/models/live_models.dart';
import 'package:oneova/backend/live/services/live_service.dart';
import 'package:oneova/backend/notifications/services/follower_alert_service.dart';
import 'package:oneova/shared/theme/app_theme.dart';
import 'package:oneova/shops3d/data/shop3d_repository.dart';
import 'package:oneova/shops3d/models/shop_models.dart';
import 'package:oneova/social_hub/live/hub/live_hub_screen.dart';
import 'package:oneova/social_hub/live/hub/live_ranking.dart';
import 'package:oneova/social_hub/live/hub/live_schedule_repository.dart';
import 'package:oneova/social_hub/live/setup/live_setup_config.dart';
import 'package:oneova/social_hub/live/setup/live_setup_memory.dart';

const _dir = String.fromEnvironment('SHOTS_DIR');

Future<void> _fonts() async {
  final sdk = Platform.environment['FLUTTER_ROOT'] ?? '${Platform.environment['HOME']}/develop/flutter';
  final dir = '$sdk/bin/cache/artifacts/material_fonts';
  Future<ByteData> f(String n) async => ByteData.sublistView(await File('$dir/$n').readAsBytes());
  final icons = FontLoader('MaterialIcons')..addFont(f('MaterialIcons-Regular.otf'));
  await icons.load();
  for (final fam in ['Inter_regular', 'Inter_500', 'Inter_600', 'Inter_700', 'Inter_800', 'Inter_900', 'Roboto']) {
    final l = FontLoader(fam);
    for (final w in ['Regular', 'Medium', 'Bold', 'Black']) {
      l.addFont(f('Roboto-$w.ttf'));
    }
    await l.load();
  }
}

Future<void> _shot(WidgetTester tester, String name, Widget child) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 2.75;
  tester.view.padding = const FakeViewPadding(top: 66, bottom: 44);
  tester.view.viewPadding = const FakeViewPadding(top: 66, bottom: 44);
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
  final now = DateTime.now();
  LiveStream live(String id, String host, String name, String title, int viewers, String cat) => LiveStream.fromJson({
    'id': id,
    'hostId': host,
    'hostDisplayName': name,
    'title': title,
    'category': cat,
    'status': 'live',
    'viewerCount': viewers,
    'totalLikes': viewers * 3,
    'totalComments': viewers,
    'createdAt': Timestamp.fromDate(now.subtract(const Duration(minutes: 18))),
  });
  LiveStream ended(String id, String host, String name, int hoursAgo) => LiveStream.fromJson({
    'id': id,
    'hostId': host,
    'hostDisplayName': name,
    'title': 'x',
    'status': 'ended',
    'createdAt': Timestamp.fromDate(now.subtract(Duration(hours: hoursAgo + 1))),
    'endedAt': Timestamp.fromDate(now.subtract(Duration(hours: hoursAgo))),
  });
  LiveSchedule sched(
    String id,
    String host,
    String name,
    String title,
    Duration inT,
    LiveSetupMode mode, {
    int rem = 0,
    bool yt = false,
  }) => LiveSchedule.fromDoc(id, {
    'hostId': host,
    'hostName': name,
    'title': title,
    'mode': mode.wire,
    'status': 'upcoming',
    'startAt': Timestamp.fromDate(now.add(inT)),
    'reminderCount': rem,
    if (yt)
      'platforms': {
        'youtube': {'status': 'scheduled', 'watchUrl': 'https://www.youtube.com/watch?v=x'},
      },
  });

  Widget app({
    required List<LiveStream> lives,
    required bool dark,
    LiveSetupConfig? last,
    List<LiveSchedule> mine = const [],
  }) => ProviderScope(
    overrides: [
      authStateProvider.overrideWith((ref) => Stream.value(null)),
      activeLiveStreamsProvider.overrideWith((ref) => Stream.value(lives)),
      followedCreatorAlertsProvider.overrideWith((ref) => Stream.value(const [])),
      liveTasteProvider.overrideWith((ref) async => const {}),
      lastLiveSetupProvider.overrideWith((ref) async => last),
      myShopProvider.overrideWith((ref) => Stream.value(const Shop3D(id: 'me', ownerId: 'me', name: 'My shop'))),
      myUpcomingLivesProvider.overrideWith((ref) => Stream.value(mine)),
      upcomingLivesProvider.overrideWith(
        (ref) => Stream.value([
          sched(
            'a',
            'h1',
            'Amina Kicks',
            'Friday sneaker drop: 20 pairs, 3D try-on',
            const Duration(minutes: 12),
            LiveSetupMode.shop,
            rem: 214,
            yt: true,
          ),
          sched(
            'b',
            'h2',
            'Brian Otieno',
            'Late-night FIFA ranked grind',
            const Duration(hours: 3, minutes: 40),
            LiveSetupMode.game,
            rem: 58,
          ),
          sched(
            'c',
            'h3',
            'Mercy Achieng',
            'Ask me anything: starting a bakery',
            const Duration(days: 1, hours: 2),
            LiveSetupMode.studio,
            rem: 9,
          ),
        ]),
      ),
      recentlyEndedLivesProvider.overrideWith(
        (ref) => Stream.value([
          ended('e1', 'r1', 'Wanjiku', 1),
          ended('e2', 'r2', 'Kevin M.', 3),
          ended('e3', 'r3', 'Studio 254', 7),
          ended('e4', 'r4', 'Zawadi', 20),
        ]),
      ),
      liveReminderProvider.overrideWith((ref, id) => Stream.value(id == 'b')),
    ],
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: dark ? Brightness.dark : Brightness.light,
        fontFamily: 'Roboto',
        scaffoldBackgroundColor: dark ? AppColors.darkBackground : AppColors.lightBackground,
      ),
      home: const LiveHubScreen(),
    ),
  );

  testWidgets('render live hub shots', (tester) async {
    if (_dir.isEmpty) return;
    GoogleFonts.config.allowRuntimeFetching = false;
    await tester.runAsync(_fonts);
    const last = LiveSetupConfig(mode: LiveSetupMode.shop, title: 'Weekend restock', audience: LiveAudience.public);
    await _shot(tester, '1_nobody_live_dark', app(lives: const [], dark: true, last: last));
    await _shot(tester, '2_nobody_live_light', app(lives: const [], dark: false));
    await _shot(
      tester,
      '3_lives_on_air_dark',
      app(
        dark: true,
        last: last,
        lives: [
          live('l1', 'x1', 'DJ Kaytee', 'Sunday chill mix from Kilimani', 840, 'Music'),
          live('l2', 'x2', 'Tech Nduta', 'Unboxing the new phone', 132, 'Tech'),
          live('l3', 'x3', 'Chef Otis', 'Pilau in 30 minutes', 47, 'Lifestyle'),
        ],
        mine: [
          sched(
            'm',
            'me',
            'Me',
            'Weekend restock: new hoodies',
            const Duration(hours: 5),
            LiveSetupMode.shop,
            rem: 31,
            yt: true,
          ),
        ],
      ),
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  }, skip: _dir.isEmpty);
}
