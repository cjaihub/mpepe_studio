/**
 * Oneova cards: an Oneova Visa card made in the app in a few taps, spending
 * from the Oneova balance (and the optional card pocket).
 *
 *   app → payCardInfo          can this person get a card? (18+, ID check, country, how many)
 *   app → payCardPrepare       the server fixes one card action and returns
 *                              exactly what the phone signs after face or fingerprint:
 *                              create · details · unfreeze · limits · pocket_in · pocket_out · close
 *   app → payCardConfirm       the signed approval; the action runs once
 *   app → payCardFreeze        freeze at once (no approval needed to make a card safer)
 *   app → payCardTestPurchase  test cards only: a pretend shop purchase through the real checks
 *   app → payCardTestRefund    test cards only: the shop refunds a purchase
 *   partner → payCardWebhook/{partner}   yes or no for each purchase, then
 *                              settled, reversed and refunded messages
 *
 * Collections (server writes only; the owner reads their own):
 *   pay_cards/{cardId}            the card: last 4 digits, expiry, status, limits,
 *                                 switches, pocket. Never a card number or code.
 *   pay_card_txns/{partner_purchaseId}   one line per purchase for the app's list
 *   pay_card_events/{partner_eventId}    each partner message, applied once
 *   pay_card_actions/{actionId}   prepared actions waiting for approval
 *   pay_card_views/{auto}         who saw card details, when, from which phone
 *
 * Money: every card is test or real for life, from the owner's country when it
 * is made. Test cards come only from the test partner and only move test
 * balances; real cards need a live partner, which doesn't exist yet.
 */
import * as crypto from 'crypto';
import { onCall, onRequest, HttpsError, CallableRequest } from 'firebase-functions/v2/https';
import * as logger from 'firebase-functions/logger';
import { getFirestore, FieldValue, Timestamp, Transaction } from 'firebase-admin/firestore';
import { limit } from '../../guard/protect';
import { requireCapability } from '../../teen/ageGuard';
import { optionalSecret } from '../../optionalSecrets';
import { toMajor, toMinor } from '../../payments/provider';
import { MoneyMode, currencyFor, moneyModeFor, walletOn } from '../payLogic';
import { b64 } from '../devicesLogic';
import { verifyDeviceApproval } from '../devices';
import { balanceRef, bucketOf, ledgerRef, writeLedger } from '../ledger';
import { payRuntime } from '../payConfig';
import { countryOf } from '../intents';
import { limitsFor } from '../send';
import {
  CARD_ACTIONS, CardAction, DECLINE_TEXT, MAX_CARDS, assertNoCardSecrets, cardActionPayload, colourOf, dayKey,
  decidePurchase, defaultLimits, holdLines, nameOnCardOf, needsStrongApproval, pocketLines, redact, refundLines,
  returnLines, settleLines, validLimits,
} from './cardLogic';
import { CardEvent, CardLimits, CardPartner, CardStatus, PartnerId, PurchaseDecision } from './cardPartner';
import { TestCardPartner } from './testCardPartner';

const db = () => getFirestore();
const cardRef = (id: string) => db().doc(`pay_cards/${id}`);
const txnRef = (partner: PartnerId, purchaseId: string) => db().doc(`pay_card_txns/${partner}_${purchaseId}`);
const eventRef = (partner: PartnerId, eventId: string) => db().doc(`pay_card_events/${partner}_${eventId}`);
const actionRef = (id: string) => db().doc(`pay_card_actions/${id}`);
const limitRef = (uid: string, mode: MoneyMode, day: string) => db().doc(`pay_limits/${uid}_${mode}_${day}`);
const ACTION_TTL_MS = 5 * 60_000;
const ID = /^[A-Za-z0-9_-]{16,40}$/;

function me(req: CallableRequest): string {
  const id = req.auth?.uid;
  if (!id) throw new HttpsError('unauthenticated', 'Sign in first.');
  return id;
}

const money = (minor: number, currency: string) => `${currency} ${toMajor(minor, currency).toLocaleString('en-US')}`;
const newId = () => crypto.randomBytes(16).toString('base64url');

// ───────────────────────────── Partners ─────────────────────────────

let testPartner: TestCardPartner | null = null;

