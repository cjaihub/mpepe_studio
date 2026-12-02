import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../shared/theme/app_theme.dart';

/// Shown instead of wallet, coin and payout screens for people under 18.
class AdultsOnlyScreen extends StatelessWidget {
  const AdultsOnlyScreen({super.key});

  static const route = '/teen/adults-only';

  /// Paths only adults can open (money, coins, gifts, payouts).
  static bool isAdultPath(String path) =>
      path.startsWith('/wallet') ||
      path.startsWith('/hub/wallet') ||
      path.startsWith('/biz/payouts') ||
      path.startsWith('/pay');

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.bg,
      appBar: AppBar(
        backgroundColor: context.bg,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_rounded, color: context.textPrimary),
          onPressed: () => context.canPop() ? context.pop() : context.go('/hub/home'),
        ),
      ),
      body: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.shield_outlined, size: 52, color: context.brandBlue),
            const SizedBox(height: 18),
            Text('For people aged 18 and over',
                textAlign: TextAlign.center, style: AppTheme.h2Style.copyWith(color: context.textPrimary)),
            const SizedBox(height: 10),
            Text(
              'The wallet, coins, gifts and payments open when you turn 18. '
              'Everything else on Oneova is ready for you.',
              textAlign: TextAlign.center,
              style: TextStyle(color: context.textSecondary, fontSize: 15, height: 1.4),
            ),
            const SizedBox(height: 24),
            OutlinedButton(
              onPressed: () => context.go('/settings/family'),
              child: const Text('Family & teen safety'),
            ),
          ],
        ),
      ),
    );
  }
}
