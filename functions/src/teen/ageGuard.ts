/**
 * Age checks other functions use (money, coins, gifts, live, messages).
 * Kept apart from the callables so importing it registers nothing.
 */
import { HttpsError, CallableRequest } from 'firebase-functions/v2/https';
import { getFirestore, FieldValue } from 'firebase-admin/firestore';
import * as logger from 'firebase-functions/logger';
import { requireAccount } from '../guard/protect';
import { AgeBand, Capability, allowed, isTeen, giftReceiverStep } from './age_logic';

const db = () => getFirestore();

/** The caller's band: token claim first, then the stored profile. */
export async function ageBandOf(uid: string, claims?: Record<string, unknown>): Promise<AgeBand | null> {
  const c = claims?.ageBand;
  if (c === 'adult' || c === 'teen13' || c === 'teen16' || c === 'under13') return c;
  const snap = await db().collection('age_profiles').doc(uid).get();
  return (snap.get('band') as AgeBand | undefined) ?? null;
}

const CAP_MESSAGES: Record<Capability, string> = {
  money: 'Wallet payments are for people aged 18 and over.',
  coins: 'Coins and gifts are for people aged 18 and over.',
  goLive: 'Going live is for people aged 16 and over.',
  matureContent: 'This content is for people aged 18 and over.',
  dmStrangers: 'This person can only get messages from people they follow.',
  publicProfile: 'Your account stays private for now.',
};

/**
 * Use inside money, coin, gift and live callables. Throws a clear message
 * when the person's age doesn't allow it, or asks for the birth date first.
 */
export async function requireCapability(request: CallableRequest<unknown>, cap: Capability): Promise<string> {
  const uid = requireAccount(request);
  const band = await ageBandOf(uid, request.auth?.token as Record<string, unknown>);
  if (band == null) throw new HttpsError('failed-precondition', 'Add your birth date in the app first.', { reason: 'age_required' });
  if (!allowed(band, cap)) throw new HttpsError('permission-denied', CAP_MESSAGES[cap], { reason: 'age_restricted', cap });
  return uid;
}

/**
 * Before a gift is charged: can `toUid` receive it? (giftReceiverStep in
 * age_logic.ts). If they haven't added a birthday yet the gift is not sent,
 * the sender keeps their coins, and the receiver gets one note a day asking
 * for their birthday so the next gift reaches them.
 */
export async function checkGiftReceiver(toUid: string, senderUid: string): Promise<void> {
  const step = giftReceiverStep(await ageBandOf(toUid));
  if (step === 'deliver') return;
  if (step === 'ask_birthday') {
    const day = new Date().toISOString().slice(0, 10);
    await db().collection('notifications').doc(`age_gift_ask_${toUid}_${day}`).set({
      userId: toUid,
      actorId: senderUid,
      category: 'system',
      priority: 'high',
      title: 'Someone wants to send you a gift',
      body: 'Add your birthday in Oneova to start receiving gifts. Update the app if you don’t see the question.',
      deepLink: '/auth/birthday',
      payload: { route: '/auth/birthday' },
      isRead: false,
      createdAt: FieldValue.serverTimestamp(),
    }).catch((e) => logger.warn('gift birthday note failed', e?.message ?? e));
    throw new HttpsError('failed-precondition',
      'They haven’t added their birthday yet, so they can’t get gifts. We’ve asked them to add it. Your coins weren’t used.',
      { reason: 'receiver_age_required' });
  }
  throw new HttpsError('failed-precondition', 'This person can’t receive gifts.', { reason: 'receiver_cannot_receive' });
}

/** True when `teenUid` follows `otherUid` (used for teen message rules). */
export async function teenFollows(teenUid: string, otherUid: string): Promise<boolean> {
  const rel = await db().doc(`relationships/${teenUid}_${otherUid}`).get();
  return rel.exists && rel.get('status') === 'accepted';
}

/**
 * Can `senderUid` start a conversation with `recipientUid`? Adults are
 * unaffected; a teen can only be messaged by people they follow, and a
 * 13–15 teen's linked parent can always message them.
 */
export async function canMessage(senderUid: string, recipientUid: string): Promise<boolean> {
  const band = await ageBandOf(recipientUid);
  if (!isTeen(band) && band != null) return true;
  if (band == null) return true; // not answered yet; they'll be asked on next open
  const link = await db().collection('parent_links').doc(recipientUid).get();
  if (link.get('parentUid') === senderUid) return true;
  return teenFollows(recipientUid, senderUid);
}
