/**
 * Google Play coin purchases: adding the coins, refunding, and purchases that
 * wait for a birthday. No callables here, so setBirthDate can use it too.
 *
 * Age rule (teen/age_logic.ts coinPurchaseStep): coins are 18+. A paid
 * purchase is only finished (consumed) once the coins are added, so money is
 * never kept for coins we refuse:
 *  - no birthday yet → `coin_purchase_holds/{tokenId}` (status waiting). The
 *    purchase stays open. When the birthday arrives, setBirthDate settles it
 *    (18+ → coins, under 18 → refund). Unanswered → Google refunds it after 3 days.
 *  - under 18 → refunded through Google Play (`coin_purchase_refunds/{tokenId}`).
 */
import * as crypto from 'crypto';
import { google } from 'googleapis';
import * as logger from 'firebase-functions/logger';
import { getFirestore, FieldValue } from 'firebase-admin/firestore';
import { creditWithDebt } from './clawbackLogic';
import { ledgerOutbox } from '../ledger/outbox';
import { AgeBand, coinPurchaseStep } from '../teen/age_logic';

const db = () => getFirestore();
export const PACKAGE = 'com.oneova.app';

/** Play product id → coins credited (bonus included). */
export const COIN_PACKS: Record<string, number> = {
  coins_10: 10,
  coins_70: 70,
  coins_350: 350,
  coins_700: 720,
  coins_1400: 1470,
  coins_3500: 3750,
  coins_7000: 7700,
  coins_17500: 19600,
};

export function publisher() {
  const auth = new google.auth.GoogleAuth({ scopes: ['https://www.googleapis.com/auth/androidpublisher'] });
  return google.androidpublisher({ version: 'v3', auth });
}

export const tokenIdOf = (token: string) => crypto.createHash('sha256').update(token).digest('hex');

export interface PlayPurchase {
  orderId?: string | null;
  regionCode?: string | null;
  purchaseTimeMillis?: string | null;
  purchaseState?: number | null;
  consumptionState?: number | null;
  obfuscatedExternalAccountId?: string | null;
}

export async function lookupPurchase(productId: string, token: string): Promise<PlayPurchase> {
  return (await publisher().purchases.products.get({ packageName: PACKAGE, productId, token })).data as PlayPurchase;
}

/** Adds the coins once per token, then finishes (consumes) the purchase. Returns the balance. */
export async function creditCoinPurchase(uid: string, productId: string, token: string, purchase: PlayPurchase): Promise<number> {
  const coins = COIN_PACKS[productId];
  const tokenId = tokenIdOf(token);
  const receiptRef = db().collection('coin_purchases').doc(tokenId);
  const wallet = db().doc(`wallets/${uid}`);
  const holdRef = db().collection('coin_purchase_holds').doc(tokenId);
  const balance = await db().runTransaction(async (tx) => {
    const [r, w, h] = await Promise.all([tx.get(receiptRef), tx.get(wallet), tx.get(holdRef)]);
    if (r.exists) return Number(w.get('balanceCoins') ?? 0);
    // Coins spent from an earlier refunded pack are paid back first (clawback).
    const { credit, debtPaid } = creditWithDebt(coins, Number(w.get('coinDebt') ?? 0));
    const now = Number(w.get('balanceCoins') ?? 0) + credit;
    tx.set(receiptRef, {
      uid, productId, coins, orderId: purchase.orderId ?? null, regionCode: purchase.regionCode ?? null,
      purchaseTimeMillis: purchase.purchaseTimeMillis ?? null, createdAt: FieldValue.serverTimestamp(),
    });
    tx.set(wallet, {
      balanceCoins: now, ...(debtPaid > 0 ? { coinDebt: FieldValue.increment(-debtPaid) } : {}), updatedAt: FieldValue.serverTimestamp(),
    }, { merge: true });
    ledgerOutbox(tx, `play_${tokenId}`, 'coin_purchase', { uid, coins, debt_paid: debtPaid, order_id: purchase.orderId ?? null });
    tx.set(wallet.collection('ledger').doc(`play_${tokenId.slice(0, 24)}`), {
      amount: coins, type: 'coin_purchase', provider: 'google_play', productId, ...(debtPaid > 0 ? { debtPaid } : {}),
      referenceId: purchase.orderId ?? tokenId, createdAt: FieldValue.serverTimestamp(),
    });
    if (h.exists) tx.set(holdRef, { status: 'credited', settledAt: FieldValue.serverTimestamp() }, { merge: true });
    return now;
  });
  // Consumable: lets the person buy the same pack again.
  if (purchase.consumptionState !== 1) {
    await publisher().purchases.products.consume({ packageName: PACKAGE, productId, token }).catch((e) =>
      logger.warn('play consume failed (client will retry)', e?.message ?? e));
  }
  return balance;
}

