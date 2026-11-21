import { test } from 'node:test';
import * as assert from 'node:assert/strict';
import { library3dRoute, libraryErrorCode } from '../library3d_logic';
import { OpError } from '../model3d_logic';

const ASSET = 'lib_0123456789abcdef01234567';

test('match forwards the cleaned query', () => {
  const r = library3dRoute('match', {
    productId: 'p1', imagePaths: ['shops/u1/products/p1/a.jpg', 'shops/u2/products/x/b.jpg', '../x', 3],
    title: '  Pixel 9 ', brand: 'Google', gtin: '0840-2447-06111', partKind: 'exterior',
  }, 'u1');
  assert.equal(r.method, 'POST');
  assert.equal(r.path, '/api/v1/3d/library/match');
  assert.equal(r.bucket, 'ai');
  assert.deepEqual(r.body, {
    product_id: 'p1', image_paths: ['shops/u1/products/p1/a.jpg'], title: 'Pixel 9', brand: 'Google',
    gtin: '0840244706111', part_kind: 'exterior',
  });
});

test('match needs something to match on and valid fields', () => {
  assert.throws(() => library3dRoute('match', { title: 'Box' }, 'u1'), /product, photos or a barcode/);
  assert.throws(() => library3dRoute('match', { gtin: '12ab' }, 'u1'), /Barcode/);
  assert.throws(() => library3dRoute('match', { productId: '../p' }, 'u1'), /Invalid product/);
  assert.throws(() => library3dRoute('match', { productId: 'p1', partKind: 'roof' }, 'u1'), /Invalid part/);
  // Someone else's photos are dropped, which leaves nothing to match on.
  assert.throws(() => library3dRoute('match', { imagePaths: ['shops/u2/a.jpg'] }, 'u1'), OpError);
});

test('use validates ids', () => {
  const r = library3dRoute('use', { productId: 'p1', assetId: ASSET }, 'u1');
  assert.deepEqual(r.body, { product_id: 'p1', asset_id: ASSET });
  assert.equal(r.bucket, 'write');
  assert.throws(() => library3dRoute('use', { productId: 'p1', assetId: 'lib_x' }, 'u1'), /Invalid 3D model/);
  assert.throws(() => library3dRoute('use', { assetId: ASSET }, 'u1'), /Invalid product/);
  assert.throws(() => library3dRoute('nope', {}, 'u1'), /Unknown library action/);
});

test('library refusals map to failed-precondition', () => {
  assert.equal(libraryErrorCode('used_item_must_scan'), 'failed-precondition');
  assert.equal(libraryErrorCode('library_own_scan'), 'failed-precondition');
  assert.equal(libraryErrorCode('rate_limited'), undefined);
});
