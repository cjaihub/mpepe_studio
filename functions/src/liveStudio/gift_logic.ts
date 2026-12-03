/**
 * LIVE STUDIO v2 — live gifting rules (pure).
 * Viewers spend coins from `wallets/{uid}.balanceCoins`; the host receives
 * HOST_SHARE of it as `pendingCoins` (released by payouts). Catalog prices
 * are server-side only, so the app can never set its own price.
 */

export const GIFT_CATALOG = {
  rose: { label: 'Rose', coins: 1 },
  thumbs: { label: 'Thumbs up', coins: 1 },
  cowrie: { label: 'Cowrie', coins: 1 },
  spark: { label: 'Spark', coins: 2 },
  coffee: { label: 'Coffee', coins: 3 },
  chai: { label: 'Chai', coins: 3 },
  heart: { label: 'Heart', coins: 5 },
  icecream: { label: 'Ice cream', coins: 7 },
  star: { label: 'Star', coins: 10 },
  sunrise: { label: 'Savanna sun', coins: 10 },
  fire: { label: 'Fire', coins: 15 },
  djembe: { label: 'Djembe', coins: 15 },
  balloon: { label: 'Balloons', coins: 20 },
  music: { label: 'Mic drop', coins: 30 },
  kente: { label: 'Kente weave', coins: 30 },
  crown: { label: 'Crown', coins: 50 },
  beads: { label: 'Bead collar', coins: 50 },
  rocket: { label: 'Rocket', coins: 100 },
  baobab: { label: 'Baobab', coins: 100 },
  trophy: { label: 'Trophy', coins: 199 },
  shield: { label: 'Savanna shield', coins: 199 },
  diamond: { label: 'Diamond', coins: 500 },
  car: { label: 'Sports car', coins: 1000 },
  castle: { label: 'Castle', coins: 2500 },
  kilimanjaro: { label: 'Kilimanjaro', coins: 2500 },
  galaxy: { label: 'Galaxy', coins: 5000 },
} as const;

export type GiftId = keyof typeof GIFT_CATALOG;
/** Creator keeps 80% of every gift; Oneova keeps 20%. */
export const HOST_SHARE = 0.8;
export const MAX_QTY = 99;
export const RECENT_GIFTS = 15;

export class GiftError extends Error {}

/** Lifetime coins gifted needed for each gifter level (index = level). Same table in lib/backend/coins/gifter_level.dart. */
export const GIFTER_LEVELS = [0, 50, 200, 500, 1_000, 2_500, 5_000, 10_000, 25_000, 50_000, 100_000, 250_000, 500_000, 1_000_000];

export function gifterLevel(lifetimeCoins: number): number {
  let level = 0;
  for (let i = 0; i < GIFTER_LEVELS.length; i++) if (lifetimeCoins >= GIFTER_LEVELS[i]) level = i;
  return level;
}

export function parseGift(data: unknown): { giftId: GiftId; qty: number } {
  const d = (data && typeof data === 'object' ? data : {}) as Record<string, unknown>;
  if (typeof d.giftId !== 'string' || !(d.giftId in GIFT_CATALOG)) throw new GiftError('Unknown gift.');
  const qty = d.qty === undefined ? 1 : d.qty;
  if (typeof qty !== 'number' || !Number.isInteger(qty) || qty < 1 || qty > MAX_QTY) {
    throw new GiftError(`Send 1–${MAX_QTY} at a time.`);
  }
  return { giftId: d.giftId as GiftId, qty };
}

export function giftPrice(giftId: GiftId, qty: number): { total: number; hostCoins: number } {
  const total = GIFT_CATALOG[giftId].coins * qty;
  return { total, hostCoins: Math.ceil(total * HOST_SHARE) };
}

export interface RecentGift {
  id: string;
  uid: string;
  name: string;
  avatarUrl: string;
  giftId: GiftId;
  qty: number;
  coins: number;
  atMs: number;
  /** Set when the gift went to a guest instead of the host. */
  toUid?: string;
  toName?: string;
}

