/**
 * Creator insights: daily roll-ups the analytics screens chart.
 *
 *   creator_daily/{authorId}/days/{YYYY-MM-DD}
 *     views, plays, watchMs, completes, likes, comments, shares,
 *     followsGained, followsLost, giftDiamonds
 *   content/{id}: playCount, watchTimeMs, completionCount, giftDiamonds
 *     (viewCount / likeCount / commentCount / shareCount are kept by the app)
 *
 * Fed by triggers on the docs the app already writes (one per person:
 * content_views, content_likes, content_reposts, content comments,
 * relationships, wallet ledger) and by `recordWatchTime`, which the feed calls
 * in small batches with how long each clip was watched. Self-views are skipped.
 *
 * Dashboard counters (docs/plans/DASHBOARD_PLAN.md, step 3), totals only:
 *   creator_daily/{authorId}/days/{day}: also `hours.hHH` (views by UTC hour)
 *     and `src.{source}` (plays by where they came from)
 *   content_daily/{postId}/days/{day}: views, plays, watchMs, completes,
 *     likes, comments, shares, src.{source}; authorId for the read rule
 *   content_stats/{postId}: stop.{s00..s19|done} (where people stopped), authorId
 *   creator_audience/{uid}: followers by country, language, age group
 */
import { onCall, HttpsError } from 'firebase-functions/v2/https';
import { onDocumentCreated, onDocumentDeleted, onDocumentWritten } from 'firebase-functions/v2/firestore';
import { getFirestore, FieldValue } from 'firebase-admin/firestore';
import { audienceFields, hourKey, normSource, stopKey } from './insightsLogic';

const db = () => getFirestore();
const day = (d = new Date()) => d.toISOString().slice(0, 10);

/** `{a: {b: 1}}`-shaped increments for dotted keys like 'hours.h07'. */
function nested(fields: Record<string, number>): Record<string, unknown> {
  const out: Record<string, any> = {};
  for (const [k, v] of Object.entries(fields)) {
    const [a, b] = k.split('.');
    if (b === undefined) out[a] = FieldValue.increment(v);
    else (out[a] ??= {})[b] = FieldValue.increment(v);
  }
  return out;
}


function bump(authorId: string, fields: Record<string, number>, batch?: FirebaseFirestore.WriteBatch) {
  const ref = db().doc(`creator_daily/${authorId}/days/${day()}`);
  const data: Record<string, unknown> = { date: day(), updatedAt: FieldValue.serverTimestamp(), ...nested(fields) };
  return batch ? batch.set(ref, data, { merge: true }) : ref.set(data, { merge: true });
}

/** Adds to one post's counters for today (only its author can read them). */
function bumpPost(contentId: string, authorId: string, fields: Record<string, number>, batch?: FirebaseFirestore.WriteBatch) {
  const ref = db().doc(`content_daily/${contentId}/days/${day()}`);
  const data: Record<string, unknown> = { date: day(), authorId, updatedAt: FieldValue.serverTimestamp(), ...nested(fields) };
  return batch ? batch.set(ref, data, { merge: true }) : ref.set(data, { merge: true });
}

async function authorOf(contentId: string): Promise<string | null> {
  if (!contentId || contentId.includes('/')) return null;
  const c = await db().doc(`content/${contentId}`).get();
  const a = c.get('authorId');
  return typeof a === 'string' && a ? a : null;
}

async function onEngagement(contentId: unknown, actor: unknown, field: string, delta: number) {
  const id = String(contentId ?? '');
  const authorId = await authorOf(id);
  if (!authorId || authorId === actor) return;
  const batch = db().batch();
  bump(authorId, field === 'views' ? { views: delta, [`hours.${hourKey(new Date())}`]: delta } : { [field]: delta }, batch);
  bumpPost(id, authorId, { [field]: delta }, batch);
  await batch.commit();
}

export const insightsOnView = onDocumentCreated('content_views/{id}', async (e) =>
  onEngagement(e.data?.get('contentId'), e.data?.get('userId'), 'views', 1));

export const insightsOnLike = onDocumentCreated('content_likes/{id}', async (e) =>
  onEngagement(e.data?.get('contentId'), e.data?.get('userId'), 'likes', 1));

export const insightsOnUnlike = onDocumentDeleted('content_likes/{id}', async (e) =>
  onEngagement(e.data?.get('contentId'), e.data?.get('userId'), 'likes', -1));

export const insightsOnShare = onDocumentCreated('content_reposts/{id}', async (e) =>
  onEngagement(e.data?.get('contentId'), e.data?.get('userId'), 'shares', 1));

export const insightsOnComment = onDocumentCreated('content/{contentId}/comments/{id}', async (e) =>
  onEngagement(e.params.contentId, e.data?.get('authorId') ?? e.data?.get('userId'), 'comments', 1));

export const insightsOnFollow = onDocumentWritten('relationships/{id}', async (e) => {
  const before = e.data?.before.data();
  const after = e.data?.after.data();
  const was = before?.status === 'accepted';
  const is = after?.status === 'accepted';
  if (was === is) return;
  const target = (after ?? before)?.followingId;
  if (typeof target !== 'string' || !target) return;
  await bump(target, is ? { followsGained: 1 } : { followsLost: 1 });
  const follower = (after ?? before)?.followerId;
  if (typeof follower === 'string' && follower && follower !== target) {
    await changeAudience(target, [follower], is ? 1 : -1);
  }
});

