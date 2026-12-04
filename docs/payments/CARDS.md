# Oneova cards

Oneova Pay users can make their own Oneova Visa card in the app in a few taps. It starts as a virtual card (it lives in the phone) for online and in-app payments. The card has no money of its own: it spends from the person's Oneova balance, and from an optional **card pocket** first.

**Status (2026-12-03):** everything is built and tested on **test cards only**. Test cards come from a built-in test partner. They have no real card number and they spend test money only. Nothing is deployed. A real card partner plugs in later behind one adapter.

## What a person can do

| In the app | Server | Approval |
|---|---|---|
| Make a card: pick a colour and the name on the card | `payCardPrepare` / `payCardConfirm` (create) | Face or fingerprint |
| See the card number, expiry and security code for 30 seconds | (details) | Face or fingerprint; screenshots blocked |
| Freeze | `payCardFreeze` | None (it only makes the card safer) |
| Unfreeze | (unfreeze) | Face or fingerprint |
| Limits for one purchase and per day; online on/off, abroad on/off, "also use my balance" | (limits) | Face or fingerprint |
| Move money into or out of the card pocket | (pocket_in / pocket_out) | Face or fingerprint; a large top-up needs a phone past its 24-hour new-phone wait |
| Close the card (pocket money goes back to the balance) | (close) | Face or fingerprint |
| Live purchase list: paid, waiting, cancelled, refunded, refused with the reason | Firestore `pay_card_txns` | — |
| Test cards only: "Try a test purchase" and "Test a refund" | `payCardTestPurchase`, `payCardTestRefund` | — |

Who can have a card:
- 18 or older (`requireCapability(req, 'money')`).
- Verified level or higher, meaning ID and selfie approved. Basic accounts are sent to the ID check.
- At most 3 open cards.
- The person's country decides the money. In a test-money country they get a test card. In a real-money country cards open only once a live card partner exists (none yet).

Screens:
- `lib/pay/cards/oneova_cards_screen.dart`: the cards, controls, the details sheet, the pocket and test purchase sheets, and the purchases list.
- `create_card_screen.dart`.
- `card_settings_screen.dart`.
- `oneova_card_face.dart`: the card design, in brand blue and pink.

Routes:
- `/wallet/cards`
- `/wallet/cards/new`
- `/wallet/cards/:id/settings`

The Cards button on the Oneova Pay home opens them.

## How it keeps money safe

- **Every purchase is approved by our ledger.** The partner asks `payCardWebhook/{partner}` for a yes or no. The server checks, in order:
  1. The card isn't frozen or closed.
  2. The currency matches.
  3. The online and abroad switches allow it.
  4. The per-purchase limit.
  5. The card's daily limit.
  6. What the person's level still allows today. Card spending counts toward the same daily limit as sending money.
  7. There's enough money: pocket first, then the balance if allowed.

  A yes holds the money at once (`card_hold`), so it can't be spent twice. Any error says no.
- **Each partner message is applied once.** It is stored by event id in `pay_card_events`, and each ledger posting is `card_{partner}_{eventId}`. A retried message gets the same answer and moves nothing.
- **Hold, settle, return, refund:**
  - When the shop takes the money (`purchase.settled`), the hold goes to `cardpartner:{partner}`.
  - If the shop takes less than was held, the rest goes back. If it takes more, the extra comes from the balance. If the balance can't cover it, the shortfall is flagged for review (`review: true`).
  - A cancellation (`purchase.reversed`) puts the money back where it came from, pocket part first.
  - A refund after payment (`purchase.refunded`) goes to the balance, and never more than was paid.
- **Ledger accounts:**
  - `user:{uid}` is the balance.
  - `cardpocket:{cardId}` is the card pocket. The amount is also mirrored on the card document.
  - `cardhold:{cardId}` holds money for open purchases.
  - `cardpartner:{partner}` is what is owed to the partner.

  Every posting adds up to zero.
- **Test money stays apart.** A card is test or real for its whole life (`mode`, `test`), fixed from the owner's country when the card is made. All of its postings use that mode. Test postings move only the test balances and never go to the Postgres books. The test partner is used for test money only, and `partnerFor('real')` returns nothing until a real partner is added.
- **No card numbers stored or logged:**
  - `assertNoCardSecrets()` runs on every card document. It refuses fields named like a card number, security code or PIN, and any Luhn-valid 13–19 digit number.
  - Logs pass through `redact()`.
  - We keep only the last 4 digits, expiry, brand, status, limits and switches.
