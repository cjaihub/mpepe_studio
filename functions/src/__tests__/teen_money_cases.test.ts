/**
 * The two cases that kept the 18+ money checks switched off in build 49:
 *  1. Someone pays for coins in Google Play before giving a birthday.
 *  2. A gift goes to someone who hasn't given a birthday yet.
 */
import { test } from 'node:test';
import * as assert from 'node:assert/strict';
import { coinPurchaseStep, giftReceiverStep, allowed, PLAY_UNFINISHED_REFUND_DAYS } from '../teen/age_logic';

test('paid coins with no birthday: purchase waits (not refused, not finished)', () => {
  assert.equal(coinPurchaseStep(null), 'wait_for_birthday');
  assert.equal(coinPurchaseStep(undefined), 'wait_for_birthday');
  // Google gives the money back on its own if the purchase is never finished.
  assert.equal(PLAY_UNFINISHED_REFUND_DAYS, 3);
});

test('paid coins: 18+ get the coins, anyone younger is refunded', () => {
  assert.equal(coinPurchaseStep('adult'), 'credit');
  assert.equal(coinPurchaseStep('teen16'), 'refund');
  assert.equal(coinPurchaseStep('teen13'), 'refund');
  assert.equal(coinPurchaseStep('under13'), 'refund');
});

test('no purchase outcome keeps money without giving coins', () => {
  for (const band of [null, 'adult', 'teen16', 'teen13', 'under13'] as const) {
    const step = coinPurchaseStep(band);
    // Coins are only credited when the coins capability is allowed.
    assert.equal(step === 'credit', allowed(band, 'coins'), `band ${band}`);
  }
});

test('gift to someone with no birthday: not sent, receiver is asked', () => {
  assert.equal(giftReceiverStep(null), 'ask_birthday');
  assert.equal(giftReceiverStep(undefined), 'ask_birthday');
});

test('gifts reach 18+ only', () => {
  assert.equal(giftReceiverStep('adult'), 'deliver');
  assert.equal(giftReceiverStep('teen16'), 'cannot_receive');
  assert.equal(giftReceiverStep('teen13'), 'cannot_receive');
  assert.equal(giftReceiverStep('under13'), 'cannot_receive');
});
