import { test } from 'node:test';
import * as assert from 'node:assert/strict';
import { addMonths, parseWebPlanId, parseWebPremiumConfig, pickPlan, webPlanPurchase } from '../webPlanLogic';

const D = (s: string) => Date.parse(s);
const now = D('2026-12-05T10:00:00Z');

test('plan ids', () => {
  assert.deepEqual(parseWebPlanId('pro_12'), { plan: 'pro', months: 12 });
  assert.equal(parseWebPlanId('pro_3'), null);
  assert.equal(parseWebPlanId('gold_1'), null);
});

test('config drops bad prices', () => {
  const c = parseWebPremiumConfig({ enabled: true, prices: { KES: { plus_1: 30000, plus_2: 1, pro_1: -1 }, usd: { plus_1: 5 } } });
  assert.deepEqual(c, { enabled: true, prices: { KES: { plus_1: 30000 } } });
  assert.equal(parseWebPremiumConfig(null).enabled, false);
});

test('months are calendar months, end of month safe', () => {
  assert.equal(new Date(addMonths(D('2026-01-31T08:00:00Z'), 1)).toISOString(), '2026-02-28T08:00:00.000Z');
  assert.equal(new Date(addMonths(D('2026-12-05T10:00:00Z'), 12)).toISOString(), '2027-12-05T10:00:00.000Z');
});

test('first purchase starts now', () => {
  const r = webPlanPurchase(null, 'plus_1', now);
  assert.ok(r.ok && r.startsAtMs === now && new Date(r.expiresAtMs).toISOString() === '2027-01-05T10:00:00.000Z');
});

test('same plan adds time to the end; expired starts fresh', () => {
  const cur = { plan: 'plus', expiresAtMs: D('2026-12-20T00:00:00Z') };
  const r = webPlanPurchase(cur, 'plus_1', now);
  assert.ok(r.ok && new Date(r.expiresAtMs).toISOString() === '2027-01-20T00:00:00.000Z');
  const old = webPlanPurchase({ plan: 'pro', expiresAtMs: D('2026-11-01T00:00:00Z') }, 'plus_12', now);
  assert.ok(old.ok && old.startsAtMs === now);
});

test('a different plan while one runs is refused', () => {
  const r = webPlanPurchase({ plan: 'plus', expiresAtMs: D('2026-12-20T00:00:00Z') }, 'pro_1', now);
  assert.equal(r.ok, false);
});

test('pickPlan: longer wins, else the running one, else free', () => {
  const play = { plan: 'pro', expiresAtMs: D('2026-12-10T00:00:00Z'), active: true };
  const web = { plan: 'plus', expiresAtMs: D('2027-03-01T00:00:00Z') };
  assert.equal(pickPlan(play, web, now).source, 'web');
  assert.equal(pickPlan(play, null, now).plan, 'pro');
  assert.equal(pickPlan({ ...play, active: false }, web, now).source, 'web');
  assert.deepEqual(pickPlan({ ...play, active: false }, { plan: 'plus', expiresAtMs: D('2026-01-01T00:00:00Z') }, now), { source: null, plan: 'free', expiresAtMs: null });
  // Tie: the higher plan.
  assert.equal(pickPlan({ plan: 'plus', expiresAtMs: D('2027-01-01T00:00:00Z') }, { plan: 'biz', expiresAtMs: D('2027-01-01T00:00:00Z') }, now).plan, 'biz');
});
