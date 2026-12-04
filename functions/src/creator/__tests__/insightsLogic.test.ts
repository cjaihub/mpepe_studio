import { test } from 'node:test';
import * as assert from 'node:assert/strict';
import { ageGroup, audienceFields, countryOf, hourKey, languageOf, normSource, stopKey } from '../insightsLogic';

test('unknown sources count as other', () => {
  assert.equal(normSource('forYou'), 'forYou');
  assert.equal(normSource('search'), 'search');
  assert.equal(normSource('hack'), 'other');
  assert.equal(normSource(undefined), 'other');
});

test('stop points in 5% steps, done from 90%', () => {
  assert.equal(stopKey(0, 10_000), 's00');
  assert.equal(stopKey(2_600, 10_000), 's05');
  assert.equal(stopKey(8_999, 10_000), 's17');
  assert.equal(stopKey(9_000, 10_000), 'done');
  assert.equal(stopKey(50_000, 10_000), 'done');
  assert.equal(stopKey(10, 0), 's00');
});

test('hour key is UTC', () => {
  assert.equal(hourKey(new Date(Date.UTC(2026, 11, 4, 7, 30))), 'h07');
});

test('age groups from a birth date, none under 13', () => {
  const now = new Date(Date.UTC(2026, 11, 4));
  assert.equal(ageGroup({ year: 2000, month: 1, day: 1 }, now), '25-34');
  assert.equal(ageGroup({ year: 2008, month: 12, day: 5 }, now), '13-17'); // turns 18 tomorrow
  assert.equal(ageGroup({ year: 2008, month: 12, day: 4 }, now), '18-24');
  assert.equal(ageGroup({ year: 2015, month: 1, day: 1 }, now), null);
  assert.equal(ageGroup({ year: 1970, month: 1, day: 1 }, now), '45+');
  assert.equal(ageGroup(null, now), null);
});

test('country and language from whichever field the profile has', () => {
  assert.equal(countryOf({ countryCode: 'ke' }), 'KE');
  assert.equal(countryOf({ location: { countryCode: 'NG' } }), 'NG');
  assert.equal(countryOf({ country: 'Kenya' }), null);
  assert.equal(languageOf({ preferredLanguage: 'sw-KE' }), 'sw');
  assert.equal(languageOf({}), null);
});

test('one follower changes total, country, language and age', () => {
  const f = audienceFields({ countryCode: 'UG', preferredLanguage: 'en' }, { year: 1999, month: 5, day: 1 }, new Date(Date.UTC(2026, 0, 1)));
  assert.deepEqual(f, ['total', 'country.UG', 'lang.en', 'age.25-34']);
  assert.deepEqual(audienceFields(undefined, null, new Date()), ['total', 'country.unknown', 'lang.unknown', 'age.unknown']);
});
