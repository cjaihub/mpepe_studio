/**
 * One Oneova account for money: rules with no I/O, so they are unit tested.
 *
 *   - Levels and daily limits (the plan's table, in US dollars; converted to
 *     the local currency with the stored rate).
 *   - Quiet risk checks: most payments just go; a few ask for the stronger
 *     approval (a phone past its new-phone wait); a few are stopped.
 *   - What the phone signs to approve a payment (face or fingerprint inside the
 *     secure chip): every detail of the payment, so a changed amount or
 *     receiver makes the signature useless.
 *   - The Oneova code: who to pay, sealed by Oneova's key in Google's locked
 *     key store. It holds no money, no password and no personal details.
 */
import * as crypto from 'crypto';
import { canonicalJson } from './devicesLogic';
import { exponent, toMinor } from '../payments/provider';
import { MoneyMode } from './payLogic';

// ───────────────────────────── Levels and limits ─────────────────────────────

export type Level = 'basic' | 'verified' | 'trusted';

/** US dollars per day (pay a person or shop, withdraw) and the most kept in balance. */
export const LIMITS_USD: Record<Level, { payPerDay: number; keep: number; withdrawPerDay: number }> = {
  basic: { payPerDay: 50, keep: 0, withdrawPerDay: 0 },
  verified: { payPerDay: 300, keep: 500, withdrawPerDay: 200 },
  trusted: { payPerDay: 1000, keep: 2000, withdrawPerDay: 1000 },
};

export const TRUSTED_AFTER_MS = 30 * 24 * 3600_000;

/** Basic → verified (ID and selfie approved) → trusted (verified 30 days, nothing on hold). */
export function levelFor(p: { kycStatus?: unknown; verifiedAtMs?: number | null; holds?: unknown[] | null }, now = Date.now()): Level {
  if (p.kycStatus !== 'verified') return 'basic';
  const since = p.verifiedAtMs ?? null;
  if (since != null && now - since >= TRUSTED_AFTER_MS && !(p.holds?.length)) return 'trusted';
  return 'verified';
}

/** A dollar limit in [currency] minor units, rounded down; null when there is no rate. */
export function usdLimitMinor(usd: number, currency: string, unitsPerUsd: number | null): number | null {
  if (unitsPerUsd == null || !(unitsPerUsd > 0)) return null;
  if (usd <= 0) return 0;
  const exact = toMinor(usd * unitsPerUsd, currency);
  return Math.max(0, Math.floor(exact));
}

// ───────────────────────────── Quiet risk checks ─────────────────────────────

export type RiskDecision = { decision: 'ok' | 'step_up' | 'block'; reason?: string };

export interface RiskInput {
  amountMinor: number;
  dailyLimitMinor: number;
  sentTodayMinor: number;
  sendsLastTenMin: number;
  firstTimeReceiver: boolean;
  accountAgeMs: number;
}

/**
 * Most payments pass with no extra step. Large ones, or a first payment of a
 * good size to someone new, need the stronger approval; too many in a short
 * time or going over the day's limit are stopped.
 */
export function riskCheck(r: RiskInput): RiskDecision {
  if (!Number.isSafeInteger(r.amountMinor) || r.amountMinor <= 0) return { decision: 'block', reason: 'bad_amount' };
  if (r.sentTodayMinor + r.amountMinor > r.dailyLimitMinor) return { decision: 'block', reason: 'over_daily_limit' };
  if (r.sendsLastTenMin >= 8) return { decision: 'block', reason: 'too_fast' };
  const half = r.dailyLimitMinor / 2;
  if (r.amountMinor > half) return { decision: 'step_up', reason: 'large' };
  if (r.firstTimeReceiver && r.amountMinor > r.dailyLimitMinor / 5) return { decision: 'step_up', reason: 'new_receiver' };
  if (r.accountAgeMs < 24 * 3600_000 && r.amountMinor > r.dailyLimitMinor / 5) return { decision: 'step_up', reason: 'new_account' };
  return { decision: 'ok' };
}

/** Plain words for a stopped payment. */
export function riskText(reason: string | undefined, limitText: string): string {
  switch (reason) {
    case 'over_daily_limit':
      return `That's over what you can send today (${limitText}). Verify your identity to send more.`;
    case 'too_fast':
      return 'Too many payments in a few minutes. Wait a little and try again.';
    default:
      return 'This payment can’t go through. Check the amount and try again.';
  }
}

// ───────────────────────────── Approval ─────────────────────────────

