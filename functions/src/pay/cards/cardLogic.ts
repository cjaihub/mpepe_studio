/**
 * Oneova card rules with no I/O, so they are unit tested:
 *   - the guard that keeps card numbers out of storage and logs
 *   - limits and the yes/no for each purchase
 *   - where each purchase takes money from (card pocket first, then balance)
 *   - the ledger lines for hold, settle, return and refund
 *   - what the phone signs to approve a card action
 */
import * as crypto from 'crypto';
import { canonicalJson } from '../devicesLogic';
import { LedgerLine, MoneyMode } from '../payLogic';
import { CardLimits, CardStatus, PartnerId } from './cardPartner';

export const MAX_CARDS = 3;
export const CARD_COLOURS = ['ocean', 'midnight', 'bloom', 'aurora'] as const;
export type CardColour = (typeof CARD_COLOURS)[number];

export const dayKey = (ms: number) => new Date(ms).toISOString().slice(0, 10);
const isMinor = (v: unknown): v is number => typeof v === 'number' && Number.isSafeInteger(v) && v >= 0;

// ───────────────────────────── Card number guard ─────────────────────────────

/** Luhn check for a digit string. */
export function luhn(digits: string): boolean {
  let sum = 0;
  let alt = false;
  for (let i = digits.length - 1; i >= 0; i--) {
    let d = digits.charCodeAt(i) - 48;
    if (d < 0 || d > 9) return false;
    if (alt) {
      d *= 2;
      if (d > 9) d -= 9;
    }
    sum += d;
    alt = !alt;
  }
  return digits.length > 0 && sum % 10 === 0;
}

const SECRET_KEY = /^(pan|card_?number|cardnumber|full_?number|number|cvv2?|cvc2?|csc|security_?code|pin|track[12]?)$/i;

/** A 13–19 digit run (spaces or dashes allowed) that passes Luhn: likely a card number. */
export function containsPan(text: string): boolean {
  const runs = text.match(/\d(?:[ -]?\d){12,18}/g) ?? [];
  return runs.some((r) => {
    const d = r.replace(/[ -]/g, '');
    return d.length >= 13 && d.length <= 19 && luhn(d);
  });
}

/**
 * Throws when [value] carries anything like card secrets: a field named like
 * a card number, security code or PIN, or a Luhn-valid 13–19 digit number.
 * Runs on every card document before it is written.
 */
export function assertNoCardSecrets(value: unknown, path = ''): void {
  if (value == null) return;
  if (typeof value === 'string') {
    if (containsPan(value)) throw new Error(`Card number refused at ${path || 'value'}.`);
    return;
  }
  if (typeof value === 'number') {
    if (Number.isSafeInteger(value) && containsPan(String(value))) throw new Error(`Card number refused at ${path || 'value'}.`);
    return;
  }
  if (Array.isArray(value)) {
    value.forEach((v, i) => assertNoCardSecrets(v, `${path}[${i}]`));
    return;
  }
  if (typeof value === 'object' && !(value instanceof Date) && !('toMillis' in (value as object)) && !('isEqual' in (value as object))) {
    for (const [k, v] of Object.entries(value as Record<string, unknown>)) {
      if (SECRET_KEY.test(k)) throw new Error(`Field "${k}" can't be stored.`);
      assertNoCardSecrets(v, path ? `${path}.${k}` : k);
    }
  }
}

/** For log lines: any likely card number becomes its last 4 digits. */
export function redact(text: string): string {
  return text.replace(/\d(?:[ -]?\d){12,18}/g, (r) => {
    const d = r.replace(/[ -]/g, '');
    return d.length >= 13 && luhn(d) ? `••••${d.slice(-4)}` : r;
  });
}

// ───────────────────────────── Making a card ─────────────────────────────