/** Adds (+1) or removes (-1) followers from a creator's audience totals. */
async function changeAudience(creator: string, followers: string[], delta: 1 | -1) {
  if (!followers.length) return;
  const now = new Date();
  const counts: Record<string, number> = {};
  for (let i = 0; i < followers.length; i += 300) {
    const ids = followers.slice(i, i + 300);
    const users = await db().getAll(...ids.map((u) => db().doc(`users/${u}`)));
    const ages = await db().getAll(...ids.map((u) => db().doc(`age_profiles/${u}`)));
    users.forEach((u, k) => {
      for (const f of audienceFields(u.data(), ages[k].get('birth'), now)) counts[f] = (counts[f] ?? 0) + delta;
    });
  }
  await db().doc(`creator_audience/${creator}`).set(
    { ...nested(counts), updatedAt: FieldValue.serverTimestamp() },
    { merge: true },
  );
}

/**
 * Recounts the signed-in creator's audience from scratch (followers made
 * before these counters existed). Up to 5,000 followers, once a day.
 */
export const insightsAudienceRefresh = onCall({ timeoutSeconds: 120, memory: '512MiB' }, async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const ref = db().doc(`creator_audience/${uid}`);
  const cur = await ref.get();
  const last = cur.get('recountedAt')?.toMillis?.() ?? 0;
  if (Date.now() - last < 24 * 3600_000) return { ok: true, skipped: true };
  const rels = await db().collection('relationships')
    .where('followingId', '==', uid).where('status', '==', 'accepted').limit(5000).get();
  const followers = rels.docs.map((d) => d.get('followerId')).filter((f): f is string => typeof f === 'string' && !!f && f !== uid);
  await ref.set({ recountedAt: FieldValue.serverTimestamp() });
  await changeAudience(uid, followers, 1);
  return { ok: true, counted: followers.length, capped: rels.size >= 5000 };
});

export const insightsOnEarning = onDocumentCreated('wallets/{uid}/ledger/{id}', async (e) => {
  const t = e.data?.get('type');
  if (t !== 'live_gift_received' && t !== 'user_gift_received') return;
  const amount = Number(e.data?.get('amount') ?? 0);
  if (!(amount > 0)) return;
  const batch = db().batch();
  bump(e.params.uid, { giftDiamonds: amount }, batch);
  const contentId = e.data?.get('contentId');
  if (typeof contentId === 'string' && contentId && !contentId.includes('/')) {
    batch.set(db().doc(`content/${contentId}`), { giftDiamonds: FieldValue.increment(amount) }, { merge: true });
  }
  await batch.commit();
});

/**
 * Watch time from the feed: [{contentId, watchMs, durationMs}], up to 40 per
 * call. Each item is capped (5 loops, 10 minutes) so nobody can inflate it.
 */
export const recordWatchTime = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const items = Array.isArray(req.data?.items) ? req.data.items.slice(0, 40) : [];
  const valid = items
    .map((i: any) => ({ id: String(i?.contentId ?? ''), watch: Number(i?.watchMs), dur: Number(i?.durationMs), src: normSource(i?.source) }))
    .filter((i: { id: string; watch: number; dur: number }) => i.id && !i.id.includes('/') && i.watch >= 500 && i.dur >= 1000 && i.dur <= 3600_000);
  if (!valid.length) return { ok: true, n: 0 };
  const docs = await db().getAll(...valid.map((i: { id: string }) => db().doc(`content/${i.id}`)));
  const batch = db().batch();
  const perAuthor = new Map<string, Record<string, number>>();
  let n = 0;
  docs.forEach((d, k) => {
    const authorId = d.get('authorId');
    if (!d.exists || typeof authorId !== 'string' || authorId === uid) return;
    const { watch, dur, src } = valid[k];
    const ms = Math.round(Math.min(watch, dur * 5, 600_000));
    const complete = ms >= dur * 0.9 ? 1 : 0;
    bumpPost(d.id, authorId, { plays: 1, watchMs: ms, completes: complete, [`src.${src}`]: 1 }, batch);
    batch.set(db().doc(`content_stats/${d.id}`),
      { authorId, ...nested({ [`stop.${stopKey(Math.min(watch, dur), dur)}`]: 1 }) }, { merge: true });
    batch.update(d.ref, {
      playCount: FieldValue.increment(1), watchTimeMs: FieldValue.increment(ms), completionCount: FieldValue.increment(complete),
      ...(d.get('mediaMetadata.durationMs') ? {} : { 'mediaMetadata.durationMs': Math.round(dur) }),
    });
    const a = perAuthor.get(authorId) ?? { plays: 0, watchMs: 0, completes: 0 };
    a.plays += 1; a.watchMs += ms; a.completes += complete;
    a[`src.${src}`] = (a[`src.${src}`] ?? 0) + 1;
    perAuthor.set(authorId, a);
    n++;
  });
  for (const [authorId, a] of perAuthor) bump(authorId, a, batch);
  if (n) await batch.commit();
  return { ok: true, n };
});
