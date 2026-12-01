import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  BATTLE_MS,
  GiftError,
  addToGoal,
  battleCounts,
  battleSideOf,
  battleWinner,
  dealCode,
  earnsDeal,
  gifterLevel,
  giftPrice,
  parseGift,
  parseGiftDeal,
  parseGoal,
  pickRecipient,
  summarize,
} from '../gift_logic';

test('prices come from the server catalog and the receiver keeps 80%', () => {
  assert.deepEqual(giftPrice('galaxy', 1), { total: 5000, hostCoins: 4000 });
  assert.deepEqual(giftPrice('rose', 3), { total: 3, hostCoins: 3 });
  assert.throws(() => parseGift({ giftId: 'free_money' }), GiftError);
  assert.throws(() => parseGift({ giftId: 'rose', qty: 100 }), GiftError);
});

test('gifts go to the host unless someone on stage is picked', () => {
  assert.equal(pickRecipient(undefined, 'host', 'me', undefined), 'host');
  assert.equal(pickRecipient('host', 'host', 'me', undefined), 'host');
  assert.equal(pickRecipient('guest1', 'host', 'me', 'guest'), 'guest1');
  assert.equal(pickRecipient('co', 'host', 'me', 'coHost'), 'co');
  assert.throws(() => pickRecipient('viewer2', 'host', 'me', 'viewer'), /not on stage/);
  assert.throws(() => pickRecipient('gone', 'host', 'me', undefined), /not on stage/);
  assert.throws(() => pickRecipient('me', 'host', 'me', 'guest'), /yourself/);
});

test('gift goal: input checks and the gift that crosses the line', () => {
  assert.throws(() => parseGoal({ title: 'x', target: 100 }, 0), GiftError);
  assert.throws(() => parseGoal({ title: 'Sing', target: 5 }, 0), GiftError);
  const g = parseGoal({ title: '  I will   sing ', target: 100 }, 1);
  assert.equal(g.title, 'I will sing');
  const a = addToGoal(g, 60, 2)!;
  assert.equal(a.justReached, false);
  const b = addToGoal(a.goal, 50, 3)!;
  assert.equal(b.justReached, true);
  assert.equal(b.goal.progress, 110);
  assert.equal(b.goal.reachedAtMs, 3);
  const c = addToGoal(b.goal, 10, 4)!;
  assert.equal(c.justReached, false, 'only once');
  assert.equal(c.goal.reachedAtMs, 3);
  assert.equal(addToGoal(undefined, 10, 0), null);
});

test('Sell Live deal: the deal gift or a bigger one earns it', () => {
  assert.throws(() => parseGiftDeal({ giftId: 'crown', percentOff: 70 }), GiftError);
  const d = parseGiftDeal({ giftId: 'crown', percentOff: 10 });
  assert.equal(d.validDays, 7);
  assert.ok(earnsDeal(d, 'crown'));
  assert.ok(earnsDeal(d, 'galaxy'));
  assert.equal(earnsDeal(d, 'rose'), null);
  assert.equal(earnsDeal(null, 'crown'), null);
  let i = 0;
  const code = dealCode(() => (i++ % 7) / 7);
  assert.match(code, /^GIFT[A-Z2-9]{8}$/);
  assert.doesNotMatch(code.slice(4), /[01IOL]/);
});

test('battles: side lookup, clock and winner', () => {
  const b = { a: { streamId: 's1' }, b: { streamId: 's2' } };
  assert.equal(battleSideOf(b, 's1'), 'a');
  assert.equal(battleSideOf(b, 's2'), 'b');
  assert.equal(battleSideOf(b, 's3'), null);
  assert.equal(battleCounts('on', 1000 + BATTLE_MS, 1000), true);
  assert.equal(battleCounts('on', 1000, 1000), false);
  assert.equal(battleCounts('invited', 5000, 1000), false);
  const side = (uid: string, score: number) => ({ uid, streamId: uid, name: uid, avatarUrl: '', score });
  assert.equal(battleWinner(side('x', 10), side('y', 3)), 'x');
  assert.equal(battleWinner(side('x', 1), side('y', 3)), 'y');
  assert.equal(battleWinner(side('x', 3), side('y', 3)), null);
});

test('gifter levels and end-of-live summary', () => {
  assert.equal(gifterLevel(0), 0);
  assert.equal(gifterLevel(50), 1);
  assert.equal(gifterLevel(999), 3);
  assert.equal(gifterLevel(2_000_000), 13);
  const s = summarize(
    [
      { uid: 'a', name: 'A', coins: 10 },
      { uid: 'b', name: 'B', coins: 500 },
      { uid: '', coins: 99 },
      { uid: 'c', coins: 0 },
    ],
    7,
  );
  assert.equal(s.coins, 510);
  assert.equal(s.gifters, 2);
  assert.equal(s.top[0].uid, 'b');
  assert.equal(s.gifts, 7);
});
