import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

/// Age bands decided by the server (functions/src/teen/age_logic.ts).
enum AgeBand { teen13, teen16, adult, under13 }

/// Before buying coins in Google Play (same rule as coinPurchaseStep in
/// functions/src/teen/age_logic.ts): only 18+ may pay; no birthday yet means
/// ask for it first, so nobody pays for coins the server would refuse.
enum CoinBuyStep { buy, askBirthday, notAllowed }

CoinBuyStep coinBuyStep(AgeBand? band) => switch (band) {
      AgeBand.adult => CoinBuyStep.buy,
      null => CoinBuyStep.askBirthday,
      _ => CoinBuyStep.notAllowed,
    };

AgeBand? ageBandFrom(Object? v) => switch (v) {
      'teen13' => AgeBand.teen13,
      'teen16' => AgeBand.teen16,
      'adult' => AgeBand.adult,
      'under13' => AgeBand.under13,
      _ => null,
    };

/// Knows the signed-in person's age band (from the `ageBand` token claim) so
/// the router can ask for a birth date once, and screens can hide what a teen
/// can't use. The server enforces the same rules; this only keeps the app
/// from offering things that would be refused.
class AgeGate extends ChangeNotifier {
  AgeGate._() {
    _sub = FirebaseAuth.instance.idTokenChanges().listen(_onToken);
  }
  static final AgeGate instance = AgeGate._();

  StreamSubscription<User?>? _sub;
  AgeBand? _band;
  bool _loaded = false;
  String? _uid;

  AgeBand? get band => _band;
  bool get loaded => _loaded;

  bool get isTeen => _band == AgeBand.teen13 || _band == AgeBand.teen16;
  bool get isYoungTeen => _band == AgeBand.teen13;

  /// Signed in (not a guest), checked, and no birth date given yet.
  bool get needsAnswer {
    final u = FirebaseAuth.instance.currentUser;
    return u != null && !u.isAnonymous && _loaded && _band == null;
  }

  // Same rules as allowed() in age_logic.ts. Unknown age counts as strict.
  bool get canUseMoney => _band == AgeBand.adult;
  bool get canUseCoins => _band == AgeBand.adult;
  bool get canSeeMature => _band == AgeBand.adult;
  bool get canGoLive => _band == AgeBand.adult || _band == AgeBand.teen16;

  Future<void> _onToken(User? user) async {
    if (user == null || user.isAnonymous) {
      _uid = user?.uid;
      _band = null;
      _loaded = user != null;
      notifyListeners();
      return;
    }
    if (_uid != user.uid) {
      _uid = user.uid;
      _loaded = false;
    }
    try {
      final r = await user.getIdTokenResult();
      _band = ageBandFrom(r.claims?['ageBand']);
    } catch (e) {
      debugPrint('[AgeGate] token read failed: $e');
    }
    _loaded = true;
    notifyListeners();
  }

  /// Reads the band again from a fresh sign-in token (e.g. the birthday was
  /// given on another phone).
  Future<void> refresh() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null || user.isAnonymous) return;
    try {
      final r = await user.getIdTokenResult(true);
      _band = ageBandFrom(r.claims?['ageBand']);
      _loaded = true;
      notifyListeners();
    } catch (e) {
      debugPrint('[AgeGate] refresh failed: $e');
    }
  }

  /// Sends the birth date; the server decides the band and adds it to the
  /// sign-in token. Returns the band.
  Future<AgeBand?> submitBirthDate(DateTime date) async {
    final res = await FirebaseFunctions.instanceFor(region: 'us-central1')
        .httpsCallable('setBirthDate')
        .call({'year': date.year, 'month': date.month, 'day': date.day});
    final band = ageBandFrom((res.data as Map?)?['band']);
    if (band == AgeBand.under13) {
      _band = band;
      notifyListeners();
      return band;
    }
    await FirebaseAuth.instance.currentUser?.getIdToken(true);
    _band = band;
    _loaded = true;
    notifyListeners();
    return band;
  }

  /// A friendly message for a server refusal caused by age, or null.
  static String? messageFor(Object error) {
    if (error is FirebaseFunctionsException) {
      final reason = (error.details is Map) ? (error.details as Map)['reason'] : null;
      if (reason == 'age_required') return 'Add your birthday first to use this.';
      if (reason == 'age_restricted' || reason == 'parent_required') return error.message;
    }
    return null;
  }

  @visibleForTesting
  void debugSet(AgeBand? b) {
    _band = b;
    _loaded = true;
    notifyListeners();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }
}
