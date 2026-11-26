"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.model3dAdmin = exports.productAi = exports.model3d = void 0;
/**
 * AI 3D for Oneova 3D Shops: callables the app uses to turn product photos into a 3D model,
 * edit/publish it, and get listing help. They reuse the shared guards (requireAccount, limit,
 * isAdmin) and forward to the self-hosted 3D service (packages/three_d_service on Cloud Run,
 * IAM-only) with an ID token for this function's service account. The service trusts the
 * caller headers only from that account (OVA3D_AUTH_BACKEND=gateway).
 *
 * Config in functions/.env.<project>: OVA3D_SERVICE_URL (terraform output ova3d_api_url; unset →
 * the feature reports "not available yet" instead of failing) and optionally
 * OVA3D_SERVICE_AUDIENCE (default https://ova3d-api).
 */
const crypto_1 = require("crypto");
const firebase_functions_1 = require("firebase-functions");
const https_1 = require("firebase-functions/v2/https");
const googleapis_1 = require("googleapis");
const protect_1 = require("../guard/protect");
const model3d_logic_1 = require("./model3d_logic");
let client = null;
let clientUrl = '';
/** ID-token client for the service's fixed audience (Cloud Run custom audience, infra/three_d.tf). */
async function serviceClient() {
    const audience = process.env.OVA3D_SERVICE_AUDIENCE || 'https://ova3d-api';
    if (!client || clientUrl !== audience) {
        const auth = new googleapis_1.google.auth.GoogleAuth();
        client = (await auth.getIdTokenClient(audience));
        clientUrl = audience;
    }
    return client;
}
async function forward(request, uid, route) {
    var _a, _b;
    var _c, _d;
    const base = ((_c = process.env.OVA3D_SERVICE_URL) !== null && _c !== void 0 ? _c : '').replace(/\/$/, '');
    if (!base)
        throw new https_1.HttpsError('unavailable', '3D models are not available yet.');
    const { max, windowMs } = model3d_logic_1.LIMITS[route.bucket];
    await (0, protect_1.limit)(uid, `model3d_${route.bucket}`, max, windowMs);
    const admin = await (0, protect_1.isAdmin)(uid, (_a = request.auth) === null || _a === void 0 ? void 0 : _a.token);
    const headers = {
        'X-Oneova-Uid': uid,
        'X-Oneova-Roles': admin ? 'seller,admin' : 'seller',
        'X-Oneova-Request-Id': (0, crypto_1.randomUUID)(),
    };
    if (route.revision !== undefined)
        headers['If-Match'] = `"${route.revision}"`;
    if (route.idempotencyKey)
        headers['Idempotency-Key'] = route.idempotencyKey;
    const query = route.query && Object.keys(route.query).length ? `?${new URLSearchParams(route.query)}` : '';
    let res;
    try {
        res = await (await serviceClient()).request({
            url: `${base}${route.path}${query}`,
            method: route.method,
            data: route.body,
            headers,
            timeout: 30000,
            validateStatus: () => true,
        });
    }
    catch (e) {
        firebase_functions_1.logger.error('[model3d] service unreachable', { path: route.path, error: String(e) });
        throw new https_1.HttpsError('unavailable', '3D service is busy. Please try again shortly.');
    }
    if (res.status >= 400) {
        const err = (_d = ((_b = res.data) === null || _b === void 0 ? void 0 : _b.error)) !== null && _d !== void 0 ? _d : {};
        if (res.status >= 500)
            firebase_functions_1.logger.warn('[model3d] service error', { status: res.status, code: err.code, path: route.path });
        throw new https_1.HttpsError((0, model3d_logic_1.httpsCode)(res.status, err.code), err.message || 'Something went wrong.', Object.assign({ code: err.code }, (err.details && typeof err.details === 'object' ? err.details : {})));
    }
    return res.status === 204 ? { ok: true } : res.data;
}
function route(build) {
    try {
        return build();
    }
    catch (e) {
        if (e instanceof model3d_logic_1.OpError)
            throw new https_1.HttpsError('invalid-argument', e.message);
        throw e;
    }
}
/** `{op, ...}` → generate | job | retry | cancel | estimate | editor | versions | save | materials |
 *  lighting | camera | texture | preview | publish | revert | deleteVersion | improve | regenerate |
 *  replace | compress | export | delete | scanStart | scanSubmit | scanStatus */
exports.model3d = (0, https_1.onCall)({ timeoutSeconds: 60, memory: '256MiB' }, async (request) => {
    var _a;
    const uid = (0, protect_1.requireAccount)(request);
    const data = ((_a = request.data) !== null && _a !== void 0 ? _a : {});
    return forward(request, uid, route(() => (0, model3d_logic_1.model3dRoute)(data.op, data)));
});
/** `{task, ...}` → analyze | description | category | tags | translate | moderate | condition */
exports.productAi = (0, https_1.onCall)({ timeoutSeconds: 120, memory: '256MiB' }, async (request) => {
    var _a;
    const uid = (0, protect_1.requireAccount)(request);
    const data = ((_a = request.data) !== null && _a !== void 0 ? _a : {});
    return forward(request, uid, route(() => (0, model3d_logic_1.productAiRoute)(data.task, data)));
});
/** Admin dashboard: `{op: 'jobs' | 'health', ...}` */
exports.model3dAdmin = (0, https_1.onCall)({ timeoutSeconds: 30, memory: '256MiB' }, async (request) => {
    var _a;
    var _b;
    const uid = (0, protect_1.requireAccount)(request);
    if (!(await (0, protect_1.isAdmin)(uid, (_a = request.auth) === null || _a === void 0 ? void 0 : _a.token))) {
        throw new https_1.HttpsError('permission-denied', 'Admins only.');
    }
    const data = ((_b = request.data) !== null && _b !== void 0 ? _b : {});
    return forward(request, uid, route(() => (0, model3d_logic_1.adminRoute)(data.op, data)));
});
//# sourceMappingURL=model3d.js.map