/** The partner that issues cards for [mode]. Real money has none until a card partner signs. */
export async function partnerFor(mode: MoneyMode): Promise<CardPartner | null> {
  if (mode === 'real') return null;
  if ((process.env.CARD_TEST_PARTNER ?? '').trim().toLowerCase() === 'off') return null;
  testPartner ??= new TestCardPartner(await optionalSecret('CARD_TEST_WEBHOOK_SECRET'));
  return testPartner;
}

async function partnerById(id: string): Promise<CardPartner | null> {
  if (id === 'test') return partnerFor('test');
  return null;
}

// ───────────────────────────── Who can have a card ─────────────────────────────

interface Eligibility {
  ok: boolean;
  /** verify: needs the ID check; country: not open there yet; max: already has the most cards. */
  reason: 'verify' | 'country' | 'max' | 'paused' | null;
  mode: MoneyMode;
  currency: string;
  country: string;
  levelDailyMinor: number;
  activeCards: number;
}

async function eligibility(uid: string): Promise<Eligibility> {
  const rt = await payRuntime();
  const country = await countryOf(uid);
  const mode = moneyModeFor(country, rt.cfg);
  const currency = currencyFor(country);
  const [lim, cards] = await Promise.all([
    limitsFor(uid, currency),
    db().collection('pay_cards').where('uid', '==', uid).where('status', 'in', ['active', 'frozen']).get(),
  ]);
  const base = { mode, currency, country, levelDailyMinor: lim.payPerDayMinor ?? 0, activeCards: cards.size };
  if (lim.level === 'basic') return { ...base, ok: false, reason: 'verify' };
  if (!walletOn(mode, rt.cfg) || !(await partnerFor(mode))) return { ...base, ok: false, reason: 'country' };
  if (lim.payPerDayMinor == null) return { ...base, ok: false, reason: 'paused' };
  if (cards.size >= MAX_CARDS) return { ...base, ok: false, reason: 'max' };
  return { ...base, ok: true, reason: null };
}

export const payCardInfo = onCall(async (req) => {
  await requireCapability(req, 'money');
  const uid = me(req);
  const e = await eligibility(uid);
  return {
    canCreate: e.ok,
    reason: e.reason,
    testMoney: e.mode === 'test',
    currency: e.currency,
    levelDailyMinor: e.levelDailyMinor,
    activeCards: e.activeCards,
    maxCards: MAX_CARDS,
  };
});

// ───────────────────────────── Card actions (approved with face or fingerprint) ─────────────────────────────

async function myCard(uid: string, cardId: unknown) {
  const id = String(cardId ?? '');
  if (!ID.test(id)) throw new HttpsError('invalid-argument', 'Missing card.');
  const c = (await cardRef(id).get()).data();
  if (!c || c.uid !== uid) throw new HttpsError('not-found', 'Card not found.');
  if (c.status === 'closed') throw new HttpsError('failed-precondition', 'This card was closed.');
  return { id, c };
}

