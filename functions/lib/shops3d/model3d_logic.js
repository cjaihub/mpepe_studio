"use strict";
/**
 * Pure routing rules for the 3D Shops AI-3D callables (no Firebase imports, unit-tested).
 *
 * The app calls `model3d` / `productAi` / `model3dAdmin`; each op maps to one route of the
 * self-hosted 3D service (packages/three_d_service). Ownership, quality gates, quotas and
 * versioning are enforced by that service; these callables add the shared Oneova guards
 * (requireAccount, limit, isAdmin) and forward the verified caller.
 */
Object.defineProperty(exports, "__esModule", { value: true });
exports.LIMITS = exports.OpError = void 0;
exports.model3dRoute = model3dRoute;
exports.productAiRoute = productAiRoute;
exports.adminRoute = adminRoute;
exports.httpsCode = httpsCode;
class OpError extends Error {
}
exports.OpError = OpError;
const ID = /^[A-Za-z0-9_-]{1,128}$/;
const VERSION = /^ver_[a-f0-9]{24}$/;
const JOB = /^job_[a-f0-9]{24}$/;
const SCAN = /^s_[a-f0-9]{20}$/;
const PART_KINDS = new Set(['exterior', 'interior', 'detail']);
function idemKey(v) {
    return typeof v === 'string' && /^[A-Za-z0-9_-]{8,80}$/.test(v) ? v : undefined;
}
function id(v, name, re = ID) {
    if (typeof v !== 'string' || !re.test(v))
        throw new OpError(`Invalid ${name}.`);
    return v;
}
function rev(v) {
    if (typeof v !== 'number' || !Number.isInteger(v) || v < 0)
        throw new OpError('Missing model revision. Reload and try again.');
    return v;
}
function obj(v) {
    return v && typeof v === 'object' && !Array.isArray(v) ? v : {};
}
/** Seller-facing 3D ops (products the caller owns). */
function model3dRoute(op, raw) {
    var _a, _b, _c;
    const d = obj(raw);
    const m = () => `/api/v1/3d/models/${id(d.productId, 'product')}`;
    switch (op) {
        case 'generate': {
            const paths = Array.isArray(d.mediaPaths) ? d.mediaPaths.filter((p) => typeof p === 'string').slice(0, 20) : [];
            const key = idemKey(d.idempotencyKey);
            return {
                method: 'POST', path: '/api/v1/3d/generate', bucket: 'generate', idempotencyKey: key,
                body: { product_id: id(d.productId, 'product'), media_type: d.isVideo === true ? 'video' : 'images', media_paths: paths },
            };
        }
        case 'job': return { method: 'GET', path: `/api/v1/3d/jobs/${id(d.jobId, 'job', JOB)}`, bucket: 'read' };
        case 'retry': return { method: 'POST', path: `/api/v1/3d/jobs/${id(d.jobId, 'job', JOB)}/retry`, bucket: 'generate' };
        case 'cancel': return { method: 'DELETE', path: `/api/v1/3d/jobs/${id(d.jobId, 'job', JOB)}`, bucket: 'write' };
        case 'estimate': return { method: 'GET', path: `/api/v1/3d/products/${id(d.productId, 'product')}/estimate`, bucket: 'read' };
        case 'editor': return { method: 'GET', path: `${m()}/editor`, bucket: 'read' };
        case 'versions': return { method: 'GET', path: `${m()}/versions`, bucket: 'read' };
        case 'save': return { method: 'PATCH', path: m(), bucket: 'write', revision: rev(d.revision), body: pick(d, ['materials', 'lighting', 'camera', 'note']) };
        case 'materials': return { method: 'PATCH', path: `${m()}/materials`, bucket: 'write', revision: rev(d.revision), body: { materials: d.materials } };
        case 'lighting': return { method: 'PATCH', path: `${m()}/lighting`, bucket: 'write', revision: rev(d.revision), body: { lighting: d.lighting } };
        case 'camera': return { method: 'PATCH', path: `${m()}/camera`, bucket: 'write', revision: rev(d.revision), body: { camera: d.camera } };
        case 'texture': return {
            method: 'POST', path: `${m()}/textures/from-storage`, bucket: 'write', revision: rev(d.revision),
            body: { storage_path: String((_a = d.storagePath) !== null && _a !== void 0 ? _a : ''), material_index: Number((_b = d.materialIndex) !== null && _b !== void 0 ? _b : 0) },
        };
        case 'preview': return { method: 'POST', path: `${m()}/preview`, bucket: 'write' };
        case 'publish': return { method: 'POST', path: `${m()}/publish`, bucket: 'write', revision: rev(d.revision), body: d.versionId ? { version_id: id(d.versionId, 'version', VERSION) } : {} };
        case 'revert': return {
            method: 'POST', path: `${m()}/revert`, bucket: 'write', revision: rev(d.revision),
            body: Object.assign(Object.assign({}, (d.versionId ? { version_id: id(d.versionId, 'version', VERSION) } : {})), { publish: d.publish === true }),
        };
        case 'deleteVersion': return { method: 'DELETE', path: `${m()}/versions/${id(d.versionId, 'version', VERSION)}`, bucket: 'write' };
        case 'improve': return { method: 'POST', path: `${m()}/ai/improve`, bucket: 'generate' };
        case 'regenerate': return { method: 'POST', path: `${m()}/ai/regenerate`, bucket: 'generate' };
        case 'replace': {
            const paths = Array.isArray(d.mediaPaths) ? d.mediaPaths.filter((p) => typeof p === 'string').slice(0, 20) : [];
            if (paths.length === 0)
                throw new OpError('Choose the new photos first.');
            return { method: 'PATCH', path: m(), bucket: 'generate', body: { action: 'replace', media_type: d.isVideo === true ? 'video' : 'images', media_paths: paths } };
        }
        case 'compress': return { method: 'POST', path: `${m()}/compress`, bucket: 'write' };
        case 'export': {
            const formats = Array.isArray(d.formats) ? d.formats.filter((f) => f === 'glb' || f === 'usdz') : [];
            if (formats.length === 0)
                throw new OpError('Choose glb or usdz.');
            return { method: 'POST', path: `${m()}/export`, bucket: 'write', body: { formats } };
        }
        case 'delete': return { method: 'DELETE', path: m(), bucket: 'write' };
        // Live scan (docs/shops3d/live-scan/contract.md §3)
        case 'scanStart': {
            const kind = (_c = d.partKind) !== null && _c !== void 0 ? _c : 'exterior';
            if (typeof kind !== 'string' || !PART_KINDS.has(kind))
                throw new OpError('Choose outside, inside or a detail.');
            const label = typeof d.partLabel === 'string' ? d.partLabel.trim().slice(0, 40) : '';
            return {
                method: 'POST', path: '/api/v1/3d/scans', bucket: 'write',
                body: { product_id: id(d.productId, 'product'), part_kind: kind, part_label: label },
            };
        }
        case 'scanSubmit': return {
            method: 'POST', path: `/api/v1/3d/scans/${id(d.scanId, 'scan', SCAN)}/submit`, bucket: 'generate',
            idempotencyKey: idemKey(d.idempotencyKey),
        };
        case 'scanStatus': return { method: 'GET', path: `/api/v1/3d/scans/${id(d.scanId, 'scan', SCAN)}`, bucket: 'read' };
        default: throw new OpError('Unknown 3D action.');
    }
}
// 'condition': contract §4 (grade + defects from the seller's photos or scan frames, nothing saved).
const AI_TASKS = new Set(['analyze', 'description', 'category', 'tags', 'translate', 'moderate', 'condition']);
/** Listing helpers (analyze photos, write title/description, category, tags, translate, policy check,
 *  condition grade + defects). */
