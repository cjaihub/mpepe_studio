import { test } from 'node:test';
import * as assert from 'node:assert/strict';
import { DEFAULT_SELLER, overDailyLimit, parseWebCoinsConfig, webCoinMenu, webCoinPrice, webCoinsFor } from '../webCoinsLogic';

test('empty or missing config sells nothing', () => {
  const c = parseWebCoinsConfig(undefined);
  assert.equal(c.enabled, false);
  assert.equal(c.bonusPct, 10);
  assert.deepEqual(c.prices, {});
  assert.equal(c.seller, DEFAULT_SELLER);
});

test('web bonus adds 10% on top of the Play coins, rounded down', () => {
  assert.equal(webCoinsFor('coins_70', 10), 77);
  assert.equal(webCoinsFor('coins_10', 10), 11);
  assert.equal(webCoinsFor('coins_700', 10), 792); // 720 + 72
  assert.equal(webCoinsFor('coins_350', 0), 350);
  assert.equal(webCoinsFor('coins_350', 500), 525); // capped at 50%
  assert.equal(webCoinsFor('nope', 10), null);
});

test('bad prices, unknown packs and currencies are dropped', () => {
  const c = parseWebCoinsConfig({
    enabled: true, bonusPct: 12.7,
    prices: { KES: { coins_70: 15000, coins_fake: 100, coins_350: -5, coins_700: 1.5 }, kes: { coins_70: 1 }, NGN: 'x' },
    dailyLimitMinor: { KES: 2_000_000, USD: 0 },
  });
  assert.equal(c.bonusPct, 12);
  assert.deepEqual(c.prices, { KES: { coins_70: 15000 } });
  assert.deepEqual(c.dailyLimitMinor, { KES: 2_000_000 });
  assert.equal(webCoinPrice(c, 'KES', 'coins_70'), 15000);
  assert.equal(webCoinPrice(c, 'KES', 'coins_350'), null);
  assert.equal(webCoinPrice(c, 'UGX', 'coins_70'), null);
});

test('menu is cheapest first with bonus coins', () => {
  const c = parseWebCoinsConfig({ enabled: true, prices: { KES: { coins_350: 70000, coins_70: 15000 } } });
  assert.deepEqual(webCoinMenu(c, 'KES').map((p) => [p.packId, p.coins, p.baseCoins]), [['coins_70', 77, 70], ['coins_350', 385, 350]]);
  assert.deepEqual(webCoinMenu(c, 'NGN'), []);
});

test('daily limit: none set means no sales; otherwise spent + new must fit', () => {
  const c = parseWebCoinsConfig({ dailyLimitMinor: { KES: 100000 } });
  assert.equal(overDailyLimit(c, 'UGX', 0, 1), true);
  assert.equal(overDailyLimit(c, 'KES', 0, 100000), false);
  assert.equal(overDailyLimit(c, 'KES', 50000, 50001), true);
});