/** The name printed on the card: letters, spaces, dots, dashes and apostrophes, 2–26 characters, upper case. */
export function nameOnCardOf(v: unknown): string | null {
  const s = String(v ?? '').normalize('NFKD').replace(/[̀-ͯ]/g, '').replace(/\s+/g, ' ').trim().toUpperCase();
  return /^[A-Z][A-Z .'-]{1,25}$/.test(s) ? s : null;
}

export const colourOf = (v: unknown): CardColour => (CARD_COLOURS.includes(v as CardColour) ? (v as CardColour) : 'ocean');

/** Starting limits: one purchase up to half the day's limit, the day up to the level's daily limit. */
export function defaultLimits(levelDailyMinor: number): CardLimits {
  return { perTxMinor: Math.max(1, Math.floor(levelDailyMinor / 2)), dailyMinor: levelDailyMinor };
}

/** Limits a person sets must be whole, positive, one purchase ≤ the day, and the day ≤ their level. */
export function validLimits(l: unknown, levelDailyMinor: number): l is CardLimits {
  const x = l as CardLimits;
  return !!x && isMinor(x.perTxMinor) && isMinor(x.dailyMinor) && x.perTxMinor > 0 && x.dailyMinor > 0
    && x.perTxMinor <= x.dailyMinor && x.dailyMinor <= levelDailyMinor;
}

// ───────────────────────────── Each purchase ─────────────────────────────

export interface CardForDecision {
  status: CardStatus;
  currency: string;
  limits: CardLimits;
  /** Online purchases allowed. */
  online: boolean;
  /** Purchases at shops outside the home country allowed. */
  abroad: boolean;
  homeCountry: string;
  /** Today's card spending. */
  spend?: { day?: string; minor?: number } | null;
  /** Money set aside on the card (card pocket). */
  pocketMinor: number;
  /** After the pocket runs out, also spend from the Oneova balance. */
  spendFromBalance: boolean;
}

export interface PurchaseAsk {
  amountMinor: number;
  currency: string;
  online: boolean;
  merchantCountry: string | null;
}

export interface Decision {
  approve: boolean;
  reason: string;
  fromPocket: number;
  fromBalance: number;
}

const no = (reason: string): Decision => ({ approve: false, reason, fromPocket: 0, fromBalance: 0 });

/**
 * Yes or no for one purchase. Anything unexpected says no.
 * [balanceMinor] is the person's available Oneova balance; [levelLeftMinor]
 * is what their level still allows today across all payments.
 */
export function decidePurchase(card: CardForDecision | null, ask: PurchaseAsk, balanceMinor: number, levelLeftMinor: number, nowMs: number): Decision {
  if (!card) return no('card_not_found');
  if (card.status !== 'active') return no(card.status === 'frozen' ? 'card_frozen' : 'card_closed');
  if (!isMinor(ask.amountMinor) || ask.amountMinor <= 0) return no('bad_amount');
  if (ask.currency !== card.currency) return no('currency_mismatch');
  if (ask.online && !card.online) return no('online_off');
  if (ask.merchantCountry && ask.merchantCountry !== card.homeCountry && !card.abroad) return no('abroad_off');
  if (ask.amountMinor > card.limits.perTxMinor) return no('over_tx_limit');
  const today = card.spend?.day === dayKey(nowMs) && isMinor(card.spend?.minor) ? card.spend!.minor! : 0;
  if (today + ask.amountMinor > card.limits.dailyMinor) return no('over_daily_limit');
  if (ask.amountMinor > Math.max(0, levelLeftMinor)) return no('over_level_limit');
  const fromPocket = Math.min(Math.max(0, card.pocketMinor), ask.amountMinor);
  const fromBalance = ask.amountMinor - fromPocket;
  if (fromBalance > 0 && (!card.spendFromBalance || fromBalance > Math.max(0, balanceMinor))) return no('not_enough_money');
  return { approve: true, reason: 'approved', fromPocket, fromBalance };
}

/** Plain words for the purchase list. */
export const DECLINE_TEXT: Record<string, string> = {
  card_frozen: 'Card was frozen',
  card_closed: 'Card was closed',
  online_off: 'Online purchases are off for this card',
  abroad_off: 'Purchases abroad are off for this card',
  over_tx_limit: 'Above this card’s limit for one purchase',
  over_daily_limit: 'Above this card’s daily limit',
  over_level_limit: 'Above what you can pay today',
  not_enough_money: 'Not enough money for this card',
  currency_mismatch: 'This card can’t pay in that currency',
  bad_amount: 'Amount not accepted',
  card_not_found: 'Unknown card',
  error: 'Something went wrong, so the purchase was refused',
};

// ───────────────────────────── Ledger lines ─────────────────────────────

/** System accounts (ledger only): the card's pocket, money held for open purchases, and what the partner is owed. */
export const pocketAccount = (cardId: string) => `cardpocket:${cardId}`;
export const holdAccount = (cardId: string) => `cardhold:${cardId}`;
export const partnerAccount = (partner: PartnerId) => `cardpartner:${partner}`;

/** Top up the card pocket from the balance (or move it back with a negative amount). */
export function pocketLines(uid: string, cardId: string, currency: string, amountMinor: number): LedgerLine[] {
  return [
    { account: `user:${uid}`, currency, amountMinor: -amountMinor, bucket: 'available' },
    { account: pocketAccount(cardId), currency, amountMinor },
  ];
}

/** A yes to a purchase: the money is held at once, so it can't be spent twice. */
export function holdLines(uid: string, cardId: string, currency: string, fromPocket: number, fromBalance: number): LedgerLine[] {
  const lines: LedgerLine[] = [{ account: holdAccount(cardId), currency, amountMinor: fromPocket + fromBalance }];
  if (fromPocket > 0) lines.push({ account: pocketAccount(cardId), currency, amountMinor: -fromPocket });
  if (fromBalance > 0) lines.push({ account: `user:${uid}`, currency, amountMinor: -fromBalance, bucket: 'available' });
  return lines;
}

export interface Held {
  /** Still held for this purchase. */
  heldMinor: number;
  /** Of the hold, what came from the pocket (returned there first). */
  pocketHeldMinor: number;
}

/**
 * A purchase cancelled before the shop took the money: [amount] (at most what
 * is held) goes back where it came from, pocket part first.
 */
export function returnLines(uid: string, cardId: string, currency: string, amountMinor: number, held: Held): { lines: LedgerLine[]; toPocket: number; toBalance: number } {
  const amt = Math.min(amountMinor, held.heldMinor);
  const toPocket = Math.min(amt, held.pocketHeldMinor);
  const toBalance = amt - toPocket;
  const lines: LedgerLine[] = [{ account: holdAccount(cardId), currency, amountMinor: -amt }];
  if (toPocket > 0) lines.push({ account: pocketAccount(cardId), currency, amountMinor: toPocket });
  if (toBalance > 0) lines.push({ account: `user:${uid}`, currency, amountMinor: toBalance, bucket: 'available' });
  return { lines, toPocket, toBalance };
}

/**
 * The shop took the money. The held amount goes to the partner. If the shop
 * took less, the rest goes back; if it took more, the extra comes from the
 * balance up to [balanceMinor] and any shortfall is flagged for review.
 */
export function settleLines(
  uid: string, cardId: string, partner: PartnerId, currency: string, settledMinor: number, held: Held, balanceMinor: number,
): { lines: LedgerLine[]; shortfallMinor: number; toPocket: number; toBalance: number; extraFromBalance: number } {
  const lines: LedgerLine[] = [];
  let toPocket = 0;
  let toBalance = 0;
  let extraFromBalance = 0;
  let shortfallMinor = 0;
  const fromHold = Math.min(settledMinor, held.heldMinor);
  if (fromHold > 0) {
    lines.push({ account: holdAccount(cardId), currency, amountMinor: -fromHold });
  }
  if (settledMinor < held.heldMinor) {
    const back = returnLines(uid, cardId, currency, held.heldMinor - settledMinor, { heldMinor: held.heldMinor - settledMinor, pocketHeldMinor: held.pocketHeldMinor });
    lines.push(...back.lines);
    toPocket = back.toPocket;
    toBalance = back.toBalance;
  } else if (settledMinor > held.heldMinor) {
    const extra = settledMinor - held.heldMinor;
    extraFromBalance = Math.min(extra, Math.max(0, balanceMinor));
    shortfallMinor = extra - extraFromBalance;
    if (extraFromBalance > 0) lines.push({ account: `user:${uid}`, currency, amountMinor: -extraFromBalance, bucket: 'available' });
  }
  const paid = fromHold + extraFromBalance;
  if (paid > 0) lines.push({ account: partnerAccount(partner), currency, amountMinor: paid });
  return { lines: merge(lines), shortfallMinor, toPocket, toBalance, extraFromBalance };
}

/** A shop refund after it took the money: back into the Oneova balance. */
export function refundLines(uid: string, partner: PartnerId, currency: string, amountMinor: number): LedgerLine[] {
  return [
    { account: partnerAccount(partner), currency, amountMinor: -amountMinor },
    { account: `user:${uid}`, currency, amountMinor, bucket: 'available' },
  ];
}

/** Adds lines for the same account and bucket together, dropping zeros. */
function merge(lines: LedgerLine[]): LedgerLine[] {
  const out = new Map<string, LedgerLine>();
  for (const l of lines) {
    const k = `${l.account}|${l.currency}|${l.bucket ?? ''}`;
    const cur = out.get(k);
    if (cur) cur.amountMinor += l.amountMinor;
    else out.set(k, { ...l });
  }
  return [...out.values()].filter((l) => l.amountMinor !== 0);
}

// ───────────────────────────── Approval ─────────────────────────────

export type CardAction = 'create' | 'details' | 'unfreeze' | 'limits' | 'pocket_in' | 'pocket_out' | 'close';

export const CARD_ACTIONS: CardAction[] = ['create', 'details', 'unfreeze', 'limits', 'pocket_in', 'pocket_out', 'close'];

export interface CardActionTerms {
  uid: string;
  actionId: string;
  action: CardAction;
  cardId: string;
  mode: MoneyMode;
  /** What the action changes (amount, limits, colour, name), fixed by the server. */
  params: Record<string, unknown>;
  challenge: string;
}

/** What the phone signs (after face or fingerprint) to approve exactly this card action. */
export function cardActionPayload(t: CardActionTerms): Buffer {
  return Buffer.from(canonicalJson({ v: 1, purpose: 'card', ...t }), 'utf8');
}

/** A large top-up of the card pocket needs a phone past its new-phone wait, like a large payment. */
export const needsStrongApproval = (action: CardAction, amountMinor: number, levelDailyMinor: number) =>
  action === 'pocket_in' && amountMinor > levelDailyMinor / 2;

// ───────────────────────────── Partner messages ─────────────────────────────

/** HMAC-SHA256 of the raw body (hex), compared in constant time. */
export function hmacValid(secret: string | null, rawBody: Buffer, signature: string | undefined): boolean {
  if (!secret || !signature) return false;
  const expected = crypto.createHmac('sha256', secret).update(rawBody).digest('hex');
  const sig = signature.replace(/^sha256=/, '').trim().toLowerCase();
  if (!/^[0-9a-f]{64}$/.test(sig)) return false;
  return crypto.timingSafeEqual(Buffer.from(expected, 'hex'), Buffer.from(sig, 'hex'));
}

export const header = (h: Record<string, string | string[] | undefined>, name: string): string | undefined => {
  const v = h[name.toLowerCase()];
  return Array.isArray(v) ? v[0] : v;
};
