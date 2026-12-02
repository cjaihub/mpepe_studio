# Teen accounts (13–17)

Oneova is for people aged 13 and over. Google Play target audience: 13–15, 16–17, 18+.

## How it works

1. **Birthday, once.** After sign-in, anyone without a birthday sees a neutral screen ("When's your birthday?"). It doesn't say what age is needed, as Google's policy asks. The server (`setBirthDate`) decides the age group and adds it to the sign-in token as `ageBand`. People can't change their birthday in the app; support can fix mistakes.
2. **Under 13:** no account. The sign-in is switched off (not deleted), and this phone can't try again for a day.
3. **13–15:** private profile, messages only from people they follow, 18+ content hidden, 60 minutes a day, quiet hours 22:00–07:00. They can make these stricter but not looser. Only a linked parent can loosen them.
4. **16–17:** same starting protections, no daily limit, quiet hours 23:00–06:00. They can change their own settings and go live.
5. **Until 18:** no wallet, top-ups, withdrawals, shop payments, coins, gifts (sending or receiving) or 18+ lives.

## Parent linking

The teen opens Settings → Family & teen safety → **Get a parent code**, which is valid for 24 hours. The parent (18+) enters the code in the same screen. After that, the parent can change the teen's protections, and can always message the teen.

## Where it's enforced

| What | Server | App |
|---|---|---|
| Money, coins, gifts | `requireCapability()` in `payCreate`, `payWithdraw`, `requestWithdrawal`, `savePayoutMethod`, `payMoveToPersonal`, `payQrCreate`, `createOrderCheckout`, `verifyCoinPurchase`, `sendUserGift`, `lsGift`. Gifts to teens are refused. | Wallet, coin and pay screens redirect to "For people aged 18 and over" |
| Going live | `lsStart` needs 16+; only adults can mark a live 18+; `lsToken` refuses 18+ lives to under-18s | 18+ switch hidden; 18+ lives left out of lists |
| Messages | `firestore.rules` `teenAllowsChat`: new direct chats with a teen only from people the teen follows, or their parent | Clear message when refused |
| Private profile | `firestore.rules` `keepsTeenPrivate` for 13–15 | Toggle explains why |
| Time limit, quiet hours | — (settings live in `teen_settings`) | `TeenTimeGuard` covers the app |

Code: `functions/src/teen/` (logic, guard, callables), `lib/auth/age/`, `lib/settings/screens/family_safety_screen.dart`.

## Before release

- Deploy functions (`setBirthDate`, `getAgeStatus`, `createParentCode`, `acceptParentCode`, `updateTeenSettings` and the changed pay/coins/live functions), plus `firestore.rules`.
- Existing accounts are asked for their birthday on next open. Until they answer, wallet, coins and live are refused, so ship the app and functions together.
- Not covered yet: other message paths (`conversations`, top-level `messages`), comments from strangers, and an 18+ flag on posts and reels (only lives have one today).
