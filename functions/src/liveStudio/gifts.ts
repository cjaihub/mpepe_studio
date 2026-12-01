/**
 * LIVE STUDIO v2 — live gifting.
 *
 * `lsGift({streamId, giftId, qty, toUid?, requestId})`: one transaction debits
 * the sender's `wallets/{uid}.balanceCoins`, credits the receiver's
 * `pendingCoins` (HOST_SHARE), writes both ledger entries, bumps the stream's
 * gift totals, the sender's top-gifter row, the gift goal and the gift battle,
 * and pushes the gift to `studio/gifts` (recent list every viewer animates).
 * A gift can go to the host or to a co-host / guest on stage.
 *
 * Also here:
 *  - `lsGiftGoal`   host sets / clears a goal ("1,000 coins → I'll sing").
 *  - `lsGiftThanks` host thanks a gifter on screen.
 *  - `lsGiftDeal`   Sell Live: "send a Crown, get 10% off" (one-use codes).
 *  - `lsGiftWrapUp` when a live ends: summary doc + thank-you notes to gifters.
 * Pure rules: gift_logic.ts.
 */
import { onCall, HttpsError } from 'firebase-functions/v2/https';
import { onDocumentUpdated } from 'firebase-functions/v2/firestore';
import * as logger from 'firebase-functions/logger';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { Paths, StageMember } from './contracts';
import { LIVEKIT_SECRETS, broadcast, db, isBlocked, loadState, rateLimit, requireLive, requireString, requireUid } from './shared';
import { displayNameOf, avatarOf } from './social_logic';
import {
  GIFT_CATALOG,
  GiftError,
  RecentGift,
  addToGoal,
  battleCounts,
  battleSideOf,
  dealCode,
  earnsDeal,
  giftId,
  giftPrice,
  parseGift,
  parseGiftDeal,
  parseGoal,
  pickRecipient,
  pushRecent,
  summarize,
} from './gift_logic';
import { ledgerOutbox } from '../ledger/outbox';
import { notifyMany } from './schedule';

const asData = (d: unknown) => (d && typeof d === 'object' ? d : {}) as Record<string, unknown>;

function giftErr(e: unknown): never {
  if (e instanceof GiftError) throw new HttpsError('invalid-argument', e.message);
  throw e;
}
import { requireCapability, ageBandOf } from '../teen/ageGuard';

