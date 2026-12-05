/**
 * Oneova Pay rules with no I/O, so they are unit tested.
 *
 * A pay-in is a `pay_intents/{id}` document:
 *   created → pending_payer → succeeded
 *                           → failed | expired | cancelled
 *   expired / cancelled → succeeded   only when the partner later confirms the
 *                                     money really arrived (a late approval);
 *                                     money that came in is never ignored.
 *   succeeded → refunded
 * Any state → review when the amount paid doesn't match the intent.
 */
import { AFRICA } from '../creator/payoutLogic';
import { CollectKind, ProviderId, Rail } from '../payments/provider';

export type IntentStatus = 'created' | 'pending_payer' | 'succeeded' | 'failed' | 'expired' | 'cancelled' | 'refunded' | 'review';
export type IntentPurpose = 'order' | 'topup' | 'merchant' | 'coins' | 'premium';

const NEXT: Record<IntentStatus, IntentStatus[]> = {
  created: ['pending_payer', 'succeeded', 'failed', 'cancelled', 'review'],
  pending_payer: ['succeeded', 'failed', 'expired', 'cancelled', 'review'],
  expired: ['succeeded', 'review'],
  cancelled: ['succeeded', 'review'],
  failed: ['review'],
  succeeded: ['refunded', 'review'],
  refunded: [],
  review: ['succeeded', 'failed', 'refunded'],
};

export function canMoveIntent(from: IntentStatus, to: IntentStatus): boolean {
  return NEXT[from]?.includes(to) ?? false;
}

export const isOpenIntent = (s: IntentStatus) => s === 'created' || s === 'pending_payer';

/** How long a payer has to approve: a phone prompt is short, a hosted page longer. */
export const intentTtlMs = (kind: CollectKind) => (kind === 'hosted' ? 45 * 60_000 : 10 * 60_000);

/** Which partners have keys right now (and whether the sandbox / wallet are on). */
export interface PayConfig {
  sandbox: boolean;
  /** Stored-value Oneova balance in some form (test money or the licensed one). */
  wallet: boolean;
  mpesa: boolean;
  momo: boolean;
  flutterwave: boolean;
  paystack: boolean;
  /**
   * Countries where real money is switched on (PAY_LIVE_COUNTRIES). Every
   * other country runs on test money only. Empty = test money everywhere.
   */
  liveCountries?: string[];
  /** The partner's keys move real money (production keys), not test money. */
  mpesaLive?: boolean;
  momoLive?: boolean;
  flutterwaveLive?: boolean;
  paystackLive?: boolean;
  /** The licensed stored balance is on for real money (PAY_WALLET_ENABLED). */
  walletReal?: boolean;
}

// ───────────────────────────── Test money vs real money ─────────────────────────────

/**
 * Real money and test money never mix. A country is either on real money
 * (listed in PAY_LIVE_COUNTRIES) or on test money. In a test-money country
 * only test partners (the sandbox, partner test keys) are offered and every
 * balance lives in the separate test balances; in a real-money country only
 * partners with real keys are offered and the test sandbox is never used.
 */
export type MoneyMode = 'real' | 'test';

/** Parses PAY_LIVE_COUNTRIES ("KE, ug") into upper-case country codes. */
export function parseLiveCountries(raw: string | undefined): string[] {
  return [...new Set(String(raw ?? '').split(/[\s,;]+/).map((c) => c.trim().toUpperCase()).filter((c) => /^[A-Z]{2}$/.test(c)))];
}

export const moneyModeFor = (country: string, cfg: PayConfig): MoneyMode =>
  (cfg.liveCountries ?? []).includes(String(country).toUpperCase()) ? 'real' : 'test';

/** Whether a stored Oneova balance can be used in this mode. */
export const walletOn = (mode: MoneyMode, cfg: PayConfig) => (mode === 'real' ? cfg.walletReal === true : cfg.wallet);

/** Partner keys are test keys unless they say otherwise (Flutterwave "_TEST", Paystack "sk_test_"). */
export const flutterwaveKeyIsLive = (key: string) => !!key && !/_TEST/i.test(key);
export const paystackKeyIsLive = (key: string) => key.startsWith('sk_live_');