export const payCardPrepare = onCall(async (req) => {
  await requireCapability(req, 'money');
  const uid = me(req);
  await limit(uid, 'pay_card_prepare', 60, 3600_000);
  const action = String(req.data?.action ?? '') as CardAction;
  if (!CARD_ACTIONS.includes(action)) throw new HttpsError('invalid-argument', 'Unknown card action.');

  let cardId: string;
  let mode: MoneyMode;
  let params: Record<string, unknown> = {};
  let title = '';
  let amountMinor = 0;
  let levelDailyMinor = 0;

  if (action === 'create') {
    const e = await eligibility(uid);
    if (!e.ok) {
      const why = {
        verify: 'Verify your identity to get an Oneova card.',
        country: 'Oneova cards open soon in your country.',
        max: `You can have up to ${MAX_CARDS} cards. Close one to make another.`,
        paused: 'Cards are paused for a moment. Try again soon.',
      }[e.reason ?? 'paused'];
      throw new HttpsError('failed-precondition', why, { reason: e.reason });
    }
    const nameOnCard = nameOnCardOf(req.data?.nameOnCard);
    if (!nameOnCard) throw new HttpsError('invalid-argument', 'Enter the name for your card (letters only).');
    cardId = newId();
    mode = e.mode;
    levelDailyMinor = e.levelDailyMinor;
    params = { nameOnCard, colour: colourOf(req.data?.colour), currency: e.currency, country: e.country, limits: defaultLimits(e.levelDailyMinor) };
    title = 'Make your Oneova card';
  } else {
    const { id, c } = await myCard(uid, req.data?.cardId);
    cardId = id;
    mode = c.mode as MoneyMode;
    const currency = String(c.currency);
    const lim = await limitsFor(uid, currency);
    levelDailyMinor = lim.payPerDayMinor ?? 0;
    switch (action) {
      case 'details':
        title = 'Show card details';
        break;
      case 'unfreeze':
        if (c.status !== 'frozen') throw new HttpsError('failed-precondition', 'This card isn’t frozen.');
        title = 'Unfreeze card';
        break;
      case 'limits': {
        const limits: CardLimits = {
          perTxMinor: toMinor(Number(req.data?.perTx), currency),
          dailyMinor: toMinor(Number(req.data?.daily), currency),
        };
        if (!validLimits(limits, levelDailyMinor)) {
          throw new HttpsError('invalid-argument', `Limits must be above zero, one purchase no more than the day, and the day up to ${money(levelDailyMinor, currency)}.`);
        }
        params = {
          limits,
          online: req.data?.online !== false,
          abroad: req.data?.abroad === true,
          spendFromBalance: req.data?.spendFromBalance !== false,
        };
        title = 'Save card settings';
        break;
      }
      case 'pocket_in':
      case 'pocket_out': {
        amountMinor = toMinor(Number(req.data?.amount), currency);
        if (!Number.isSafeInteger(amountMinor) || amountMinor <= 0) throw new HttpsError('invalid-argument', 'Enter an amount.');
        if (action === 'pocket_in') {
          const bal = await balanceRef(uid, mode).get();
          if (bucketOf(bal.data(), currency, 'available') < amountMinor) throw new HttpsError('failed-precondition', 'Not enough in your Oneova balance.');
        } else if (amountMinor > Number(c.pocketMinor ?? 0)) {
          throw new HttpsError('failed-precondition', 'That’s more than the card pocket holds.');
        }
        params = { amountMinor, currency };
        title = action === 'pocket_in' ? `Move ${money(amountMinor, currency)} to your card` : `Move ${money(amountMinor, currency)} to your balance`;
        break;
      }
      case 'close':
        title = 'Close card';
        break;
      default:
        throw new HttpsError('invalid-argument', 'Unknown card action.');
    }
  }

  const actionId = newId();
  const challenge = crypto.randomBytes(32).toString('base64url');
  const large = needsStrongApproval(action, amountMinor, levelDailyMinor);
  await actionRef(actionId).set({
    uid, action, cardId, mode, params, challenge, large, status: 'awaiting_approval',
    expiresAt: Timestamp.fromMillis(Date.now() + ACTION_TTL_MS), createdAt: FieldValue.serverTimestamp(),
  });
  const payload = cardActionPayload({ uid, actionId, action, cardId, mode, params, challenge });
  return {
    actionId, action, cardId, title, testMoney: mode === 'test', strongApproval: large,
    payload: payload.toString('base64'), expiresAt: Date.now() + ACTION_TTL_MS,
  };
});

const APPROVAL_TEXT: Record<string, string> = {
  unknown_device: 'Set up this phone for payments first.',
  revoked: 'This phone was removed from your payment phones.',
  not_trusted: 'Confirm this phone for payments first.',
  cool_down: 'This phone is new, so larger moves open 24 hours after it was added.',
  bad_signature: 'The approval didn’t match. Try again.',
};