function productAiRoute(task, raw) {
    if (typeof task !== 'string' || !AI_TASKS.has(task))
        throw new OpError('Unknown AI task.');
    const d = obj(raw);
    return {
        method: 'POST', path: `/api/v1/ai/${task}`, bucket: 'ai',
        body: Object.assign(Object.assign(Object.assign({}, pick(d, ['title', 'description', 'language', 'tone'])), (d.productId ? { product_id: id(d.productId, 'product') } : {})), { image_paths: strings(d.imagePaths, 10), target_languages: strings(d.targetLanguages, 10), categories: strings(d.categories, 300) }),
    };
}
/** Admin dashboard (oneova.web.app/admin) reads. */
function adminRoute(op, raw) {
    const d = obj(raw);
    if (op === 'jobs') {
        const query = {};
        for (const k of ['status', 'kind', 'before'])
            if (typeof d[k] === 'string')
                query[k] = d[k];
        if (typeof d.sellerId === 'string')
            query.seller_id = id(d.sellerId, 'seller');
        if (typeof d.limit === 'number')
            query.limit = String(Math.max(1, Math.min(200, Math.floor(d.limit))));
        return { method: 'GET', path: '/api/v1/admin/jobs', bucket: 'read', query };
    }
    if (op === 'health')
        return { method: 'GET', path: '/api/v1/admin/system-health', bucket: 'read' };
    throw new OpError('Unknown admin action.');
}
/** Per-user limits on top of the service's own (functions/src/guard/protect.ts limit()). */
exports.LIMITS = {
    read: { max: 600, windowMs: 10 * 60000 },
    write: { max: 240, windowMs: 10 * 60000 },
    generate: { max: 20, windowMs: 60 * 60000 },
    ai: { max: 120, windowMs: 60 * 60000 },
};
/** Service error code / HTTP status → HttpsError code the app already handles. */
function httpsCode(status, code) {
    if (code === 'entitlement_required')
        return 'resource-exhausted';
    if (code === 'quality_gate_failed' || code === 'conflict' || code === 'precondition_required')
        return 'failed-precondition';
    switch (status) {
        case 400:
        case 422: return 'invalid-argument';
        case 401: return 'unauthenticated';
        case 402: return 'resource-exhausted';
        case 403: return 'permission-denied';
        case 404: return 'not-found';
        case 409:
        case 428: return 'failed-precondition';
        case 429: return 'resource-exhausted';
        case 503: return 'unavailable';
        default: return status >= 500 ? 'internal' : 'unknown';
    }
}
function pick(d, keys) {
    const out = {};
    for (const k of keys)
        if (d[k] !== undefined && d[k] !== null)
            out[k] = d[k];
    return out;
}
function strings(v, max) {
    return Array.isArray(v) ? v.filter((x) => typeof x === 'string').slice(0, max) : [];
}
//# sourceMappingURL=model3d_logic.js.map