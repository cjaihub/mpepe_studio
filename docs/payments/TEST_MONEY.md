# Test money and real money

Oneova Pay keeps test money and real money completely apart, so test money can never be
withdrawn as real money.

## How it works

- **Each country is either on test money or on real money.** A country is on real money only
  when it is listed in `PAY_LIVE_COUNTRIES` (functions env, for example `PAY_LIVE_COUNTRIES=KE`).
  Every other country is on test money. Today the list is empty, so every country is on test money.
- **In a test-money country** only test partners are offered: the Oneova sandbox and partners
  using test keys (M-Pesa sandbox, MTN sandbox, Flutterwave `_TEST` keys, Paystack `sk_test_`
  keys). A partner with real keys is never used there.
- **In a real-money country** only partners with real keys are offered, the sandbox is never
  used, and the Oneova balance needs `PAY_WALLET_ENABLED=true` (the stored-money licence).
- **Test money has its own balances:** `pay_test_balances/{uid}` and
  `pay_test_business_balances/{uid}`. Real money stays in `pay_balances` and
  `pay_business_balances`.
- **Every payment, order and withdrawal records which money it is** (`test: true/false`), and
  everything that follows it (order release, refund, withdrawal result) uses the same money.
  Records from before this change have no `test` field; they are all test money.
- **Test postings are marked `test: true` in `pay_ledger`** and are not sent to the Postgres
  ledger, which keeps the real books only.
- **Withdrawals:** test money goes to the test partner (nothing real is sent). Real money always
  needs a verified identity.
- **The app** reads the balance that matches the account's country (`moneyMode` from `payMethods`).

## Admin tool: `payTestMoneyTool` (admins only)

- `report`: how many accounts hold real and test money, and which countries are on real money.
- `move_old` with `confirm: "MOVE"`: one time, right after this change is deployed. Moves every
  amount in the old balances (all sandbox money so far) into the test balances. Refused once any
  country is on real money.
- `close` with `confirm: "CLOSE"`: empties every test balance so testers start from zero. Money
  held for a withdrawal still in progress stays.

## Turning on real money in a country (later)

1. Real partner keys in Secret Manager (the owner enters them), `MPESA_ENV=production` etc.
2. Add the country to `PAY_LIVE_COUNTRIES` and deploy.
3. Test with a small real payment by the owner.

## Still to do

- The Postgres ledger already holds test postings from before this change; they need to be
  marked or cleared there (ask first).
- Support tickets and account deletion read only the real balances.
- An order paid with real money to a seller whose country is still on test money is credited to
  the seller's real balance, which their app won't show until their country is on real money
  (cross-border, piece 7).