export const payCardConfirm = onCall(async (req) => {
  await requireCapability(req, 'money');
  const uid = me(req);
  const actionId = String(req.data?.actionId ?? '');
  const deviceId = String(req.data?.deviceId ?? '');
  const signature = b64(req.data?.signature, 128);
  if (!ID.test(actionId) || !/^[A-Za-z0-9_-]{16,64}$/.test(deviceId) || !signature) throw new HttpsError('invalid-argument', 'Missing approval.');

  // One use only: claim the action before doing anything.
  const a = await db().runTransaction(async (tx) => {
    const d = (await tx.get(actionRef(actionId))).data();
    if (!d || d.uid !== uid) throw new HttpsError('not-found', 'Action not found.');
    if (d.status !== 'awaiting_approval') throw new HttpsError('failed-precondition', 'This was already done. Start again.');
    if ((d.expiresAt as Timestamp).toMillis() < Date.now()) throw new HttpsError('deadline-exceeded', 'This took too long. Start again.');
    tx.update(actionRef(actionId), { status: 'used', usedAt: FieldValue.serverTimestamp() });
    return d;
  });
  const action = a.action as CardAction;
  const mode = a.mode as MoneyMode;
  const params = a.params as Record<string, any>;
  const payload = cardActionPayload({ uid, actionId, action, cardId: a.cardId, mode, params, challenge: a.challenge });
  const ok = await verifyDeviceApproval(uid, deviceId, payload, signature, a.large === true);
  if (!ok.ok) throw new HttpsError('permission-denied', APPROVAL_TEXT[ok.reason ?? ''] ?? 'The approval didn’t go through.', { reason: ok.reason });

  const cardId = String(a.cardId);
  switch (action) {
    case 'create':
      return createCard(uid, cardId, mode, params, deviceId);
    case 'details': {
      const { c } = await myCard(uid, cardId);
      const partner = await partnerById(String(c.partner));
      if (!partner) throw new HttpsError('unavailable', 'Card details can’t be shown right now.');
      const view = await partner.detailsView(
        { partnerCardId: c.partnerCardId, last4: c.last4, expMonth: c.expMonth, expYear: c.expYear, brand: c.brand }, String(c.nameOnCard),
      );
      if (view.kind !== 'ok') throw new HttpsError('unavailable', 'Card details can’t be shown right now.');
      await db().collection('pay_card_views').add({ uid, cardId, deviceId, at: FieldValue.serverTimestamp() });
      // Never logged, never stored: straight to the phone's screen.
      return { status: 'ok', details: view.value, test: partner.test };
    }
    case 'unfreeze':
      return setStatus(uid, cardId, 'active');
    case 'close':
      return closeCard(uid, cardId, mode, deviceId);
    case 'limits': {
      const { c } = await myCard(uid, cardId);
      const partner = await partnerById(String(c.partner));
      const res = partner ? await partner.setLimits(String(c.partnerCardId), params.limits) : null;
      if (!res || res.kind !== 'ok') throw new HttpsError('unavailable', 'Couldn’t save the card settings. Try again.');
      const update = { limits: params.limits, online: params.online, abroad: params.abroad, spendFromBalance: params.spendFromBalance };
      assertNoCardSecrets(update);
      await cardRef(cardId).update({ ...update, updatedAt: FieldValue.serverTimestamp() });
      return { status: 'ok' };
    }
    case 'pocket_in':
    case 'pocket_out':
      return movePocket(uid, cardId, mode, action, Number(params.amountMinor), String(params.currency), actionId);
  }
  throw new HttpsError('invalid-argument', 'Unknown card action.');
});

async function createCard(uid: string, cardId: string, mode: MoneyMode, params: Record<string, any>, deviceId: string) {
  const existing = (await cardRef(cardId).get()).data();
  if (existing) return { status: 'ok', cardId };
  const partner = await partnerFor(mode);
  if (!partner) throw new HttpsError('failed-precondition', 'Oneova cards open soon in your country.');
  const limits = params.limits as CardLimits;
  const made = await partner.createCard({ reference: cardId, uid, nameOnCard: params.nameOnCard, currency: params.currency, limits });
  if (made.kind !== 'ok') {
    logger.warn('card create refused', { partner: partner.id, reason: redact(made.reason) });
    throw new HttpsError('unavailable', 'Your card couldn’t be made right now. Try again in a moment.');
  }
  const card = {
    uid, partner: partner.id, partnerCardId: made.value.partnerCardId, mode, test: mode === 'test',
    currency: params.currency, homeCountry: params.country,
    last4: made.value.last4, expMonth: made.value.expMonth, expYear: made.value.expYear, brand: made.value.brand,
    nameOnCard: params.nameOnCard, colour: params.colour, status: 'active' as CardStatus, limits,
    online: true, abroad: false, spendFromBalance: true, pocketMinor: 0, spend: { day: dayKey(Date.now()), minor: 0 },
    createdBy: deviceId,
  };
  assertNoCardSecrets(card);
  await db().runTransaction(async (tx) => {
    const [snap, open] = await Promise.all([
      tx.get(cardRef(cardId)),
      tx.get(db().collection('pay_cards').where('uid', '==', uid).where('status', 'in', ['active', 'frozen'])),
    ]);
    if (snap.exists) return;
    if (open.size >= MAX_CARDS) throw new HttpsError('failed-precondition', `You can have up to ${MAX_CARDS} cards.`);
    tx.set(cardRef(cardId), { ...card, createdAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp() });
  });
  logger.info('card made', { cardId, partner: partner.id, mode });
  return { status: 'ok', cardId };
}

