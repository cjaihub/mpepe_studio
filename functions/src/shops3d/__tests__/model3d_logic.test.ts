import { test } from 'node:test';
import * as assert from 'node:assert/strict';
import { adminRoute, httpsCode, model3dRoute, OpError, productAiRoute } from '../model3d_logic';

const VER = 'ver_0123456789abcdef01234567';
const JOB = 'job_0123456789abcdef01234567';

test('generate defaults to the product photos', () => {
  const r = model3dRoute('generate', { productId: 'p1' });
  assert.equal(r.method, 'POST');
  assert.equal(r.path, '/api/v1/3d/generate');
  assert.equal(r.bucket, 'generate');
  assert.deepEqual(r.body, { product_id: 'p1', media_type: 'images', media_paths: [] });
});

test('edits carry the model revision', () => {
  const r = model3dRoute('lighting', { productId: 'p1', revision: 7, lighting: { preset: 'warm' } });
  assert.equal(r.revision, 7);
  assert.equal(r.path, '/api/v1/3d/models/p1/lighting');
  assert.throws(() => model3dRoute('camera', { productId: 'p1' }), OpError);
});

test('ids are validated before anything is sent', () => {
  assert.throws(() => model3dRoute('editor', { productId: '../admin' }), /Invalid product/);
  assert.throws(() => model3dRoute('job', { jobId: 'x' }), /Invalid job/);
  assert.throws(() => model3dRoute('deleteVersion', { productId: 'p1', versionId: 'v1' }), /Invalid version/);
  assert.throws(() => model3dRoute('nope', {}), /Unknown 3D action/);
});

test('job routes', () => {
  assert.equal(model3dRoute('retry', { jobId: JOB }).path, `/api/v1/3d/jobs/${JOB}/retry`);
  assert.equal(model3dRoute('cancel', { jobId: JOB }).method, 'DELETE');
  assert.equal(model3dRoute('publish', { productId: 'p1', revision: 1, versionId: VER }).body?.version_id, VER);
});

test('replace and export need input', () => {
  assert.throws(() => model3dRoute('replace', { productId: 'p1' }), /new photos/);
  assert.deepEqual(model3dRoute('export', { productId: 'p1', formats: ['usdz', 'obj'] }).body, { formats: ['usdz'] });
});

test('product AI tasks', () => {
  const r = productAiRoute('translate', { title: 'Box', targetLanguages: ['fr', 3], productId: 'p1' });
  assert.equal(r.path, '/api/v1/ai/translate');
  assert.deepEqual(r.body?.target_languages, ['fr']);
  assert.equal(r.body?.product_id, 'p1');
  assert.throws(() => productAiRoute('hack', {}), /Unknown AI task/);
});

test('admin routes', () => {
  const r = adminRoute('jobs', { status: 'failed', limit: 999, sellerId: 'u1' });
  assert.deepEqual(r.query, { status: 'failed', seller_id: 'u1', limit: '200' });
  assert.equal(adminRoute('health', {}).path, '/api/v1/admin/system-health');
});

test('service errors map to callable codes', () => {
  assert.equal(httpsCode(402, 'entitlement_required'), 'resource-exhausted');
  assert.equal(httpsCode(409, 'quality_gate_failed'), 'failed-precondition');
  assert.equal(httpsCode(403), 'permission-denied');
  assert.equal(httpsCode(503, 'budget_exhausted'), 'unavailable');
  assert.equal(httpsCode(500), 'internal');
});

const SCAN = 's_0123456789abcdef0123';

test('live scan ops map to the scan routes with the same guards as generate', () => {
  const start = model3dRoute('scanStart', { productId: 'p1', partKind: 'interior', partLabel: '  Cabin  ' });
  assert.equal(start.method, 'POST');
  assert.equal(start.path, '/api/v1/3d/scans');
  assert.equal(start.bucket, 'write');
  assert.deepEqual(start.body, { product_id: 'p1', part_kind: 'interior', part_label: 'Cabin' });
  assert.equal(model3dRoute('scanStart', { productId: 'p1' }).body?.part_kind, 'exterior');
  assert.throws(() => model3dRoute('scanStart', { productId: 'p1', partKind: 'garage' }), /outside, inside/);
  assert.throws(() => model3dRoute('scanStart', { productId: '../x' }), /Invalid product/);

  const submit = model3dRoute('scanSubmit', { scanId: SCAN, idempotencyKey: 'scan-abc-123' });
  assert.equal(submit.path, `/api/v1/3d/scans/${SCAN}/submit`);
  assert.equal(submit.bucket, 'generate');
  assert.equal(submit.idempotencyKey, 'scan-abc-123');
  assert.equal(model3dRoute('scanSubmit', { scanId: SCAN, idempotencyKey: 'x' }).idempotencyKey, undefined);

  const status = model3dRoute('scanStatus', { scanId: SCAN });
  assert.equal(status.method, 'GET');
  assert.equal(status.bucket, 'read');
  assert.throws(() => model3dRoute('scanStatus', { scanId: 's_../../jobs' }), /Invalid scan/);
});

test('condition is a product AI task', () => {
  const r = productAiRoute('condition', { productId: 'p1', imagePaths: ['shops/u/products/p1/a.jpg'] });
  assert.equal(r.path, '/api/v1/ai/condition');
  assert.deepEqual(r.body?.image_paths, ['shops/u/products/p1/a.jpg']);
});
