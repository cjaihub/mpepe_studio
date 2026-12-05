/**
 * Writes `subscriptions/{uid}` (the plan the app reads) from the two places a
 * plan can come from: `play_plans/{uid}` (Google Play) and `web_plans/{uid}`
 * (prepaid time from oneova.site). See webPlanLogic.pickPlan.
 */
import { onSchedule } from 'firebase-functions/v2/scheduler';
import * as logger from 'firebase-functions/logger';
import { getFirestore, FieldValue, Timestamp } from 'firebase-admin/firestore';
import { PlanRecord, pickPlan } from './webPlanLogic';

const db = () => getFirestore();
const ms = (t: unknown) => (t instanceof Timestamp ? t.toMillis() : null);

function rec(d: FirebaseFirestore.DocumentData | undefined): PlanRecord | null {
  if (!d) return null;
  return { plan: String(d.plan ?? 'free'), expiresAtMs: ms(d.expiresAt), active: d.active !== false };
}

export async function writeEffectivePlan(uid: string): Promise<void> {
  const [playSnap, webSnap, curSnap] = await Promise.all([
    db().doc(`play_plans/${uid}`).get(), db().doc(`web_plans/${uid}`).get(), db().doc(`subscriptions/${uid}`).get(),
  ]);
  // Accounts from before play_plans existed: their subscriptions doc is the Play record.
  const legacy = !playSnap.exists && curSnap.exists && curSnap.get('source') !== 'web' ? curSnap.data() : undefined;
  const playData = playSnap.data() ?? legacy;
  const pick = pickPlan(rec(playData), rec(webSnap.data()), Date.now());
  const doc = pick.source === 'web'
    ? {
      uid, plan: pick.plan, active: true, autoRenewing: false, source: 'web', productId: null, basePlanId: null,
      state: 'WEB_PREPAID', expiresAt: Timestamp.fromMillis(pick.expiresAtMs!), updatedAt: FieldValue.serverTimestamp(),
    }
    : { ...(playData ?? { uid, plan: 'free', active: false, expiresAt: null }), source: playData ? 'play' : null, updatedAt: FieldValue.serverTimestamp() };
  const batch = db().batch();
  batch.set(db().doc(`subscriptions/${uid}`), doc, { merge: true });
  batch.set(db().doc(`users/${uid}`), { oneovaPlan: pick.plan, oneovaPlanUpdatedAt: FieldValue.serverTimestamp() }, { merge: true });
  await batch.commit();
}

/** Once a day: a note 3 days before web Premium ends, and the plan record refreshed when it has ended. */
export const webPlanDaily = onSchedule('every day 07:00', async () => {
  const now = Date.now();
  const soon = await db().collection('web_plans')
    .where('expiresAt', '>', Timestamp.fromMillis(now + 2 * 86400_000))
    .where('expiresAt', '<=', Timestamp.fromMillis(now + 3 * 86400_000)).get();
  for (const d of soon.docs) {
    const end = (d.get('expiresAt') as Timestamp).toDate().toISOString().slice(0, 10);
    await db().collection('notifications').doc(`webplan_end_${d.id}_${end}`).set({
      userId: d.id, recipientId: d.id, category: 'system', priority: 'normal', type: 'plan',
      title: 'Your Premium ends in 3 days', body: `Your ${String(d.get('plan'))} plan ends on ${end}. Add more time on oneova.site/account.`,
      deepLink: '/plans', isRead: false, createdAt: FieldValue.serverTimestamp(),
    });
  }
  const ended = await db().collection('web_plans')
    .where('expiresAt', '<=', Timestamp.fromMillis(now))
    .where('expiresAt', '>', Timestamp.fromMillis(now - 2 * 86400_000)).get();
  for (const d of ended.docs) await writeEffectivePlan(d.id).catch((e) => logger.warn('plan refresh failed', d.id, e?.message ?? e));
});