async function setStatus(uid: string, cardId: string, status: 'active' | 'frozen') {
  const { c } = await myCard(uid, cardId);
  if (c.status === status) return { status: 'ok' };
  // Freezing is ours to decide at once: our ledger says no to every purchase on a frozen card.
  await cardRef(cardId).update({ status, updatedAt: FieldValue.serverTimestamp() });
  const partner = await partnerById(String(c.partner));
  const res = partner ? await partner.setStatus(String(c.partnerCardId), status) : null;
  if (!res || res.kind !== 'ok') logger.warn('card status not sent to partner', { cardId, status });
  return { status: 'ok' };
}

export const payCardFreeze = onCall(async (req) => {
  const uid = me(req);
  await limit(uid, 'pay_card_freeze', 60, 3600_000);
  return setStatus(uid, String(req.data?.cardId ?? ''), 'frozen');
});

async function movePocket(uid: string, cardId: string, mode: MoneyMode, action: 'pocket_in' | 'pocket_out', amountMinor: number, currency: string, actionId: string) {
  const txnId = `cardpocket_${actionId}`;
  const signed = action === 'pocket_in' ? amountMinor : -amountMinor;
  await db().runTransaction(async (tx) => {
    const [card, posted, bal] = await Promise.all([tx.get(cardRef(cardId)), tx.get(ledgerRef(txnId)), tx.get(balanceRef(uid, mode))]);
    const c = card.data();
    if (!c || c.uid !== uid || posted.exists) return;
    if (c.status === 'closed') throw new HttpsError('failed-precondition', 'This card was closed.');
    if (action === 'pocket_in' && bucketOf(bal.data(), currency, 'available') < amountMinor) {
      throw new HttpsError('failed-precondition', 'Not enough in your Oneova balance.');
    }
    if (action === 'pocket_out' && Number(c.pocketMinor ?? 0) < amountMinor) {
      throw new HttpsError('failed-precondition', 'That’s more than the card pocket holds.');
    }
    writeLedger(tx, txnId, false, 'card_pocket', pocketLines(uid, cardId, currency, signed), { cardId, uid }, mode);
    tx.update(cardRef(cardId), { pocketMinor: FieldValue.increment(signed), updatedAt: FieldValue.serverTimestamp() });
  });
  return { status: 'ok' };
}

async function closeCard(uid: string, cardId: string, mode: MoneyMode, deviceId: string) {
  const { c } = await myCard(uid, cardId);
  const partner = await partnerById(String(c.partner));
  const res = partner ? await partner.setStatus(String(c.partnerCardId), 'closed') : null;
  if (!res || res.kind !== 'ok') throw new HttpsError('unavailable', 'Couldn’t close the card right now. Freeze it and try again.');
  const txnId = `cardclose_${cardId}`;
  await db().runTransaction(async (tx) => {
    const [card, posted] = await Promise.all([tx.get(cardRef(cardId)), tx.get(ledgerRef(txnId))]);
    const cur = card.data();
    if (!cur || cur.status === 'closed') return;
    const pocket = Number(cur.pocketMinor ?? 0);
    // Whatever is in the card pocket goes back to the balance.
    if (pocket > 0) writeLedger(tx, txnId, posted.exists, 'card_close', pocketLines(uid, cardId, String(cur.currency), -pocket), { cardId, uid }, mode);
    tx.update(cardRef(cardId), {
      status: 'closed', pocketMinor: 0, closedAt: FieldValue.serverTimestamp(), closedBy: deviceId, updatedAt: FieldValue.serverTimestamp(),
    });
  });
  return { status: 'ok' };
}

