/**
 * Buying coins on oneova.site: the rules, no I/O.
 *
 * Settings live in `app_config/web_coins` (edited on oneova.site/admin):
 * ```
 * {
 *   enabled: true,
 *   bonusPct: 10,                       // extra coins on the web (Play keeps ~15%)
 *   prices: { KES: { coins_70: 15000, ... }, NGN: {...} },   // minor units
 *   dailyLimitMinor: { KES: 2000000 },  // per person, last 24 hours
 *   seller: 'Oneova, by Aboul Tuyizere',
 * }
 * ```
 * A pack with no price in the buyer's currency is simply not sold there.
 * Coins come from the shared pack table (same packs as Google Play).
 */
import { COIN_PACKS } from './packs';

export const DEFAULT_SELLER = 'Oneova, by Aboul Tuyizere';
export const DEFAULT_BONUS_PCT = 10;
export const MAX_BONUS_PCT = 50;

export interface WebCoinsConfig {
  enabled: boolean;
  bonusPct: number;
  prices: Record<string, Record<string, number>>;
  dailyLimitMinor: Record<string, number>;
  seller: string;
}

const isMinor = (v: unknown): v is number => typeof v === 'number' && Number.isSafeInteger(v) && v > 0;
const CUR = /^[A-Z]{3}$/;

/** Reads the admin doc defensively: anything odd is dropped, never trusted. */
export function parseWebCoinsConfig(raw: unknown): WebCoinsConfig {
  const m = (raw && typeof raw === 'object' ? raw : {}) as Record<string, unknown>;
  const bonus = Number(m.bonusPct);
  const prices: Record<string, Record<string, number>> = {};
  if (m.prices && typeof m.prices === 'object') {
    for (const [cur, table] of Object.entries(m.prices as Record<string, unknown>)) {
      if (!CUR.test(cur) || !table || typeof table !== 'object') continue;
      const row: Record<string, number> = {};
      for (const [pack, minor] of Object.entries(table as Record<string, unknown>)) {
        if (COIN_PACKS[pack] != null && isMinor(minor)) row[pack] = minor;
      }
      if (Object.keys(row).length) prices[cur] = row;
    }
  }
  const limits: Record<string, number> = {};
  if (m.dailyLimitMinor && typeof m.dailyLimitMinor === 'object') {
    for (const [cur, v] of Object.entries(m.dailyLimitMinor as Record<string, unknown>)) {
      if (CUR.test(cur) && isMinor(v)) limits[cur] = v;
    }
  }
  const seller = typeof m.seller === 'string' && m.seller.trim() ? m.seller.trim().slice(0, 80) : DEFAULT_SELLER;
  return {
    enabled: m.enabled === true,
    bonusPct: Number.isFinite(bonus) ? Math.min(MAX_BONUS_PCT, Math.max(0, Math.floor(bonus))) : DEFAULT_BONUS_PCT,
    prices,
    dailyLimitMinor: limits,
    seller,
  };
}

/** Coins a web buyer gets for a pack: the Play coins plus the web bonus (rounded down). */
export function webCoinsFor(packId: string, bonusPct: number): number | null {
  const base = COIN_PACKS[packId];
  if (base == null) return null;
  return base + Math.floor((base * Math.max(0, Math.min(MAX_BONUS_PCT, bonusPct))) / 100);
}

/** Price of a pack in a currency, or null when it isn't sold there. */
export function webCoinPrice(cfg: WebCoinsConfig, currency: string, packId: string): number | null {
  return cfg.prices[currency]?.[packId] ?? null;
}

/** The packs a buyer in [currency] can see, cheapest first. */
export function webCoinMenu(cfg: WebCoinsConfig, currency: string) {
  const row = cfg.prices[currency] ?? {};
  return Object.entries(row)
    .map(([packId, amountMinor]) => ({ packId, amountMinor, coins: webCoinsFor(packId, cfg.bonusPct)!, baseCoins: COIN_PACKS[packId] }))
    .sort((a, b) => a.amountMinor - b.amountMinor);
}

/**
 * Would this purchase go over the person's 24-hour limit? [spentMinor] is what
 * they already paid (or are paying) for coins in that currency in the last day.
 * No limit set for the currency = no web coin sales there (safe default).
 */
export function overDailyLimit(cfg: WebCoinsConfig, currency: string, spentMinor: number, amountMinor: number): boolean {
  const limit = cfg.dailyLimitMinor[currency];
  if (!limit) return true;
  return spentMinor + amountMinor > limit;
}
