/**
 * One Oneova account for money: send, request and receive by @name or by the
 * Oneova code. No phone number and no PIN: every payment is approved on the
 * payer's own phone with face or fingerprint, signed by the key in its secure
 * chip (pay/devices.ts).
 *
 *   app → payCodeMine        my Oneova code (QR, link, pay file); renew: a new one
 *   app → payResolve         who an @name or a code belongs to: name and photo first
 *   app → paySendPrepare     the server fixes the payment (who, how much, which
 *                            money), runs the limits and risk checks, and returns
 *                            exactly what the phone must sign
 *   app → paySendConfirm     the signed approval; the money moves once
 *   app → payRequestCreate   ask someone for money; they pay it with paySendPrepare
 *   app → payRequestDecline
 *
 * Money safety:
 *   - Sender and receiver must be on the same money (test or real). When they
 *     use different currencies the sender pays in theirs and the receiver gets
 *     theirs at the stored rate, fixed for the 5 minutes of the approval; the
 *     two sides meet in `fx:pool` and every currency adds up to zero.
 *   - The approval signs every detail; a changed amount or receiver fails.
 *   - The posting `send_{id}` is written once: a double tap can't pay twice.
 *   - Daily limits by level, checked again inside the transaction.
 */
import * as crypto from 'crypto';
import { onCall, HttpsError, CallableRequest } from 'firebase-functions/v2/https';
import * as logger from 'firebase-functions/logger';
import { getFirestore, FieldValue, Timestamp } from 'firebase-admin/firestore';
import { KeyManagementServiceClient } from '@google-cloud/kms';
import { limit } from '../guard/protect';
import { requireCapability } from '../teen/ageGuard';
import { toMajor, toMinor } from '../payments/provider';
import { storedUsdRate } from '../commerce/fx';
import { MoneyMode, currencyFor, moneyModeFor, walletOn } from './payLogic';
import {
  LIMITS_USD, PAY_CODE_LINK, codeSealData, codeString, convertDown, crossRate, fitsKeepLimit, handleOf, levelFor, newCodeId,
  payForReceive, riskCheck, riskText, sendPayload, shownRate, usdLimitMinor, verifyCode,
} from './sendLogic';
import { b64 } from './devicesLogic';
import { verifyDeviceApproval } from './devices';
import { balanceRef, bucketOf, ledgerRef, writeLedger } from './ledger';
import { payRuntime } from './payConfig';
import { countryOf } from './intents';

const db = () => getFirestore();
const sendRef = (id: string) => db().doc(`pay_sends/${id}`);
const requestRef = (id: string) => db().doc(`pay_requests/${id}`);
const limitRef = (uid: string, mode: MoneyMode, day: string) => db().doc(`pay_limits/${uid}_${mode}_${day}`);
const SEND_TTL_MS = 5 * 60_000;
const ID = /^[A-Za-z0-9_-]{16,40}$/;

function me(req: CallableRequest): string {
  const id = req.auth?.uid;
  if (!id) throw new HttpsError('unauthenticated', 'Sign in first.');
  return id;
}

const today = () => new Date().toISOString().slice(0, 10);
const money = (minor: number, currency: string) => `${currency} ${toMajor(minor, currency).toLocaleString('en-US')}`;

// ───────────────────────────── People ─────────────────────────────

interface Person { uid: string; name: string; handle: string | null; photo: string | null; verified: boolean }

async function personOf(uid: string): Promise<Person | null> {
  const [u, kyc] = await Promise.all([db().doc(`users/${uid}`).get(), db().doc(`kyc/${uid}`).get()]);
  if (!u.exists) return null;
  const d = u.data()!;
  const verified = kyc.get('status') === 'verified';
  // A verified account shows its verified name; others the profile name.
  const name = [verified ? kyc.get('verifiedName') : null, d.fullName, d.displayName, d.username]
    .find((v) => typeof v === 'string' && v.trim())?.trim() ?? 'Oneova user';
  const photo = [d.profilePhotoUrl, d.photoUrl, d.avatarUrl].find((v) => typeof v === 'string' && v.startsWith('http')) ?? null;
  return { uid, name, handle: typeof d.username === 'string' ? d.username : null, photo, verified };
}

