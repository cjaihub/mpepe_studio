import { test } from 'node:test';
import * as assert from 'node:assert/strict';
import { ageOn, bandFor, checkBirthDate, allowed, teenDefaults, parentCode } from '../teen/age_logic';

const NOW = new Date(Date.UTC(2026, 10, 29)); // 29 Nov 2026

test('age counts the birthday only once it has happened', () => {
  assert.equal(ageOn({ year: 2013, month: 11, day: 29 }, NOW), 13);
  assert.equal(ageOn({ year: 2013, month: 11, day: 30 }, NOW), 12);
  assert.equal(ageOn({ year: 2013, month: 12, day: 1 }, NOW), 12);
  assert.equal(ageOn({ year: 2008, month: 11, day: 29 }, NOW), 18);
});

test('bands: under 13, 13–15, 16–17, 18+', () => {
  assert.equal(bandFor(12), 'under13');
  assert.equal(bandFor(13), 'teen13');
  assert.equal(bandFor(15), 'teen13');
  assert.equal(bandFor(16), 'teen16');
  assert.equal(bandFor(17), 'teen16');
  assert.equal(bandFor(18), 'adult');
});

test('rejects dates that do not exist or are in the future', () => {
  assert.throws(() => checkBirthDate({ year: 2010, month: 2, day: 30 }, NOW));
  assert.throws(() => checkBirthDate({ year: 2027, month: 1, day: 1 }, NOW));
  assert.throws(() => checkBirthDate({ year: 1800, month: 1, day: 1 }, NOW));
  assert.throws(() => checkBirthDate({ year: '2010' }, NOW));
  assert.deepEqual(checkBirthDate({ year: 2010, month: 2, day: 28 }, NOW), { year: 2010, month: 2, day: 28 });
});

test('money, coins and gifts are 18+ only; unknown age is treated strictly', () => {
  for (const cap of ['money', 'coins', 'matureContent', 'dmStrangers'] as const) {
    assert.equal(allowed('teen13', cap), false);
    assert.equal(allowed('teen16', cap), false);
    assert.equal(allowed(null, cap), false);
    assert.equal(allowed('adult', cap), true);
  }
  assert.equal(allowed('teen13', 'goLive'), false);
  assert.equal(allowed('teen16', 'goLive'), true);
  assert.equal(allowed(undefined, 'goLive'), false);
});

test('teens start private with messages only from people they follow', () => {
  for (const b of ['teen13', 'teen16'] as const) {
    const d = teenDefaults(b)!;
    assert.equal(d.privateAccount, true);
    assert.equal(d.dmFrom, 'following');
    assert.equal(d.hideMatureContent, true);
  }
  assert.equal(teenDefaults('adult'), null);
});

test('parent codes are 6 easy-to-read characters', () => {
  const c = parentCode();
  assert.match(c, /^[A-HJ-NP-Z2-9]{6}$/);
});