/**
 * Which money a stored intent, payout or order moved. New documents always
 * carry `test`; documents from before the switch don't, and they are all test
 * money (no partner had real keys and no country was on real money then).
 */
export const modeOf = (test: unknown): MoneyMode => (test === false ? 'real' : 'test');

export interface PayMethod {
  /** Stable id the app sends back, e.g. `momo:MTN`, `card`, `bank`, `balance`. */
  id: string;
  rail: Rail | 'balance';
  provider: ProviderId | 'oneova';
  kind: CollectKind;
  label: string;
  network?: string;
  /** The payer types their phone number (prompt rails). */
  needsPhone: boolean;
  /** Test money (the sandbox or a partner's test keys): nothing real moves. */
  sandbox?: boolean;
}

const MOMO_COUNTRIES = ['UG', 'GH', 'RW', 'ZM', 'CM', 'CI', 'BJ'];
const PAYSTACK_COUNTRIES = ['NG', 'GH', 'KE', 'ZA', 'CI'];

export const currencyFor = (country: string) => AFRICA[country]?.currency ?? 'USD';

/**
 * Ways to pay in [country], best first. A rail appears only when a partner
 * with keys can take it. In a test-money country only test partners are used
 * (the sandbox serves any rail no test partner covers); in a real-money
 * country only partners with real keys are used. Every method says which
 * money it moves (`sandbox: true` = test money).
 */
export function methodsFor(country: string, cfg: PayConfig): PayMethod[] {
  const a = AFRICA[country];
  const mode = moneyModeFor(country, cfg);
  const real = mode === 'real';
  // A partner is usable only when its keys match the country's money.
  const mpesa = cfg.mpesa && (cfg.mpesaLive === true) === real;
  const momo = cfg.momo && (cfg.momoLive === true) === real;
  const flw = cfg.flutterwave && (cfg.flutterwaveLive === true) === real;
  const ps = cfg.paystack && (cfg.paystackLive === true) === real;
  const sandbox = cfg.sandbox && !real;
  const out: PayMethod[] = [];
  const tag = (m: PayMethod): PayMethod => (real ? m : { ...m, sandbox: true });
  const sbx = (m: Omit<PayMethod, 'provider' | 'sandbox' | 'kind'>): PayMethod => ({ ...m, kind: 'prompt', provider: 'sandbox', sandbox: true });

  for (const n of a?.networks ?? []) {
    const id = `momo:${n.id}`;
    const base = { id, rail: 'mobile_money' as const, label: n.label, network: n.id };
    if (n.id === 'MPESA' && country === 'KE' && mpesa) out.push(tag({ ...base, provider: 'mpesa', kind: 'prompt', needsPhone: true }));
    else if (n.id === 'MTN' && MOMO_COUNTRIES.includes(country) && momo) out.push(tag({ ...base, provider: 'mtn_momo', kind: 'prompt', needsPhone: true }));
    else if (flw) out.push(tag({ ...base, provider: 'flutterwave', kind: 'hosted', needsPhone: true }));
    else if (ps && PAYSTACK_COUNTRIES.includes(country) && n.paystack) out.push(tag({ ...base, provider: 'paystack', kind: 'hosted', needsPhone: true }));
    else if (sandbox) out.push(sbx({ ...base, needsPhone: true }));
  }

  if (flw) out.push(tag({ id: 'card', rail: 'card', provider: 'flutterwave', kind: 'hosted', label: 'Debit or credit card', needsPhone: false }));
  else if (ps && PAYSTACK_COUNTRIES.includes(country)) out.push(tag({ id: 'card', rail: 'card', provider: 'paystack', kind: 'hosted', label: 'Debit or credit card', needsPhone: false }));
  else if (sandbox) out.push(sbx({ id: 'card', rail: 'card', label: 'Debit or credit card', needsPhone: false }));

  if (a?.bank) {
    if (flw) out.push(tag({ id: 'bank', rail: 'bank', provider: 'flutterwave', kind: 'hosted', label: 'Bank transfer', needsPhone: false }));
    else if (ps && PAYSTACK_COUNTRIES.includes(country)) out.push(tag({ id: 'bank', rail: 'bank', provider: 'paystack', kind: 'hosted', label: 'Bank transfer', needsPhone: false }));
  }

  if (walletOn(mode, cfg)) out.unshift(tag({ id: 'balance', rail: 'balance', provider: 'oneova', kind: 'instant', label: 'Oneova balance', needsPhone: false }));
  return out;
}