/** An @name or an Oneova code (QR text, link or pay file) → the account it belongs to. */
async function resolveTo(to: unknown): Promise<Person> {
  const s = String(to ?? '').trim();
  if (s.startsWith('OV1.') || s.startsWith(PAY_CODE_LINK)) {
    const pem = await sealPublicKey();
    const codeId = pem ? verifyCode(s, pem) : null;
    if (!codeId) throw new HttpsError('invalid-argument', 'This isn’t a real Oneova code. Ask for their code again.');
    const c = (await db().doc(`pay_codes/${codeId}`).get()).data();
    if (!c || c.active !== true) throw new HttpsError('failed-precondition', 'This code was replaced by a new one. Ask for their new code.');
    const p = await personOf(String(c.uid));
    if (!p) throw new HttpsError('not-found', 'This account is closed.');
    return p;
  }
  const h = handleOf(s);
  if (!h) throw new HttpsError('invalid-argument', 'Enter their @name or scan their Oneova code.');
  const q = await db().collection('users').where('username', '==', h).limit(1).get();
  const p = q.empty ? null : await personOf(q.docs[0].id);
  if (!p) throw new HttpsError('not-found', `No account called @${h}.`);
  return p;
}

const publicView = (p: Person) => ({ uid: p.uid, name: p.name, handle: p.handle, photo: p.photo, verified: p.verified });

// ───────────────────────────── Oneova code seal (Cloud KMS) ─────────────────────────────

/**
 * PAY_CODE_KMS_KEY: the full name of an asymmetric EC P-256 signing key
 * version in Cloud KMS. The private key never leaves Google's key store; the
 * public key checks codes here and in the app. Unset = codes open soon.
 */
const kmsKey = () => (process.env.PAY_CODE_KMS_KEY ?? '').trim();
let kms: KeyManagementServiceClient | null = null;
let pemCache: string | null = null;

async function sealPublicKey(): Promise<string | null> {
  if (!kmsKey()) return null;
  if (pemCache) return pemCache;
  kms ??= new KeyManagementServiceClient();
  const [pk] = await kms.getPublicKey({ name: kmsKey() });
  pemCache = pk.pem ?? null;
  return pemCache;
}

async function seal(codeId: string): Promise<Buffer> {
  kms ??= new KeyManagementServiceClient();
  const digest = crypto.createHash('sha256').update(codeSealData(codeId)).digest();
  const [res] = await kms.asymmetricSign({ name: kmsKey(), digest: { sha256: digest } });
  return Buffer.from(res.signature as Uint8Array);
}

export const payCodeMine = onCall(async (req) => {
  await requireCapability(req, 'money');
  const uid = me(req);
  if (!kmsKey()) throw new HttpsError('failed-precondition', 'Your Oneova code opens soon. You can already be paid by your @name.');
  const renew = req.data?.renew === true;
  if (renew) await limit(uid, 'pay_code_renew', 10, 24 * 3600_000);
  const ownerRef = db().doc(`pay_code_owner/${uid}`);
  const current = (await ownerRef.get()).data();
  if (current?.code && !renew) return { code: current.code, link: `${PAY_CODE_LINK}${current.code}`, publicKey: await sealPublicKey() };

  const codeId = newCodeId();
  const code = codeString(codeId, await seal(codeId));
  await db().runTransaction(async (tx) => {
    const cur = (await tx.get(ownerRef)).data();
    // The old code stops working everywhere at once.
    if (cur?.codeId) tx.update(db().doc(`pay_codes/${cur.codeId}`), { active: false, replacedAt: FieldValue.serverTimestamp() });
    tx.set(db().doc(`pay_codes/${codeId}`), { uid, active: true, createdAt: FieldValue.serverTimestamp() });
    tx.set(ownerRef, { codeId, code, updatedAt: FieldValue.serverTimestamp() });
  });
  return { code, link: `${PAY_CODE_LINK}${code}`, publicKey: await sealPublicKey() };
});

