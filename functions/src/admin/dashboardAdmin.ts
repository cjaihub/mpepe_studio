/**
 * Admin "Dashboard & money" (docs/plans/DASHBOARD_PLAN.md §3), read-only first version.
 *
 *   adminPlatformSummary({ days })        platform totals, per-day series, top creators,
 *                                         money held in wallets, withdrawals waiting
 *   adminAccountLookup({ query, reason }) one account's numbers and money; the reason is
 *                                         required and every lookup goes to admin_audit
 *
 * Admins only (users/{uid}.role == 'admin' or the admin claim). Real data only:
 * creator_daily, wallets, withdrawals, users, content. Nothing here writes money.
 */
import { onCall, HttpsError } from 'firebase-functions/v2/https';
import { getFirestore, FieldValue, Timestamp } from 'firebase-admin/firestore';
import { requireAdmin } from '../guard/protect';

const db = () => getFirestore();
const DIAMOND_USD = 0.01; // same as functions/src/creator/payoutLogic.ts and the app
const SUM_KEYS = ['views', 'plays', 'watchMs', 'completes', 'likes', 'comments', 'shares', 'followsGained', 'followsLost', 'giftDiamonds'] as const;
type Totals = Record<(typeof SUM_KEYS)[number], number>;

const zero = (): Totals => Object.fromEntries(SUM_KEYS.map((k) => [k, 0])) as Totals;
const num = (v: unknown) => (typeof v === 'number' && Number.isFinite(v) ? v : 0);
const dayStr = (d: Date) => d.toISOString().slice(0, 10);
function addInto(t: Totals, d: FirebaseFirestore.DocumentData) {
  for (const k of SUM_KEYS) t[k] += num(d[k]);
}

async function audit(actorUid: string, action: string, targetId: string, reason: string, details: Record<string, unknown> = {}) {
  await db().collection('admin_audit').add({
    actorUid, action, targetType: action.split('.')[0], targetId, reason: reason.slice(0, 300), details, via: 'dashboard',
    at: FieldValue.serverTimestamp(),
  });
}

async function countSince(col: string, field: string, since: Date): Promise<number | null> {
  try {
    return (await db().collection(col).where(field, '>=', Timestamp.fromDate(since)).count().get()).data().count;
  } catch {
    return null; // index missing or mixed field types: show "not available", never a guess
  }
}

export const adminPlatformSummary = onCall({ timeoutSeconds: 120, memory: '512MiB' }, async (req) => {
  const admin = await requireAdmin(req);
  const days = Math.min(90, Math.max(1, Math.floor(num((req.data as any)?.days) || 28)));
  const since = new Date(Date.now() - (days - 1) * 86400_000);
  const from = dayStr(since);

  // Creator totals: creator_daily/{uid}/days/{YYYY-MM-DD}. Parents may be empty docs, so list them.
  const creators = (await db().collection('creator_daily').listDocuments()).slice(0, 1500);
  const total = zero();
  const series: Record<string, Totals> = {};
  const perCreator: { uid: string; t: Totals }[] = [];
  for (let i = 0; i < creators.length; i += 40) {
    const chunk = creators.slice(i, i + 40);
    const snaps = await Promise.all(chunk.map((c) => c.collection('days').where('date', '>=', from).get()));
    snaps.forEach((s, j) => {
      if (s.empty) return;
      const t = zero();
      s.docs.forEach((d) => {
        const data = d.data();
        addInto(t, data);
        addInto((series[d.id] ??= zero()), data);
      });
      addInto(total, t);
      perCreator.push({ uid: chunk[j].id, t });
    });
  }

  const top = async (key: keyof Totals) => {
    const list = [...perCreator].sort((a, b) => b.t[key] - a.t[key]).filter((c) => c.t[key] > 0).slice(0, 10);
    const users = await Promise.all(list.map((c) => db().doc(`users/${c.uid}`).get()));
    return list.map((c, i) => ({
      uid: c.uid,
      name: String(users[i].get('displayName') ?? users[i].get('fullName') ?? ''),
      username: String(users[i].get('username') ?? ''),
      country: String(users[i].get('country') ?? users[i].get('countryCode') ?? ''),
      views: c.t.views, followsGained: c.t.followsGained, giftDiamonds: c.t.giftDiamonds,
    }));
  };

  // Money held in creator wallets (Diamonds), capped read.
  const wallets = await db().collection('wallets').limit(3000).get();
  const held = { available: 0, pending: 0, locked: 0, withdrawn: 0, wallets: wallets.size };
  wallets.docs.forEach((w) => {
    held.available += num(w.get('availableCoins'));
    held.pending += num(w.get('pendingCoins'));
    held.locked += num(w.get('lockedCoins'));
    held.withdrawn += num(w.get('withdrawnCoins'));
  });

  // Withdrawals in the period and the ones still waiting.
  const wSnap = await db().collection('withdrawals').where('createdAt', '>=', Timestamp.fromDate(since)).limit(2000).get();
  const byStatus: Record<string, { count: number; usd: number }> = {};
  wSnap.docs.forEach((d) => {
    const s = String(d.get('status') ?? 'unknown');
    (byStatus[s] ??= { count: 0, usd: 0 }).count += 1;
    byStatus[s].usd += num(d.get('amountUsd'));
  });
  const waiting = (await db().collection('withdrawals').where('status', 'in', ['pending', 'processing']).limit(50).get()).docs.map((d) => ({
    id: d.id,
    uid: String(d.get('uid') ?? ''),
    status: String(d.get('status') ?? ''),
    review: d.get('review') === true,
    amountUsd: num(d.get('amountUsd')),
    currency: String(d.get('currency') ?? ''),
    localAmount: num(d.get('localAmount')),
    rail: String(d.get('rail') ?? ''),
    country: String(d.get('country') ?? ''),
    createdAt: (d.get('createdAt') as Timestamp | undefined)?.toMillis() ?? null,
  }));

  const [newAccounts, newPosts] = await Promise.all([countSince('users', 'createdAt', since), countSince('content', 'createdAt', since)]);

  await audit(admin, 'dashboard.summary', 'platform', '', { days });
  return {
    days, from, to: dayStr(new Date()),
    totals: { ...total, activeCreators: perCreator.length, newAccounts, newPosts, giftUsd: total.giftDiamonds * DIAMOND_USD },
    series: Object.keys(series).sort().map((d) => ({ day: d, ...series[d] })),
    topByViews: await top('views'),
    topByGifts: await top('giftDiamonds'),
    held: { ...held, availableUsd: held.available * DIAMOND_USD, pendingUsd: held.pending * DIAMOND_USD, lockedUsd: held.locked * DIAMOND_USD, withdrawnUsd: held.withdrawn * DIAMOND_USD },
    withdrawals: { byStatus, waiting },
  };
});

