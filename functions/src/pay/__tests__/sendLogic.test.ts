import { test } from 'node:test';
import * as assert from 'node:assert/strict';
import * as crypto from 'crypto';
import {
  LIMITS_USD, PAY_CODE_LINK, TRUSTED_AFTER_MS, codeSealData, codeString, fitsKeepLimit, handleOf, levelFor, newCodeId,
  parseCode, riskCheck, sendPayload, usdLimitMinor, verifyCode, crossRate, convertDown, payForReceive,
} from '../sendLogic';
import { verifySignature } from '../devicesLogic';

const now = Date.UTC(2026, 11, 3);

test('levels: basic, verified, trusted after 30 quiet days', () => {
  assert.equal(levelFor({ kycStatus: 'none' }, now), 'basic');
  assert.equal(levelFor({ kycStatus: 'review' }, now), 'basic');
  assert.equal(levelFor({ kycStatus: 'verified', verifiedAtMs: now - 1000 }, now), 'verified');
  assert.equal(levelFor({ kycStatus: 'verified', verifiedAtMs: now - TRUSTED_AFTER_MS }, now), 'trusted');
  assert.equal(levelFor({ kycStatus: 'verified', verifiedAtMs: now - TRUSTED_AFTER_MS, holds: ['fraud_check'] }, now), 'verified');
  assert.equal(levelFor({ kycStatus: 'verified', verifiedAtMs: null }, now), 'verified');
});

test('limits follow the plan table and convert to local money', () => {
  assert.deepEqual(LIMITS_USD.basic, { payPerDay: 50, keep: 0, withdrawPerDay: 0 });
  assert.deepEqual(LIMITS_USD.verified, { payPerDay: 300, keep: 500, withdrawPerDay: 200 });
  assert.deepEqual(LIMITS_USD.trusted, { payPerDay: 1000, keep: 2000, withdrawPerDay: 1000 });
  assert.equal(usdLimitMinor(50, 'KES', 129.5), 647_500); // KES 6,475.00
  assert.equal(usdLimitMinor(50, 'UGX', 3700), 185_000); // no cents in UGX
  assert.equal(usdLimitMinor(50, 'KES', null), null);
  assert.equal(usdLimitMinor(0, 'KES', 129.5), 0);
});

test('risk: most payments just go', () => {
  const base = { dailyLimitMinor: 10_000, sentTodayMinor: 0, sendsLastTenMin: 0, firstTimeReceiver: false, accountAgeMs: 90 * 86400_000 };
  assert.deepEqual(riskCheck({ ...base, amountMinor: 1_000 }), { decision: 'ok' });
  assert.equal(riskCheck({ ...base, amountMinor: 6_000 }).decision, 'step_up');
  assert.equal(riskCheck({ ...base, amountMinor: 3_000, firstTimeReceiver: true }).reason, 'new_receiver');
  assert.equal(riskCheck({ ...base, amountMinor: 3_000, accountAgeMs: 3600_000 }).reason, 'new_account');
  assert.equal(riskCheck({ ...base, amountMinor: 1_000, firstTimeReceiver: true }).decision, 'ok');
  assert.equal(riskCheck({ ...base, amountMinor: 2_000, sentTodayMinor: 9_000 }).reason, 'over_daily_limit');
  assert.equal(riskCheck({ ...base, amountMinor: 100, sendsLastTenMin: 8 }).reason, 'too_fast');
  assert.equal(riskCheck({ ...base, amountMinor: 0 }).decision, 'block');
  assert.equal(riskCheck({ ...base, dailyLimitMinor: 0, amountMinor: 1 }).decision, 'block');
});

test('the most kept in balance applies to real money only', () => {
  assert.equal(fitsKeepLimit('test', 10_000_000, 0), true);
  assert.equal(fitsKeepLimit('real', 100, 0), false);
  assert.equal(fitsKeepLimit('real', 500, 500), true);
  assert.equal(fitsKeepLimit('real', 501, 500), false);
  assert.equal(fitsKeepLimit('real', 1, null), false);
});

