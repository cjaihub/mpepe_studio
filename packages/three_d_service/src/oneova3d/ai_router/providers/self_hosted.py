"""Oneova's own GPU model server (no third-party 3D SaaS).

The model server (packages/three_d_model_server) wraps permissively licensed
open-source models and runs in Oneova's own Google Cloud project, either as a
Vertex AI endpoint with a custom container or as a Cloud Run GPU service.
Several deployments (different models, regions, GPU types) can be declared as
separate providers in providers.yaml and the router chooses between them.

Wire contract (both modes):
  request  {"task": str, "inputs": [gs://…], "output_uri": gs://…/prefix, "params": {...}}
  response {"outputs": {name: relative_path | [relative_paths]}, "gpu_seconds": float, "metrics": {...},
            "result": {...}}   # optional inline JSON (scan_mesh not_filmed_ratio, project_points hits)
  scan tasks also take params.refs = {name: gs://…} for named inputs (manifest, masks, cameras, splat, mesh).
"""

from __future__ import annotations

import asyncio
from typing import Any

import httpx

from ...domain.errors import AwaitingCallback, ProviderError
from ..base import AIRequest, AIResult, Capability, Provider, register_adapter
from .llm import _raise_for

_TASKS = {
    Capability.IMAGE_TO_3D: "image_to_3d",
    Capability.MESH_REPAIR: "mesh_repair",
    Capability.TEXTURE_ENHANCEMENT: "texture_enhancement",
    Capability.PREVIEW_RENDER: "preview_render",
    Capability.SCAN_MASKS: "scan_masks",
    Capability.SCAN_RECONSTRUCT: "scan_reconstruct",
    Capability.SCAN_MESH: "scan_mesh",
    Capability.PROJECT_POINTS: "project_points",
}


@register_adapter("self_hosted_3d")
class SelfHosted3D(Provider):
    """config:
    mode: "vertex" | "cloud_run"
    vertex: project, location, endpoint_id
    cloud_run: url (audience = url)
    gpu_price_per_second: float  (cost model; e.g. L4 ≈ 0.0002/s on Cloud Run)
    model: informational, e.g. "trellis-image-large"
    params: default params merged into every request
    """

    _client: httpx.AsyncClient | None = None
    _creds: Any = None

    def client(self) -> httpx.AsyncClient:
        if self._client is None:
            self._client = httpx.AsyncClient(timeout=self.spec.timeout_s)
        return self._client

    async def aclose(self) -> None:
        if self._client is not None:
            await self._client.aclose()

    def is_configured(self) -> bool:
        cfg = self.spec.config
        if cfg.get("mode") == "vertex":
            return bool(cfg.get("project") and cfg.get("endpoint_id"))
        return bool(cfg.get("url"))

    def _endpoint(self) -> str:
        cfg = self.spec.config
        if cfg.get("mode") == "vertex":
            loc = cfg.get("location", "us-central1")
            return (
                f"https://{loc}-aiplatform.googleapis.com/v1/projects/{cfg['project']}"
                f"/locations/{loc}/endpoints/{cfg['endpoint_id']}:rawPredict"
            )
        return cfg["url"].rstrip("/") + "/v1/tasks"

    async def _auth_header(self) -> dict[str, str]:
        import google.auth.transport.requests

        cfg = self.spec.config
        request = google.auth.transport.requests.Request()
        if cfg.get("mode") == "vertex":
            import google.auth

            if self._creds is None:
                self._creds, _ = google.auth.default(scopes=["https://www.googleapis.com/auth/cloud-platform"])
            if not self._creds.valid:
                await asyncio.to_thread(self._creds.refresh, request)
            return {"Authorization": f"Bearer {self._creds.token}"}
        from google.oauth2 import id_token

        token = await asyncio.to_thread(id_token.fetch_id_token, request, cfg["url"])
        return {"Authorization": f"Bearer {token}"}

    def estimate_cost(self, req: AIRequest) -> float:
        # typical_units = typical GPU seconds for this task
        return self.spec.cost.per_call_usd + self.spec.cost.per_unit_usd * self.spec.cost.typical_units

    async def health_check(self) -> bool:
        if not self.is_configured():
            return False
        if self.spec.config.get("mode") == "vertex":
            return True  # Vertex endpoint health is tracked by the breaker
        try:
            resp = await self.client().get(
                self.spec.config["url"].rstrip("/") + "/healthz", headers=await self._auth_header(), timeout=5
            )
            return resp.status_code == 200
        except httpx.HTTPError:
            return False

    async def invoke(self, req: AIRequest) -> AIResult:
        task = _TASKS.get(req.capability)
        if task is None:
            raise ProviderError(f"{self.id} cannot serve {req.capability}", retryable=False)
        if not req.output_prefix:
            raise ProviderError("output_prefix is required for 3D tasks", retryable=False)
        storage = self.ctx.storage
        output_uri = storage.uri(req.output_prefix)
        if not output_uri.startswith("gs://"):
            raise ProviderError("Self-hosted model server requires GCS storage", retryable=False)
        payload = dict(req.payload)
        # Named blob references (scan tasks: manifest, masks prefix, cameras, splat, mesh) → gs:// URIs.
        refs = payload.pop("refs", None) or {}
        params = {**self.spec.config.get("params", {}), **payload}
        if refs:
            params["refs"] = {name: storage.uri(key) for name, key in refs.items() if key}
        body = {
            "task": task,
            "inputs": [storage.uri(k) for k in req.input_keys],
            "output_uri": output_uri,
            "params": params,
        }
        callback_url = self.spec.config.get("callback_url")
        if callback_url and req.callback:
            # Async mode: the server answers 202 {"task_id"} and later POSTs a signed result.
            body["callback"] = {**req.callback, "url": callback_url}
        try:
            resp = await self.client().post(self._endpoint(), headers=await self._auth_header(), json=body)
        except httpx.TimeoutException as e:
            raise ProviderError(f"{self.id} timed out", retryable=True) from e
        except httpx.HTTPError as e:
            raise ProviderError(f"{self.id} transport error: {e}", retryable=True) from e
        _raise_for(resp, self.id)
        data = resp.json()
        if resp.status_code == 202 and data.get("task_id"):
            raise AwaitingCallback(str(data["task_id"]), self.id)
        outputs = data.get("outputs") or {}
        result = data.get("result") if isinstance(data.get("result"), dict) else {}  # inline JSON answers
        if not outputs and not result:
            raise ProviderError(f"{self.id} returned no outputs", retryable=True)

        def to_key(rel: str) -> str:
            return f"{req.output_prefix.rstrip('/')}/{rel.lstrip('/')}"

        keys = {k: [to_key(x) for x in v] if isinstance(v, list) else to_key(v) for k, v in outputs.items()}
        gpu_s = float(data.get("gpu_seconds", 0))
        cost = self.spec.cost.per_call_usd + gpu_s * float(self.spec.config.get("gpu_price_per_second", 0))
        return AIResult(provider_id=self.id, output={**(data.get("metrics") or {}), **result}, output_keys=keys,
                        cost_usd=cost, units=gpu_s)