/**
 * Refunds a paid coin purchase through Google Play and takes the item back.
 * If Google refuses, the purchase is still never finished, so Google refunds
 * it on its own after 3 days. Safe to call twice.
 */
export async function refundCoinPurchase(uid: string, productId: string, token: string, purchase: PlayPurchase, why: string): Promise<void> {
  const tokenId = tokenIdOf(token);
  const ref = db().collection('coin_purchase_refunds').doc(tokenId);
  if ((await ref.get()).get('status') === 'refunded') return;
  let status = 'refunded';
  if (purchase.orderId) {
    try {
      await publisher().orders.refund({ packageName: PACKAGE, orderId: purchase.orderId, revoke: true });
    } catch (e: any) {
      status = 'left_unfinished'; // Google refunds it after 3 days.
      logger.error('play refund failed; purchase left unfinished so Google refunds it', purchase.orderId, e?.message ?? e);
    }
  } else {
    status = 'left_unfinished';
  }
  await ref.set({ uid, productId, orderId: purchase.orderId ?? null, why, status, at: FieldValue.serverTimestamp() }, { merge: true });
  const hold = db().collection('coin_purchase_holds').doc(tokenId);
  if ((await hold.get()).exists) await hold.set({ status, settledAt: FieldValue.serverTimestamp() }, { merge: true });
}

/** Remembers a paid purchase that waits for the buyer's birthday. */
export async function holdForBirthday(uid: string, productId: string, token: string, purchase: PlayPurchase): Promise<void> {
  await db().collection('coin_purchase_holds').doc(tokenIdOf(token)).set({
    uid, productId, token, orderId: purchase.orderId ?? null, status: 'waiting', createdAt: FieldValue.serverTimestamp(),
  }, { merge: true });
}

/**
 * Called right after someone gives their birthday: purchases they paid for
 * while it was missing get their coins (18+) or a refund (under 18).
 * Never throws (the birthday answer must not fail because of this).
 */
export async function settleHeldCoinPurchases(uid: string, band: AgeBand): Promise<{ credited: number; refunded: number }> {
  let credited = 0;
  let refunded = 0;
  try {
    const held = await db().collection('coin_purchase_holds').where('uid', '==', uid).where('status', '==', 'waiting').limit(20).get();
    for (const doc of held.docs) {
      const productId = String(doc.get('productId'));
      const token = String(doc.get('token'));
      try {
        const purchase = await lookupPurchase(productId, token);
        if (purchase.purchaseState !== 0) {
          await doc.ref.set({ status: 'gone', settledAt: FieldValue.serverTimestamp() }, { merge: true });
          continue;
        }
        if (coinPurchaseStep(band) === 'credit') {
          await creditCoinPurchase(uid, productId, token, purchase);
          credited++;
        } else {
          await refundCoinPurchase(uid, productId, token, purchase, `age_${band}`);
          refunded++;
        }
      } catch (e: any) {
        logger.error('settling held coin purchase failed (client retry will settle it)', doc.id, e?.message ?? e);
      }
    }
  } catch (e: any) {
    logger.error('reading held coin purchases failed', uid, e?.message ?? e);
  }
  return { credited, refunded };
}
