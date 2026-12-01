import { test } from 'node:test';
import * as assert from 'node:assert/strict';
import { planHlsJob } from '../reelsHlsLogic';

const reel = (over: Record<string, unknown> = {}) => ({
  type: 'short_video',
  authorId: 'user_1',
  storagePaths: ['content/user_1/1733100000000_post.mp4', 'content/user_1/1733100000000_cover.jpg'],
  mediaMetadata: { durationMs: 28000 },
  coverTimeMs: 1500,
  ...over,
});

test('a posted short video is converted from its own upload', () => {
  assert.deepEqual(planHlsJob('abc123', reel()), {
    sourceObject: 'content/user_1/1733100000000_post.mp4',
    coverMs: 1500,
  });
});

test('photos, already-claimed posts and bad ids are skipped', () => {
  assert.equal(planHlsJob('abc', reel({ type: 'photo' })), null);
  assert.equal(planHlsJob('abc', reel({ hls: { status: 'processing' } })), null);
  assert.equal(planHlsJob('a/b', reel()), null);
  assert.equal(planHlsJob('abc', undefined), null);
});

test("a post cannot point the job at someone else's upload", () => {
  assert.equal(planHlsJob('abc', reel({ storagePaths: ['content/user_2/1_post.mp4'] })), null);
  assert.equal(planHlsJob('abc', reel({ storagePaths: ['content/user_1/../user_2/1_post.mp4'] })), null);
  assert.equal(planHlsJob('abc', reel({ storagePaths: ['masters/user_1/1_post.mp4'] })), null);
  assert.equal(planHlsJob('abc', reel({ storagePaths: [] })), null);
});

test('very long videos are skipped and a missing cover time is 0', () => {
  assert.equal(planHlsJob('abc', reel({ mediaMetadata: { durationMs: 11 * 60 * 1000 } })), null);
  assert.equal(planHlsJob('abc', reel({ coverTimeMs: undefined }))?.coverMs, 0);
});
