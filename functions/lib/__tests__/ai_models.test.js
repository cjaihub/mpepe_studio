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
const vertexAi_1 = require("../vertexAi");
const RETIRED = ['google/gemini-2.5-flash', 'gemini-2.0-flash', 'gemini-1.5-flash'];
(0, node_test_1.test)('no retired model is the first choice', () => {
    assert.ok(vertexAi_1.OPENROUTER_TEXT_MODELS.length >= 2, 'keeps a backup OpenRouter model');
    assert.equal(vertexAi_1.OPENROUTER_TEXT_MODEL, vertexAi_1.OPENROUTER_TEXT_MODELS[0]);
    for (const m of RETIRED) {
        assert.notEqual(vertexAi_1.OPENROUTER_TEXT_MODEL, m);
        assert.notEqual(vertexAi_1.GEMINI_FLASH_MODELS[0], m);
    }
    assert.ok(!vertexAi_1.GEMINI_FLASH_MODELS.includes('gemini-1.5-flash'));
    assert.ok(!vertexAi_1.GEMINI_FLASH_MODELS.includes('gemini-2.0-flash'));
});
(0, node_test_1.test)('a missing model moves on to the next one', () => {
    assert.equal((0, vertexAi_1.isOpenRouterModelGone)(404, ''), true);
    assert.equal((0, vertexAi_1.isOpenRouterModelGone)(400, '{"error":{"message":"google/gemini-2.5-flash is no longer available on OpenRouter"}}'), true);
    assert.equal((0, vertexAi_1.isOpenRouterModelGone)(400, 'google/x is not a valid model ID'), true);
});
(0, node_test_1.test)('other errors do not try every model', () => {
    assert.equal((0, vertexAi_1.isOpenRouterModelGone)(401, 'invalid api key'), false);
    assert.equal((0, vertexAi_1.isOpenRouterModelGone)(429, 'rate limited'), false);
    assert.equal((0, vertexAi_1.isOpenRouterModelGone)(500, 'internal error'), false);
});
//# sourceMappingURL=ai_models.test.js.map