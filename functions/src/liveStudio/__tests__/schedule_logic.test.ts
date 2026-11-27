import { test } from 'node:test';
import * as assert from 'node:assert/strict';
import {
  MISSED_AFTER_MS,
  REMIND_BEFORE_MS,
  ScheduleError,
  parseScheduleInput,
  startsInLabel,
  tickAction,
  youtubePrivacy,
} from '../schedule_logic';

const NOW = Date.UTC(2026, 10, 27, 12, 0, 0);
const HOUR = 60 * 60_000;

test('parseScheduleInput accepts a valid live and keeps only API platforms', () => {
  const s = parseScheduleInput(
    { title: '  New drop  ', startAtMs: NOW + HOUR, mode: 'shop', platforms: ['youtube', 'tiktok', 'youtube'], coverUrl: 'https://x/y.jpg' },
    NOW,
  );
  assert.equal(s.title, 'New drop');
  assert.equal(s.mode, 'shop');
  assert.deepEqual(s.platforms, ['youtube']);
  assert.equal(s.coverUrl, 'https://x/y.jpg');
  assert.equal(s.audienceMode, 'public');
});

test('parseScheduleInput rejects bad times and titles', () => {
  assert.throws(() => parseScheduleInput({ title: 'x', startAtMs: NOW + 60_000 }, NOW), ScheduleError);
  assert.throws(() => parseScheduleInput({ title: 'x', startAtMs: NOW + 31 * 24 * HOUR }, NOW), ScheduleError);
  assert.throws(() => parseScheduleInput({ title: '', startAtMs: NOW + HOUR }, NOW), ScheduleError);
  assert.throws(() => parseScheduleInput({ title: 'x' }, NOW), ScheduleError);
});

test('followers-only lives are never put on public platforms', () => {
  const s = parseScheduleInput({ title: 'x', startAtMs: NOW + HOUR, audienceMode: 'followers', platforms: ['youtube'] }, NOW);
  assert.deepEqual(s.platforms, []);
  assert.equal(youtubePrivacy('followers'), 'unlisted');
});

test('unknown mode falls back to solo, non-https cover dropped', () => {
  const s = parseScheduleInput({ title: 'x', startAtMs: NOW + HOUR, mode: 'weird', coverUrl: 'http://a' }, NOW);
  assert.equal(s.mode, 'solo');
  assert.equal(s.coverUrl, null);
});

test('tickAction: remind, start, missed, nothing', () => {
  const base = { status: 'upcoming' as const, reminded: false, startNoticeSent: false };
  assert.equal(tickAction({ ...base, startAtMs: NOW + HOUR }, NOW), null);
  assert.equal(tickAction({ ...base, startAtMs: NOW + REMIND_BEFORE_MS - 1 }, NOW), 'remind');
  assert.equal(tickAction({ ...base, reminded: true, startAtMs: NOW + 60_000 }, NOW), null);
  assert.equal(tickAction({ ...base, startAtMs: NOW - 1 }, NOW), 'startNow');
  assert.equal(tickAction({ ...base, startNoticeSent: true, startAtMs: NOW - 1 }, NOW), null);
  assert.equal(tickAction({ ...base, startAtMs: NOW - MISSED_AFTER_MS }, NOW), 'missed');
  assert.equal(tickAction({ ...base, status: 'live', startAtMs: NOW - 1 }, NOW), null);
});

test('startsInLabel', () => {
  assert.equal(startsInLabel(NOW + 15 * 60_000, NOW), 'in 15 min');
  assert.equal(startsInLabel(NOW + 2 * HOUR, NOW), 'in 2 h');
  assert.equal(startsInLabel(NOW + 49 * HOUR, NOW), 'in 2 days');
});
