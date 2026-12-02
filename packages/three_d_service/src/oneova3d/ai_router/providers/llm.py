"""Language/vision adapters: Vertex AI Gemini and OpenRouter.

These serve product understanding, description generation, translation,
image analysis, AI quality review and content moderation. Both are already
part of Oneova's AI stack; the router treats them as interchangeable.

Payload contract (all text capabilities):
    {"system": str, "prompt": str, "json": bool, "max_output_tokens": int}
plus `input_keys` = image blob keys to attach.
Output: {"text": str, "json": dict | None}
"""

from __future__ import annotations

import asyncio
import base64
import json
from typing import Any

import httpx

from ...domain.errors import ProviderError
from ..base import AIRequest, AIResult, Provider, register_adapter

_MAX_IMAGES = 16


def _parse_json(text: str) -> dict[str, Any] | None:
    t = text.strip()
    if t.startswith("```"):
        t = t.strip("`")
        t = t[t.find("\n") + 1 :] if "\n" in t else t
    try:
        v = json.loads(t)
        return v if isinstance(v, dict) else {"items": v}
    except json.JSONDecodeError:
        start, end = t.find("{"), t.rfind("}")
        if start != -1 and end > start:
            try:
                return json.loads(t[start : end + 1])
            except json.JSONDecodeError:
                return None
    return None


def _sniff_mime(data: bytes) -> str:
    if data[:3] == b"\xff\xd8\xff":
        return "image/jpeg"
    if data[:8] == b"\x89PNG\r\n\x1a\n":
        return "image/png"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "image/webp"
    return "application/octet-stream"


def _raise_for(resp: httpx.Response, who: str) -> None:
    if resp.status_code < 400:
        return
    retryable = resp.status_code in (408, 409, 425, 429) or resp.status_code >= 500
    raise ProviderError(f"{who} HTTP {resp.status_code}: {resp.text[:300]}", retryable=retryable)


class _HttpProvider(Provider):
    _client: httpx.AsyncClient | None = None

    def client(self) -> httpx.AsyncClient:
        if self._client is None:
            self._client = httpx.AsyncClient(timeout=self.spec.timeout_s)
        return self._client

    async def aclose(self) -> None:
        if self._client is not None:
            await self._client.aclose()

    async def _images(self, keys: list[str]) -> list[tuple[bytes, str]]:
        data = await asyncio.gather(*(self.ctx.storage.get(k) for k in keys[:_MAX_IMAGES]))
        return [(d, _sniff_mime(d)) for d in data]


@register_adapter("openrouter_chat")
class OpenRouterChat(_HttpProvider):
    """config: model, api_key (use ${OPENROUTER_API_KEY}), base_url, price_per_1k_tokens."""

    def is_configured(self) -> bool:
        return bool(self.spec.config.get("api_key") and self.spec.config.get("model"))

    async def invoke(self, req: AIRequest) -> AIResult:
        cfg = self.spec.config
        content: list[dict[str, Any]] = [{"type": "text", "text": req.payload.get("prompt", "")}]
        for data, mime in await self._images(req.input_keys):
            b64 = base64.b64encode(data).decode()
            content.append({"type": "image_url", "image_url": {"url": f"data:{mime};base64,{b64}"}})
        messages: list[dict[str, Any]] = []
        if req.payload.get("system"):
            messages.append({"role": "system", "content": req.payload["system"]})
        messages.append({"role": "user", "content": content})
        body: dict[str, Any] = {
            "model": cfg["model"],
            "messages": messages,
            "max_tokens": int(req.payload.get("max_output_tokens", 1024)),
            "temperature": float(req.payload.get("temperature", 0.2)),
            "usage": {"include": True},
        }
        if req.payload.get("json"):
            body["response_format"] = {"type": "json_object"}
        resp = await self.client().post(
            cfg.get("base_url", "https://openrouter.ai/api/v1") + "/chat/completions",
            headers={"Authorization": f"Bearer {cfg['api_key']}", "X-Title": "Oneova 3D Intelligence"},
            json=body,
        )
        _raise_for(resp, "OpenRouter")
        data = resp.json()
        try:
            text = data["choices"][0]["message"]["content"] or ""
        except (KeyError, IndexError) as e:
            raise ProviderError(f"OpenRouter malformed response: {e}") from e
        usage = data.get("usage") or {}
        cost = usage.get("cost")
        if cost is None:
            tokens = usage.get("total_tokens", 0)
            cost = tokens / 1000 * float(cfg.get("price_per_1k_tokens", 0))
        return AIResult(
            provider_id=self.id,
            output={"text": text, "json": _parse_json(text) if req.payload.get("json") else None},
            cost_usd=float(cost),
            units=usage.get("total_tokens"),
        )


