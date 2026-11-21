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
import { randomUUID } from 'crypto';
import { logger } from 'firebase-functions';
import { HttpsError, onCall } from 'firebase-functions/v2/https';
import { google } from 'googleapis';
import { isAdmin, limit, requireAccount } from '../guard/protect';
import { library3dRoute, libraryErrorCode } from './library3d_logic';
import { httpsCode, LIMITS, OpError, Route } from './model3d_logic';

type Client = { request: (opts: Record<string, unknown>) => Promise<{ status: number; data: unknown }> };
let client: Client | null = null;
let clientAudience = '';

async function serviceClient(): Promise<Client> {
  const audience = process.env.OVA3D_SERVICE_AUDIENCE || 'https://ova3d-api';
  if (!client || clientAudience !== audience) {
    const auth = new google.auth.GoogleAuth();
    client = (await auth.getIdTokenClient(audience)) as unknown as Client;
    clientAudience = audience;
  }
  return client;
}

async function forward(uid: string, admin: boolean, route: Route): Promise<unknown> {
  const base = (process.env.OVA3D_SERVICE_URL ?? '').replace(/\/$/, '');
  if (!base) throw new HttpsError('unavailable', 'The 3D library is not available yet.');
  const { max, windowMs } = LIMITS[route.bucket];
  await limit(uid, `library3d_${route.bucket}`, max, windowMs);
  let res: { status: number; data: unknown };
  try {
    res = await (await serviceClient()).request({
      url: `${base}${route.path}`,
      method: route.method,
      data: route.body,
      headers: {
        'X-Oneova-Uid': uid,
        'X-Oneova-Roles': admin ? 'seller,admin' : 'seller',
        'X-Oneova-Request-Id': randomUUID(),
      },
      timeout: 30_000,
      validateStatus: () => true,
    });
  } catch (e) {
    logger.error('[library3d] service unreachable', { path: route.path, error: String(e) });
    throw new HttpsError('unavailable', '3D service is busy. Please try again shortly.');
  }
  if (res.status >= 400) {
    const err = ((res.data as { error?: { code?: string; message?: string; details?: unknown } })?.error) ?? {};
    if (res.status >= 500) logger.warn('[library3d] service error', { status: res.status, code: err.code, path: route.path });
    const code = libraryErrorCode(err.code) ?? httpsCode(res.status, err.code);
    throw new HttpsError(code as never, err.message || 'Something went wrong.',
      { code: err.code, ...(err.details && typeof err.details === 'object' ? (err.details as object) : {}) });
  }
  return res.data;
}

export const library3d = onCall({ timeoutSeconds: 60, memory: '256MiB' }, async (request) => {
  const uid = requireAccount(request);
  const data = (request.data ?? {}) as { op?: unknown };
  let route: Route;
  try {
    route = library3dRoute(data.op, data, uid);
  } catch (e) {
    if (e instanceof OpError) throw new HttpsError('invalid-argument', e.message);
    throw e;
  }
  const admin = await isAdmin(uid, request.auth?.token as Record<string, unknown>);
  return forward(uid, admin, route);
});