export interface SendTerms {
  uid: string;
  sendId: string;
  toUid: string;
  amountMinor: number;
  currency: string;
  mode: MoneyMode;
  challenge: string;
  /** Only when the receiver uses another currency: what they get (signed too). */
  receiveMinor?: number;
  receiveCurrency?: string;
}

/** What the payer's phone signs (after face or fingerprint) to approve exactly this payment. */
export function sendPayload(t: SendTerms): Buffer {
  return Buffer.from(canonicalJson({ v: 1, purpose: 'send', ...t }), 'utf8');
}

/** Can [receiver] get [amount] more without going over the most kept in balance? (real money only) */
export function fitsKeepLimit(mode: MoneyMode, balanceAfterMinor: number, keepLimitMinor: number | null): boolean {
  if (mode === 'test') return true;
  return keepLimitMinor != null && balanceAfterMinor <= keepLimitMinor;
}

// ───────────────────────────── Oneova code ─────────────────────────────

export const PAY_CODE_LINK = 'https://oneova.site/pay/';
const CODE_ID = /^[A-Za-z0-9_-]{16}$/;
const SIG = /^[A-Za-z0-9_-]{80,120}$/;

/** The bytes Oneova's key seals for one code. */
export const codeSealData = (codeId: string) => Buffer.from(`oneova-pay-code|v1|${codeId}`, 'utf8');

export const newCodeId = () => crypto.randomBytes(12).toString('base64url');

/** `OV1.<code id>.<seal>`: what goes in the QR, the link and the pay file. */
export const codeString = (codeId: string, seal: Buffer) => `OV1.${codeId}.${seal.toString('base64url')}`;

/** Reads a code from a scan, a link or a pay file's text; null when it isn't an Oneova code. */
export function parseCode(scanned: unknown): { codeId: string; seal: Buffer } | null {
  let s = String(scanned ?? '').trim();
  if (s.startsWith(PAY_CODE_LINK)) s = s.slice(PAY_CODE_LINK.length).split(/[?#/]/)[0];
  const m = /^OV1\.([A-Za-z0-9_-]+)\.([A-Za-z0-9_-]+)$/.exec(s);
  if (!m || !CODE_ID.test(m[1]) || !SIG.test(m[2])) return null;
  return { codeId: m[1], seal: Buffer.from(m[2], 'base64url') };
}

/**
 * Checks the seal with Oneova's public key: a changed letter or a code made
 * anywhere else fails. Returns the code id, or null.
 */
export function verifyCode(scanned: unknown, publicKeyPem: string): string | null {
  const c = parseCode(scanned);
  if (!c || !publicKeyPem) return null;
  try {
    return crypto.verify('sha256', codeSealData(c.codeId), { key: publicKeyPem, dsaEncoding: 'der' }, c.seal) ? c.codeId : null;
  } catch {
    return null;
  }
}

/** An @name as typed: lower case, no @; null when it can't be a name. */
export function handleOf(v: unknown): string | null {
  const h = String(v ?? '').trim().replace(/^@/, '').toLowerCase();
  return /^[a-z0-9._]{2,30}$/.test(h) ? h : null;
}

// ───────────────────────────── Between currencies ─────────────────────────────

/**
 * 1 of [from] in [to], from the stored "1 USD = x" rates. Null when a rate is
 * missing or broken: sending between those currencies pauses.
 */
export function crossRate(fromPerUsd: number | null, toPerUsd: number | null): number | null {
  if (!fromPerUsd || !toPerUsd || !Number.isFinite(fromPerUsd) || !Number.isFinite(toPerUsd) || fromPerUsd <= 0 || toPerUsd <= 0) return null;
  return toPerUsd / fromPerUsd;
}

/** What [amountMinor] of [from] becomes in [to], rounded down so Oneova never makes money up. */
export function convertDown(amountMinor: number, from: string, to: string, rate: number): number {
  const v = (amountMinor / 10 ** exponent(from)) * rate * 10 ** exponent(to);
  return Math.floor(v + 1e-9);
}

/** What the payer sends in [from] so the receiver gets exactly [receiveMinor] of [to] (rounded up). */
export function payForReceive(receiveMinor: number, from: string, to: string, rate: number): number {
  const v = (receiveMinor / 10 ** exponent(to) / rate) * 10 ** exponent(from);
  return Math.ceil(v - 1e-9);
}

/** A short rate for people to read: 1 KES = 0.0077 USD, 1 USD = 129.5 KES. */
export function shownRate(rate: number): number {
  return Number(rate.toPrecision(rate >= 1 ? 6 : 4));
}
