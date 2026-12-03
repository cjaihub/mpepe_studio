import { test } from 'node:test';
import * as assert from 'node:assert/strict';
import {
  PayConfig, balanceEntries, emptyBalanceLines, flutterwaveKeyIsLive, ledgerBalanced, methodsFor, modeOf, moneyModeFor,
  parseLiveCountries, paystackKeyIsLive, walletOn,
} from '../payLogic';

const off: PayConfig = { sandbox: false, wallet: false, mpesa: false, momo: false, flutterwave: false, paystack: false };

test('no country on real money: everything is test money', () => {
  const cfg = { ...off, sandbox: true, wallet: true, mpesa: true };
  assert.equal(moneyModeFor('KE', cfg), 'test');
  const m = methodsFor('KE', cfg);
  assert.ok(m.length > 0);
  assert.ok(m.every((x) => x.sandbox === true), 'every way to pay is marked test money');
  // M-Pesa with sandbox keys serves test money in Kenya.
  assert.equal(m.find((x) => x.id === 'momo:MPESA')!.provider, 'mpesa');
});

test('a partner with real keys is never used in a test-money country', () => {
  const cfg = { ...off, sandbox: true, wallet: true, mpesa: true, mpesaLive: true, flutterwave: true, flutterwaveLive: true };
  const m = methodsFor('KE', cfg);
  assert.ok(m.every((x) => x.provider === 'sandbox' || x.provider === 'oneova'), JSON.stringify(m.map((x) => x.provider)));
  assert.ok(m.every((x) => x.sandbox === true));
});

test('a real-money country: only real partners, no sandbox, no test tag', () => {
  const cfg = { ...off, sandbox: true, wallet: true, liveCountries: ['KE'], mpesa: true, mpesaLive: true };
  assert.equal(moneyModeFor('KE', cfg), 'real');
  const m = methodsFor('KE', cfg);
  assert.deepEqual(m.map((x) => x.id), ['momo:MPESA']);
  assert.equal(m[0].provider, 'mpesa');
  assert.notEqual(m[0].sandbox, true);
  // Test keys don't open a real-money country.
  assert.deepEqual(methodsFor('KE', { ...cfg, mpesaLive: false }), []);
  // The neighbour stays on test money at the same time.
  assert.ok(methodsFor('UG', cfg).every((x) => x.sandbox === true));
});

test('the Oneova balance for real money needs the licence switch', () => {
  const cfg = { ...off, sandbox: true, wallet: true, liveCountries: ['KE'] };
  assert.equal(walletOn('real', cfg), false);
  assert.equal(walletOn('test', cfg), true);
  assert.equal(methodsFor('KE', cfg).some((x) => x.id === 'balance'), false);
  assert.equal(methodsFor('KE', { ...cfg, walletReal: true })[0].id, 'balance');
});

test('live countries are read safely', () => {
  assert.deepEqual(parseLiveCountries(' ke, ug;RW  zz1 '), ['KE', 'UG', 'RW']);
  assert.deepEqual(parseLiveCountries(undefined), []);
  assert.deepEqual(parseLiveCountries(''), []);
});

test('stored money says which it is; anything from before the switch is test money', () => {
  assert.equal(modeOf(true), 'test');
  assert.equal(modeOf(false), 'real');
  assert.equal(modeOf(undefined), 'test');
  assert.equal(modeOf(null), 'test');
  assert.equal(modeOf('false'), 'test');
});

test('partner test keys are recognised', () => {
  assert.equal(flutterwaveKeyIsLive('FLWSECK_TEST-abc'), false);
  assert.equal(flutterwaveKeyIsLive('FLWSECK-abc'), true);
  assert.equal(paystackKeyIsLive('sk_test_abc'), false);
  assert.equal(paystackKeyIsLive('sk_live_abc'), true);
  assert.equal(paystackKeyIsLive(''), false);
});

test('closing a test balance is one balanced record', () => {
  const doc = { KES: { available: 5000, pending: 200, locked: 300 }, UGX: { available: 0 }, updatedAt: 'x', bad: 1 };
  const all = balanceEntries(doc);
  assert.equal(all.length, 3);
  const open = balanceEntries(doc, ['available', 'pending']);
  assert.deepEqual(open.map((e) => e.bucket), ['available', 'pending']);
  const lines = emptyBalanceLines('user:u1', open, 'test:closed');
  assert.ok(ledgerBalanced(lines));
  assert.equal(lines.find((l) => l.account === 'test:closed')!.amountMinor, 5200);
  assert.deepEqual(balanceEntries(undefined), []);
});
