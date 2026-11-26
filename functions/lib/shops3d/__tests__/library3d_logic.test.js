"use strict";
var __createBinding = (this && this.__createBinding) || (Object.create ? (function(o, m, k, k2) {
    if (k2 === undefined) k2 = k;
    var desc = Object.getOwnPropertyDescriptor(m, k);
    if (!desc || ("get" in desc ? !m.__esModule : desc.writable || desc.configurable)) {
      desc = { enumerable: true, get: function() { return m[k]; } };
    }
    Object.defineProperty(o, k2, desc);
}) : (function(o, m, k, k2) {
    if (k2 === undefined) k2 = k;
    o[k2] = m[k];
}));
var __setModuleDefault = (this && this.__setModuleDefault) || (Object.create ? (function(o, v) {
    Object.defineProperty(o, "default", { enumerable: true, value: v });
}) : function(o, v) {
    o["default"] = v;
});
var __importStar = (this && this.__importStar) || (function () {
    var ownKeys = function(o) {
        ownKeys = Object.getOwnPropertyNames || function (o) {
            var ar = [];
            for (var k in o) if (Object.prototype.hasOwnProperty.call(o, k)) ar[ar.length] = k;
            return ar;
        };
        return ownKeys(o);
    };
    return function (mod) {
        if (mod && mod.__esModule) return mod;
        var result = {};
        if (mod != null) for (var k = ownKeys(mod), i = 0; i < k.length; i++) if (k[i] !== "default") __createBinding(result, mod, k[i]);
        __setModuleDefault(result, mod);
        return result;
    };
})();
Object.defineProperty(exports, "__esModule", { value: true });
const node_test_1 = require("node:test");
const assert = __importStar(require("node:assert/strict"));
const library3d_logic_1 = require("../library3d_logic");
const model3d_logic_1 = require("../model3d_logic");
const ASSET = 'lib_0123456789abcdef01234567';
(0, node_test_1.test)('match forwards the cleaned query', () => {
    const r = (0, library3d_logic_1.library3dRoute)('match', {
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
(0, node_test_1.test)('match needs something to match on and valid fields', () => {
    assert.throws(() => (0, library3d_logic_1.library3dRoute)('match', { title: 'Box' }, 'u1'), /product, photos or a barcode/);
    assert.throws(() => (0, library3d_logic_1.library3dRoute)('match', { gtin: '12ab' }, 'u1'), /Barcode/);
    assert.throws(() => (0, library3d_logic_1.library3dRoute)('match', { productId: '../p' }, 'u1'), /Invalid product/);
    assert.throws(() => (0, library3d_logic_1.library3dRoute)('match', { productId: 'p1', partKind: 'roof' }, 'u1'), /Invalid part/);
    // Someone else's photos are dropped, which leaves nothing to match on.
    assert.throws(() => (0, library3d_logic_1.library3dRoute)('match', { imagePaths: ['shops/u2/a.jpg'] }, 'u1'), model3d_logic_1.OpError);
});
(0, node_test_1.test)('use validates ids', () => {
    const r = (0, library3d_logic_1.library3dRoute)('use', { productId: 'p1', assetId: ASSET }, 'u1');
    assert.deepEqual(r.body, { product_id: 'p1', asset_id: ASSET });
    assert.equal(r.bucket, 'write');
    assert.throws(() => (0, library3d_logic_1.library3dRoute)('use', { productId: 'p1', assetId: 'lib_x' }, 'u1'), /Invalid 3D model/);
    assert.throws(() => (0, library3d_logic_1.library3dRoute)('use', { assetId: ASSET }, 'u1'), /Invalid product/);
    assert.throws(() => (0, library3d_logic_1.library3dRoute)('nope', {}, 'u1'), /Unknown library action/);
});
(0, node_test_1.test)('library refusals map to failed-precondition', () => {
    assert.equal((0, library3d_logic_1.libraryErrorCode)('used_item_must_scan'), 'failed-precondition');
    assert.equal((0, library3d_logic_1.libraryErrorCode)('library_own_scan'), 'failed-precondition');
    assert.equal((0, library3d_logic_1.libraryErrorCode)('rate_limited'), undefined);
});
//# sourceMappingURL=library3d_logic.test.js.map