import { test } from 'node:test';
import * as assert from 'node:assert/strict';
import { ledgerBalanced } from '../payLogic';
import {
  CardForDecision, assertNoCardSecrets, cardActionPayload, containsPan, dayKey, decidePurchase, defaultLimits, holdLines,
  holdAccount, luhn, nameOnCardOf, needsStrongApproval, pocketAccount, pocketLines, redact, refundLines, returnLines,
  settleLines, validLimits, colourOf,
} from '../cards/cardLogic';
import { TestCardPartner, testCard, testDetails } from '../cards/testCardPartner';

const now = Date.UTC(2026, 11, 3, 12);
const card = (over: Partial<CardForDecision> = {}): CardForDecision => ({
  status: 'active', currency: 'KES', limits: { perTxMinor: 1_000_000, dailyMinor: 2_000_000 }, online: true, abroad: false,
  homeCountry: 'KE', spend: null, pocketMinor: 0, spendFromBalance: true, ...over,
});
const ask = (amountMinor: number, over: Partial<{ online: boolean; merchantCountry: string | null; currency: string }> = {}) => ({
  amountMinor, currency: 'KES', online: true, merchantCountry: 'KE', ...over,
});

test('card numbers never get stored or logged', () => {
  assert.equal(luhn('4111111111111111'), true);
  assert.equal(luhn('4111111111111112'), false);
  assert.equal(containsPan('card 4111 1111 1111 1111 ok'), true);
  assert.equal(containsPan('order 1234567890123'), false);
  assert.throws(() => assertNoCardSecrets({ note: 'pay 4111-1111-1111-1111' }));
  assert.throws(() => assertNoCardSecrets({ cvv: '123' }));
  assert.throws(() => assertNoCardSecrets({ nested: { pan: 'x' } }));
  assert.throws(() => assertNoCardSecrets({ securityCode: '000' }));
  assert.doesNotThrow(() => assertNoCardSecrets({ last4: '1111', expMonth: 3, expYear: 2030, limits: { perTxMinor: 100, dailyMinor: 200 } }));
  assert.equal(redact('got 4111111111111111 back'), 'got ••••1111 back');
});

test('name on card and colour are cleaned', () => {
  assert.equal(nameOnCardOf('  Aboul   Tuyizere '), 'ABOUL TUYIZERE');
  assert.equal(nameOnCardOf('Zoë O’Neil'), null); // curly apostrophe isn't allowed
  assert.equal(nameOnCardOf("Zoë O'Neil"), "ZOE O'NEIL");
  assert.equal(nameOnCardOf('A'), null);
  assert.equal(nameOnCardOf('Robert 1234'), null);
  assert.equal(colourOf('bloom'), 'bloom');
  assert.equal(colourOf('neon'), 'ocean');
});

test('limits fit inside the person’s level', () => {
  assert.deepEqual(defaultLimits(3_885_000), { perTxMinor: 1_942_500, dailyMinor: 3_885_000 });
  assert.equal(validLimits({ perTxMinor: 100, dailyMinor: 200 }, 200), true);
  assert.equal(validLimits({ perTxMinor: 300, dailyMinor: 200 }, 500), false); // one purchase over the day
  assert.equal(validLimits({ perTxMinor: 100, dailyMinor: 600 }, 500), false); // day over the level
  assert.equal(validLimits({ perTxMinor: 0, dailyMinor: 100 }, 500), false);
  assert.equal(validLimits({ perTxMinor: 1.5, dailyMinor: 100 }, 500), false);
});

