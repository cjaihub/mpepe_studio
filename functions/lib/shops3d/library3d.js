"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.library3d = void 0;
/**
 * Oneova 3D library callable (`library3d`): find an already-scanned 3D model for a new item and
 * reuse it instead of scanning (contract §5). Same guards as `model3d` (requireAccount, App Check
 * as configured for the project's callables, limit, isAdmin) and the same forwarding to the
 * self-hosted 3D service (Cloud Run, IAM-only, OVA3D_SERVICE_URL / OVA3D_SERVICE_AUDIENCE).
 *
 * `{op: 'match', productId?, imagePaths?, title?, brand?, model?, gtin?, partKind?}` →
 *   `{matches: [{assetId, title, brand, model, posterUrl, score, matchedBy, parts, usesCount, ownedByYou}], usedItem}`
 * `{op: 'use', productId, assetId}` → `{productId, assetId, modelSource: 'library', scanParts, usesCount, changed}`
 */
const crypto_1 = require("crypto");
const firebase_functions_1 = require("firebase-functions");
const https_1 = require("firebase-functions/v2/https");
const googleapis_1 = require("googleapis");
const protect_1 = require("../guard/protect");
const library3d_logic_1 = require("./library3d_logic");
const model3d_logic_1 = require("./model3d_logic");
let client = null;
let clientAudience = '';
async function serviceClient() {
    const audience = process.env.OVA3D_SERVICE_AUDIENCE || 'https://ova3d-api';
    if (!client || clientAudience !== audience) {
        const auth = new googleapis_1.google.auth.GoogleAuth();
        client = (await auth.getIdTokenClient(audience));
        clientAudience = audience;
    }
    return client;
}
async function forward(uid, admin, route) {
    var _a;
    var _b, _c, _d;
    const base = ((_b = process.env.OVA3D_SERVICE_URL) !== null && _b !== void 0 ? _b : '').replace(/\/$/, '');
    if (!base)
        throw new https_1.HttpsError('unavailable', 'The 3D library is not available yet.');
    const { max, windowMs } = model3d_logic_1.LIMITS[route.bucket];
    await (0, protect_1.limit)(uid, `library3d_${route.bucket}`, max, windowMs);
    let res;
    try {
        res = await (await serviceClient()).request({
            url: `${base}${route.path}`,
            method: route.method,
            data: route.body,
            headers: {
                'X-Oneova-Uid': uid,
                'X-Oneova-Roles': admin ? 'seller,admin' : 'seller',
                'X-Oneova-Request-Id': (0, crypto_1.randomUUID)(),
            },
            timeout: 30000,
            validateStatus: () => true,
        });
    }
    catch (e) {
        firebase_functions_1.logger.error('[library3d] service unreachable', { path: route.path, error: String(e) });
        throw new https_1.HttpsError('unavailable', '3D service is busy. Please try again shortly.');
    }
    if (res.status >= 400) {
        const err = (_c = ((_a = res.data) === null || _a === void 0 ? void 0 : _a.error)) !== null && _c !== void 0 ? _c : {};
        if (res.status >= 500)
            firebase_functions_1.logger.warn('[library3d] service error', { status: res.status, code: err.code, path: route.path });
        const code = (_d = (0, library3d_logic_1.libraryErrorCode)(err.code)) !== null && _d !== void 0 ? _d : (0, model3d_logic_1.httpsCode)(res.status, err.code);
        throw new https_1.HttpsError(code, err.message || 'Something went wrong.', Object.assign({ code: err.code }, (err.details && typeof err.details === 'object' ? err.details : {})));
    }
    return res.data;
}
exports.library3d = (0, https_1.onCall)({ timeoutSeconds: 60, memory: '256MiB' }, async (request) => {
    var _a;
    var _b;
    const uid = (0, protect_1.requireAccount)(request);
    const data = ((_b = request.data) !== null && _b !== void 0 ? _b : {});
    let route;
    try {
        route = (0, library3d_logic_1.library3dRoute)(data.op, data, uid);
    }
    catch (e) {
        if (e instanceof model3d_logic_1.OpError)
            throw new https_1.HttpsError('invalid-argument', e.message);
        throw e;
    }
    const admin = await (0, protect_1.isAdmin)(uid, (_a = request.auth) === null || _a === void 0 ? void 0 : _a.token);
    return forward(uid, admin, route);
});
//# sourceMappingURL=library3d.js.map