/** Every non-zero amount in a balances document: currency × bucket. */
export function balanceEntries(data: Record<string, unknown> | undefined, buckets: Bucket[] = ['available', 'pending', 'locked']): { currency: string; bucket: Bucket; amountMinor: number }[] {
  const out: { currency: string; bucket: Bucket; amountMinor: number }[] = [];
  for (const [currency, v] of Object.entries(data ?? {})) {
    if (!/^[A-Z]{3}$/.test(currency) || typeof v !== 'object' || v === null) continue;
    for (const bucket of buckets) {
      const n = (v as Record<string, unknown>)[bucket];
      if (typeof n === 'number' && Number.isSafeInteger(n) && n !== 0) out.push({ currency, bucket, amountMinor: n });
    }
  }
  return out;
}

/**
 * Lines that empty [account]'s [entries] into [sink] (a system account), so a
 * test balance can be closed with a balanced posting.
 */
export function emptyBalanceLines(account: string, entries: { currency: string; bucket: Bucket; amountMinor: number }[], sink: string): LedgerLine[] {
  const lines: LedgerLine[] = [];
  const perCurrency = new Map<string, number>();
  for (const e of entries) {
    lines.push({ account, currency: e.currency, amountMinor: -e.amountMinor, bucket: e.bucket });
    perCurrency.set(e.currency, (perCurrency.get(e.currency) ?? 0) + e.amountMinor);
  }
  for (const [currency, sum] of perCurrency) if (sum !== 0) lines.push({ account: sink, currency, amountMinor: sum });
  return lines;
}

/** Top-up limits, in USD-equivalent major units (checked against the local amount × rate). */
export const TOPUP_MIN_USD = 1;
export const TOPUP_MAX_USD = 1000;

// ───────────────────────────── Ledger ─────────────────────────────

export type Bucket = 'available' | 'pending' | 'locked';

/**
 * One line of a double-entry posting. Positive = money into the account.
 * `user:{uid}` accounts also move the user's personal `pay_balances` [bucket];
 * `biz:{uid}` accounts move the same owner's business balance
 * (`pay_business_balances/{uid}`): shop sales and scan-to-pay land there;
 * `escrow:{orderId}`, `platform:revenue`, `clearing:{provider}` and
 * `payout:{provider}` are system accounts recorded in the ledger only.
 */
export interface LedgerLine {
  account: string;
  currency: string;
  amountMinor: number;
  bucket?: Bucket;
}

/** Every posting must sum to zero per currency, with integer minor units. */
export function ledgerBalanced(lines: LedgerLine[]): boolean {
  if (!lines.length) return false;
  const sums = new Map<string, number>();
  for (const l of lines) {
    if (!Number.isSafeInteger(l.amountMinor) || !l.account || !l.currency) return false;
    sums.set(l.currency, (sums.get(l.currency) ?? 0) + l.amountMinor);
  }
  return [...sums.values()].every((v) => v === 0);
}

/** `user:{uid}` → uid, anything else → null. */
export const userOf = (account: string) => (account.startsWith('user:') ? account.slice(5) : null);

/** `biz:{uid}` → the business owner's uid, anything else → null. */
export const businessOf = (account: string) => (account.startsWith('biz:') ? account.slice(4) : null);

/** Which balance a payout or move uses: the personal one or the business one. */
export type BalanceKind = 'personal' | 'business';
export const balanceKind = (v: unknown): BalanceKind => (v === 'business' ? 'business' : 'personal');
export const ownerAccount = (kind: BalanceKind, uid: string) => `${kind === 'business' ? 'biz' : 'user'}:${uid}`;

// ───────────────────────────── Orders ─────────────────────────────