test('purchase checks: status, switches, limits, money', () => {
  assert.equal(decidePurchase(null, ask(100), 1000, 1000, now).reason, 'card_not_found');
  assert.equal(decidePurchase(card({ status: 'frozen' }), ask(100), 1000, 1000, now).reason, 'card_frozen');
  assert.equal(decidePurchase(card({ status: 'closed' }), ask(100), 1000, 1000, now).reason, 'card_closed');
  assert.equal(decidePurchase(card(), ask(0), 1000, 1000, now).reason, 'bad_amount');
  assert.equal(decidePurchase(card(), ask(100, { currency: 'USD' }), 1000, 1000, now).reason, 'currency_mismatch');
  assert.equal(decidePurchase(card({ online: false }), ask(100), 1000, 1000, now).reason, 'online_off');
  assert.equal(decidePurchase(card(), ask(100, { merchantCountry: 'FR' }), 1000, 1000, now).reason, 'abroad_off');
  assert.equal(decidePurchase(card({ abroad: true }), ask(100, { merchantCountry: 'FR' }), 1000, 1000, now).approve, true);
  assert.equal(decidePurchase(card({ limits: { perTxMinor: 50, dailyMinor: 500 } }), ask(100), 1000, 1000, now).reason, 'over_tx_limit');
  assert.equal(decidePurchase(card({ spend: { day: dayKey(now), minor: 1_950_000 } }), ask(100_000), 1e9, 1e9, now).reason, 'over_daily_limit');
  // Yesterday's spending doesn't count today.
  assert.equal(decidePurchase(card({ spend: { day: '2026-12-02', minor: 1_950_000 } }), ask(100_000), 1e9, 1e9, now).approve, true);
  assert.equal(decidePurchase(card(), ask(100), 1000, 99, now).reason, 'over_level_limit');
  assert.equal(decidePurchase(card(), ask(1001), 1000, 5000, now).reason, 'not_enough_money');
});

test('pocket first, then balance; balance off caps the card at its pocket', () => {
  const both = decidePurchase(card({ pocketMinor: 300 }), ask(1000), 5000, 5000, now);
  assert.deepEqual([both.approve, both.fromPocket, both.fromBalance], [true, 300, 700]);
  const pocketOnly = decidePurchase(card({ pocketMinor: 300, spendFromBalance: false }), ask(1000), 5000, 5000, now);
  assert.equal(pocketOnly.reason, 'not_enough_money');
  const fits = decidePurchase(card({ pocketMinor: 3000, spendFromBalance: false }), ask(1000), 0, 5000, now);
  assert.deepEqual([fits.approve, fits.fromPocket, fits.fromBalance], [true, 1000, 0]);
});

test('every card posting adds up to zero', () => {
  const p = pocketLines('u1', 'c1', 'KES', 500);
  assert.ok(ledgerBalanced(p));
  assert.deepEqual(p.map((l) => [l.account, l.amountMinor]), [['user:u1', -500], [pocketAccount('c1'), 500]]);
  const h = holdLines('u1', 'c1', 'KES', 300, 700);
  assert.ok(ledgerBalanced(h));
  assert.equal(h.find((l) => l.account === holdAccount('c1'))!.amountMinor, 1000);
  assert.ok(ledgerBalanced(refundLines('u1', 'test', 'KES', 400)));
});

test('a cancelled purchase goes back where it came from, pocket part first', () => {
  const r = returnLines('u1', 'c1', 'KES', 1000, { heldMinor: 1000, pocketHeldMinor: 300 });
  assert.ok(ledgerBalanced(r.lines));
  assert.deepEqual([r.toPocket, r.toBalance], [300, 700]);
  // Never more than what is held.
  const over = returnLines('u1', 'c1', 'KES', 5000, { heldMinor: 200, pocketHeldMinor: 0 });
  assert.deepEqual([over.toPocket, over.toBalance], [0, 200]);
});

test('settling: exact, less, more and more than the balance', () => {
  const held = { heldMinor: 1000, pocketHeldMinor: 200 };
  const exact = settleLines('u1', 'c1', 'test', 'KES', 1000, held, 0);
  assert.ok(ledgerBalanced(exact.lines));
  assert.deepEqual(exact.lines.map((l) => [l.account, l.amountMinor]), [['cardhold:c1', -1000], ['cardpartner:test', 1000]]);
  const less = settleLines('u1', 'c1', 'test', 'KES', 900, held, 0);
  assert.ok(ledgerBalanced(less.lines));
  assert.equal(less.toPocket + less.toBalance, 100);
  assert.equal(less.lines.find((l) => l.account === 'cardhold:c1')!.amountMinor, -1000);
  const more = settleLines('u1', 'c1', 'test', 'KES', 1100, held, 5000);
  assert.ok(ledgerBalanced(more.lines));
  assert.deepEqual([more.extraFromBalance, more.shortfallMinor], [100, 0]);
  const short = settleLines('u1', 'c1', 'test', 'KES', 1100, held, 40);
  assert.ok(ledgerBalanced(short.lines));
  assert.deepEqual([short.extraFromBalance, short.shortfallMinor], [40, 60]);
});

