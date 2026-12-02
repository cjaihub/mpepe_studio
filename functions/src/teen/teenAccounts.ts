/**
 * Teen accounts (13–17) and parent linking.
 *
 * Storage (all written only by these functions):
 *   age_profiles/{uid}     birth date + band. Deny-all to clients.
 *   teen_settings/{uid}    protections for a teen. Read by the teen and a
 *                          linked parent (firestore.rules).
 *   parent_codes/{code}    one-day code a teen gives to a parent. Deny-all.
 *   parent_links/{teenUid} { parentUid, linkedAt }. Read by teen and parent.
 * The band is also put on the sign-in token as the `ageBand` claim so
 * firestore.rules and other functions can check it cheaply.
 */
import { onCall, HttpsError } from 'firebase-functions/v2/https';
import * as logger from 'firebase-functions/logger';
import { getAuth } from 'firebase-admin/auth';
import { getFirestore, FieldValue, Timestamp } from 'firebase-admin/firestore';
import { requireAccount, limit } from '../guard/protect';
import {
  AgeBand, ageOn, bandFor, checkBirthDate, isTeen, teenDefaults,
  parentCode, PARENT_CODE_TTL_MS, PARENT_LOCKED,
} from './age_logic';
import { ageBandOf } from './ageGuard';
import { settleHeldCoinPurchases } from '../coins/coinPurchase';

const db = () => getFirestore();

// ───────────────────────── Callables ─────────────────────────

