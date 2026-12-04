import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oneova/backend/coins/gift_catalog.dart';
import 'package:oneova/social_hub/gifts/chat_gift_bubble.dart';
import 'package:oneova/social_hub/gifts/gift_particles.dart';
import 'package:oneova/social_hub/gifts/gift_show.dart';
import 'package:oneova/social_hub/gifts/pending_chat_gifts.dart';

Widget _stage(GiftType gift, {required bool calm}) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(size: const Size(400, 800), disableAnimations: calm),
        child: Scaffold(
          body: GiftCinematic(
            item: GiftStageItem(GiftShowEvent(senderId: 'a', senderName: 'Amina', gift: gift), 1),
            animation: const AlwaysStoppedAnimation(0.5),
          ),
        ),
      ),
    );

void main() {
  final legend = giftCatalog.lastWhere((g) => g.tier >= 3);

  testWidgets('a legend gift plays its particles normally', (t) async {
    await t.pumpWidget(_stage(legend, calm: false));
    expect(find.byType(GiftParticleField), findsWidgets);
    expect(find.text('Amina'), findsOneWidget);
  });

  testWidgets('calm mode shows the gift and sender with no particles', (t) async {
    await t.pumpWidget(_stage(legend, calm: true));
    expect(find.byType(GiftParticleField), findsNothing);
    expect(find.text('Amina'), findsOneWidget);
  });

  test('chat gift cards use one fixed message id per gift', () {
    final ref = chatGiftRef(giftCatalog.first, 3, 'req_12345678');
    final parsed = parseChatGiftRef(ref)!;
    expect(parsed.qty, 3);
    expect(chatGiftMessageId(parsed.requestId), 'gift_req_12345678');
  });
}