// ───────────────────────────── Purchases ─────────────────────────────

function notify(tx: Transaction, id: string, uid: string, title: string, body: string) {
  tx.set(db().collection('notifications').doc(id), {
    userId: uid, recipientId: uid, category: 'system', priority: 'high', type: 'payment',
    title, body, deepLink: '/wallet/cards', isRead: false, createdAt: FieldValue.serverTimestamp(),
  });
}

/**
 * Applies one partner message exactly once and returns the decision for a
 * purchase request (other messages return approve: true once applied).
 * Any error says no to a purchase.
 */
export async function applyCardEvent(partner: CardPartner, ev: CardEvent): Promise<PurchaseDecision> {
  const evRef = eventRef(partner.id, ev.eventId);
  const seen = (await evRef.get()).data();
  if (seen) return { approve: seen.approve === true, reason: String(seen.reason ?? 'seen') };

  const found = await db().collection('pay_cards').where('partner', '==', partner.id).where('partnerCardId', '==', ev.partnerCardId).limit(1).get();
  if (found.empty) {
    await evRef.set({ type: ev.type, approve: false, reason: 'card_not_found', at: FieldValue.serverTimestamp() });
    return { approve: false, reason: 'card_not_found' };
  }
  const cardId = found.docs[0].id;
  const c0 = found.docs[0].data();
  const uid = String(c0.uid);
  const mode = c0.mode as MoneyMode;
  const currency = String(c0.currency);
  const lim = ev.type === 'purchase.request' ? await limitsFor(uid, currency) : null;
  const pRef = txnRef(partner.id, ev.purchaseId);
  const now = Date.now();
  const day = dayKey(now);

  return db().runTransaction(async (tx) => {
    const [evSnap, cardSnap, pSnap, bal, used] = await Promise.all([
      tx.get(evRef), tx.get(cardRef(cardId)), tx.get(pRef), tx.get(balanceRef(uid, mode)), tx.get(limitRef(uid, mode, day)),
    ]);
    if (evSnap.exists) return { approve: evSnap.get('approve') === true, reason: String(evSnap.get('reason') ?? 'seen') };
    const c = cardSnap.data()!;
    const p = pSnap.data();
    const available = bucketOf(bal.data(), currency, 'available');
    const ledgerId = `card_${partner.id}_${ev.eventId}`;
    const meta = { cardId, uid, purchaseId: ev.purchaseId, partner: partner.id };
    const record = (approve: boolean, reason: string) => {
      tx.set(evRef, { type: ev.type, purchaseId: ev.purchaseId, cardId, approve, reason, at: FieldValue.serverTimestamp() });
      return { approve, reason };
    };

    if (ev.type === 'purchase.request') {
      if (p) return record(p.status !== 'declined', 'duplicate_purchase');
      const levelLeft = lim?.payPerDayMinor == null ? 0 : lim.payPerDayMinor - Number(used.get(`sent.${currency}`) ?? 0);
      const d = decidePurchase({
        status: c.status, currency, limits: c.limits, online: c.online !== false, abroad: c.abroad === true, homeCountry: String(c.homeCountry ?? ''),
        spend: c.spend, pocketMinor: Number(c.pocketMinor ?? 0), spendFromBalance: c.spendFromBalance !== false,
      }, { amountMinor: ev.amountMinor, currency: ev.currency, online: ev.online, merchantCountry: ev.merchantCountry }, available, levelLeft, now);
      const base = {
        uid, cardId, partner: partner.id, purchaseId: ev.purchaseId, merchant: ev.merchant, merchantCountry: ev.merchantCountry,
        online: ev.online, amountMinor: ev.amountMinor, currency: ev.currency, mode, test: mode === 'test', day,
        createdAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp(),
      };
      if (!d.approve) {
        tx.set(pRef, { ...base, status: 'declined', reason: d.reason, reasonText: DECLINE_TEXT[d.reason] ?? DECLINE_TEXT.error });
        notify(tx, `card_no_${partner.id}_${ev.purchaseId}`, uid, 'Card purchase refused',
          `${money(ev.amountMinor, ev.currency)} at ${ev.merchant}: ${DECLINE_TEXT[d.reason] ?? DECLINE_TEXT.error}.`);
        return record(false, d.reason);
      }
      writeLedger(tx, ledgerId, false, 'card_hold', holdLines(uid, cardId, currency, d.fromPocket, d.fromBalance), meta, mode);
      const sameDay = c.spend?.day === day;
      tx.update(cardRef(cardId), {
        pocketMinor: FieldValue.increment(-d.fromPocket),
        spend: { day, minor: (sameDay ? Number(c.spend?.minor ?? 0) : 0) + ev.amountMinor },
        lastUsedAt: FieldValue.serverTimestamp(),
      });
      tx.set(limitRef(uid, mode, day), { uid, mode, day, sent: { [currency]: FieldValue.increment(ev.amountMinor) } }, { merge: true });
      tx.set(pRef, { ...base, status: 'held', heldMinor: ev.amountMinor, pocketHeldMinor: d.fromPocket, settledMinor: 0, refundedMinor: 0 });
      notify(tx, `card_ok_${partner.id}_${ev.purchaseId}`, uid, mode === 'test' ? 'Test card purchase' : 'Card purchase',
        `${money(ev.amountMinor, ev.currency)} at ${ev.merchant}.`);
      return record(true, 'approved');
    }

    if (!p) return record(false, 'unknown_purchase');
    const held = { heldMinor: Number(p.heldMinor ?? 0), pocketHeldMinor: Number(p.pocketHeldMinor ?? 0) };

    if (ev.type === 'purchase.reversed') {
      if (held.heldMinor <= 0) return record(true, 'nothing_held');
      const back = returnLines(uid, cardId, currency, ev.amountMinor, held);
      const amt = back.toPocket + back.toBalance;
      writeLedger(tx, ledgerId, false, 'card_return', back.lines, meta, mode);
      tx.update(cardRef(cardId), {
        pocketMinor: FieldValue.increment(back.toPocket),
        ...(c.spend?.day === p.day ? { 'spend.minor': FieldValue.increment(-amt) } : {}),
      });
      tx.set(limitRef(uid, mode, String(p.day)), { sent: { [currency]: FieldValue.increment(-amt) } }, { merge: true });
      const left = held.heldMinor - amt;
      tx.update(pRef, {
        heldMinor: left, pocketHeldMinor: held.pocketHeldMinor - back.toPocket,
        status: left === 0 && Number(p.settledMinor ?? 0) === 0 ? 'returned' : p.status, updatedAt: FieldValue.serverTimestamp(),
      });
      return record(true, 'returned');
    }

    if (ev.type === 'purchase.settled') {
      if (p.status === 'paid' || p.status === 'refunded') return record(true, 'already_settled');
      const s = settleLines(uid, cardId, partner.id, currency, ev.amountMinor, held, available);
      if (s.lines.length) writeLedger(tx, ledgerId, false, 'card_settle', s.lines, meta, mode);
      tx.update(cardRef(cardId), { pocketMinor: FieldValue.increment(s.toPocket) });
      tx.update(pRef, {
        status: 'paid', heldMinor: 0, pocketHeldMinor: 0, settledMinor: ev.amountMinor - s.shortfallMinor,
        review: s.shortfallMinor > 0, shortfallMinor: s.shortfallMinor, paidAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp(),
      });
      if (s.shortfallMinor > 0) logger.error('card settle shortfall', { cardId, purchaseId: ev.purchaseId, shortfall: s.shortfallMinor });
      return record(true, 'settled');
    }

    // purchase.refunded: the shop gives money back after taking it.
    const room = Number(p.settledMinor ?? 0) - Number(p.refundedMinor ?? 0);
    const amt = Math.min(ev.amountMinor, Math.max(0, room));
    if (amt <= 0) return record(true, 'nothing_to_refund');
    writeLedger(tx, ledgerId, false, 'card_refund', refundLines(uid, partner.id, currency, amt), meta, mode);
    const refunded = Number(p.refundedMinor ?? 0) + amt;
    tx.update(pRef, { refundedMinor: refunded, status: refunded >= Number(p.settledMinor ?? 0) ? 'refunded' : 'paid', updatedAt: FieldValue.serverTimestamp() });
    notify(tx, `card_refund_${partner.id}_${ev.eventId}`, uid, 'Card refund', `${money(amt, currency)} from ${p.merchant} is back in your Oneova balance.`);
    return record(true, 'refunded');
  }).catch((e) => {
    logger.error('card event failed', { partner: partner.id, type: ev.type, error: redact(String(e)) });
    return { approve: false, reason: 'error' };
  });
}

