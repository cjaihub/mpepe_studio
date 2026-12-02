import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'age_gate.dart';
import 'birthday_screen.dart';

/// Call before opening the Google Play purchase sheet for coins. Asks for the
/// birthday first if it's missing, and returns true only for 18+, so nobody
/// pays for coins the server would then refuse.
Future<bool> ensureCanBuyCoins(BuildContext context) async {
  final gate = AgeGate.instance;
  if (gate.band == null) await gate.refresh();
  var step = coinBuyStep(gate.band);
  if (step == CoinBuyStep.askBirthday && context.mounted) {
    await context.push(BirthdayScreen.route);
    step = coinBuyStep(gate.band);
  }
  if (step == CoinBuyStep.notAllowed && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('Coins are for people aged 18 and over.'),
      behavior: SnackBarBehavior.floating,
    ));
  }
  return step == CoinBuyStep.buy;
}
