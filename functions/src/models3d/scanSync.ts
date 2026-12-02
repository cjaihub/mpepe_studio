/**
 * Keeps a product's live-scan fields true when the seller puts a library model
 * on it (model3dAttach).
 *
 * The 3D service (live scan, 3D library) writes `scanParts`, `modelSource` and
 * defect pins, and mirrors scanned part `main` into `model3dUrl`. Once a model
 * from the seller's own library replaces `model3dUrl`, the scanned `main` part
 * and the pins placed on it describe a model that is no longer shown, so they
 * are cleared here. Other scanned parts (inside, close-ups) stay. Pure logic so
 * it can be unit tested.
 */

type Doc = Record<string, unknown>;

/** Fields to merge into products/{id} together with the new model3dUrl. */
export function scanFieldsAfterAttach(product: Doc | undefined, jobKind: unknown): Doc {
  const out: Doc = { modelSource: jobKind === 'generate' ? 'ai' : 'upload' };
  if (!product) return out;
  if (product.libraryAssetId != null) out.libraryAssetId = null;

  const parts = Array.isArray(product.scanParts) ? product.scanParts : [];
  const kept = parts.filter((p) => !(p && typeof p === 'object' && (p as Doc).id === 'main'));
  if (kept.length !== parts.length) out.scanParts = kept;

  const defects = Array.isArray(product.defects) ? product.defects : [];
  let changed = false;
  const next = defects.flatMap((d) => {
    if (!d || typeof d !== 'object') return [d];
    const x = d as Doc;
    const onMain = (x.partId ?? 'main') === 'main';
    if (!onMain) return [x];
    // The AI's unconfirmed finds were for the old model: drop them.
    if (x.source === 'ai' && x.confirmed !== true) {
      changed = true;
      return [];
    }
    // The seller's own marks stay in the Condition list, just not pinned.
    if (x.position != null || x.normal != null) {
      changed = true;
      const { position: _p, normal: _n, ...rest } = x;
      return [rest];
    }
    return [x];
  });
  if (changed) out.defects = next;
  return out;
}