test('the phone signs every detail of a card action', () => {
  const base = { uid: 'u1', actionId: 'a1', action: 'pocket_in' as const, cardId: 'c1', mode: 'test' as const, params: { amountMinor: 500, currency: 'KES' }, challenge: 'x' };
  const a = cardActionPayload(base);
  assert.notDeepEqual(a, cardActionPayload({ ...base, params: { amountMinor: 5000, currency: 'KES' } }));
  assert.notDeepEqual(a, cardActionPayload({ ...base, mode: 'real' }));
  assert.notDeepEqual(a, cardActionPayload({ ...base, cardId: 'c2' }));
  assert.deepEqual(a, cardActionPayload({ ...base, params: { currency: 'KES', amountMinor: 500 } })); // key order doesn't matter
  assert.equal(needsStrongApproval('pocket_in', 600, 1000), true);
  assert.equal(needsStrongApproval('pocket_in', 400, 1000), false);
  assert.equal(needsStrongApproval('details', 0, 1000), false);
});

test('test partner: same card on retry, marked details, no real card numbers', async () => {
  const p = new TestCardPartner('s3cret');
  assert.equal(p.test, true);
  const a = await p.createCard({ reference: 'card-ref-1', uid: 'u1', nameOnCard: 'A B', currency: 'KES', limits: { perTxMinor: 1, dailyMinor: 1 } });
  const b = await p.createCard({ reference: 'card-ref-1', uid: 'u1', nameOnCard: 'A B', currency: 'KES', limits: { perTxMinor: 1, dailyMinor: 1 } });
  assert.equal(a.kind, 'ok');
  assert.deepEqual(a, b);
  const c = testCard('card-ref-1', now);
  assert.match(c.partnerCardId, /^tc_/);
  assert.match(c.last4, /^\d{4}$/);
  const d = testDetails(c.partnerCardId, c.last4, c.expMonth, c.expYear, 'A B', now);
  assert.equal(d.type, 'test');
  if (d.type === 'test') {
    assert.ok(d.number.startsWith('0000 '), 'test numbers start with 0000, which no card network uses');
    assert.equal(d.expiresAt, now + 30_000);
  }
  const notTest = await p.detailsView({ ...c, partnerCardId: 'real_123' }, 'A B');
  assert.equal(notTest.kind, 'rejected');
});

test('test partner messages: signature checked, bad bodies ignored', () => {
  const p = new TestCardPartner('s3cret');
  const body = { type: 'purchase.request', eventId: 'evt_12345678', purchaseId: 'pur_12345678', cardId: 'tc_1', amountMinor: 500, currency: 'kes', merchant: 'Shop\nX', merchantCountry: 'ke', online: true };
  const raw = Buffer.from(JSON.stringify(body));
  assert.equal(p.verifyWebhook({ 'x-oneova-signature': p.sign(raw) }, raw), true);
  assert.equal(p.verifyWebhook({ 'x-oneova-signature': p.sign(Buffer.from('other')) }, raw), false);
  assert.equal(new TestCardPartner(null).verifyWebhook({ 'x-oneova-signature': p.sign(raw) }, raw), false);
  const ev = p.parseWebhook(body)!;
  assert.deepEqual([ev.currency, ev.merchant, ev.merchantCountry], ['KES', 'Shop X', 'KE']);
  assert.equal(p.parseWebhook({ ...body, amountMinor: -5 }), null);
  assert.equal(p.parseWebhook({ ...body, type: 'card.hacked' }), null);
  assert.equal(p.parseWebhook({ ...body, eventId: 'x' }), null);
});
