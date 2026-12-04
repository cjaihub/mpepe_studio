import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../pay/security/device_key.dart';
import '../../pay/security/payment_device_service.dart';

/// One Oneova card as the server keeps it (`pay_cards/{id}`). Never a card
/// number or security code: those only show for a few seconds after face or
/// fingerprint, straight from the card partner.
class OneovaCard {
  final String id;
  final String last4;
  final int expMonth;
  final int expYear;
  final String brand;
  final String nameOnCard;
  final String colour;
  final String status; // active | frozen | closed
  final String currency;
  final bool test;
  final int perTxMinor;
  final int dailyMinor;
  final int spentTodayMinor;
  final int pocketMinor;
  final bool online;
  final bool abroad;
  final bool spendFromBalance;
  final DateTime? createdAt;

  const OneovaCard({
    required this.id,
    required this.last4,
    required this.expMonth,
    required this.expYear,
    required this.brand,
    required this.nameOnCard,
    required this.colour,
    required this.status,
    required this.currency,
    required this.test,
    required this.perTxMinor,
    required this.dailyMinor,
    required this.spentTodayMinor,
    required this.pocketMinor,
    required this.online,
    required this.abroad,
    required this.spendFromBalance,
    this.createdAt,
  });

  bool get frozen => status == 'frozen';
  bool get closed => status == 'closed';
  String get expiry => '${expMonth.toString().padLeft(2, '0')}/${(expYear % 100).toString().padLeft(2, '0')}';

  factory OneovaCard.fromDoc(DocumentSnapshot<Map<String, dynamic>> d) {
    final m = d.data() ?? const {};
    final limits = Map<String, dynamic>.from(m['limits'] as Map? ?? const {});
    final spend = Map<String, dynamic>.from(m['spend'] as Map? ?? const {});
    final today = DateTime.now().toUtc().toIso8601String().substring(0, 10);
    int n(Object? v) => (v as num?)?.toInt() ?? 0;
    return OneovaCard(
      id: d.id,
      last4: '${m['last4'] ?? '••••'}',
      expMonth: n(m['expMonth']),
      expYear: n(m['expYear']),
      brand: '${m['brand'] ?? 'visa'}',
      nameOnCard: '${m['nameOnCard'] ?? ''}',
      colour: '${m['colour'] ?? 'ocean'}',
      status: '${m['status'] ?? 'active'}',
      currency: '${m['currency'] ?? 'KES'}',
      test: m['test'] != false,
      perTxMinor: n(limits['perTxMinor']),
      dailyMinor: n(limits['dailyMinor']),
      spentTodayMinor: spend['day'] == today ? n(spend['minor']) : 0,
      pocketMinor: n(m['pocketMinor']),
      online: m['online'] != false,
      abroad: m['abroad'] == true,
      spendFromBalance: m['spendFromBalance'] != false,
      createdAt: (m['createdAt'] as Timestamp?)?.toDate(),
    );
  }
}

/// One line in a card's purchase list (`pay_card_txns`).
class CardPurchase {
  final String id;
  final String purchaseId;
  final String merchant;
  final int amountMinor;
  final String currency;
  final String status; // held | paid | returned | refunded | declined
  final String? reasonText;
  final int refundedMinor;
  final bool online;
  final bool test;
  final DateTime? createdAt;

  const CardPurchase({
    required this.id,
    required this.purchaseId,
    required this.merchant,
    required this.amountMinor,
    required this.currency,
    required this.status,
    this.reasonText,
    required this.refundedMinor,
    required this.online,
    required this.test,
    this.createdAt,
  });

  factory CardPurchase.fromDoc(DocumentSnapshot<Map<String, dynamic>> d) {
    final m = d.data() ?? const {};
    return CardPurchase(
      id: d.id,
      purchaseId: '${m['purchaseId'] ?? ''}',
      merchant: '${m['merchant'] ?? 'Shop'}',
      amountMinor: (m['amountMinor'] as num?)?.toInt() ?? 0,
      currency: '${m['currency'] ?? ''}',
      status: '${m['status'] ?? 'held'}',
      reasonText: m['reasonText'] as String?,
      refundedMinor: (m['refundedMinor'] as num?)?.toInt() ?? 0,
      online: m['online'] == true,
      test: m['test'] != false,
      createdAt: (m['createdAt'] as Timestamp?)?.toDate(),
    );
  }
}

