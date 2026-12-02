/**
 * Delete my account (Settings → Privacy & Security → Delete Account).
 *
 * Google Play requires that "delete account" really removes the account and
 * its data, and our public page (oneova.site/deletion) promises the
 * same. Before this, the app only flagged `users/{uid}` and removed the login,
 * so posts, media and settings stayed behind.
 *
 * What it does, in order:
 *   1. Refuses while money is still owed to the person (wallet cash, business
 *      balance, creator earnings, a payout in progress) so nobody loses money.
 *   2. Deletes the profile tree `users/{uid}` and the person's own documents
 *      in the main content collections, plus their uploaded files.
 *   3. Removes the sign-in account.
 *
 * Kept on purpose (money and safety laws; see deletion.html section 5):
 * `pay_ledger`, `pay_balances`, `pay_business_balances`, `pay_payouts`,
 * `wallets/{uid}` (earnings ledger), `withdrawals`, KYC/KYB files.
 * A small `account_deletions/{uid}` record says when and what was removed.
 */
import { onCall, HttpsError } from 'firebase-functions/v2/https';
import * as logger from 'firebase-functions/logger';
import { getAuth } from 'firebase-admin/auth';
import { getFirestore, FieldValue, Query } from 'firebase-admin/firestore';
import { getStorage } from 'firebase-admin/storage';
import { requireAccount, limit } from './guard/protect';

const db = () => getFirestore();

/** Docs whose id is the user's uid. */
const BY_ID = ['user_settings', 'social_connections', 'algorithmic_state', 'security_state', 'ova_context', 'creators', 'biz_shops', 'age_profiles', 'teen_settings', 'parent_links'];

/** Top-level docs the person owns, found by an owner field. */
const BY_FIELD: Array<[string, string]> = [
  ['content', 'authorId'],
  ['posts', 'authorId'],
  ['stories', 'authorId'],
  ['comments', 'authorId'],
  ['studio_projects', 'ownerId'],
  ['live_streams', 'hostId'],
  ['products', 'sellerId'],
  ['relationships', 'followerId'],
  ['relationships', 'followingId'],
  ['notifications', 'recipientId'],
  ['registered_computers', 'userId'],
  ['parent_links', 'parentUid'],
];

/** Storage folders that only hold the person's own uploads. */
const STORAGE_PREFIXES = ['users', 'audio', 'videos', 'content', 'masters', 'ar_effect_uploads', 'voice_profiles', 'shops'];

/** Sum of every bucket of every currency in a pay balance doc. */
function moneyLeft(data: FirebaseFirestore.DocumentData | undefined): number {
  let sum = 0;
  for (const v of Object.values(data ?? {})) {
    if (!v || typeof v !== 'object') continue;
    for (const b of ['available', 'pending', 'locked']) {
      const n = (v as Record<string, unknown>)[b];
      if (typeof n === 'number' && Number.isFinite(n)) sum += Math.abs(n);
    }
  }
  return sum;
}

async function deleteQuery(q: Query): Promise<number> {
  let n = 0;
  for (;;) {
    const snap = await q.limit(200).get();
    if (snap.empty) return n;
    await Promise.all(snap.docs.map((d) => db().recursiveDelete(d.ref)));
    n += snap.size;
    if (snap.size < 200) return n;
  }
}

export const deleteMyAccount = onCall({ timeoutSeconds: 540, memory: '512MiB' }, async (req) => {
  const uid = requireAccount(req);
  await limit(uid, 'delete_account', 5, 60 * 60_000);

  // 1. Money first: never erase someone who still has money with us.
  const [bal, biz, wallet] = await Promise.all([
    db().doc(`pay_balances/${uid}`).get(),
    db().doc(`pay_business_balances/${uid}`).get(),
    db().doc(`wallets/${uid}`).get(),
  ]);
  const w = wallet.data() ?? {};
  const earnings = ['pendingCoins', 'availableCoins', 'lockedCoins'].reduce((s, k) => s + Math.max(0, Number(w[k] ?? 0)), 0);
  if (moneyLeft(bal.data()) > 0 || moneyLeft(biz.data()) > 0 || earnings > 0) {
    throw new HttpsError(
      'failed-precondition',
      'You still have money or earnings in Oneova. Withdraw it (or wait for a payout to finish), then delete your account.',
      { reason: 'money_left' },
    );
  }

  // 2. Data.
  const counts: Record<string, number> = {};
  const errors: string[] = [];
  const step = async (name: string, fn: () => Promise<number>) => {
    try {
      counts[name] = (counts[name] ?? 0) + (await fn());
    } catch (e) {
      errors.push(name);
      logger.error('deleteMyAccount step failed', { uid, step: name, error: String(e) });
    }
  };

  for (const [col, field] of BY_FIELD) {
    await step(col, () => deleteQuery(db().collection(col).where(field, '==', uid)));
  }
  for (const col of BY_ID) {
    await step(col, async () => {
      await db().recursiveDelete(db().collection(col).doc(uid));
      return 1;
    });
  }
  await step('users', async () => {
    await db().recursiveDelete(db().collection('users').doc(uid));
    return 1;
  });
  const bucket = getStorage().bucket();
  for (const p of STORAGE_PREFIXES) {
    await step(`storage:${p}`, async () => {
      await bucket.deleteFiles({ prefix: `${p}/${uid}/`, force: true });
      return 1;
    });
  }

  await db().doc(`account_deletions/${uid}`).set({
    deletedAt: FieldValue.serverTimestamp(),
    counts,
    failedSteps: errors,
    kept: ['pay_ledger', 'pay_balances', 'pay_business_balances', 'pay_payouts', 'wallets', 'withdrawals', 'kyc', 'kyb'],
  });

  // 3. Sign-in account last, so a failure above can be retried by the person.
  try {
    await getAuth().deleteUser(uid);
  } catch (e) {
    logger.error('deleteMyAccount auth delete failed', { uid, error: String(e) });
    throw new HttpsError('internal', 'Your data was removed but signing out failed. Please try again.');
  }
  logger.info('Account deleted', { uid, counts, failedSteps: errors });
  return { ok: true, failedSteps: errors.length };
});