/**
 * How a paid order's escrow is released, in integer minor units:
 * the seller gets the items minus commission (rounded down to the seller's
 * favour of the platform never taking more than the percent), the rider the
 * delivery fee, the platform the rest. Sums exactly to the total.
 */
export function orderSplit(itemsMinor: number, deliveryMinor: number, commissionPercent: number) {
  if (!Number.isSafeInteger(itemsMinor) || !Number.isSafeInteger(deliveryMinor) || itemsMinor < 0 || deliveryMinor < 0) {
    throw new Error('amounts must be non-negative integers');
  }
  const pct = Math.min(Math.max(commissionPercent, 0), 50);
  const platform = Math.floor((itemsMinor * pct) / 100);
  return { seller: itemsMinor - platform, rider: deliveryMinor, platform, total: itemsMinor + deliveryMinor };
}

/** Payout fee on a balance withdrawal, in minor units (mobile money 1.5%, bank 1%). */
export function balancePayoutFee(rail: Rail, amountMinor: number): number {
  const pct = rail === 'mobile_money' ? 1.5 : 1;
  return Math.ceil((amountMinor * pct) / 100);
}

/** Masks a phone number for display: 2547…1234. */
export const maskMsisdn = (m: string) => (m.length > 8 ? `${m.slice(0, 4)}…${m.slice(-4)}` : '…');

// ───────────────────────────── Scan to pay ─────────────────────────────

/** Merchant QR codes: `https://oneova.web.app/p/{code}`; the code is the only thing in the QR. */
export const PAY_QR_PREFIX = 'https://oneova.web.app/p/';
export const QR_CODE = /^[A-Za-z0-9_-]{22}$/;
/** A one-time code (with an amount) expires after this. */
export const QR_ONE_TIME_TTL_MS = 15 * 60_000;

/** Extracts the code from a scanned QR string, or null if it isn't an Oneova Pay code. */
export function qrCodeFrom(scanned: string): string | null {
  const s = String(scanned ?? '').trim();
  const code = s.startsWith(PAY_QR_PREFIX) ? s.slice(PAY_QR_PREFIX.length).split(/[?#/]/)[0] : s;
  return QR_CODE.test(code) ? code : null;
}

/**
 * Merchant fee (merchant discount rate) in basis points, deducted from what the
 * merchant receives; rounded down so it never exceeds the rate. Same rule as
 * `merchant_payment` in services/ledger/config/fee_rules.json.
 */
export const MERCHANT_FEE_BPS = 100;

export function merchantFee(amountMinor: number, bps = MERCHANT_FEE_BPS): number {
  if (!Number.isSafeInteger(amountMinor) || amountMinor <= 0) throw new Error('amount must be a positive integer');
  const b = Math.min(Math.max(Math.floor(bps), 0), 1000);
  return Math.floor((amountMinor * b) / 10_000);
}

/** Lines for a merchant payment: payer side → merchant (net) + platform (fee). */
export function merchantLines(from: string, merchantUid: string, currency: string, amountMinor: number, fee: number): LedgerLine[] {
  const lines: LedgerLine[] = [
    { account: from, currency, amountMinor: -amountMinor, ...(from.startsWith('user:') ? { bucket: 'available' as Bucket } : {}) },
    // Scan to pay is a sale: it lands in the merchant's business balance.
    { account: `biz:${merchantUid}`, currency, amountMinor: amountMinor - fee, bucket: 'available' },
  ];
  if (fee > 0) lines.push({ account: 'platform:revenue', currency, amountMinor: fee });
  return lines;
}

/** Why a merchant code can't be paid right now, or null. [q] is the `pay_qr` doc. */
export function qrProblem(q: { active?: unknown; oneTime?: unknown; paid?: unknown; expiresAt?: { toMillis(): number } | null } | undefined, now = Date.now()): string | null {
  if (!q || q.active !== true) return 'This code isn’t active.';
  if (q.oneTime === true && q.paid === true) return 'This code was already paid.';
  const exp = q.expiresAt?.toMillis();
  if (exp && exp < now) return 'This code has expired. Ask for a new one.';
  return null;
}