export const adminAccountLookup = onCall({ timeoutSeconds: 60 }, async (req) => {
  const admin = await requireAdmin(req);
  const q = String((req.data as any)?.query ?? '').trim();
  const reason = String((req.data as any)?.reason ?? '').trim();
  if (!q) throw new HttpsError('invalid-argument', 'Enter a username, email or account ID.');
  if (reason.length < 5) throw new HttpsError('invalid-argument', 'Write why you are looking at this account (at least 5 characters).');

  let uid = '';
  const handle = q.replace(/^@/, '').toLowerCase();
  const byName = await db().doc(`usernames/${handle}`).get();
  if (byName.exists) uid = String(byName.get('uid') ?? '');
  if (!uid) {
    const u = await db().collection('users').where('username', '==', handle).limit(1).get();
    if (!u.empty) uid = u.docs[0].id;
  }
  if (!uid && q.includes('@')) {
    const u = await db().collection('users').where('email', '==', q.toLowerCase()).limit(1).get();
    if (!u.empty) uid = u.docs[0].id;
  }
  if (!uid && /^[A-Za-z0-9]{20,40}$/.test(q) && (await db().doc(`users/${q}`).get()).exists) uid = q;
  if (!uid) throw new HttpsError('not-found', 'No account matches that.');

  await audit(admin, 'dashboard.lookup', uid, reason, { query: q });

  const from = dayStr(new Date(Date.now() - 27 * 86400_000));
  const [user, wallet, daysSnap, wSnap, kyc] = await Promise.all([
    db().doc(`users/${uid}`).get(),
    db().doc(`wallets/${uid}`).get(),
    db().collection(`creator_daily/${uid}/days`).where('date', '>=', from).get(),
    db().collection('withdrawals').where('uid', '==', uid).orderBy('createdAt', 'desc').limit(20).get(),
    db().doc(`kyc/${uid}`).get(),
  ]);
  const t = zero();
  daysSnap.docs.forEach((d) => addInto(t, d.data()));
  const u = user.data() ?? {};
  const w = wallet.data() ?? {};
  return {
    uid,
    profile: {
      name: String(u.displayName ?? u.fullName ?? ''),
      username: String(u.username ?? ''),
      accountType: String(u.accountType ?? 'personal'),
      verified: u.isVerified === true || u.verified === true,
      country: String(u.country ?? u.countryCode ?? ''),
      followers: num(u.followers),
      following: num(u.following),
      createdAt: (u.createdAt as Timestamp | undefined)?.toMillis?.() ?? null,
      suspended: u.suspended === true || u.isSuspended === true,
    },
    last28: { ...t, giftUsd: t.giftDiamonds * DIAMOND_USD },
    wallet: {
      coins: num(w.balanceCoins),
      availableUsd: num(w.availableCoins) * DIAMOND_USD,
      pendingUsd: num(w.pendingCoins) * DIAMOND_USD,
      lockedUsd: num(w.lockedCoins) * DIAMOND_USD,
      withdrawnUsd: num(w.withdrawnCoins) * DIAMOND_USD,
    },
    kyc: String(kyc.get('status') ?? 'none'),
    withdrawals: wSnap.docs.map((d) => ({
      id: d.id, status: String(d.get('status') ?? ''), amountUsd: num(d.get('amountUsd')),
      rail: String(d.get('rail') ?? ''), createdAt: (d.get('createdAt') as Timestamp | undefined)?.toMillis() ?? null,
    })),
  };
});
