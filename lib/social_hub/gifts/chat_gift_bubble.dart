// Oneova gifts — a gift inside a chat.
//
// The chat message carries only a reference (`mediaType: 'gift'`,
// `mediaUrl: 'oneova-gift:<giftId>:<qty>:<requestId>'`). The coins move in
// sendUserGift; the bubble confirms the gift against the reader's own wallet
// ledger (`wallets/{me}/ledger/ugift_{senderUid}_r{requestId}`, server-written),
// so a hand-made "gift" message never shows as paid.

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../backend/coins/gift_catalog.dart';
import '../../shared/theme/app_theme.dart';
import '../coins/incoming_gift_overlay.dart';
import 'gift_look.dart';
import 'gift_orb.dart';
import 'gift_show.dart';

const _scheme = 'oneova-gift';

/// The chat message's `mediaUrl` for a gift.
String chatGiftRef(GiftType gift, int qty, String requestId) => '$_scheme:${gift.id}:$qty:$requestId';

/// Parsed chat gift, or null if [ref] isn't one.
({GiftType gift, int qty, String requestId})? parseChatGiftRef(String? ref) {
  if (ref == null || !ref.startsWith('$_scheme:')) return null;
  final p = ref.split(':');
  if (p.length != 4 || !giftCatalog.any((g) => g.id == p[1])) return null;
  final qty = int.tryParse(p[2]) ?? 1;
  if (!RegExp(r'^[A-Za-z0-9_-]{8,80}$').hasMatch(p[3])) return null;
  return (gift: giftById(p[1]), qty: qty.clamp(1, 99), requestId: p[3]);
}

class ChatGiftBubble extends StatefulWidget {
  const ChatGiftBubble({
    super.key,
    required this.ref,
    required this.isMe,
    required this.myUid,
    required this.senderUid,
    required this.senderName,
    this.senderAvatar = '',
  });

  final String ref;
  final bool isMe;
  final String myUid;
  final String senderUid;
  final String senderName;
  final String senderAvatar;

  @override
  State<ChatGiftBubble> createState() => _ChatGiftBubbleState();
}

/// Ledger lookups already done in this session (message ref → coins or null).
final Map<String, int?> _confirmed = {};

class _ChatGiftBubbleState extends State<ChatGiftBubble> {
  late final parsed = parseChatGiftRef(widget.ref);
  int? _coins;
  bool _checked = false;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    final p = parsed;
    if (p == null || widget.myUid.isEmpty || widget.senderUid.isEmpty) {
      setState(() => _checked = true);
      return;
    }
    if (_confirmed.containsKey(widget.ref)) {
      setState(() {
        _coins = _confirmed[widget.ref];
        _checked = true;
      });
      return;
    }
    try {
      final doc = await FirebaseFirestore.instance
          .doc('wallets/${widget.myUid}/ledger/ugift_${widget.senderUid}_r${p.requestId}')
          .get();
      final ok = doc.exists && doc.get('giftId') == p.gift.id;
      final amount = ok ? ((doc.get('amount') as num?)?.toInt().abs() ?? 0) : null;
      _confirmed[widget.ref] = amount;
      if (mounted) {
        setState(() {
          _coins = amount;
          _checked = true;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _checked = true);
    }
  }

  void _replay() {
    final p = parsed;
    if (p == null || _coins == null) return;
    HapticFeedback.mediumImpact();
    IncomingGiftOverlay.play(GiftShowEvent(
      senderId: widget.senderUid,
      senderName: widget.isMe ? 'You' : widget.senderName,
      senderAvatar: widget.senderAvatar,
      gift: p.gift,
      qty: p.qty,
      received: widget.isMe ? null : _coins,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final p = parsed;
    if (p == null) {
      return const Text('Gift', style: TextStyle(color: AppColors.textSecondary));
    }
    final look = giftLook(p.gift);
    final confirmed = _coins != null;
    final line = !_checked
        ? 'Checking…'
        : !confirmed
            ? 'Not confirmed'
            : widget.isMe
                ? 'You sent ${formatCoins(_coins!)} coins'
                : '+${formatCoins(_coins!)} coins for you';
    return GestureDetector(
      onTap: _replay,
      child: Container(
        width: 212,
        padding: const EdgeInsets.fromLTRB(10, 10, 12, 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [look.deep, GiftTones.sheetBottom, look.mid.withValues(alpha: 0.55)],
          ),
          border: Border.all(color: look.light.withValues(alpha: 0.35)),
          boxShadow: [BoxShadow(color: look.mid.withValues(alpha: 0.3), blurRadius: 14, offset: const Offset(0, 4))],
        ),
        child: Row(children: [
          GiftOrb(gift: p.gift, size: 50, animate: confirmed),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(widget.isMe ? 'GIFT SENT' : 'GIFT FOR YOU',
                  style: TextStyle(fontSize: 9.5, letterSpacing: 1.2, fontWeight: FontWeight.w900, color: look.light)),
              const SizedBox(height: 2),
              Row(children: [
                Flexible(
                  child: Text(p.gift.label,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: AppColors.brandWhite)),
                ),
                if (p.qty > 1) ...[
                  const SizedBox(width: 6),
                  Text('×${p.qty}', style: const TextStyle(fontSize: 15, fontStyle: FontStyle.italic, fontWeight: FontWeight.w900, color: AppColors.brandWhite)),
                ],
              ]),
              const SizedBox(height: 4),
              Row(children: [
                if (confirmed) ...[
                  const OneovaCoin(size: 12),
                  const SizedBox(width: 4),
                ] else if (_checked) ...[
                  const Icon(Icons.info_outline_rounded, size: 12, color: AppColors.textSecondary),
                  const SizedBox(width: 4),
                ],
                Flexible(
                  child: Text(line,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: confirmed ? AppColors.brandWhite : AppColors.textSecondary)),
                ),
              ]),
              if (confirmed)
                const Padding(
                  padding: EdgeInsets.only(top: 2),
                  child: Text('Tap to play', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: AppColors.textSecondary)),
                ),
            ]),
          ),
        ]),
      ),
    );
  }
}