/** Test cards only: a pretend shop purchase that runs the real checks, then the shop takes the money. */
export const payCardTestPurchase = onCall(async (req) => {
  await requireCapability(req, 'money');
  const uid = me(req);
  await limit(uid, 'pay_card_test_purchase', 30, 3600_000);
  const { c } = await myCard(uid, req.data?.cardId);
  if (c.test !== true || c.partner !== 'test') throw new HttpsError('failed-precondition', 'Test purchases work on test cards only.');
  const partner = (await partnerById('test'))!;
  const amountMinor = toMinor(Number(req.data?.amount), String(c.currency));
  if (!Number.isSafeInteger(amountMinor) || amountMinor <= 0) throw new HttpsError('invalid-argument', 'Enter an amount.');
  const merchant = String(req.data?.merchant ?? 'Test shop').replace(/[\r\n]/g, ' ').trim().slice(0, 40) || 'Test shop';
  const purchaseId = newId();
  const ask: CardEvent = {
    type: 'purchase.request', eventId: newId(), purchaseId, partnerCardId: String(c.partnerCardId), amountMinor,
    currency: String(c.currency), merchant, merchantCountry: req.data?.abroad === true ? 'ZZ' : String(c.homeCountry ?? ''),
    online: req.data?.online !== false,
  };
  const d = await applyCardEvent(partner, ask);
  if (d.approve) await applyCardEvent(partner, { ...ask, type: 'purchase.settled', eventId: newId() });
  return { approved: d.approve, reason: d.reason, text: d.approve ? 'Paid' : (DECLINE_TEXT[d.reason] ?? DECLINE_TEXT.error), purchaseId };
});