/** Newest first, capped at RECENT_GIFTS. */
export function pushRecent(list: RecentGift[] | undefined, g: RecentGift): RecentGift[] {
  return [g, ...(Array.isArray(list) ? list : [])].slice(0, RECENT_GIFTS);
}

/**
 * Document id for one gift. With a client [requestId] (one per tap, reused on
 * retry) the same gift always gets the same id, so a retry can't charge twice.
 */
export function giftId(uid: string, requestId: unknown, nowMs: number): string {
  if (typeof requestId === 'string' && /^[A-Za-z0-9_-]{8,80}$/.test(requestId)) return `${uid}_r${requestId}`;
  return `${uid}_${nowMs.toString(36)}`;
}

// ─── Who receives, goals, Sell Live deals, battles (pure) ────────────────────

/**
 * Who a live gift goes to: the host, or someone on stage (co-host / guest).
 * `roleOf` is the recipient's members-doc role (undefined = not a member).
 */
export function pickRecipient(
  toUid: unknown,
  hostId: string,
  senderUid: string,
  roleOf: string | undefined,
): string {
  if (toUid === undefined || toUid === null || toUid === '' || toUid === hostId) return hostId;
  if (typeof toUid !== 'string' || toUid.length > 128) throw new GiftError('Unknown person.');
  if (toUid === senderUid) throw new GiftError('You cannot send a gift to yourself.');
  if (roleOf !== 'coHost' && roleOf !== 'guest') throw new GiftError('That person is not on stage any more.');
  return toUid;
}

export const GOAL_MIN = 10;
export const GOAL_MAX = 1_000_000;

export interface GiftGoal {
  title: string;
  target: number;
  progress: number;
  startedAtMs: number;
  reachedAtMs: number | null;
}

/** Host input for a gift goal: `{title, target}`. */
export function parseGoal(data: unknown, nowMs: number): GiftGoal {
  const d = (data && typeof data === 'object' ? data : {}) as Record<string, unknown>;
  const title = typeof d.title === 'string' ? d.title.trim().replace(/\s+/g, ' ') : '';
  if (title.length < 2 || title.length > 60) throw new GiftError('Say what happens when the goal is reached (2–60 letters).');
  const target = d.target;
  if (typeof target !== 'number' || !Number.isInteger(target) || target < GOAL_MIN || target > GOAL_MAX) {
    throw new GiftError(`The goal must be ${GOAL_MIN}–${GOAL_MAX.toLocaleString('en')} coins.`);
  }
  return { title, target, progress: 0, startedAtMs: nowMs, reachedAtMs: null };
}

/** Goal after a gift of [coins]; `justReached` is true only on the gift that crosses the line. */
export function addToGoal(goal: unknown, coins: number, nowMs: number): { goal: GiftGoal; justReached: boolean } | null {
  if (!goal || typeof goal !== 'object') return null;
  const g = goal as Partial<GiftGoal>;
  if (typeof g.target !== 'number' || typeof g.title !== 'string') return null;
  const before = typeof g.progress === 'number' ? g.progress : 0;
  const progress = before + coins;
  const wasReached = g.reachedAtMs != null;
  const justReached = !wasReached && progress >= g.target;
  return {
    goal: {
      title: g.title,
      target: g.target,
      progress,
      startedAtMs: typeof g.startedAtMs === 'number' ? g.startedAtMs : nowMs,
      reachedAtMs: wasReached ? (g.reachedAtMs as number) : justReached ? nowMs : null,
    },
    justReached,
  };
}

/** Sell Live: "send this gift, get this % off" (`live_streams/{id}.giftDeal`). */
export interface GiftDeal {
  giftId: GiftId;
  percentOff: number;
  validDays: number;
}

