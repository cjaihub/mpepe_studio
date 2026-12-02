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
const scanSync_1 = require("../models3d/scanSync");
(0, node_test_1.test)('a product that is not saved yet only gets the model source', () => {
    assert.deepEqual((0, scanSync_1.scanFieldsAfterAttach)(undefined, 'upload'), { modelSource: 'upload' });
    assert.deepEqual((0, scanSync_1.scanFieldsAfterAttach)(undefined, 'generate'), { modelSource: 'ai' });
});
(0, node_test_1.test)('a product that was never scanned keeps its defects and has no scanParts written', () => {
    const out = (0, scanSync_1.scanFieldsAfterAttach)({ name: 'Lamp', defects: [{ id: 'd1', partId: 'main', label: 'Scuff' }] }, 'upload');
    assert.deepEqual(out, { modelSource: 'upload' });
});
(0, node_test_1.test)('a model from the 3D library is no longer the product\'s model after attach', () => {
    const out = (0, scanSync_1.scanFieldsAfterAttach)({ modelSource: 'library', libraryAssetId: 'lib_1' }, 'upload');
    assert.deepEqual(out, { modelSource: 'upload', libraryAssetId: null });
});
(0, node_test_1.test)('the scanned main part goes, other parts stay', () => {
    const out = (0, scanSync_1.scanFieldsAfterAttach)({
        scanParts: [
            { id: 'main', glbUrl: 'https://x/scan.glb' },
            { id: 'interior', splatUrl: 'https://x/in.spz' },
        ],
    }, 'generate');
    assert.equal(out.modelSource, 'ai');
    assert.deepEqual(out.scanParts, [{ id: 'interior', splatUrl: 'https://x/in.spz' }]);
});
(0, node_test_1.test)('pins on the old main model: AI guesses dropped, seller marks kept without position', () => {
    const out = (0, scanSync_1.scanFieldsAfterAttach)({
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
//# sourceMappingURL=models3d_scan_sync.test.js.map