/// Whether this person can make a card now, and why not.
class CardEligibility {
  final bool canCreate;
  final String? reason; // verify | country | max | paused
  final bool testMoney;
  final String currency;
  final int levelDailyMinor;
  final int activeCards;
  final int maxCards;
  const CardEligibility({
    required this.canCreate,
    this.reason,
    required this.testMoney,
    required this.currency,
    required this.levelDailyMinor,
    required this.activeCards,
    required this.maxCards,
  });
}

/// Card details shown for a few seconds after face or fingerprint. Kept only
/// in memory by the details sheet, never saved or logged.
class CardDetails {
  final String number;
  final String securityCode;
  final String expiry;
  final String nameOnCard;
  final DateTime expiresAt;
  final bool test;
  const CardDetails({
    required this.number,
    required this.securityCode,
    required this.expiry,
    required this.nameOnCard,
    required this.expiresAt,
    required this.test,
  });
}

/// The phone isn't set up for payments yet.
class CardPhoneNotReady implements Exception {
  const CardPhoneNotReady();
}

final oneovaCardServiceProvider = Provider<OneovaCardService>((ref) => OneovaCardService());

/// Oneova cards on the app side (server: functions/src/pay/cards/). Every
/// change that makes a card more open is approved with face or fingerprint:
/// the server prepares the exact action, the phone's secure chip signs it.
class OneovaCardService {
  final FirebaseFunctions _fn = FirebaseFunctions.instance;
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  static const _secure = MethodChannel('com.oneova.app/secure_window');

  String? get _uid => FirebaseAuth.instance.currentUser?.uid;

  Future<Map<String, dynamic>> _call(String name, [Map<String, dynamic>? data]) async {
    final res = await _fn
        .httpsCallable(name, options: HttpsCallableOptions(timeout: const Duration(seconds: 30)))
        .call<Map<String, dynamic>>(data ?? const {});
    return Map<String, dynamic>.from(res.data);
  }

  /// My cards (not closed), newest first, live.
  Stream<List<OneovaCard>> watchCards() {
    final uid = _uid;
    if (uid == null) return const Stream.empty();
    return _db.collection('pay_cards').where('uid', isEqualTo: uid).snapshots().map((s) {
      final list = s.docs.map(OneovaCard.fromDoc).where((c) => !c.closed).toList()
        ..sort((a, b) => (b.createdAt ?? DateTime.now()).compareTo(a.createdAt ?? DateTime.now()));
      return list;
    });
  }

  /// A card's purchases, newest first, live.
  Stream<List<CardPurchase>> watchPurchases(String cardId, {int limit = 50}) {
    final uid = _uid;
    if (uid == null) return const Stream.empty();
    return _db
        .collection('pay_card_txns')
        .where('uid', isEqualTo: uid)
        .where('cardId', isEqualTo: cardId)
        .orderBy('createdAt', descending: true)
        .limit(limit)
        .snapshots()
        .map((s) => s.docs.map(CardPurchase.fromDoc).toList());
  }

  Future<CardEligibility> eligibility() async {
    final r = await _call('payCardInfo');
    return CardEligibility(
      canCreate: r['canCreate'] == true,
      reason: r['reason'] as String?,
      testMoney: r['testMoney'] == true,
      currency: '${r['currency'] ?? 'KES'}',
      levelDailyMinor: (r['levelDailyMinor'] as num?)?.toInt() ?? 0,
      activeCards: (r['activeCards'] as num?)?.toInt() ?? 0,
      maxCards: (r['maxCards'] as num?)?.toInt() ?? 3,
    );
  }

