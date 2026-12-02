"use strict";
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
var __rest = (this && this.__rest) || function (s, e) {
    var t = {};
    for (var p in s) if (Object.prototype.hasOwnProperty.call(s, p) && e.indexOf(p) < 0)
        t[p] = s[p];
    if (s != null && typeof Object.getOwnPropertySymbols === "function")
        for (var i = 0, p = Object.getOwnPropertySymbols(s); i < p.length; i++) {
            if (e.indexOf(p[i]) < 0 && Object.prototype.propertyIsEnumerable.call(s, p[i]))
                t[p[i]] = s[p[i]];
        }
    return t;
};
Object.defineProperty(exports, "__esModule", { value: true });
exports.scanFieldsAfterAttach = scanFieldsAfterAttach;
/** Fields to merge into products/{id} together with the new model3dUrl. */
function scanFieldsAfterAttach(product, jobKind) {
    const out = { modelSource: jobKind === 'generate' ? 'ai' : 'upload' };
    if (!product)
        return out;
    if (product.libraryAssetId != null)
        out.libraryAssetId = null;
    const parts = Array.isArray(product.scanParts) ? product.scanParts : [];
    const kept = parts.filter((p) => !(p && typeof p === 'object' && p.id === 'main'));
    if (kept.length !== parts.length)
        out.scanParts = kept;
    const defects = Array.isArray(product.defects) ? product.defects : [];
    let changed = false;
    const next = defects.flatMap((d) => {
        var _a;
        if (!d || typeof d !== 'object')
            return [d];
        const x = d;
        const onMain = ((_a = x.partId) !== null && _a !== void 0 ? _a : 'main') === 'main';
        if (!onMain)
            return [x];
        // The AI's unconfirmed finds were for the old model: drop them.
        if (x.source === 'ai' && x.confirmed !== true) {
            changed = true;
            return [];
        }
        // The seller's own marks stay in the Condition list, just not pinned.
        if (x.position != null || x.normal != null) {
            changed = true;
            const { position: _p, normal: _n } = x, rest = __rest(x, ["position", "normal"]);
            return [rest];
        }
        return [x];
    });
    if (changed)
        out.defects = next;
    return out;
}
//# sourceMappingURL=scanSync.js.map