- **Card details:**
  - They show only after face or fingerprint.
  - They are never saved, and every view is recorded in `pay_card_views`.
  - Android blocks screenshots and screen recording while they show (`FLAG_SECURE` through `com.oneova.app/secure_window`).
  - The sheet closes after 30 seconds. Copied values clear from the clipboard after 45 seconds.
  - Test details start with `0000`, which no card network uses, and are marked TEST.
  - A real partner will show details in its own secure view (`secure_view`), so the numbers never pass through Oneova's servers.
- **Every approval signs every detail** (`cardActionPayload`): the action, card, money mode, amount or limits, and a one-time challenge. A prepared action can be used once and expires after 5 minutes.

Code: `functions/src/pay/cards/`
- `cardPartner.ts`: the adapter.
- `cardLogic.ts`: rules with no I/O.
- `testCardPartner.ts`.
- `cards.ts`: callables, webhook and ledger.

Tests: `functions/src/pay/__tests__/cards.test.ts`.

## Adding a real card partner

1. You sign with the partner and get **sandbox** access. You put the keys in Secret Manager yourself, never in chat.
2. Add one file, `functions/src/pay/cards/<partner>Partner.ts`, implementing `CardPartner`:
   - create card, set status, set limits, details view (`secure_view`)
   - check the message signature, read messages, reply to a purchase request
3. In `partnerFor()`, return it for test money while it's on sandbox keys. Return it for real money only when its keys are live and the country is on real money (`PAY_LIVE_COUNTRIES`), the same rule as the other partners.
4. Give the partner the webhook address `https://us-central1-mpepe-2b4bd.cloudfunctions.net/payCardWebhook/<partner>`. Before real use, set `minInstances: 1` on that function: partners expect an answer within about 2–4 seconds.

Environment:
- `CARD_TEST_PARTNER=off` turns test cards off.
- `CARD_TEST_WEBHOOK_SECRET` (optional) lets the test partner accept signed webhook test messages.

## Finding a card partner (for your search)

There are three kinds of partners, from quickest to most your own. Coverage and prices change often, so check each with their sales team.

**1. Ready card programme partners.** They already have a sponsor bank and a Visa or Mastercard range. You use their app connection, and they print or issue the Oneova design.
- Sudo Africa (Nigeria based)
- Maplerad (lists Kenya, Uganda, Ghana and others; mostly US dollar cards)
- Union54 (Zambia based; Mastercard)

Fastest: about 1 to 3 months after the company exists.

**2. Sponsor bank plus a card processor: your own Oneova Visa programme.**
- **Sponsor banks in Kenya:**
  - KCB Bank: listed by Visa as a sponsor bank; already sponsors a fintech's cards across East Africa.
  - Diamond Trust Bank: runs a virtual Visa programme for a Kenyan fintech with Paymentology.
  - You can also ask Equity Bank, I&M Bank and Co-operative Bank whether they sponsor fintech card programmes.
- **Across Africa:** Ecobank and Stanbic.
- **Card processors:** Paymentology (works with Kenyan banks), Network International (processes cards across Africa).
- Visa's own fintech partner programme for Africa can introduce you to sponsors.

About 6 to 12 months.

**3. Oneova as a Visa member.** This comes after a Central Bank of Kenya licence.

**What they will ask you for:**
- Oneova LTD's papers, directors' IDs and proof of address, and who owns the company.
- A business plan with expected cardholders, spending and countries.
- A plan for stopping money laundering and fraud, and the named person in charge of it.
- How you check identity (we have ID, selfie, 18+ and levels) and screen against sanctions lists.
- A safety deposit or prefunding held at the bank.
- Card terms for users and a complaints and disputes process.
- The card design for Visa's approval.
- A short security self-assessment. It stays small because card numbers never pass through Oneova.

**Questions to ask each partner:**
1. Which countries' residents can hold the cards, and in which currencies (Kenyan shillings, or only US dollars)?
2. Do you ask our server to approve each purchase in real time (a webhook), and how many seconds do we get to answer?
3. Can you show card details in your own secure view inside our app, so we never touch card numbers?
4. Is there a test system we can use now, with test purchases?
5. Costs:
   - set-up fee
   - monthly minimum
   - cost per virtual card and per plastic card
   - cost per purchase
   - extra for other currencies
   - what share of each purchase comes back to us
6. How much safety deposit or prefunding do you need?
7. Who handles disputes and chargebacks, and how?
8. Do online purchases have the extra security check (3-D Secure)? Can the card be added to Google Pay and Apple Pay later?
9. Can we offer plastic cards later, and how are they delivered?
10. How long from signing to the first live card?
11. If we get our own licence or Visa membership later, can the cards move to it?
12. Where is the data kept, and how long is the contract?