/** Test cards only: the shop refunds a paid purchase. */
export const payCardTestRefund = onCall(async (req) => {
  await requireCapability(req, 'money');
  const uid = me(req);
  await limit(uid, 'pay_card_test_refund', 30, 3600_000);
  const purchaseId = String(req.data?.purchaseId ?? '');
  if (!ID.test(purchaseId)) throw new HttpsError('invalid-argument', 'Missing purchase.');
  const p = (await txnRef('test', purchaseId).get()).data();
  if (!p || p.uid !== uid || p.test !== true) throw new HttpsError('not-found', 'Purchase not found.');
  if (p.status !== 'paid') throw new HttpsError('failed-precondition', 'Only paid purchases can be refunded.');
  const c = (await cardRef(String(p.cardId)).get()).data()!;
  const partner = (await partnerById('test'))!;
  const d = await applyCardEvent(partner, {
    type: 'purchase.refunded', eventId: newId(), purchaseId, partnerCardId: String(c.partnerCardId),
    amountMinor: Number(p.settledMinor) - Number(p.refundedMinor ?? 0), currency: String(p.currency), merchant: String(p.merchant),
    merchantCountry: p.merchantCountry ?? null, online: p.online === true,
  });
  return { ok: d.approve };
});

/** Messages from a card partner: /payCardWebhook/{partner}. The signature is checked on the raw body first. */
export const payCardWebhook = onRequest({ timeoutSeconds: 10 }, async (req, res) => {
  const id = String(req.path ?? '').split('/').filter(Boolean).pop() ?? '';
  const partner = await partnerById(id);
  if (!partner || req.method !== 'POST') {
    res.status(404).send('');
    return;
  }
  const raw = (req as unknown as { rawBody?: Buffer }).rawBody ?? Buffer.from('');
  if (!partner.verifyWebhook(req.headers, raw)) {
    res.status(401).send('');
    return;
  }
  const ev = partner.parseWebhook(req.body);
  if (!ev) {
    res.status(200).json({ ignored: true });
    return;
  }
  const d = await applyCardEvent(partner, ev);
  const reply = partner.decisionReply(d);
  res.status(reply.status).json(reply.body);
});