/** Neutral age screen answer. Set once; changes go through support. */
export const setBirthDate = onCall(async (request) => {
  const uid = requireAccount(request);
  await limit(uid, 'age_set', 5, 3600000);
  const now = new Date();
  let birth;
  try {
    birth = checkBirthDate(request.data, now);
  } catch (e) {
    throw new HttpsError('invalid-argument', (e as Error).message);
  }
  const ref = db().collection('age_profiles').doc(uid);
  const existing = await ref.get();
  if (existing.exists) {
    const band = existing.get('band') as AgeBand;
    return { band, locked: true };
  }
  const band = bandFor(ageOn(birth, now));
  await ref.set({ birth, band, setAt: FieldValue.serverTimestamp() });

  const user = await getAuth().getUser(uid);
  await getAuth().setCustomUserClaims(uid, { ...(user.customClaims ?? {}), ageBand: band });

  if (band === 'under13') {
    // Not allowed under 13: switch the sign-in off (not deleted, so a
    // mistake can be fixed through support) and remember when they turn 13.
    const turns13 = Date.UTC(birth.year + 13, birth.month - 1, birth.day);
    await db().collection('age_blocks').doc(uid).set({ until: Timestamp.fromMillis(turns13), at: FieldValue.serverTimestamp() });
    await getAuth().updateUser(uid, { disabled: true });
    await getAuth().revokeRefreshTokens(uid);
    logger.info('age gate: under 13, sign-in disabled', { uid });
    await settleHeldCoinPurchases(uid, band); // refunds anything paid while the birthday was missing
    return { band, locked: true };
  }

  const defaults = teenDefaults(band);
  if (defaults) {
    await db().collection('teen_settings').doc(uid).set({ band, ...defaults, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    // Make the profile private so strangers don't see it.
    await db().collection('users').doc(uid).set({ isPrivate: true, privateAccount: true }, { merge: true });
  }
  // Coin purchases paid while the birthday was missing: coins (18+) or refund.
  const settled = await settleHeldCoinPurchases(uid, band);
  return { band, locked: true, ...settled };
});

/** What the app needs to show: band, teen settings, linked parent / teens. */
export const getAgeStatus = onCall(async (request) => {
  const uid = requireAccount(request);
  const band = await ageBandOf(uid);
  const [settings, link, kids] = await Promise.all([
    db().collection('teen_settings').doc(uid).get(),
    db().collection('parent_links').doc(uid).get(),
    db().collection('parent_links').where('parentUid', '==', uid).limit(10).get(),
  ]);
  return {
    band,
    teenSettings: settings.exists ? settings.data() : null,
    parentUid: link.exists ? link.get('parentUid') : null,
    teens: kids.docs.map((d) => ({ uid: d.id, linkedAt: d.get('linkedAt')?.toMillis?.() ?? null })),
  };
});

/** A teen makes a one-day code to give to a parent. */
export const createParentCode = onCall(async (request) => {
  const uid = requireAccount(request);
  await limit(uid, 'parent_code', 10, 3600000);
  const band = await ageBandOf(uid, request.auth?.token as Record<string, unknown>);
  if (!isTeen(band)) throw new HttpsError('failed-precondition', 'Parent linking is for teen accounts.');
  let code = '';
  for (let i = 0; i < 5; i++) {
    code = parentCode();
    if (!(await db().collection('parent_codes').doc(code).get()).exists) break;
  }
  await db().collection('parent_codes').doc(code).set({
    teenUid: uid, expiresAt: Timestamp.fromMillis(Date.now() + PARENT_CODE_TTL_MS), createdAt: FieldValue.serverTimestamp(),
  });
  return { code, expiresInHours: PARENT_CODE_TTL_MS / 3600000 };
});

/** A parent (18+) enters the teen's code to link accounts. */
export const acceptParentCode = onCall(async (request) => {
  const uid = requireAccount(request);
  await limit(uid, 'parent_accept', 10, 3600000);
  const band = await ageBandOf(uid, request.auth?.token as Record<string, unknown>);
  if (band !== 'adult') throw new HttpsError('permission-denied', 'Only adults (18+) can be a parent on Oneova. Add your birth date first if you haven’t.');
  const code = String((request.data as { code?: unknown })?.code ?? '').trim().toUpperCase();
  if (!/^[A-Z2-9]{6}$/.test(code)) throw new HttpsError('invalid-argument', 'Enter the 6-character code from your teen’s phone.');
  const codeRef = db().collection('parent_codes').doc(code);
  const teenUid = await db().runTransaction(async (tx) => {
    const snap = await tx.get(codeRef);
    if (!snap.exists || (snap.get('expiresAt') as Timestamp).toMillis() < Date.now()) {
      throw new HttpsError('not-found', 'That code didn’t work or has expired. Ask your teen for a new one.');
    }
    const t = String(snap.get('teenUid'));
    if (t === uid) throw new HttpsError('invalid-argument', 'You can’t link to your own account.');
    tx.delete(codeRef);
    tx.set(db().collection('parent_links').doc(t), { parentUid: uid, linkedAt: FieldValue.serverTimestamp() });
    tx.set(db().collection('teen_settings').doc(t), { parentUid: uid, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    return t;
  });
  return { teenUid };
});

/**
 * Change a teen's protections. A linked parent can change any of them; a
 * 16–17 teen can change their own; a 13–15 teen can only make them stricter.
 */
export const updateTeenSettings = onCall(async (request) => {
  const uid = requireAccount(request);
  await limit(uid, 'teen_settings', 30, 3600000);
  const data = (request.data ?? {}) as Record<string, unknown>;
  const teenUid = typeof data.teenUid === 'string' && data.teenUid ? data.teenUid : uid;
  const ref = db().collection('teen_settings').doc(teenUid);
  const current = await ref.get();
  if (!current.exists) throw new HttpsError('not-found', 'No teen settings for this account.');
  const isParent = current.get('parentUid') === uid;
  const isSelf = teenUid === uid;
  if (!isParent && !isSelf) throw new HttpsError('permission-denied', 'Only the teen or their linked parent can change these.');

  const patch: Record<string, unknown> = {};
  const band = current.get('band') as AgeBand;
  for (const key of PARENT_LOCKED) {
    if (!(key in data)) continue;
    const next = data[key];
    if (!validSetting(key, next)) throw new HttpsError('invalid-argument', `Check the value for ${key}.`);
    if (isSelf && !isParent && band === 'teen13' && !stricter(key, current.get(key), next)) {
      throw new HttpsError('permission-denied', 'Ask your linked parent to change this.', { reason: 'parent_required' });
    }
    patch[key] = next;
  }
  if (data.unlinkParent === true) {
    if (!isParent && band === 'teen13') throw new HttpsError('permission-denied', 'Ask your parent to remove the link.');
    patch.parentUid = FieldValue.delete();
    await db().collection('parent_links').doc(teenUid).delete();
  }
  if (Object.keys(patch).length === 0) return { ok: true };
  patch.updatedAt = FieldValue.serverTimestamp();
  await ref.set(patch, { merge: true });
  if ('privateAccount' in patch) {
    await db().collection('users').doc(teenUid).set({ isPrivate: patch.privateAccount, privateAccount: patch.privateAccount }, { merge: true });
  }
  return { ok: true };
});

function validSetting(key: string, v: unknown): boolean {
  switch (key) {
    case 'privateAccount':
    case 'hideMatureContent':
      return typeof v === 'boolean';
    case 'dmFrom':
      return v === 'following' || v === 'nobody';
    case 'dailyLimitMinutes':
      return v === null || (Number.isInteger(v) && (v as number) >= 15 && (v as number) <= 600);
    case 'quietHours': {
      if (v === null) return true;
      const q = v as Record<string, unknown>;
      return typeof q === 'object' && /^\d{2}:\d{2}$/.test(String(q.start)) && /^\d{2}:\d{2}$/.test(String(q.end));
    }
  }
  return false;
}

/** Is `next` at least as protective as `prev`? */
function stricter(key: string, prev: unknown, next: unknown): boolean {
  switch (key) {
    case 'privateAccount':
    case 'hideMatureContent':
      return next === true || prev === next;
    case 'dmFrom':
      return next === 'nobody' || prev === next;
    case 'dailyLimitMinutes':
      return next !== null && (prev == null || (next as number) <= (prev as number));
    default:
      return false;
  }
}