export function parseGiftDeal(data: unknown): GiftDeal {
  const d = (data && typeof data === 'object' ? data : {}) as Record<string, unknown>;
  if (typeof d.giftId !== 'string' || !(d.giftId in GIFT_CATALOG)) throw new GiftError('Pick a gift for the deal.');
  const pct = d.percentOff;
  if (typeof pct !== 'number' || !Number.isInteger(pct) || pct < 5 || pct > 50) throw new GiftError('The discount must be 5–50%.');
  const days = d.validDays === undefined ? 7 : d.validDays;
  if (typeof days !== 'number' || !Number.isInteger(days) || days < 1 || days > 30) throw new GiftError('The code must last 1–30 days.');
  return { giftId: d.giftId as GiftId, percentOff: pct, validDays: days };
}

/** Does this gift earn the deal? Bigger gifts than the deal gift count too. */
export function earnsDeal(deal: unknown, giftId: GiftId): GiftDeal | null {
  if (!deal || typeof deal !== 'object') return null;
  const d = deal as Partial<GiftDeal>;
  if (typeof d.giftId !== 'string' || !(d.giftId in GIFT_CATALOG)) return null;
  if (typeof d.percentOff !== 'number' || d.percentOff < 1 || d.percentOff > 90) return null;
  if (GIFT_CATALOG[giftId].coins < GIFT_CATALOG[d.giftId as GiftId].coins) return null;
  return { giftId: d.giftId as GiftId, percentOff: d.percentOff, validDays: typeof d.validDays === 'number' ? d.validDays : 7 };
}

/** One-use discount code: "GIFT" + 8 letters/digits without look-alikes. */
export function dealCode(random: () => number = Math.random): string {
  const abc = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  let s = 'GIFT';
  for (let i = 0; i < 8; i++) s += abc[Math.floor(random() * abc.length) % abc.length];
  return s;
}

export const BATTLE_MS = 5 * 60_000;
export const BATTLE_INVITE_MS = 60_000;

export type BattleStatus = 'invited' | 'on' | 'done' | 'declined' | 'cancelled';

export interface BattleSide {
  uid: string;
  streamId: string;
  name: string;
  avatarUrl: string;
  score: number;
}

/** Which side ('a' | 'b') a live is on, or null. */
export function battleSideOf(b: { a?: { streamId?: string }; b?: { streamId?: string } } | undefined, streamId: string): 'a' | 'b' | null {
  if (b?.a?.streamId === streamId) return 'a';
  if (b?.b?.streamId === streamId) return 'b';
  return null;
}

/** Gifts count while the battle is on and before it ends. */
export function battleCounts(status: unknown, endsAtMs: unknown, nowMs: number): boolean {
  return status === 'on' && typeof endsAtMs === 'number' && nowMs < endsAtMs;
}

/** Winner uid, or null for a draw. */
export function battleWinner(a: BattleSide, b: BattleSide): string | null {
  if (a.score === b.score) return null;
  return a.score > b.score ? a.uid : b.uid;
}

export interface GiftSummary {
  coins: number;
  gifts: number;
  gifters: number;
  top: { uid: string; name: string; avatarUrl: string; coins: number }[];
}

/** Totals for the end-of-live summary from the per-gifter rows. */
export function summarize(rows: { uid?: unknown; name?: unknown; avatarUrl?: unknown; coins?: unknown }[], gifts: number): GiftSummary {
  const clean = rows
    .map((r) => ({
      uid: typeof r.uid === 'string' ? r.uid : '',
      name: typeof r.name === 'string' ? r.name : 'Someone',
      avatarUrl: typeof r.avatarUrl === 'string' ? r.avatarUrl : '',
      coins: typeof r.coins === 'number' && r.coins > 0 ? r.coins : 0,
    }))
    .filter((r) => r.uid && r.coins > 0)
    .sort((x, y) => y.coins - x.coins);
  return {
    coins: clean.reduce((s, r) => s + r.coins, 0),
    gifts: Math.max(0, Math.floor(gifts)),
    gifters: clean.length,
    top: clean.slice(0, 5),
  };
}
