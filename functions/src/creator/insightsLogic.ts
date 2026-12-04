/**
 * Pure rules for the Dashboard counters (docs/plans/DASHBOARD_PLAN.md, step 3).
 * Only totals are kept: never a list of who watched or who follows.
 */

/** Where a play came from. Anything else counts as 'other'. */
export const SOURCES = ['forYou', 'following', 'profile', 'search', 'share', 'other'] as const;
export type Source = (typeof SOURCES)[number];

export function normSource(raw: unknown): Source {
  return (SOURCES as readonly string[]).includes(String(raw)) ? (raw as Source) : 'other';
}

/**
 * Where in the clip someone stopped, in 5% steps: 's00' (first 5%) to 's19'
 * (last 5%), or 'done' when they watched at least 90%.
 */
export function stopKey(watchMs: number, durationMs: number): string {
  if (!(durationMs > 0)) return 's00';
  const f = watchMs / durationMs;
  if (f >= 0.9) return 'done';
  const step = Math.max(0, Math.min(19, Math.floor(f * 20)));
  return `s${String(step).padStart(2, '0')}`;
}

/** 'h00'..'h23' for the UTC hour of [d]. The app shifts it to the creator's own time. */
export const hourKey = (d: Date) => `h${String(d.getUTCHours()).padStart(2, '0')}`;

/** Age groups shown to creators. Under 13 has no account, so it never appears. */
export function ageGroup(birth: unknown, now: Date): string | null {
  const b = birth as { year?: unknown; month?: unknown; day?: unknown } | null;
  const y = Number(b?.year), m = Number(b?.month), dd = Number(b?.day);
  if (!Number.isInteger(y) || !Number.isInteger(m) || !Number.isInteger(dd)) return null;
  let age = now.getUTCFullYear() - y;
  if (now.getUTCMonth() + 1 < m || (now.getUTCMonth() + 1 === m && now.getUTCDate() < dd)) age--;
  if (age < 13 || age > 120) return null;
  if (age < 18) return '13-17';
  if (age < 25) return '18-24';
  if (age < 35) return '25-34';
  if (age < 45) return '35-44';
  return '45+';
}

const code2 = (v: unknown) => (typeof v === 'string' && /^[A-Za-z]{2}$/.test(v.trim()) ? v.trim().toUpperCase() : null);

/** A person's country code from their profile, whichever field the app saved it in. */
export function countryOf(user: Record<string, unknown> | undefined): string | null {
  if (!user) return null;
  const loc = (user.location ?? user.locationData) as Record<string, unknown> | undefined;
  return code2(user.countryCode) ?? code2(loc?.countryCode) ?? code2(user.country) ?? null;
}

/** A person's app language ('en', 'sw', …). */
export function languageOf(user: Record<string, unknown> | undefined): string | null {
  const v = user?.preferredLanguage ?? user?.language;
  if (typeof v !== 'string') return null;
  const l = v.trim().toLowerCase().split(/[-_]/)[0];
  return /^[a-z]{2,3}$/.test(l) ? l : null;
}

/** Field paths to change in creator_audience/{uid} for one follower. */
export function audienceFields(
  user: Record<string, unknown> | undefined,
  birth: unknown,
  now: Date,
): string[] {
  const out = ['total'];
  const c = countryOf(user);
  const l = languageOf(user);
  const a = ageGroup(birth, now);
  out.push(`country.${c ?? 'unknown'}`, `lang.${l ?? 'unknown'}`, `age.${a ?? 'unknown'}`);
  return out;
}

/** Fewer people than this in a group are shown as "Other", so nobody can be picked out. */
export const MIN_GROUP = 10;
/** Groups are shown only once this many followers are counted. */
export const MIN_AUDIENCE = 100;