test('the phone signs every detail: a changed amount or receiver fails', () => {
  const { publicKey, privateKey } = crypto.generateKeyPairSync('ec', { namedCurve: 'P-256' });
  const spki = publicKey.export({ type: 'spki', format: 'der' });
  const terms = { uid: 'a', sendId: 's1', toUid: 'b', amountMinor: 5000, currency: 'KES', mode: 'test' as const, challenge: 'c' };
  const sig = crypto.sign('sha256', sendPayload(terms), privateKey);
  assert.ok(verifySignature(spki, sendPayload(terms), sig));
  assert.ok(!verifySignature(spki, sendPayload({ ...terms, amountMinor: 50000 }), sig));
  assert.ok(!verifySignature(spki, sendPayload({ ...terms, toUid: 'thief' }), sig));
  assert.ok(!verifySignature(spki, sendPayload({ ...terms, mode: 'real' }), sig));
});

test('Oneova code: sealed, a changed letter or a fake fails', () => {
  const oneova = crypto.generateKeyPairSync('ec', { namedCurve: 'P-256' });
  const pem = oneova.publicKey.export({ type: 'spki', format: 'pem' }).toString();
  const id = newCodeId();
  const code = codeString(id, crypto.sign('sha256', codeSealData(id), oneova.privateKey));
  assert.equal(verifyCode(code, pem), id);
  assert.equal(verifyCode(`${PAY_CODE_LINK}${code}?x=1`, pem), id);
  // One letter changed in the code id.
  const flipped = code.replace(`.${id}.`, `.${id[0] === 'A' ? 'B' : 'A'}${id.slice(1)}.`);
  assert.equal(verifyCode(flipped, pem), null);
  // A code sealed with any other key.
  const fake = crypto.generateKeyPairSync('ec', { namedCurve: 'P-256' });
  assert.equal(verifyCode(codeString(id, crypto.sign('sha256', codeSealData(id), fake.privateKey)), pem), null);
  assert.equal(verifyCode('OV1.short.sig', pem), null);
  assert.equal(parseCode('https://example.com/pay/x'), null);
  assert.equal(verifyCode(code, ''), null);
});

test('@names are read safely', () => {
  assert.equal(handleOf(' @Cj.Josh '), 'cj.josh');
  assert.equal(handleOf('a'), null);
  assert.equal(handleOf('bad name'), null);
});

test('between currencies: rate from stored USD rates, missing ones refused', () => {
  assert.ok(Math.abs(crossRate(129.5, 1)! - 1 / 129.5) < 1e-12);
  assert.equal(crossRate(null, 1), null);
  assert.equal(crossRate(0, 1), null);
  assert.equal(crossRate(129.5, Number.NaN), null);
});

test('between currencies: the receiver amount rounds down, never making money up', () => {
  const rate = crossRate(129.5, 3700)!; // KES -> UGX
  assert.equal(convertDown(100_00, 'KES', 'UGX', rate), Math.floor(100 * (3700 / 129.5)));
  assert.equal(convertDown(1, 'KES', 'USD', crossRate(129.5, 1)!), 0);
});

test('between currencies: paying a request sends just enough for it to arrive in full', () => {
  const rate = crossRate(129.5, 1)!; // KES -> USD
  const pay = payForReceive(10_00, 'KES', 'USD', rate);
  assert.ok(convertDown(pay, 'KES', 'USD', rate) >= 10_00);
  assert.ok(convertDown(pay - 1, 'KES', 'USD', rate) < 10_00);
});

test('between currencies: the approval signs what the receiver gets; same-currency approvals unchanged', () => {
  const base = { uid: 'a', sendId: 's', toUid: 'b', amountMinor: 500, currency: 'KES', mode: 'test' as const, challenge: 'c' };
  assert.ok(!sendPayload(base).toString().includes('receive'));
  const cross = sendPayload({ ...base, receiveMinor: 3, receiveCurrency: 'USD' }).toString();
  assert.ok(cross.includes('"receiveMinor":3'));
  assert.notEqual(cross, sendPayload({ ...base, receiveMinor: 4, receiveCurrency: 'USD' }).toString());
});