  /// Prepares [action] on the server, asks for face or fingerprint, then runs it once.
  Future<Map<String, dynamic>> _approved(String action, Map<String, dynamic> data) async {
    final prep = await _call('payCardPrepare', {'action': action, ...data});
    final payload = base64Decode('${prep['payload']}');
    final ({String deviceId, String signature}) ok;
    try {
      ok = await PaymentDeviceService.instance.approve(payload, title: '${prep['title'] ?? 'Approve'}', subtitle: 'Oneova card');
    } on StateError {
      throw const CardPhoneNotReady();
    }
    return _call('payCardConfirm', {'actionId': prep['actionId'], 'deviceId': ok.deviceId, 'signature': ok.signature});
  }

  Future<String> create({required String nameOnCard, required String colour}) async {
    final r = await _approved('create', {'nameOnCard': nameOnCard, 'colour': colour});
    return '${r['cardId']}';
  }

  Future<CardDetails> details(String cardId) async {
    final r = await _approved('details', {'cardId': cardId});
    final d = Map<String, dynamic>.from(r['details'] as Map);
    if (d['type'] != 'test') {
      // Real partners show details on their own secure page; added with the first partner.
      throw StateError('secure_view');
    }
    return CardDetails(
      number: '${d['number']}',
      securityCode: '${d['securityCode']}',
      expiry: '${(d['expMonth'] as num).toInt().toString().padLeft(2, '0')}/${((d['expYear'] as num).toInt() % 100).toString().padLeft(2, '0')}',
      nameOnCard: '${d['nameOnCard']}',
      expiresAt: DateTime.fromMillisecondsSinceEpoch((d['expiresAt'] as num).toInt()),
      test: r['test'] == true,
    );
  }

  /// Freezing makes a card safer, so it needs no approval and works at once.
  Future<void> freeze(String cardId) => _call('payCardFreeze', {'cardId': cardId});

  Future<void> unfreeze(String cardId) => _approved('unfreeze', {'cardId': cardId});

  Future<void> saveSettings(
    String cardId, {
    required num perTx,
    required num daily,
    required bool online,
    required bool abroad,
    required bool spendFromBalance,
  }) =>
      _approved('limits', {
        'cardId': cardId,
        'perTx': perTx,
        'daily': daily,
        'online': online,
        'abroad': abroad,
        'spendFromBalance': spendFromBalance,
      });

  /// Moves money from the Oneova balance into the card pocket ([toCard]) or back.
  Future<void> movePocket(String cardId, num amount, {required bool toCard}) =>
      _approved(toCard ? 'pocket_in' : 'pocket_out', {'cardId': cardId, 'amount': amount});

  Future<void> close(String cardId) => _approved('close', {'cardId': cardId});

  /// Test cards only: a pretend shop purchase through the real checks.
  Future<({bool approved, String text})> testPurchase(String cardId, {required num amount, required String merchant, bool online = true, bool abroad = false}) async {
    final r = await _call('payCardTestPurchase', {'cardId': cardId, 'amount': amount, 'merchant': merchant, 'online': online, 'abroad': abroad});
    return (approved: r['approved'] == true, text: '${r['text'] ?? ''}');
  }

  Future<void> testRefund(String purchaseId) => _call('payCardTestRefund', {'purchaseId': purchaseId});

  /// Blocks screenshots and screen recording while card details show (Android).
  Future<void> secureScreen(bool on) async {
    try {
      await _secure.invokeMethod('secure', on);
    } catch (_) {
      // Other platforms: nothing to do.
    }
  }
}

/// Plain words for a card error.
String cardErrorText(Object e) {
  if (e is CardPhoneNotReady) return 'Set up this phone for payments first, then try again.';
  if (e is DeviceKeyException) return e.message;
  if (e is FirebaseFunctionsException) {
    if (e.code == 'resource-exhausted') return 'Too many tries in a short time. Wait a few minutes and try again.';
    if (e.code == 'unauthenticated') return 'Please sign in again to continue.';
    final msg = e.message ?? '';
    if (msg.trim().isNotEmpty && !msg.contains('Exception') && e.code != 'internal') return msg;
  }
  return 'Something went wrong. Please try again.';
}
