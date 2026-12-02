/**
 * Pure routing rules for the `library3d` callable (no Firebase imports, unit-tested).
 * Contract: docs/shops3d/live-scan/contract.md §5.
 *
 * - match {productId?, imagePaths?, title?, brand?, model?, gtin?, partKind?} → POST /api/v1/3d/library/match
 * - use   {productId, assetId}                                              → POST /api/v1/3d/library/use
 *
 * Ownership, the used-item refusal and the library gates are enforced by the 3D service.
 */
import type { Route } from './model3d_logic';
import { OpError } from './model3d_logic';

const ID = /^[A-Za-z0-9_-]{1,128}$/;
const ASSET = /^lib_[a-f0-9]{24}$/;
const GTIN = /^\d{8,14}$/;
const PART_KINDS = new Set(['exterior', 'interior', 'detail']);

function obj(v: unknown): Record<string, unknown> {
  return v && typeof v === 'object' && !Array.isArray(v) ? (v as Record<string, unknown>) : {};
}

function text(v: unknown, max: number): string | undefined {
  if (typeof v !== 'string') return undefined;
  const t = v.trim();
  return t ? t.slice(0, max) : undefined;
}

/** Only the caller's own uploads (`shops/{uid}/…`) may be matched. */
function imagePaths(v: unknown, uid: string): string[] {
  if (!Array.isArray(v)) return [];
  const prefix = `shops/${uid}/`;
  return v
    .filter((p): p is string => typeof p === 'string' && p.startsWith(prefix) && !p.includes('..') && p.length <= 500)
    .slice(0, 10);
}

export function library3dRoute(op: unknown, raw: unknown, uid: string): Route {
  const d = obj(raw);
  switch (op) {
    case 'match': {
      const body: Record<string, unknown> = {};
      if (d.productId !== undefined && d.productId !== null) {
        if (typeof d.productId !== 'string' || !ID.test(d.productId)) throw new OpError('Invalid product.');
        body.product_id = d.productId;
      }
      const paths = imagePaths(d.imagePaths, uid);
      if (paths.length) body.image_paths = paths;
      const title = text(d.title, 200);
      const brand = text(d.brand, 80);
      const model = text(d.model, 80);
      if (title) body.title = title;
      if (brand) body.brand = brand;
      if (model) body.model = model;
      const gtin = typeof d.gtin === 'string' ? d.gtin.replace(/[\s-]/g, '') : '';
      if (gtin) {
        if (!GTIN.test(gtin)) throw new OpError('Barcode must be 8 to 14 digits.');
        body.gtin = gtin;
      }
      if (d.partKind !== undefined && d.partKind !== null) {
        if (typeof d.partKind !== 'string' || !PART_KINDS.has(d.partKind)) throw new OpError('Invalid part.');
        body.part_kind = d.partKind;
      }
      if (!body.product_id && !paths.length && !body.gtin) {
        throw new OpError('Give a product, photos or a barcode to match.');
      }
      return { method: 'POST', path: '/api/v1/3d/library/match', bucket: 'ai', body };
    }
    case 'use': {
      if (typeof d.productId !== 'string' || !ID.test(d.productId)) throw new OpError('Invalid product.');
      if (typeof d.assetId !== 'string' || !ASSET.test(d.assetId)) throw new OpError('Invalid 3D model.');
      return { method: 'POST', path: '/api/v1/3d/library/use', bucket: 'write', body: { product_id: d.productId, asset_id: d.assetId } };
    }
    default:
      throw new OpError('Unknown library action.');
  }
}

/** Library-specific service error codes → callable codes (the rest use model3d's httpsCode). */
export function libraryErrorCode(code?: string): string | undefined {
  if (code === 'used_item_must_scan' || code === 'library_own_scan' || code === 'library_asset_unavailable') {
    return 'failed-precondition';
  }
  return undefined;
}
