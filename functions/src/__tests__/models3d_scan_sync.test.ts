import { test } from 'node:test';
import * as assert from 'node:assert/strict';
import { scanFieldsAfterAttach } from '../models3d/scanSync';

test('a product that is not saved yet only gets the model source', () => {
  assert.deepEqual(scanFieldsAfterAttach(undefined, 'upload'), { modelSource: 'upload' });
  assert.deepEqual(scanFieldsAfterAttach(undefined, 'generate'), { modelSource: 'ai' });
});

test('a product that was never scanned keeps its defects and has no scanParts written', () => {
  const out = scanFieldsAfterAttach({ name: 'Lamp', defects: [{ id: 'd1', partId: 'main', label: 'Scuff' }] }, 'upload');
  assert.deepEqual(out, { modelSource: 'upload' });
});

test('a model from the 3D library is no longer the product\'s model after attach', () => {
  const out = scanFieldsAfterAttach({ modelSource: 'library', libraryAssetId: 'lib_1' }, 'upload');
  assert.deepEqual(out, { modelSource: 'upload', libraryAssetId: null });
});

test('the scanned main part goes, other parts stay', () => {
  const out = scanFieldsAfterAttach({
    scanParts: [
      { id: 'main', glbUrl: 'https://x/scan.glb' },
      { id: 'interior', splatUrl: 'https://x/in.spz' },
    ],
  }, 'generate');
  assert.equal(out.modelSource, 'ai');
  assert.deepEqual(out.scanParts, [{ id: 'interior', splatUrl: 'https://x/in.spz' }]);
});

test('pins on the old main model: AI guesses dropped, seller marks kept without position', () => {
  const out = scanFieldsAfterAttach({
    defects: [
      { id: 'a', source: 'ai', confirmed: false, partId: 'main', position: '0 0 0', normal: '0 0 1' },
      { id: 'b', source: 'ai', confirmed: true, partId: 'main', position: '0 1 0', normal: '0 1 0' },
      { id: 'c', source: 'seller', partId: 'interior', position: '1 0 0', normal: '1 0 0' },
      { id: 'd', source: 'seller', label: 'Box dented' },
    ],
  }, 'upload');
  assert.deepEqual(out.defects, [
    { id: 'b', source: 'ai', confirmed: true, partId: 'main' },
    { id: 'c', source: 'seller', partId: 'interior', position: '1 0 0', normal: '1 0 0' },
    { id: 'd', source: 'seller', label: 'Box dented' },
  ]);
});
