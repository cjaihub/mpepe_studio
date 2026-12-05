# One Oneova account: send, request, receive

No phone number and no PIN. People pay each other by **@name** or by their **Oneova code**,
and every payment is approved on the payer's own phone with face or fingerprint.

## How a payment works

1. The app sends who (an @name or a code) and how much to `paySendPrepare`.
2. The server finds the person and returns their **name and photo** to show first. It also fixes
   the money (test or real, same currency), runs the daily limit and quiet risk checks, and returns
   the exact bytes the phone must sign. Prepared payments last 5 minutes.
3. The person approves with face or fingerprint. The key inside the phone's secure chip signs
   those bytes (`PaymentDeviceService.approve`). The bytes hold every detail, so a changed amount,
   receiver or money type makes the approval useless.
4. `paySendConfirm` checks the signature against the phone registered for payments, checks the
   balance and limits again, and moves the money once (`send_{id}` in the ledger).

## Limits (from the plan; shown in US dollars, applied in local money)

| Level | How | Pay per day | Most kept in balance | Withdraw per day |
|---|---|---|---|---|
| Basic | account, 18 or older | $50 | none | none |
| Verified | ID and selfie approved | $300 | $500 | $200 |
| Trusted | verified 30 days, nothing on hold | $1,000 | $2,000 | $1,000 |

"Most kept in balance" applies to real money only. Withdraw limits are written down here but
not applied to withdrawals yet (piece 8).

## Quiet risk checks

Most payments just go. A payment over half the day's limit, or a first payment of a good size to
someone new, or a good size from an account less than a day old, needs the **stronger approval**: a
phone that is past its first 24 hours. Going over the day's limit, or 8 payments in 10 minutes, is
stopped with a plain message.

## The Oneova code

`OV1.<code id>.<seal>`, shown as a QR, a link (`https://oneova.site/pay/<code>`) or a small pay file.

- The seal is made by a P-256 key kept in **Cloud KMS** (`PAY_CODE_KMS_KEY`); the private key never
  leaves Google's key store. A changed letter or a code made elsewhere fails the check.
- The code holds no money, no password and no personal details; the server maps it to the owner.
- `payCodeMine({ renew: true })` makes a new code and the old one stops working everywhere.
- If `PAY_CODE_KMS_KEY` is missing, codes say "opens soon" and people pay by @name.

## Requests

`payRequestCreate` asks someone for money; they get a notification and pay it through
`paySendPrepare({ requestId })`, which takes who and how much from the request.
`payRequestDecline` declines (payer) or cancels (requester).

## Not done yet

- (Done 2026-12-05) App screens: `/wallet/send` (by @name, scanned code, `oneova.site/pay/<code>` link or
  pay file; pays requests with `?request=`), `/wallet/request`, `/wallet/requests` (to pay / I asked) and
  `/wallet/code` (QR, link, share, pay file, make a new code). Code: `lib/pay/send/send_money_screens.dart`.
- (Done 2026-12-05) Sending between currencies (piece 7): the sender pays in their currency, the receiver
  gets theirs at the stored hourly rate (`fx_rates/USD`), fixed for the 5 minutes of the approval and signed
  by the phone (`receiveMinor`, `receiveCurrency`). Rounded down for the receiver; paying a request sends just
  enough for it to arrive in full. The two sides meet in `fx:pool`; each currency adds up to zero. No fee yet.
  Test money and real money still never mix. Needs `paySendPrepare` and `paySendConfirm` redeployed.
- (Done 2026-12-04) The Cloud KMS key is live: key ring `oneova-pay` (us-central1), key `pay-code-seal`,
  EC P-256 SHA-256, version 1. The functions service account can sign and read the public key.
  `PAY_CODE_KMS_KEY` is in `functions/.env.mpepe-2b4bd` in the main checkout. Copy that file before
  deploying the send functions from any worktree: a deploy without it turns codes off again.
