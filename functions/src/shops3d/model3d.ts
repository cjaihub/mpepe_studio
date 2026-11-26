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
import { randomUUID } from 'crypto';
import { logger } from 'firebase-functions';
import { CallableRequest, HttpsError, onCall } from 'firebase-functions/v2/https';
import { google } from 'googleapis';
import { isAdmin, limit, requireAccount } from '../guard/protect';
import { adminRoute, httpsCode, LIMITS, model3dRoute, OpError, productAiRoute, Route } from './model3d_logic';

type Client = { request: (opts: Record<string, unknown>) => Promise<{ status: number; data: unknown }> };
let client: Client | null = null;
let clientUrl = '';

/** ID-token client for the service's fixed audience (Cloud Run custom audience, infra/three_d.tf). */
async function serviceClient(): Promise<Client> {
  const audience = process.env.OVA3D_SERVICE_AUDIENCE || 'https://ova3d-api';
  if (!client || clientUrl !== audience) {
    const auth = new google.auth.GoogleAuth();
    client = (await auth.getIdTokenClient(audience)) as unknown as Client;
    clientUrl = audience;
  }
  return client;
}

async function forward(request: CallableRequest<unknown>, uid: string, route: Route): Promise<unknown> {
  const base = (process.env.OVA3D_SERVICE_URL ?? '').replace(/\/$/, '');
  if (!base) throw new HttpsError('unavailable', '3D models are not available yet.');
  const { max, windowMs } = LIMITS[route.bucket];
  await limit(uid, `model3d_${route.bucket}`, max, windowMs);
  const admin = await isAdmin(uid, request.auth?.token as Record<string, unknown>);
  const headers: Record<string, string> = {
    'X-Oneova-Uid': uid,
    'X-Oneova-Roles': admin ? 'seller,admin' : 'seller',
    'X-Oneova-Request-Id': randomUUID(),
  };
  if (route.revision !== undefined) headers['If-Match'] = `"${route.revision}"`;
  if (route.idempotencyKey) headers['Idempotency-Key'] = route.idempotencyKey;
  const query = route.query && Object.keys(route.query).length ? `?${new URLSearchParams(route.query)}` : '';
  let res: { status: number; data: unknown };
  try {
    res = await (await serviceClient()).request({
      url: `${base}${route.path}${query}`,
      method: route.method,
      data: route.body,
      headers,
      timeout: 30_000,
      validateStatus: () => true,
    });
  } catch (e) {
    logger.error('[model3d] service unreachable', { path: route.path, error: String(e) });
    throw new HttpsError('unavailable', '3D service is busy. Please try again shortly.');
  }
  if (res.status >= 400) {
    const err = ((res.data as { error?: { code?: string; message?: string; details?: unknown } })?.error) ?? {};
    if (res.status >= 500) logger.warn('[model3d] service error', { status: res.status, code: err.code, path: route.path });
    throw new HttpsError(httpsCode(res.status, err.code) as never, err.message || 'Something went wrong.',
      { code: err.code, ...(err.details && typeof err.details === 'object' ? (err.details as object) : {}) });
  }
  return res.status === 204 ? { ok: true } : res.data;
}

function route<T>(build: () => T): T {
  try {
    return build();
  } catch (e) {
    if (e instanceof OpError) throw new HttpsError('invalid-argument', e.message);
    throw e;
  }
}

/** `{op, ...}` → generate | job | retry | cancel | estimate | editor | versions | save | materials |
 *  lighting | camera | texture | preview | publish | revert | deleteVersion | improve | regenerate |
 *  replace | compress | export | delete | scanStart | scanSubmit | scanStatus */
export const model3d = onCall({ timeoutSeconds: 60, memory: '256MiB' }, async (request) => {
  const uid = requireAccount(request);
  const data = (request.data ?? {}) as { op?: unknown };
  return forward(request, uid, route(() => model3dRoute(data.op, data)));
});

/** `{task, ...}` → analyze | description | category | tags | translate | moderate | condition */
export const productAi = onCall({ timeoutSeconds: 120, memory: '256MiB' }, async (request) => {
  const uid = requireAccount(request);
  const data = (request.data ?? {}) as { task?: unknown };
  return forward(request, uid, route(() => productAiRoute(data.task, data)));
});

/** Admin dashboard: `{op: 'jobs' | 'health', ...}` */
export const model3dAdmin = onCall({ timeoutSeconds: 30, memory: '256MiB' }, async (request) => {
  const uid = requireAccount(request);
  if (!(await isAdmin(uid, request.auth?.token as Record<string, unknown>))) {
    throw new HttpsError('permission-denied', 'Admins only.');
  }
  const data = (request.data ?? {}) as { op?: unknown };
  return forward(request, uid, route(() => adminRoute(data.op, data)));
});
