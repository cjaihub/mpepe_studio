"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.library3dRoute = library3dRoute;
exports.libraryErrorCode = libraryErrorCode;
const model3d_logic_1 = require("./model3d_logic");
const ID = /^[A-Za-z0-9_-]{1,128}$/;
const ASSET = /^lib_[a-f0-9]{24}$/;
const GTIN = /^\d{8,14}$/;
const PART_KINDS = new Set(['exterior', 'interior', 'detail']);
function obj(v) {
    return v && typeof v === 'object' && !Array.isArray(v) ? v : {};
}
function text(v, max) {
    if (typeof v !== 'string')
        return undefined;
    const t = v.trim();
    return t ? t.slice(0, max) : undefined;
}
/** Only the caller's own uploads (`shops/{uid}/…`) may be matched. */
function imagePaths(v, uid) {
    if (!Array.isArray(v))
        return [];
    const prefix = `shops/${uid}/`;
    return v
        .filter((p) => typeof p === 'string' && p.startsWith(prefix) && !p.includes('..') && p.length <= 500)
        .slice(0, 10);
}
function library3dRoute(op, raw, uid) {
    const d = obj(raw);
    switch (op) {
        case 'match': {
            const body = {};
            if (d.productId !== undefined && d.productId !== null) {
                if (typeof d.productId !== 'string' || !ID.test(d.productId))
                    throw new model3d_logic_1.OpError('Invalid product.');
                body.product_id = d.productId;
            }
            const paths = imagePaths(d.imagePaths, uid);
            if (paths.length)
                body.image_paths = paths;
            const title = text(d.title, 200);
            const brand = text(d.brand, 80);
            const model = text(d.model, 80);
            if (title)
                body.title = title;
            if (brand)
                body.brand = brand;
            if (model)
                body.model = model;
            const gtin = typeof d.gtin === 'string' ? d.gtin.replace(/[\s-]/g, '') : '';
            if (gtin) {
                if (!GTIN.test(gtin))
                    throw new model3d_logic_1.OpError('Barcode must be 8 to 14 digits.');
                body.gtin = gtin;
            }
            if (d.partKind !== undefined && d.partKind !== null) {
                if (typeof d.partKind !== 'string' || !PART_KINDS.has(d.partKind))
                    throw new model3d_logic_1.OpError('Invalid part.');
                body.part_kind = d.partKind;
            }
            if (!body.product_id && !paths.length && !body.gtin) {
                throw new model3d_logic_1.OpError('Give a product, photos or a barcode to match.');
            }
            return { method: 'POST', path: '/api/v1/3d/library/match', bucket: 'ai', body };
        }
        case 'use': {
            if (typeof d.productId !== 'string' || !ID.test(d.productId))
                throw new model3d_logic_1.OpError('Invalid product.');
            if (typeof d.assetId !== 'string' || !ASSET.test(d.assetId))
                throw new model3d_logic_1.OpError('Invalid 3D model.');
            return { method: 'POST', path: '/api/v1/3d/library/use', bucket: 'write', body: { product_id: d.productId, asset_id: d.assetId } };
        }
        default:
            throw new model3d_logic_1.OpError('Unknown library action.');
    }
}
/** Library-specific service error codes → callable codes (the rest use model3d's httpsCode). */
function libraryErrorCode(code) {
    if (code === 'used_item_must_scan' || code === 'library_own_scan' || code === 'library_asset_unavailable') {
        return 'failed-precondition';
    }
    return undefined;
}
//# sourceMappingURL=library3d_logic.js.map