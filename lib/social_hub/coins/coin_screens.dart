import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:in_app_purchase/in_app_purchase.dart';

import '../../auth/age/coin_age_check.dart';
import '../../backend/coins/coin_store_service.dart';
import '../../shared/theme/app_theme.dart';
import '../gifts/gift_picker.dart';

/// Small "Lv 7" pill next to a name, from `gifter_stats/{uid}`. Hidden at level 0.
class GifterLevelBadge extends ConsumerWidget {
  const GifterLevelBadge({super.key, required this.uid});
  final String uid;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final coins = ref.watch(gifterCoinsProvider(uid)).value ?? 0;
    final level = gifterLevelFor(coins);
    if (level == 0) return const SizedBox.shrink();
    final top = level >= 10;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        gradient: LinearGradient(colors: top ? const [AppColors.brandPink, AppColors.brandBlue] : const [AppColors.brandBlue, AppColors.brandBlue]),
        borderRadius: BorderRadius.circular(AppRadius.full),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.card_giftcard_rounded, size: 10, color: Colors.white),
          const SizedBox(width: 3),
          Text('Lv $level', style: const TextStyle(fontSize: 9.5, fontWeight: FontWeight.w900, color: Colors.white, letterSpacing: 0.4)),
        ],
      ),
    );
  }
}

/// Buy coins with Google Play. Opens as a bottom sheet.
class CoinStoreSheet extends ConsumerStatefulWidget {
  const CoinStoreSheet({super.key});

  static Future<void> show(BuildContext context) {
    HapticFeedback.lightImpact();
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const CoinStoreSheet(),
    );
  }

  @override
  ConsumerState<CoinStoreSheet> createState() => _CoinStoreSheetState();
}

class _CoinStoreSheetState extends ConsumerState<CoinStoreSheet> {
  late final Future<List<ProductDetails>> _packs = ref.read(coinStoreServiceProvider).loadPacks();
  StreamSubscription<String>? _events;
  String? _buying;

  @override
  void initState() {
    super.initState();
    _events = ref.read(coinStoreServiceProvider).events.listen((m) {
      if (!mounted) return;
      setState(() => _buying = null);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m), behavior: SnackBarBehavior.floating));
    });
  }

  @override
  void dispose() {
    _events?.cancel();
    super.dispose();
  }

  Future<void> _buy(ProductDetails p) async {
    HapticFeedback.selectionClick();
    // 18+ only: ask for the birthday before Google Play takes any money.
    if (!await ensureCanBuyCoins(context) || !mounted) return;
    setState(() => _buying = p.id);
    try {
      await ref.read(coinStoreServiceProvider).buy(p);
    } catch (e) {
      if (mounted) {
        setState(() => _buying = null);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e is StateError ? e.message : 'Could not start the purchase.')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final balance = ref.watch(coinBalanceProvider).value;
    return Container(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(AppRadius.xl)),
        border: Border.all(color: context.border),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 8),
            Center(child: Container(width: 36, height: 4, decoration: BoxDecoration(color: context.border, borderRadius: BorderRadius.circular(2)))),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Row(
                children: [
                  Text('Get coins', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: context.textPrimary)),
                  const Spacer(),
                  const Icon(Icons.toll_rounded, size: 16, color: AppColors.brandPink),
                  const SizedBox(width: 4),
                  Text(balance == null ? '…' : '$balance',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: context.textPrimary)),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Text('Send gifts in lives and to people you love. Paid securely with Google Play.',
                  style: TextStyle(fontSize: 12, color: context.textSecondary)),
            ),
            Flexible(
              child: FutureBuilder<List<ProductDetails>>(
                future: _packs,
                builder: (context, snap) {
                  if (snap.hasError) {
                    final e = snap.error;
                    return Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(e is StateError ? e.message : 'Coin packs are not available right now.',
                          textAlign: TextAlign.center, style: TextStyle(fontSize: 12.5, color: context.textSecondary)),
                    );
                  }
                  if (!snap.hasData) {
                    return const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator(color: AppColors.brandBlue)));
                  }
                  final packs = snap.data!;
                  return GridView.builder(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      mainAxisSpacing: 8,
                      crossAxisSpacing: 8,
                      mainAxisExtent: 96,
                    ),
                    itemCount: packs.length,
                    itemBuilder: (context, i) {
                      final p = packs[i];
                      final busy = _buying == p.id;
                      return InkWell(
                        borderRadius: BorderRadius.circular(AppRadius.md),
                        onTap: _buying == null ? () => _buy(p) : null,
                        child: Container(
                          decoration: AppDecorations.card(context),
                          padding: const EdgeInsets.all(8),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Icon(Icons.toll_rounded, color: AppColors.brandPink, size: 22),
                              const SizedBox(height: 4),
                              Text('${coinPackCoins[p.id] ?? ''}',
                                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: context.textPrimary)),
                              const SizedBox(height: 2),
                              busy
                                  ? const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.brandBlue))
                                  : Text(p.price, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppColors.brandBlue)),
                            ],
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Send a gift to someone from their profile, a chat, a reel or a comment.
/// Uses Oneova's shared gift picker; returns what was sent, or null.
class UserGiftSheet extends ConsumerWidget {
  const UserGiftSheet({super.key, required this.toUid, required this.toName, this.toAvatar = ''});
  final String toUid;
  final String toName;
  final String toAvatar;

  static Future<GiftPickResult?> show(BuildContext context, {required String toUid, required String toName, String toAvatar = ''}) async {
    HapticFeedback.lightImpact();
    final sent = await showModalBottomSheet<GiftPickResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => UserGiftSheet(toUid: toUid, toName: toName, toAvatar: toAvatar),
    );
    if (sent != null && context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text('You sent $toName ${sent.qty > 1 ? '${sent.qty} × ' : 'a '}${sent.gift.label}'),
        behavior: SnackBarBehavior.floating,
        backgroundColor: AppColors.brandBlue,
      ));
    }
    return sent;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => GiftPicker(
        balance: ref.watch(coinBalanceProvider).value ?? 0,
        toName: toName,
        toAvatar: toAvatar,
        allowMessage: true,
        onTopUp: () => CoinStoreSheet.show(context),
        onSend: (gift, qty, requestId, message) => ref
            .read(coinStoreServiceProvider)
            .sendGift(toUid: toUid, giftId: gift.id, qty: qty, message: message, requestId: requestId),
      );
}
