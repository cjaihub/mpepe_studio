// Oneova gifts — chat gift cards that still need posting.
//
// A chat gift is paid first (sendUserGift moves the coins), then its card is
// posted as a chat message. If posting fails (weak network, app closed), the
// coins are already gone, so the card is kept on the phone and posted again:
// right away a few times, then whenever that chat is opened.
//
// The message id is fixed per gift (`gift_<requestId>`), and a card that is
// already in the chat is never posted twice.

import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../backend/messaging_repository.dart';

const _prefsKey = 'oneova_pending_chat_gifts_v1';

typedef PendingChatGift = ({String chatId, String senderId, String recipientId, String ref, String requestId});

String chatGiftMessageId(String requestId) => 'gift_$requestId';

class PendingChatGifts {
  PendingChatGifts._();

  static Future<List<PendingChatGift>> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_prefsKey) ?? const [];
    final out = <PendingChatGift>[];
    for (final s in raw) {
      try {
        final m = jsonDecode(s) as Map<String, dynamic>;
        out.add((
          chatId: m['chatId'] as String,
          senderId: m['senderId'] as String,
          recipientId: m['recipientId'] as String,
          ref: m['ref'] as String,
          requestId: m['requestId'] as String,
        ));
      } catch (_) {}
    }
    return out;
  }

  static Future<void> _save(List<PendingChatGift> items) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_prefsKey, [
      for (final g in items)
        jsonEncode({
          'chatId': g.chatId,
          'senderId': g.senderId,
          'recipientId': g.recipientId,
          'ref': g.ref,
          'requestId': g.requestId,
        }),
    ]);
  }

  static Future<void> _remember(PendingChatGift g) async {
    final items = await _load();
    if (items.any((x) => x.requestId == g.requestId)) return;
    await _save([...items, g]);
  }

  static Future<void> _forget(String requestId) async {
    final items = await _load();
    await _save([for (final x in items) if (x.requestId != requestId) x]);
  }

  /// Posts one card if it isn't in the chat yet. True when it is there.
  static Future<bool> _post(MessagingRepository repo, PendingChatGift g) async {
    final id = chatGiftMessageId(g.requestId);
    final existing = await FirebaseFirestore.instance
        .collection('chats')
        .doc(g.chatId)
        .collection('messages')
        .doc(id)
        .get();
    if (existing.exists) return true;
    await repo.sendMessage(
      g.chatId,
      g.senderId,
      '',
      messageId: id,
      recipientId: g.recipientId,
      mediaUrl: g.ref,
      mediaType: 'gift',
    );
    return true;
  }

  /// Posts a paid gift's card, trying a few times. If it still can't be
  /// posted, keeps it to post later and returns false.
  static Future<bool> post(MessagingRepository repo, PendingChatGift g) async {
    await _remember(g);
    for (var attempt = 0; attempt < 3; attempt++) {
      if (attempt > 0) await Future<void>.delayed(Duration(milliseconds: 800 * attempt * attempt));
      try {
        if (await _post(repo, g)) {
          await _forget(g.requestId);
          return true;
        }
      } catch (_) {}
    }
    return false;
  }

  /// Posts any kept cards for [chatId] sent by [senderId]. Returns how many
  /// went through.
  static Future<int> flush(MessagingRepository repo, String chatId, String senderId) async {
    final items = (await _load()).where((g) => g.chatId == chatId && g.senderId == senderId).toList();
    var done = 0;
    for (final g in items) {
      try {
        if (await _post(repo, g)) {
          await _forget(g.requestId);
          done++;
        }
      } catch (_) {}
    }
    return done;
  }
}