export const payResolve = onCall(async (req) => {
  const uid = me(req);
  await limit(uid, 'pay_resolve', 120, 3600_000);
  const p = await resolveTo(req.data?.to);
  if (p.uid === uid) throw new HttpsError('failed-precondition', 'This is your own account.');
  return publicView(p);
});

// ───────────────────────────── Limits ─────────────────────────────

export async function limitsFor(uid: string, currency: string) {
  const [kyc, holds, rate] = await Promise.all([
    db().doc(`kyc/${uid}`).get(), db().doc(`payout_holds/${uid}`).get(), storedUsdRate(currency),
  ]);
  const verifiedAt = kyc.get('verifiedAt') ?? kyc.get('reviewedAt');
  const level = levelFor({
    kycStatus: kyc.get('status'),
    verifiedAtMs: verifiedAt instanceof Timestamp ? verifiedAt.toMillis() : null,
    holds: (holds.get('reasons') as unknown[] | undefined) ?? null,
  });
  const usd = LIMITS_USD[level];
  return {
    level,
    payPerDayMinor: usdLimitMinor(usd.payPerDay, currency, rate),
    keepMinor: usdLimitMinor(usd.keep, currency, rate),
  };
}

// ───────────────────────────── Send ─────────────────────────────

export const paySendPrepare = onCall(async (req) => {
  await requireCapability(req, 'money');
  const uid = me(req);
  await limit(uid, 'pay_send_prepare', 60, 3600_000);
  const rt = await payRuntime();

  // Paying a request: the request fixes who and how much.
  const requestId = req.data?.requestId ? String(req.data.requestId) : null;
  let request: FirebaseFirestore.DocumentData | undefined;
  if (requestId) {
    if (!ID.test(requestId)) throw new HttpsError('invalid-argument', 'Missing request.');
    request = (await requestRef(requestId).get()).data();
    if (!request || request.payerUid !== uid) throw new HttpsError('not-found', 'Request not found.');
    if (request.status !== 'open') throw new HttpsError('failed-precondition', 'This request is already paid or closed.');
  }
  const to = request ? await personOf(String(request.requesterUid)) : await resolveTo(req.data?.to);
  if (!to) throw new HttpsError('not-found', 'This account is closed.');
  if (to.uid === uid) throw new HttpsError('failed-precondition', 'This is your own account.');

  const [myCountry, theirCountry] = await Promise.all([countryOf(uid), countryOf(to.uid)]);
  const mode = moneyModeFor(myCountry, rt.cfg);
  if (!walletOn(mode, rt.cfg)) throw new HttpsError('failed-precondition', 'Sending money opens soon in your country.');
  const currency = currencyFor(myCountry);
  // Test money and real money never mix, even between countries.
  if (moneyModeFor(theirCountry, rt.cfg) !== mode) throw new HttpsError('failed-precondition', 'Sending to this country opens soon.');
  const theirCurrency = currencyFor(theirCountry);
  const cross = theirCurrency !== currency;
  let rate: number | null = null;
  if (cross) {
    rate = crossRate(await storedUsdRate(currency), await storedUsdRate(theirCurrency));
    if (!rate) throw new HttpsError('unavailable', `Sending to ${theirCurrency} is paused for a moment. Try again soon.`);
  }
  // A request fixes what the requester gets, in their currency.
  if (request && request.currency !== (cross ? theirCurrency : currency)) throw new HttpsError('failed-precondition', 'This request is in another currency.');
  const amountMinor = request
    ? (cross ? payForReceive(Number(request.amountMinor), currency, theirCurrency, rate!) : Number(request.amountMinor))
    : toMinor(Number(req.data?.amount), currency);
  if (!Number.isSafeInteger(amountMinor) || amountMinor < toMinor(1, currency)) throw new HttpsError('invalid-argument', 'Enter an amount.');
  const receiveMinor = !cross ? amountMinor : request ? Number(request.amountMinor) : convertDown(amountMinor, currency, theirCurrency, rate!);
  if (cross && (!Number.isSafeInteger(receiveMinor) || receiveMinor < 1)) throw new HttpsError('invalid-argument', 'That amount is too small to send to another currency.');
  const fx = cross ? { receiveMinor, receiveCurrency: theirCurrency } : {};

  const lim = await limitsFor(uid, currency);
  if (lim.payPerDayMinor == null) throw new HttpsError('unavailable', 'Sending is paused for a moment. Try again soon.');
  const [used, recent, before, bal] = await Promise.all([
    limitRef(uid, mode, today()).get(),
    db().collection('pay_sends').where('uid', '==', uid).where('createdAt', '>', Timestamp.fromMillis(Date.now() - 10 * 60_000)).get(),
    db().collection('pay_sends').where('uid', '==', uid).where('toUid', '==', to.uid).where('status', '==', 'sent').limit(1).get(),
    balanceRef(uid, mode).get(),
  ]);
  const user = await import('firebase-admin/auth').then((m) => m.getAuth().getUser(uid)).catch(() => null);
  const created = user?.metadata.creationTime ? Date.parse(user.metadata.creationTime) : Date.now();
  const risk = riskCheck({
    amountMinor,
    dailyLimitMinor: lim.payPerDayMinor,
    sentTodayMinor: Number(used.get(`sent.${currency}`) ?? 0),
    sendsLastTenMin: recent.size,
    firstTimeReceiver: before.empty,
    accountAgeMs: Date.now() - created,
  });
  if (risk.decision === 'block') throw new HttpsError('failed-precondition', riskText(risk.reason, money(lim.payPerDayMinor, currency)));
  if (bucketOf(bal.data(), currency, 'available') < amountMinor) throw new HttpsError('failed-precondition', 'Not enough in your Oneova balance.');

  const sendId = crypto.randomBytes(16).toString('base64url');
  const challenge = crypto.randomBytes(32).toString('base64url');
  const note = typeof req.data?.note === 'string' ? req.data.note.trim().slice(0, 80) : (request?.note ?? null);
  await sendRef(sendId).set({
    uid, toUid: to.uid, amountMinor, currency, mode, test: mode === 'test', note: note || null,
    ...fx, rate: rate ?? null,
    requestId, challenge, large: risk.decision === 'step_up', riskReason: risk.reason ?? null, level: lim.level,
    status: 'awaiting_approval', expiresAt: Timestamp.fromMillis(Date.now() + SEND_TTL_MS),
    createdAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp(),
  });
  const payload = sendPayload({ uid, sendId, toUid: to.uid, amountMinor, currency, mode, challenge, ...fx });
  return {
    sendId, to: publicView(to), amountMinor, currency, amount: toMajor(amountMinor, currency), note: note || null,
    ...fx, rate: rate ? shownRate(rate) : null,
    testMoney: mode === 'test', strongApproval: risk.decision === 'step_up',
    // The phone signs these exact bytes after face or fingerprint.
    payload: payload.toString('base64'), expiresAt: Date.now() + SEND_TTL_MS,
  };
});

