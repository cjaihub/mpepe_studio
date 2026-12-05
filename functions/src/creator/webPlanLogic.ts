/**
 * Premium bought on oneova.site as prepaid time (M-Pesa and mobile money can't
 * renew by themselves). The rules, no I/O.
 *
 * Settings: `app_config/web_premium` (edited on oneova.site/admin)
 * ```
 * { enabled: true, prices: { KES: { plus_1: 30000, plus_12: 300000, pro_1: ..., biz_12: ... } } }
 * ```
 * A person's plan comes from two places, each kept on its own:
 *   play_plans/{uid}  Google Play subscription (auto-renew)
 *   web_plans/{uid}   prepaid time bought on the web
 * `subscriptions/{uid}` (what the app reads) is always [pickPlan] of the two.
 */
export type PaidPlan = 'plus' | 'pro' | 'biz';
export const PLAN_RANK: Record<string, number> = { free: 0, plus: 1, pro: 2, biz: 3 };
export const WEB_TERMS = [1, 12] as const;

export interface WebPremiumConfig {
  enabled: boolean;
  prices: Record<string, Record<string, number>>;
}

/** 'pro_12' → { plan: 'pro', months: 12 }. */
export function parseWebPlanId(id: string): { plan: PaidPlan; months: number } | null {
  const m = /^(plus|pro|biz)_(1|12)$/.exec(String(id));
  return m ? { plan: m[1] as PaidPlan, months: Number(m[2]) } : null;
}

export function parseWebPremiumConfig(raw: unknown): WebPremiumConfig {
  const m = (raw && typeof raw === 'object' ? raw : {}) as Record<string, unknown>;
  const prices: Record<string, Record<string, number>> = {};
  if (m.prices && typeof m.prices === 'object') {
    for (const [cur, table] of Object.entries(m.prices as Record<string, unknown>)) {
      if (!/^[A-Z]{3}$/.test(cur) || !table || typeof table !== 'object') continue;
      const row: Record<string, number> = {};
      for (const [id, v] of Object.entries(table as Record<string, unknown>)) {
        if (parseWebPlanId(id) && typeof v === 'number' && Number.isSafeInteger(v) && v > 0) row[id] = v;
      }
      if (Object.keys(row).length) prices[cur] = row;
    }
  }
  return { enabled: m.enabled === true, prices };
}

/** Adds calendar months in UTC (31 Jan + 1 month → last day of Feb). */
export function addMonths(ms: number, months: number): number {
  const d = new Date(ms);
  const day = d.getUTCDate();
  d.setUTCDate(1);
  d.setUTCMonth(d.getUTCMonth() + months);
  const last = new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth() + 1, 0)).getUTCDate();
  d.setUTCDate(Math.min(day, last));
  return d.getTime();
}

export interface PlanRecord { plan: string; expiresAtMs: number | null; active?: boolean }

const isActive = (p: PlanRecord | null | undefined, now: number) =>
  !!p && p.plan !== 'free' && p.active !== false && (p.expiresAtMs ?? 0) > now;

/**
 * Can this person buy [planId] on the web now, and until when would it run?
 * Same plan: the time is added to the end. A different plan while web time is
 * still running is refused (no mixing; they can buy it once the current one ends).
 */
export function webPlanPurchase(current: PlanRecord | null, planId: string, now: number):
  { ok: true; plan: PaidPlan; months: number; startsAtMs: number; expiresAtMs: number } | { ok: false; reason: string } {
  const p = parseWebPlanId(planId);
  if (!p) return { ok: false, reason: 'Unknown plan.' };
  if (isActive(current, now) && current!.plan !== p.plan) {
    return { ok: false, reason: `You already have ${cap(current!.plan)} until ${new Date(current!.expiresAtMs!).toISOString().slice(0, 10)}. Add more ${cap(current!.plan)} time, or pick another plan after it ends.` };
  }
  const startsAtMs = isActive(current, now) ? current!.expiresAtMs! : now;
  return { ok: true, plan: p.plan, months: p.months, startsAtMs, expiresAtMs: addMonths(startsAtMs, p.months) };
}

/**
 * The plan the app shows, from the Play record and the web record:
 * both running → the one that lasts longer (a higher plan wins a tie);
 * one running → that one; none → free (keeping the Play record's details).
 */
export function pickPlan(play: PlanRecord | null, web: PlanRecord | null, now: number): { source: 'play' | 'web' | null; plan: string; expiresAtMs: number | null } {
  const a = isActive(play, now);
  const b = isActive(web, now);
  if (a && b) {
    const pick = web!.expiresAtMs! > play!.expiresAtMs! || (web!.expiresAtMs === play!.expiresAtMs && PLAN_RANK[web!.plan] > PLAN_RANK[play!.plan]) ? 'web' : 'play';
    const r = pick === 'web' ? web! : play!;
    return { source: pick, plan: r.plan, expiresAtMs: r.expiresAtMs };
  }
  if (a) return { source: 'play', plan: play!.plan, expiresAtMs: play!.expiresAtMs };
  if (b) return { source: 'web', plan: web!.plan, expiresAtMs: web!.expiresAtMs };
  return { source: null, plan: 'free', expiresAtMs: null };
}

const cap = (s: string) => s.charAt(0).toUpperCase() + s.slice(1);
