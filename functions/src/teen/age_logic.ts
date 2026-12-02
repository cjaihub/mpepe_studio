/**
 * Teen accounts: pure age rules (no Firebase), so they can be unit tested.
 *
 * Oneova is for people aged 13 and over (Play target audience 13–15, 16–17,
 * 18+). The birth date is asked once with a neutral screen (it doesn't say
 * what age is needed), then the server decides the band:
 *
 *   under13  → no account (signed out, told to come back later)
 *   teen13   → 13–15: strongest protections, settings locked unless a linked
 *              parent changes them
 *   teen16   → 16–17: same safety defaults, can go live and message people
 *              they follow
 *   adult    → 18+: everything
 *
 * Money (wallet cash, top-ups, withdrawals, transfers, shop payments), coins
 * and gifts are 18+ only, which also matches the ID checks for withdrawals.
 */

export type AgeBand = 'under13' | 'teen13' | 'teen16' | 'adult';

export interface BirthDate { year: number; month: number; day: number }

/** Whole years between the birth date and `now` (UTC calendar dates). */
export function ageOn(b: BirthDate, now: Date): number {
  let age = now.getUTCFullYear() - b.year;
  const m = now.getUTCMonth() + 1;
  if (m < b.month || (m === b.month && now.getUTCDate() < b.day)) age -= 1;
  return age;
}

/** Throws a plain Error with a person-friendly message when the date is not real. */
export function checkBirthDate(raw: unknown, now: Date): BirthDate {
  const r = (raw ?? {}) as Record<string, unknown>;
  const year = Number(r.year), month = Number(r.month), day = Number(r.day);
  if (![year, month, day].every(Number.isInteger)) throw new Error('Enter your full birth date.');
  const d = new Date(Date.UTC(year, month - 1, day));
  if (d.getUTCFullYear() !== year || d.getUTCMonth() !== month - 1 || d.getUTCDate() !== day) {
    throw new Error('That date does not exist. Check the day and month.');
  }
  if (d.getTime() > now.getTime()) throw new Error('Your birth date can’t be in the future.');
  if (year < now.getUTCFullYear() - 120) throw new Error('Check the year you entered.');
  return { year, month, day };
}

export function bandFor(age: number): AgeBand {
  if (age < 13) return 'under13';
  if (age < 16) return 'teen13';
  if (age < 18) return 'teen16';
  return 'adult';
}

export const isTeen = (b: AgeBand | null | undefined) => b === 'teen13' || b === 'teen16';

/** Things the app can do, checked on the server and mirrored in the app. */
export type Capability =
  | 'money'         // wallet cash: top-up, withdraw, transfer, shop/QR pay
  | 'coins'         // buy coins, send or receive gifts
  | 'goLive'        // host a live stream
  | 'matureContent' // see or post 18+ content
  | 'dmStrangers'   // be messaged by people they don't follow
  | 'publicProfile';// have a public profile

/**
 * What each band may do by default. A missing band (birth date not given yet)
 * is treated like the strictest teen band until the person answers, so old
 * accounts can't skip the question to reach money features.
 */
export function allowed(band: AgeBand | null | undefined, cap: Capability): boolean {
  if (band === 'adult') return true;
  if (band === 'teen16') return cap === 'goLive' || cap === 'publicProfile';
  return false;
}

/** Defaults written to the teen's own settings when the band is first set. */
export function teenDefaults(band: AgeBand): Record<string, unknown> | null {
  if (band === 'teen13') {
    return { privateAccount: true, dmFrom: 'following', hideMatureContent: true, dailyLimitMinutes: 60, quietHours: { start: '22:00', end: '07:00' } };
  }
  if (band === 'teen16') {
    return { privateAccount: true, dmFrom: 'following', hideMatureContent: true, dailyLimitMinutes: null, quietHours: { start: '23:00', end: '06:00' } };
  }
  return null;
}

/** Settings a 13–15 teen can't loosen on their own (a linked parent can). */
export const PARENT_LOCKED = ['privateAccount', 'dmFrom', 'hideMatureContent', 'dailyLimitMinutes', 'quietHours'] as const;

/** Six-character parent code without look-alike letters. */
export function parentCode(rand: () => number = Math.random): string {
  const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  let s = '';
  for (let i = 0; i < 6; i++) s += chars[Math.floor(rand() * chars.length)];
  return s;
}

export const PARENT_CODE_TTL_MS = 24 * 3600 * 1000;

/**
 * A Google Play coin purchase that has been paid. What happens depends on the
 * buyer's age, so money is never kept for coins we won't give:
 *   credit            18+: add the coins and finish the purchase.
 *   wait_for_birthday no birthday yet: keep the purchase open (not finished)
 *                     and ask for the birthday. 18+ → coins are added;
 *                     under 18 → refunded. If they never answer, Google Play
 *                     refunds an unfinished purchase on its own after 3 days.
 *   refund            under 18: refund it through Google Play straight away.
 */
export type CoinPurchaseStep = 'credit' | 'wait_for_birthday' | 'refund';

export function coinPurchaseStep(band: AgeBand | null | undefined): CoinPurchaseStep {
  if (band === 'adult') return 'credit';
  if (band == null) return 'wait_for_birthday';
  return 'refund';
}

/** Google Play refunds a purchase nobody finishes within this many days. */
export const PLAY_UNFINISHED_REFUND_DAYS = 3;

/**
 * Someone tries to send a gift. What happens depends on the receiver's age:
 *   deliver        18+: the gift goes through.
 *   ask_birthday   no birthday yet: the gift is NOT sent and the sender keeps
 *                  their coins; the receiver gets a note asking for their
 *                  birthday so the next gift reaches them.
 *   cannot_receive under 18: the gift is not sent, the sender keeps their coins.
 */
export type GiftReceiverStep = 'deliver' | 'ask_birthday' | 'cannot_receive';

export function giftReceiverStep(band: AgeBand | null | undefined): GiftReceiverStep {
  if (band === 'adult') return 'deliver';
  if (band == null) return 'ask_birthday';
  return 'cannot_receive';
}