export const lsGift = onCall({ secrets: LIVEKIT_SECRETS }, async (req) => {
  await requireCapability(req, 'coins'); // teen accounts: see teen/age_logic.ts
  const uid = requireUid(req);
  const data = asData(req.data);
  const streamId = requireString(data.streamId, 'streamId', 128);
  let gift;
  try {
    gift = parseGift(data);
  } catch (e) {
    giftErr(e);
  }
  const state = await loadState(streamId);
  requireLive(state);
  if (await isBlocked(streamId, uid)) throw new HttpsError('permission-denied', 'You are blocked from this live.');

  // Who gets it: the host, or someone on stage.
  const wantTo = typeof data.toUid === 'string' && data.toUid ? data.toUid : state.hostId;
  const [member, user, toMember] = await Promise.all([
    db().doc(`${Paths.members(streamId)}/${uid}`).get(),
    db().doc(`users/${uid}`).get(),
    wantTo === state.hostId ? Promise.resolve(null) : db().doc(`${Paths.members(streamId)}/${wantTo}`).get(),
  ]);
  let toUid: string;
  try {
    toUid = pickRecipient(wantTo, state.hostId, uid, toMember?.exists ? (toMember.get('role') as string) : undefined);
  } catch (e) {
    giftErr(e);
  }
  if (toUid === uid) throw new HttpsError('failed-precondition', 'You cannot send gifts to your own live.');
  // Teen accounts: only adults can receive gifts (teen/age_logic.ts).
  if (await ageBandOf(toUid) !== 'adult') throw new HttpsError('failed-precondition', 'This person can’t receive gifts.');
  await rateLimit(streamId, uid, 'gift', 10, 10_000);

  const { total, hostCoins } = giftPrice(gift.giftId, gift.qty);
  const m = member.data() as Partial<StageMember> | undefined;
  const u = user.exists ? (user.data() as Record<string, unknown>) : undefined;
  const name = m?.displayName || displayNameOf(u);
  const avatarUrl = m?.avatarUrl || avatarOf(u);
  const toName = toUid === state.hostId ? undefined : ((toMember?.get('displayName') as string) || 'Guest');
  const now = Date.now();
  const giftDocId = giftId(uid, data.requestId, now);

  const senderWallet = db().doc(`wallets/${uid}`);
  const receiverWallet = db().doc(`wallets/${toUid}`);
  const feed = db().doc(`${Paths.streams}/${streamId}/studio/gifts`);
  const streamRef = db().doc(`${Paths.streams}/${streamId}`);
  let duplicate = false;
  let goalReached: string | null = null;
  let deal: ReturnType<typeof earnsDeal> = null;
  const balance = await db().runTransaction(async (tx) => {
    duplicate = false;
    goalReached = null;
    deal = null;
    const [w, f, dup, s] = await Promise.all([
      tx.get(senderWallet),
      tx.get(feed),
      tx.get(senderWallet.collection('ledger').doc(`gift_${giftDocId}`)),
      tx.get(streamRef),
    ]);
    const have = Number(w.get('balanceCoins') ?? 0);
    // Same requestId again (a retry): it was already sent, charge nothing.
    if (dup.exists) {
      duplicate = true;
      return have;
    }
    if (!Number.isFinite(have) || have < total) {
      throw new HttpsError('failed-precondition', `Not enough coins. This gift costs ${total}.`);
    }
    // Battle: only gifts to the host count for their side.
    const battleId = s.get('battleId') as string | undefined;
    const battleRef = battleId ? db().doc(`live_battles/${battleId}`) : null;
    const battle = battleRef && toUid === state.hostId ? await tx.get(battleRef) : null;

    const recent: RecentGift = {
      id: giftDocId, uid, name, avatarUrl, giftId: gift.giftId, qty: gift.qty, coins: total, atMs: now,
      ...(toName ? { toUid, toName } : {}),
    };
    tx.set(senderWallet, { balanceCoins: have - total, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    ledgerOutbox(tx, `gift_${giftDocId}`, 'gift', { sender: uid, coins: total, receiver: toUid, receiver_diamonds: hostCoins });
    tx.set(senderWallet.collection('ledger').doc(`gift_${giftDocId}`), {
      amount: -total,
      type: 'live_gift_sent',
      referenceId: streamId,
      giftId: gift.giftId,
      qty: gift.qty,
      toUid,
      createdAt: FieldValue.serverTimestamp(),
    });
    tx.set(receiverWallet, { pendingCoins: FieldValue.increment(hostCoins), updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    tx.set(receiverWallet.collection('ledger').doc(`gift_${giftDocId}`), {
      amount: hostCoins,
      type: 'live_gift_received',
      status: 'pending',
      referenceId: streamId,
      giftId: gift.giftId,
      qty: gift.qty,
      fromUid: uid,
      createdAt: FieldValue.serverTimestamp(),
    });
    tx.set(feed, { recent: pushRecent(f.get('recent'), recent), updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    tx.set(
      db().doc(`${Paths.streams}/${streamId}/studio_gift_totals/${uid}`),
      { uid, name, avatarUrl, coins: FieldValue.increment(total), lastAtMs: now },
      { merge: true },
    );
    const goal = addToGoal(s.get('giftGoal'), total, now);
    if (goal?.justReached) goalReached = goal.goal.title;
    tx.set(
      streamRef,
      {
        giftCoins: FieldValue.increment(total),
        giftCount: FieldValue.increment(gift.qty),
        ...(goal ? { giftGoal: goal.goal } : {}),
      },
      { merge: true },
    );
    if (battle?.exists && battleRef) {
      const side = battleSideOf(battle.data() as never, streamId);
      if (side && battleCounts(battle.get('status'), battle.get('endsAtMs'), now)) {
        tx.update(battleRef, { [`${side}.score`]: FieldValue.increment(total) });
      }
    }
    // Gifter level (coins/coinEconomy.ts GIFTER_LEVELS).
    tx.set(
      db().doc(`gifter_stats/${uid}`),
      { uid, lifetimeCoins: FieldValue.increment(total), giftsSent: FieldValue.increment(gift.qty), updatedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );
    deal = toUid === state.hostId ? earnsDeal(s.get('giftDeal'), gift.giftId) : null;
    return have - total;
  });

  if (duplicate) {
    return { ok: true, balanceCoins: balance, giftId: gift.giftId, label: GIFT_CATALOG[gift.giftId].label, coins: 0, duplicate: true };
  }
  await broadcast(
    streamId,
    'studio.gift',
    { v: 1, type: 'gift', uid, name, giftId: gift.giftId, qty: gift.qty, ts: now } as never,
    { lossy: true },
  );
  if (goalReached) {
    await notifyMany([state.hostId], `giftgoal_${streamId}_${now}`, state.hostId, {
      category: 'liveHost',
      title: 'Gift goal reached!',
      body: `Your viewers reached “${goalReached}”. Time to deliver!`,
      deepLink: `/live/viewer/${streamId}`,
    }).catch(() => undefined);
  }
  const code = deal ? await grantDealCode(state.hostId, uid, streamId, giftDocId, deal).catch((e) => {
    logger.warn('[lsGift] deal code failed', { streamId, error: String(e) });
    return null;
  }) : null;
  return {
    ok: true,
    balanceCoins: balance,
    giftId: gift.giftId,
    label: GIFT_CATALOG[gift.giftId].label,
    coins: total,
    ...(code ? { dealCode: code.code, dealPercent: code.percentOff } : {}),
  };
});

/**
 * One-use code in the seller's shop (checkout already accepts shop codes),
 * plus a copy for the buyer in `users/{uid}/gift_codes` (read-only to them).
 * One code per buyer per live.
 */
async function grantDealCode(
  sellerId: string,
  buyerId: string,
  streamId: string,
  giftDocId: string,
  deal: { percentOff: number; validDays: number },
): Promise<{ code: string; percentOff: number } | null> {
  const mine = db().doc(`users/${buyerId}/gift_codes/${streamId}`);
  const prev = await mine.get();
  if (prev.exists) return { code: prev.get('code') as string, percentOff: prev.get('percentOff') as number };
  const shop = await db().doc(`biz_shops/${sellerId}`).get();
  if (!shop.exists) return null;
  const endsAt = Timestamp.fromMillis(Date.now() + deal.validDays * 86_400_000);
  for (let i = 0; i < 4; i++) {
    const code = dealCode();
    const codeRef = db().doc(`biz_shops/${sellerId}/codes/${code}`);
    const made = await db().runTransaction(async (tx) => {
      const [c, p] = await Promise.all([tx.get(codeRef), tx.get(mine)]);
      if (p.exists) return { code: p.get('code') as string, percentOff: p.get('percentOff') as number };
      if (c.exists) return null;
      tx.set(codeRef, {
        code, active: true, percentOff: deal.percentOff, maxUses: 1, uses: 0, endsAt, createdAt: FieldValue.serverTimestamp(),
      });
      tx.set(mine, {
        code, percentOff: deal.percentOff, sellerId, shopName: (shop.get('name') as string) || 'Shop', streamId, giftDocId, endsAt,
        createdAt: FieldValue.serverTimestamp(),
      });
      return { code, percentOff: deal.percentOff };
    });
    if (made) {
      await notifyMany([buyerId], `giftdeal_${streamId}`, sellerId, {
        category: 'payment',
        title: `${deal.percentOff}% off at ${(shop.get('name') as string) || 'the shop'}`,
        body: `Thanks for your gift! Use code ${made.code} at checkout within ${deal.validDays} days.`,
        deepLink: `/shops/${sellerId}`,
      }).catch(() => undefined);
      return made;
    }
  }
  return null;
}

async function requireHost(streamId: string, uid: string) {
  const state = await loadState(streamId);
  requireLive(state);
  if (state.hostId !== uid) throw new HttpsError('permission-denied', 'Only the host can do this.');
  return state;
}

/** Host sets `{title, target}` or clears (`{clear: true}`) the gift goal. */
export const lsGiftGoal = onCall(async (req) => {
  const uid = requireUid(req);
  const data = asData(req.data);
  const streamId = requireString(data.streamId, 'streamId', 128);
  await requireHost(streamId, uid);
  const ref = db().doc(`${Paths.streams}/${streamId}`);
  if (data.clear === true) {
    await ref.set({ giftGoal: FieldValue.delete() }, { merge: true });
    return { ok: true };
  }
  let goal;
  try {
    goal = parseGoal(data, Date.now());
  } catch (e) {
    giftErr(e);
  }
  await ref.set({ giftGoal: goal }, { merge: true });
  return { ok: true, goal };
});

/** Host thanks a gifter: shows on everyone's screen for a few seconds. */
export const lsGiftThanks = onCall({ secrets: LIVEKIT_SECRETS }, async (req) => {
  const uid = requireUid(req);
  const data = asData(req.data);
  const streamId = requireString(data.streamId, 'streamId', 128);
  const toUid = requireString(data.toUid, 'toUid', 128);
  await requireHost(streamId, uid);
  await rateLimit(streamId, uid, 'thanks', 6, 30_000);
  const row = await db().doc(`${Paths.streams}/${streamId}/studio_gift_totals/${toUid}`).get();
  if (!row.exists) throw new HttpsError('failed-precondition', 'This person hasn’t sent a gift yet.');
  const thanks = {
    id: `${toUid}_${Date.now().toString(36)}`,
    uid: toUid,
    name: (row.get('name') as string) || 'Someone',
    avatarUrl: (row.get('avatarUrl') as string) || '',
    atMs: Date.now(),
  };
  const feed = db().doc(`${Paths.streams}/${streamId}/studio/gifts`);
  await db().runTransaction(async (tx) => {
    const f = await tx.get(feed);
    const prev = Array.isArray(f.get('thanks')) ? (f.get('thanks') as unknown[]) : [];
    tx.set(feed, { thanks: [thanks, ...prev].slice(0, 5), updatedAt: FieldValue.serverTimestamp() }, { merge: true });
  });
  return { ok: true };
});

/** Sell Live: host sets `{giftId, percentOff, validDays}` or `{clear: true}`. */
export const lsGiftDeal = onCall(async (req) => {
  const uid = requireUid(req);
  const data = asData(req.data);
  const streamId = requireString(data.streamId, 'streamId', 128);
  await requireHost(streamId, uid);
  const ref = db().doc(`${Paths.streams}/${streamId}`);
  if (data.clear === true) {
    await ref.set({ giftDeal: FieldValue.delete() }, { merge: true });
    return { ok: true };
  }
  if (!(await db().doc(`biz_shops/${uid}`).get()).exists) {
    throw new HttpsError('failed-precondition', 'Open your shop first to offer gift deals.');
  }
  let deal;
  try {
    deal = parseGiftDeal(data);
  } catch (e) {
    giftErr(e);
  }
  await ref.set({ giftDeal: deal }, { merge: true });
  return { ok: true, deal };
});

/**
 * When a live ends: write `studio/summary` (coins, gifters, top 5), tell the
 * host, and send each gifter (up to 200) a thank-you note.
 */
export const lsGiftWrapUp = onDocumentUpdated(`${Paths.streams}/{streamId}`, async (event) => {
  const before = event.data?.before.data();
  const after = event.data?.after.data();
  if (!before || !after || before.status === 'ended' || after.status !== 'ended') return;
  const streamId = event.params.streamId;
  const hostId = after.hostId as string | undefined;
  if (!hostId) return;
  const gifts = Number(after.giftCount ?? 0);
  if (!(gifts > 0)) return;
  const rows = await db()
    .collection(`${Paths.streams}/${streamId}/studio_gift_totals`)
    .orderBy('coins', 'desc')
    .limit(200)
    .get();
  const sum = summarize(rows.docs.map((d) => d.data()), gifts);
  const goal = after.giftGoal as { title?: string; target?: number; reachedAtMs?: number | null } | undefined;
  await db().doc(`${Paths.streams}/${streamId}/studio/summary`).set({
    ...sum,
    hostId,
    title: (after.title as string) || 'Live',
    goal: goal?.title ? { title: goal.title, target: goal.target ?? 0, reached: goal.reachedAtMs != null } : null,
    createdAt: FieldValue.serverTimestamp(),
  });
  const host = (after.hostDisplayName as string) || 'The host';
  await notifyMany([hostId], `giftsum_${streamId}`, hostId, {
    category: 'liveHost',
    title: 'Your live gift summary',
    body: `${sum.coins.toLocaleString('en')} coins from ${sum.gifters} ${sum.gifters === 1 ? 'person' : 'people'}. Say thanks to your top fans!`,
    deepLink: `/live/summary/${streamId}`,
  });
  await notifyMany(
    rows.docs.map((d) => d.id),
    `giftthx_${streamId}`,
    hostId,
    {
      category: 'social',
      title: `${host} says thank you`,
      body: 'Thanks for your gifts during the live!',
      deepLink: `/profile/${hostId}`,
      image: (after.hostAvatarUrl as string) || null,
    },
  );
});
