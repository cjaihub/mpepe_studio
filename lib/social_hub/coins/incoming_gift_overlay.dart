import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../backend/coins/gift_catalog.dart';
import '../gifts/gift_show.dart';

/// Plays a gift the moment it lands for the signed-in person, anywhere in
/// the app, through Oneova's gift show (bigger gifts, bigger show; the
/// sender's note shows big). Several gifts in a row queue up and streaks of
/// the same gift merge into one counter. Tap to skip.
///
/// Listens to `users/{uid}/gift_inbox`, written by `sendUserGift`.
class IncomingGiftOverlay extends StatefulWidget {
  const IncomingGiftOverlay({super.key, required this.child});
  final Widget child;

  static _IncomingGiftOverlayState? _active;

  /// Replays a gift moment over the whole app (e.g. tapping a gift in chat).
  static void play(GiftShowEvent e) => _active?._show.add(e);

  @override
  State<IncomingGiftOverlay> createState() => _IncomingGiftOverlayState();
}

class _IncomingGiftOverlayState extends State<IncomingGiftOverlay> {
  StreamSubscription<User?>? _auth;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _inbox;
  final GiftShowController _show = GiftShowController(lanes: false, stageMinTier: 0);
  DateTime _since = DateTime.now();

  @override
  void initState() {
    super.initState();
    IncomingGiftOverlay._active = this;
    _auth = FirebaseAuth.instance.authStateChanges().listen(_listen);
  }

  void _listen(User? user) {
    _inbox?.cancel();
    _inbox = null;
    if (user == null || user.isAnonymous) return;
    // Only gifts that land from now on are played; older ones are in notifications.
    _since = DateTime.now().subtract(const Duration(seconds: 5));
    _inbox = FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .collection('gift_inbox')
        .orderBy('createdAt', descending: true)
        .limit(10)
        .snapshots()
        .listen((snap) {
      for (final c in snap.docChanges.reversed) {
        if (c.type != DocumentChangeType.added) continue;
        final d = c.doc.data();
        if (d == null) continue;
        final at = (d['createdAt'] as Timestamp?)?.toDate() ?? DateTime.now();
        if (at.isBefore(_since)) continue;
        _show.add(GiftShowEvent(
          senderId: (d['fromUid'] as String?) ?? '',
          senderName: (d['fromName'] as String?) ?? 'Someone',
          senderAvatar: (d['fromAvatar'] as String?) ?? '',
          gift: giftById(d['giftId'] as String?),
          qty: (d['qty'] as num?)?.toInt() ?? 1,
          message: (d['message'] as String?) ?? '',
          received: (d['received'] as num?)?.toInt() ?? 0,
        ));
      }
    }, onError: (_) {});
  }

  @override
  void dispose() {
    if (IncomingGiftOverlay._active == this) IncomingGiftOverlay._active = null;
    _auth?.cancel();
    _inbox?.cancel();
    _show.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
        textDirection: TextDirection.ltr,
        children: [
          widget.child,
          Positioned.fill(child: GiftShowLayer(controller: _show, tapToSkip: true)),
        ],
      );
}
