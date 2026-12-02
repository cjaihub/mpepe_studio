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
const model3d_logic_1 = require("../model3d_logic");
const VER = 'ver_0123456789abcdef01234567';
const JOB = 'job_0123456789abcdef01234567';
(0, node_test_1.test)('generate defaults to the product photos', () => {
    const r = (0, model3d_logic_1.model3dRoute)('generate', { productId: 'p1' });
    assert.equal(r.method, 'POST');
    assert.equal(r.path, '/api/v1/3d/generate');
    assert.equal(r.bucket, 'generate');
    assert.deepEqual(r.body, { product_id: 'p1', media_type: 'images', media_paths: [] });
});
(0, node_test_1.test)('edits carry the model revision', () => {
    const r = (0, model3d_logic_1.model3dRoute)('lighting', { productId: 'p1', revision: 7, lighting: { preset: 'warm' } });
    assert.equal(r.revision, 7);
    assert.equal(r.path, '/api/v1/3d/models/p1/lighting');
    assert.throws(() => (0, model3d_logic_1.model3dRoute)('camera', { productId: 'p1' }), model3d_logic_1.OpError);
});
(0, node_test_1.test)('ids are validated before anything is sent', () => {
    assert.throws(() => (0, model3d_logic_1.model3dRoute)('editor', { productId: '../admin' }), /Invalid product/);
    assert.throws(() => (0, model3d_logic_1.model3dRoute)('job', { jobId: 'x' }), /Invalid job/);
    assert.throws(() => (0, model3d_logic_1.model3dRoute)('deleteVersion', { productId: 'p1', versionId: 'v1' }), /Invalid version/);
    assert.throws(() => (0, model3d_logic_1.model3dRoute)('nope', {}), /Unknown 3D action/);
});
(0, node_test_1.test)('job routes', () => {
    var _a;
    assert.equal((0, model3d_logic_1.model3dRoute)('retry', { jobId: JOB }).path, `/api/v1/3d/jobs/${JOB}/retry`);
    assert.equal((0, model3d_logic_1.model3dRoute)('cancel', { jobId: JOB }).method, 'DELETE');
    assert.equal((_a = (0, model3d_logic_1.model3dRoute)('publish', { productId: 'p1', revision: 1, versionId: VER }).body) === null || _a === void 0 ? void 0 : _a.version_id, VER);
});
(0, node_test_1.test)('replace and export need input', () => {
    assert.throws(() => (0, model3d_logic_1.model3dRoute)('replace', { productId: 'p1' }), /new photos/);
    assert.deepEqual((0, model3d_logic_1.model3dRoute)('export', { productId: 'p1', formats: ['usdz', 'obj'] }).body, { formats: ['usdz'] });
});
(0, node_test_1.test)('product AI tasks', () => {
    var _a, _b;
    const r = (0, model3d_logic_1.productAiRoute)('translate', { title: 'Box', targetLanguages: ['fr', 3], productId: 'p1' });
    assert.equal(r.path, '/api/v1/ai/translate');
    assert.deepEqual((_a = r.body) === null || _a === void 0 ? void 0 : _a.target_languages, ['fr']);
    assert.equal((_b = r.body) === null || _b === void 0 ? void 0 : _b.product_id, 'p1');
    assert.throws(() => (0, model3d_logic_1.productAiRoute)('hack', {}), /Unknown AI task/);
});
(0, node_test_1.test)('admin routes', () => {
    const r = (0, model3d_logic_1.adminRoute)('jobs', { status: 'failed', limit: 999, sellerId: 'u1' });
    assert.deepEqual(r.query, { status: 'failed', seller_id: 'u1', limit: '200' });
    assert.equal((0, model3d_logic_1.adminRoute)('health', {}).path, '/api/v1/admin/system-health');
});
(0, node_test_1.test)('service errors map to callable codes', () => {
    assert.equal((0, model3d_logic_1.httpsCode)(402, 'entitlement_required'), 'resource-exhausted');
    assert.equal((0, model3d_logic_1.httpsCode)(409, 'quality_gate_failed'), 'failed-precondition');
    assert.equal((0, model3d_logic_1.httpsCode)(403), 'permission-denied');
    assert.equal((0, model3d_logic_1.httpsCode)(503, 'budget_exhausted'), 'unavailable');
    assert.equal((0, model3d_logic_1.httpsCode)(500), 'internal');
});
const SCAN = 's_0123456789abcdef0123';
(0, node_test_1.test)('live scan ops map to the scan routes with the same guards as generate', () => {
    var _a;
    const start = (0, model3d_logic_1.model3dRoute)('scanStart', { productId: 'p1', partKind: 'interior', partLabel: '  Cabin  ' });
    assert.equal(start.method, 'POST');
    assert.equal(start.path, '/api/v1/3d/scans');
    assert.equal(start.bucket, 'write');
    assert.deepEqual(start.body, { product_id: 'p1', part_kind: 'interior', part_label: 'Cabin' });
    assert.equal((_a = (0, model3d_logic_1.model3dRoute)('scanStart', { productId: 'p1' }).body) === null || _a === void 0 ? void 0 : _a.part_kind, 'exterior');
    assert.throws(() => (0, model3d_logic_1.model3dRoute)('scanStart', { productId: 'p1', partKind: 'garage' }), /outside, inside/);
    assert.throws(() => (0, model3d_logic_1.model3dRoute)('scanStart', { productId: '../x' }), /Invalid product/);
    const submit = (0, model3d_logic_1.model3dRoute)('scanSubmit', { scanId: SCAN, idempotencyKey: 'scan-abc-123' });
    assert.equal(submit.path, `/api/v1/3d/scans/${SCAN}/submit`);
    assert.equal(submit.bucket, 'generate');
    assert.equal(submit.idempotencyKey, 'scan-abc-123');
    assert.equal((0, model3d_logic_1.model3dRoute)('scanSubmit', { scanId: SCAN, idempotencyKey: 'x' }).idempotencyKey, undefined);
    const status = (0, model3d_logic_1.model3dRoute)('scanStatus', { scanId: SCAN });
    assert.equal(status.method, 'GET');
    assert.equal(status.bucket, 'read');
    assert.throws(() => (0, model3d_logic_1.model3dRoute)('scanStatus', { scanId: 's_../../jobs' }), /Invalid scan/);
});
(0, node_test_1.test)('condition is a product AI task', () => {
    var _a;
    const r = (0, model3d_logic_1.productAiRoute)('condition', { productId: 'p1', imagePaths: ['shops/u/products/p1/a.jpg'] });
    assert.equal(r.path, '/api/v1/ai/condition');
    assert.deepEqual((_a = r.body) === null || _a === void 0 ? void 0 : _a.image_paths, ['shops/u/products/p1/a.jpg']);
});
//# sourceMappingURL=model3d_logic.test.js.map