/**
 * Scheduled lives — pure rules (no Firestore), shared by lsSchedule and the
 * 5-minute tick. See schedule.ts for the callable and the timer.
 *
 *   live_schedules/{id}               public card: host, title, startAt, status…
 *   live_schedules/{id}/reminders/{uid} viewers who tapped "Remind me"
 *   live_schedules_private/{id}       server-only: platform ingest keys
 */

export const SCHEDULE_MIN_LEAD_MS = 5 * 60_000;
export const SCHEDULE_MAX_LEAD_MS = 30 * 24 * 60 * 60_000;
export const MAX_UPCOMING_PER_HOST = 10;
/** "Starts in 15 minutes" reminder. */
export const REMIND_BEFORE_MS = 15 * 60_000;
/** Not started this long after the planned time → missed. */
export const MISSED_AFTER_MS = 2 * 60 * 60_000;
export const SCHEDULE_TITLE_MAX = 120;
export const SCHEDULE_DESCRIPTION_MAX = 500;

export const SCHEDULE_MODES = ['solo', 'studio', 'game', 'shop'] as const;
export type ScheduleMode = (typeof SCHEDULE_MODES)[number];

/** Platforms whose own API lets Oneova create the scheduled event ahead of time. */
export const API_SCHEDULED_PLATFORMS = ['youtube'] as const;

export type ScheduleStatus = 'upcoming' | 'live' | 'done' | 'missed' | 'cancelled';

export class ScheduleError extends Error {}

export interface ScheduleInput {
  title: string;
  description: string;
  category: string;
  mode: ScheduleMode;
  startAtMs: number;
  coverUrl: string | null;
  audienceMode: 'public' | 'followers';
  platforms: string[];
}

const CONTROL = /[\u0000-\u001f\u007f]/;

function text(v: unknown, max: number, name: string, required: boolean): string {
  const s = typeof v === 'string' ? v.trim() : '';
  if (required && !s) throw new ScheduleError(`Add a ${name}.`);
  if (s.length > max) throw new ScheduleError(`The ${name} is too long (max ${max} characters).`);
  if (CONTROL.test(s.replace(/\n/g, ''))) throw new ScheduleError(`The ${name} has characters that are not allowed.`);
  return s;
}

export function parseScheduleInput(data: unknown, nowMs: number): ScheduleInput {
  const d = (data && typeof data === 'object' && !Array.isArray(data) ? data : {}) as Record<string, unknown>;
  const title = text(d.title, SCHEDULE_TITLE_MAX, 'title', true);
  const description = text(d.description, SCHEDULE_DESCRIPTION_MAX, 'description', false);
  const category = text(d.category, 40, 'category', false) || 'Entertainment';
  const mode = (SCHEDULE_MODES as readonly string[]).includes(d.mode as string) ? (d.mode as ScheduleMode) : 'solo';
  const startAtMs = typeof d.startAtMs === 'number' && Number.isFinite(d.startAtMs) ? Math.round(d.startAtMs) : NaN;
  if (Number.isNaN(startAtMs)) throw new ScheduleError('Pick a start time.');
  if (startAtMs < nowMs + SCHEDULE_MIN_LEAD_MS) throw new ScheduleError('Pick a time at least 5 minutes from now.');
  if (startAtMs > nowMs + SCHEDULE_MAX_LEAD_MS) throw new ScheduleError('You can schedule up to 30 days ahead.');
  const cover = typeof d.coverUrl === 'string' ? d.coverUrl.trim() : '';
  const coverUrl = cover.startsWith('https://') && cover.length <= 2048 ? cover : null;
  const audienceMode = d.audienceMode === 'followers' ? 'followers' : 'public';
  const raw = Array.isArray(d.platforms) ? d.platforms : [];
  const platforms = [...new Set(raw.filter((p): p is string => typeof p === 'string'))].filter((p) =>
    (API_SCHEDULED_PLATFORMS as readonly string[]).includes(p),
  );
  // A followers-only live is never announced on public platforms.
  return { title, description, category, mode, startAtMs, coverUrl, audienceMode, platforms: audienceMode === 'public' ? platforms : [] };
}

export interface ScheduleTimes {
  status: ScheduleStatus;
  startAtMs: number;
  reminded: boolean;
  startNoticeSent: boolean;
}

export type TickAction = 'remind' | 'startNow' | 'missed' | null;

/** What the 5-minute tick should do for one schedule right now. */
export function tickAction(s: ScheduleTimes, nowMs: number): TickAction {
  if (s.status !== 'upcoming') return null;
  if (nowMs - s.startAtMs >= MISSED_AFTER_MS) return 'missed';
  if (nowMs >= s.startAtMs) return s.startNoticeSent ? null : 'startNow';
  if (s.startAtMs - nowMs <= REMIND_BEFORE_MS && !s.reminded) return 'remind';
  return null;
}

/** "in 15 min", "in 2 h", used in notification copy. */
export function startsInLabel(startAtMs: number, nowMs: number): string {
  const min = Math.max(1, Math.round((startAtMs - nowMs) / 60_000));
  if (min < 60) return `in ${min} min`;
  const h = Math.round(min / 60);
  return h < 24 ? `in ${h} h` : `in ${Math.round(h / 24)} days`;
}

/** YouTube privacy for a scheduled broadcast mirrors the Oneova audience. */
export function youtubePrivacy(audienceMode: 'public' | 'followers'): 'public' | 'unlisted' {
  return audienceMode === 'public' ? 'public' : 'unlisted';
}

export function toMs(v: unknown): number | null {
  if (v && typeof v === 'object' && 'toMillis' in v && typeof (v as { toMillis: unknown }).toMillis === 'function') {
    return (v as { toMillis: () => number }).toMillis();
  }
  if (typeof v === 'number') return v;
  return null;
}
