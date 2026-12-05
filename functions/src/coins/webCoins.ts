/**
 * Coins and receipts on oneova.site/account (signed in with the same Oneova account).
 *
 *   webCoinShop    what this person can buy here: packs priced in their currency
 *                  (with the web bonus), the ways to pay, and whether their age allows it
 *   webReceipts    their payments made on oneova.site, newest first
 *
 * Paying itself goes through payCreate with purpose 'coins' and from 'web'
 * (pay/intents.ts): the server prices it, the payment company confirms it, and
 * the coins are added once in the same transaction as the ledger posting.
 */
import { onCall, HttpsError } from 'firebase-functions/v2/https';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';
import { countryOf } from '../pay/intents';
import { payRuntime } from '../pay/payConfig';
import { currencyFor, methodsFor, moneyModeFor } from '../pay/payLogic';
import { toMajor } from '../payments/provider';
import { AFRICA } from '../creator/payoutLogic';
import { ageBandOf } from '../teen/ageGuard';
import { allowed } from '../teen/age_logic';
import { parseWebCoinsConfig, webCoinMenu } from './webCoinsLogic';
import { parseWebPlanId, parseWebPremiumConfig } from '../creator/webPlanLogic';

const db = () => getFirestore();

export const webCoinShop = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const [country, rt, cfgSnap, band, wallet] = await Promise.all([
    countryOf(uid, req.data?.country),
    payRuntime(),
    db().doc('app_config/web_coins').get(),
    ageBandOf(uid, req.auth?.token as Record<string, unknown>),
    db().doc(`wallets/${uid}`).get(),
  ]);
  const wc = parseWebCoinsConfig(cfgSnap.data());
  const currency = currencyFor(country);
  const live = moneyModeFor(country, rt.cfg) === 'real';
  const packs = wc.enabled && live ? webCoinMenu(wc, currency).map((p) => ({ ...p, amount: toMajor(p.amountMinor, currency) })) : [];
  return {
    country,
    countryName: AFRICA[country]?.name ?? null,
    currency,
    open: wc.enabled && live && packs.length > 0,
    bonusPct: wc.bonusPct,
    packs,
    methods: live ? methodsFor(country, rt.cfg).filter((m) => m.rail !== 'balance').map((m) => ({ id: m.id, label: m.label, kind: m.kind, needsPhone: !!m.needsPhone, dial: AFRICA[country]?.dial ?? null })) : [],
    // 'needs_birthday' | 'not_allowed' | 'ok'
    age: band == null ? 'needs_birthday' : allowed(band, 'coins') && allowed(band, 'money') ? 'ok' : 'not_allowed',
    balanceCoins: Number(wallet.get('balanceCoins') ?? 0),
    seller: wc.seller,
  };
});

export const webReceipts = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const since = Timestamp.fromMillis(Date.now() - 400 * 86400_000);
  const [snap, cfgSnap] = await Promise.all([
    db().collection('pay_intents').where('uid', '==', uid).where('createdAt', '>', since).get(),
    db().doc('app_config/web_coins').get(),
  ]);
  const seller = parseWebCoinsConfig(cfgSnap.data()).seller;
  const rows = snap.docs
    .filter((d) => d.get('from') === 'web' && ['succeeded', 'refunded', 'review'].includes(String(d.get('status'))))
    .map((d) => {
      const x = d.data();
      return {
        id: d.id,
        purpose: x.purpose,
        what: x.purpose === 'coins' ? `${Number(x.coins ?? 0).toLocaleString('en-US')} coins` : x.purpose === 'premium' ? String(x.refId) : 'Payment',
        status: x.status,
        amount: toMajor(Number(x.amountMinor), String(x.currency)),
        currency: x.currency,
        method: x.method?.label ?? null,
        paidAtMs: (x.paidAt as Timestamp | undefined)?.toMillis() ?? (x.createdAt as Timestamp | undefined)?.toMillis() ?? null,
      };
    })
    .sort((a, b) => (b.paidAtMs ?? 0) - (a.paidAtMs ?? 0))
    .slice(0, 100);
  return { seller, receipts: rows };
});

/** Premium on oneova.site: prices in the buyer's currency and their current plans (Play and web). */
export const webPremiumShop = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const [country, rt, cfgSnap, band, sub, web, play] = await Promise.all([
    countryOf(uid, req.data?.country),
    payRuntime(),
    db().doc('app_config/web_premium').get(),
    ageBandOf(uid, req.auth?.token as Record<string, unknown>),
    db().doc(`subscriptions/${uid}`).get(),
    db().doc(`web_plans/${uid}`).get(),
    db().doc(`play_plans/${uid}`).get(),
  ]);
  const wp = parseWebPremiumConfig(cfgSnap.data());
  const currency = currencyFor(country);
  const live = moneyModeFor(country, rt.cfg) === 'real';
  const row = wp.prices[currency] ?? {};
  const options = wp.enabled && live
    ? Object.entries(row).map(([id, amountMinor]) => ({ id, ...parseWebPlanId(id)!, amountMinor, amount: toMajor(amountMinor, currency) }))
    : [];
  const t = (s: FirebaseFirestore.DocumentSnapshot) => (s.get('expiresAt') as Timestamp | undefined)?.toMillis() ?? null;
  const playData = play.exists ? play : sub.get('source') !== 'web' ? sub : null;
  return {
    country,
    currency,
    open: options.length > 0,
    options,
    methods: live ? methodsFor(country, rt.cfg).filter((m) => m.rail !== 'balance').map((m) => ({ id: m.id, label: m.label, kind: m.kind, needsPhone: !!m.needsPhone, dial: AFRICA[country]?.dial ?? null })) : [],
    age: band == null ? 'needs_birthday' : allowed(band, 'money') ? 'ok' : 'not_allowed',
    current: { plan: String(sub.get('plan') ?? 'free'), active: sub.get('active') === true && (t(sub) ?? 0) > Date.now(), source: sub.get('source') ?? null, expiresAtMs: t(sub) },
    web: web.exists ? { plan: String(web.get('plan')), expiresAtMs: t(web) } : null,
    play: playData && playData.get('active') === true && (t(playData) ?? 0) > Date.now()
      ? { plan: String(playData.get('plan')), expiresAtMs: t(playData), autoRenewing: playData.get('autoRenewing') === true } : null,
  };
});
