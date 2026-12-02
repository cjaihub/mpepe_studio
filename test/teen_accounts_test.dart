import 'package:flutter_test/flutter_test.dart';
import 'package:oneova/auth/age/adults_only_screen.dart';
import 'package:oneova/auth/age/age_gate.dart';
import 'package:oneova/auth/age/teen_time_guard.dart';

void main() {
  test('coins: the birthday is asked before Google Play takes money', () {
    // No birthday yet: ask first, never open the purchase sheet.
    expect(coinBuyStep(null), CoinBuyStep.askBirthday);
    expect(coinBuyStep(AgeBand.adult), CoinBuyStep.buy);
    expect(coinBuyStep(AgeBand.teen16), CoinBuyStep.notAllowed);
    expect(coinBuyStep(AgeBand.teen13), CoinBuyStep.notAllowed);
    expect(coinBuyStep(AgeBand.under13), CoinBuyStep.notAllowed);
  });

  test('age band names from the server token claim', () {
    expect(ageBandFrom('teen13'), AgeBand.teen13);
    expect(ageBandFrom('teen16'), AgeBand.teen16);
    expect(ageBandFrom('adult'), AgeBand.adult);
    expect(ageBandFrom('under13'), AgeBand.under13);
    expect(ageBandFrom(null), isNull);
    expect(ageBandFrom('12'), isNull);
  });

  test('quiet hours that cross midnight', () {
    final q = {'start': '22:00', 'end': '07:00'};
    expect(inQuietHours(q, DateTime(2026, 11, 29, 23, 30)), isTrue);
    expect(inQuietHours(q, DateTime(2026, 11, 29, 6, 59)), isTrue);
    expect(inQuietHours(q, DateTime(2026, 11, 29, 7, 0)), isFalse);
    expect(inQuietHours(q, DateTime(2026, 11, 29, 15, 0)), isFalse);
  });

  test('quiet hours inside one day, and off', () {
    final q = {'start': '13:00', 'end': '14:00'};
    expect(inQuietHours(q, DateTime(2026, 11, 29, 13, 30)), isTrue);
    expect(inQuietHours(q, DateTime(2026, 11, 29, 14, 0)), isFalse);
    expect(inQuietHours(null, DateTime(2026, 11, 29, 13, 30)), isFalse);
    expect(inQuietHours({'start': 'x', 'end': '07:00'}, DateTime(2026, 11, 29, 3)), isFalse);
  });

  test('money screens are adults-only paths', () {
    for (final p in ['/wallet/coins', '/hub/wallet', '/biz/payouts', '/pay/done', '/wallet/withdraw']) {
      expect(AdultsOnlyScreen.isAdultPath(p), isTrue, reason: p);
    }
    for (final p in ['/hub/home', '/settings/family', '/playlist']) {
      expect(AdultsOnlyScreen.isAdultPath(p), isFalse, reason: p);
    }
  });
}