const APPROVAL_TEXT: Record<string, string> = {
  unknown_device: 'Set up this phone for payments first.',
  revoked: 'This phone was removed from your payment phones.',
  not_trusted: 'Confirm this phone for payments first.',
  cool_down: 'This phone is new, so larger payments open 24 hours after it was added.',
  bad_signature: 'The approval didn’t match. Try again.',
};

export const paySendConfirm = onCall(async (req) => {
  await requireCapability(req, 'money');
  const uid = me(req);
  const sendId = String(req.data?.sendId ?? '');
  const deviceId = String(req.data?.deviceId ?? '');
  const signature = b64(req.data?.signature, 128);
  if (!ID.test(sendId) || !/^[A-Za-z0-9_-]{16,64}$/.test(deviceId) || !signature) throw new HttpsError('invalid-argument', 'Missing approval.');
  const s = (await sendRef(sendId).get()).data();
  if (!s || s.uid !== uid) throw new HttpsError('not-found', 'Payment not found.');
  if (s.status === 'sent') return { status: 'sent', sendId };
  if (s.status !== 'awaiting_approval') throw new HttpsError('failed-precondition', 'This payment was stopped. Start again.');
  if ((s.expiresAt as Timestamp).toMillis() < Date.now()) {
    await sendRef(sendId).update({ status: 'expired', updatedAt: FieldValue.serverTimestamp() });
    throw new HttpsError('deadline-exceeded', 'This took too long. Start the payment again.');
  }
  const mode = s.mode as MoneyMode;
  const fx = s.receiveCurrency ? { receiveMinor: Number(s.receiveMinor), receiveCurrency: String(s.receiveCurrency) } : {};
  const inCurrency = s.receiveCurrency ? String(s.receiveCurrency) : String(s.currency);
  const inMinor = s.receiveCurrency ? Number(s.receiveMinor) : Number(s.amountMinor);
  const payload = sendPayload({ uid, sendId, toUid: s.toUid, amountMinor: s.amountMinor, currency: s.currency, mode, challenge: s.challenge, ...fx });
  const ok = await verifyDeviceApproval(uid, deviceId, payload, signature, s.large === true);
  if (!ok.ok) throw new HttpsError('permission-denied', APPROVAL_TEXT[ok.reason ?? ''] ?? 'The approval didn’t go through.', { reason: ok.reason });

  const lim = await limitsFor(uid, s.currency);
  const receiverLim = await limitsFor(String(s.toUid), inCurrency);
  const txnId = `send_${sendId}`;
  const day = today();
  await db().runTransaction(async (tx) => {
    const [cur, posted, from, toBal, used, reqSnap] = await Promise.all([
      tx.get(sendRef(sendId)), tx.get(ledgerRef(txnId)), tx.get(balanceRef(uid, mode)), tx.get(balanceRef(s.toUid, mode)),
      tx.get(limitRef(uid, mode, day)), s.requestId ? tx.get(requestRef(s.requestId)) : Promise.resolve(null),
    ]);
    const c = cur.data();
    if (!c || c.status !== 'awaiting_approval' || posted.exists) return;
    const fail = (why: string) => {
      tx.update(sendRef(sendId), { status: 'failed', failureReason: why, updatedAt: FieldValue.serverTimestamp() });
    };
    if (bucketOf(from.data(), s.currency, 'available') < s.amountMinor) return fail('Not enough in your Oneova balance.');
    if (lim.payPerDayMinor == null || Number(used.get(`sent.${s.currency}`) ?? 0) + s.amountMinor > lim.payPerDayMinor) {
      return fail('That’s over what you can send today.');
    }
    const after = bucketOf(toBal.data(), inCurrency, 'available') + inMinor;
    if (!fitsKeepLimit(mode, after, receiverLim.keepMinor)) return fail('The receiver can’t hold that much yet. Ask them to verify their identity.');
    if (reqSnap && reqSnap.get('status') !== 'open') return fail('This request is already paid or closed.');

    writeLedger(tx, txnId, false, 'send', s.receiveCurrency ? [
      // Between currencies: out in the sender's currency, in at the receiver's, through the exchange pool.
      { account: `user:${uid}`, currency: s.currency, amountMinor: -s.amountMinor, bucket: 'available' },
      { account: 'fx:pool', currency: s.currency, amountMinor: s.amountMinor },
      { account: 'fx:pool', currency: inCurrency, amountMinor: -inMinor },
      { account: `user:${s.toUid}`, currency: inCurrency, amountMinor: inMinor, bucket: 'available' },
    ] : [
      { account: `user:${uid}`, currency: s.currency, amountMinor: -s.amountMinor, bucket: 'available' },
      { account: `user:${s.toUid}`, currency: s.currency, amountMinor: s.amountMinor, bucket: 'available' },
    ], { sendId, from: uid, to: s.toUid, deviceId, ...(s.rate ? { rate: s.rate } : {}) }, mode);
    tx.set(limitRef(uid, mode, day), { uid, mode, day, sent: { [s.currency]: FieldValue.increment(s.amountMinor) }, count: FieldValue.increment(1) }, { merge: true });
    tx.update(sendRef(sendId), { status: 'sent', deviceId, sentAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp() });
    if (reqSnap) tx.update(reqSnap.ref, { status: 'paid', sendId, paidAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp() });
    const amount = money(inMinor, inCurrency);
    tx.set(db().collection('notifications').doc(`send_in_${sendId}`), {
      userId: s.toUid, recipientId: s.toUid, actorId: uid, category: 'system', priority: 'high', type: 'payment',
      title: 'Money received', body: `${amount} is in your Oneova balance.${s.note ? ` “${s.note}”` : ''}`,
      deepLink: '/wallet', isRead: false, createdAt: FieldValue.serverTimestamp(),
    });
  });
  const done = (await sendRef(sendId).get()).data()!;
  if (done.status !== 'sent') throw new HttpsError('failed-precondition', String(done.failureReason ?? 'The payment didn’t go through.'));
  logger.info('pay send', { sendId, mode, large: s.large === true });
  return { status: 'sent', sendId };
});