@register_adapter("vertex_gemini")
class VertexGemini(_HttpProvider):
    """config: project, location, model, price_per_1k_input_tokens, price_per_1k_output_tokens.

    Auth uses the Cloud Run service account (Application Default Credentials).
    """

    _creds: Any = None

    def is_configured(self) -> bool:
        return bool(self.spec.config.get("project") and self.spec.config.get("model"))

    async def _token(self) -> str:
        import google.auth
        import google.auth.transport.requests

        if self._creds is None:
            self._creds, _ = google.auth.default(scopes=["https://www.googleapis.com/auth/cloud-platform"])
        if not self._creds.valid:
            await asyncio.to_thread(self._creds.refresh, google.auth.transport.requests.Request())
        return self._creds.token

    async def invoke(self, req: AIRequest) -> AIResult:
        cfg = self.spec.config
        location = cfg.get("location", "us-central1")
        host = "aiplatform.googleapis.com" if location == "global" else f"{location}-aiplatform.googleapis.com"
        url = (
            f"https://{host}/v1/projects/{cfg['project']}/locations/{location}"
            f"/publishers/google/models/{cfg['model']}:generateContent"
        )
        parts: list[dict[str, Any]] = [{"text": req.payload.get("prompt", "")}]
        for key in req.input_keys[:_MAX_IMAGES]:
            uri = self.ctx.storage.uri(key)
            if uri.startswith("gs://"):
                info = await self.ctx.storage.stat(key)
                parts.append({"fileData": {"fileUri": uri, "mimeType": info.content_type if info else "image/jpeg"}})
            else:
                data = await self.ctx.storage.get(key)
                parts.append({"inlineData": {"mimeType": _sniff_mime(data), "data": base64.b64encode(data).decode()}})
        gen_cfg: dict[str, Any] = {
            "maxOutputTokens": int(req.payload.get("max_output_tokens", 1024)),
            "temperature": float(req.payload.get("temperature", 0.2)),
        }
        if req.payload.get("json"):
            gen_cfg["responseMimeType"] = "application/json"
        body: dict[str, Any] = {"contents": [{"role": "user", "parts": parts}], "generationConfig": gen_cfg}
        if req.payload.get("system"):
            body["systemInstruction"] = {"parts": [{"text": req.payload["system"]}]}
        resp = await self.client().post(url, headers={"Authorization": f"Bearer {await self._token()}"}, json=body)
        _raise_for(resp, "Vertex AI")
        data = resp.json()
        cands = data.get("candidates") or []
        if not cands:
            block = (data.get("promptFeedback") or {}).get("blockReason")
            raise ProviderError(f"Vertex AI returned no candidates (block={block})", retryable=False)
        text = "".join(p.get("text", "") for p in cands[0].get("content", {}).get("parts", []))
        usage = data.get("usageMetadata") or {}
        cost = usage.get("promptTokenCount", 0) / 1000 * float(cfg.get("price_per_1k_input_tokens", 0)) + usage.get(
            "candidatesTokenCount", 0
        ) / 1000 * float(cfg.get("price_per_1k_output_tokens", 0))
        return AIResult(
            provider_id=self.id,
            output={"text": text, "json": _parse_json(text) if req.payload.get("json") else None},
            cost_usd=cost,
            units=usage.get("totalTokenCount"),
        )

