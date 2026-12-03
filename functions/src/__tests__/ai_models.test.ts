import { test } from 'node:test';
import * as assert from 'node:assert/strict';
import { GEMINI_FLASH_MODELS, OPENROUTER_TEXT_MODEL, OPENROUTER_TEXT_MODELS, isOpenRouterModelGone } from '../vertexAi';

const RETIRED = ['google/gemini-2.5-flash', 'gemini-2.0-flash', 'gemini-1.5-flash'];

test('no retired model is the first choice', () => {
  assert.ok(OPENROUTER_TEXT_MODELS.length >= 2, 'keeps a backup OpenRouter model');
  assert.equal(OPENROUTER_TEXT_MODEL, OPENROUTER_TEXT_MODELS[0]);
  for (const m of RETIRED) {
    assert.notEqual(OPENROUTER_TEXT_MODEL, m);
    assert.notEqual(GEMINI_FLASH_MODELS[0], m);
  }
  assert.ok(!GEMINI_FLASH_MODELS.includes('gemini-1.5-flash'));
  assert.ok(!GEMINI_FLASH_MODELS.includes('gemini-2.0-flash'));
});

test('a missing model moves on to the next one', () => {
  assert.equal(isOpenRouterModelGone(404, ''), true);
  assert.equal(
    isOpenRouterModelGone(400, '{"error":{"message":"google/gemini-2.5-flash is no longer available on OpenRouter"}}'),
    true,
  );
  assert.equal(isOpenRouterModelGone(400, 'google/x is not a valid model ID'), true);
});

test('other errors do not try every model', () => {
  assert.equal(isOpenRouterModelGone(401, 'invalid api key'), false);
  assert.equal(isOpenRouterModelGone(429, 'rate limited'), false);
  assert.equal(isOpenRouterModelGone(500, 'internal error'), false);
});