// ───────────────────────────── Requests ─────────────────────────────

export const payRequestCreate = onCall(async (req) => {
  await requireCapability(req, 'money');
  const uid = me(req);
  await limit(uid, 'pay_request_create', 30, 3600_000);
  const payer = await resolveTo(req.data?.from);
  if (payer.uid === uid) throw new HttpsError('failed-precondition', 'This is your own account.');
  const currency = currencyFor(await countryOf(uid));
  const amountMinor = toMinor(Number(req.data?.amount), currency);
  if (!Number.isSafeInteger(amountMinor) || amountMinor < toMinor(1, currency)) throw new HttpsError('invalid-argument', 'Enter an amount.');
  const note = typeof req.data?.note === 'string' ? req.data.note.trim().slice(0, 80) || null : null;
  const id = crypto.randomBytes(16).toString('base64url');
  const me_ = await personOf(uid);
  await db().runTransaction(async (tx) => {
    tx.set(requestRef(id), {
      requesterUid: uid, payerUid: payer.uid, amountMinor, currency, note, status: 'open',
      createdAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp(),
    });
    tx.set(db().collection('notifications').doc(`pay_request_${id}`), {
      userId: payer.uid, recipientId: payer.uid, actorId: uid, category: 'system', priority: 'high', type: 'payment',
      title: 'Money request', body: `${me_?.name ?? 'Someone'} asks you for ${money(amountMinor, currency)}.${note ? ` “${note}”` : ''}`,
      deepLink: `/pay/request/${id}`, isRead: false, createdAt: FieldValue.serverTimestamp(),
    });
  });
  return { requestId: id, to: publicView(payer), amountMinor, currency };
});

export const payRequestDecline = onCall(async (req) => {
  const uid = me(req);
  const id = String(req.data?.requestId ?? '');
  if (!ID.test(id)) throw new HttpsError('invalid-argument', 'Missing request.');
  await db().runTransaction(async (tx) => {
    const r = (await tx.get(requestRef(id))).data();
    if (!r || (r.payerUid !== uid && r.requesterUid !== uid)) throw new HttpsError('not-found', 'Request not found.');
    if (r.status === 'open') {
      tx.update(requestRef(id), { status: r.payerUid === uid ? 'declined' : 'cancelled', updatedAt: FieldValue.serverTimestamp() });
    }
  });
  return { ok: true };
});
